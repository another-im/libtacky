# Overview: see messagestore.tcl for the sparse-cache complexities.

# Message dict keys: timestamp, chat_jid, from_jid, from_resource, body,
#   server_id, own_id, origin_id, reply_id, reply_to, raw_xml (debug),
#   server_status, encryption, fail_reason, attachments, thread,
#   thread_parent (XEP-0201: '' on the chat's timeline; see THREADS.md),
#   unstyled (XEP-0393 §7: the sender asked for no styling; not a column,
#   the store reads it back from raw_xml -- see styling.tcl).

# chat_jid: MUC groupchat - room@muc?join; MUC PM - room@muc/nick;
#   1:1 - bare JID.

# server_status answers one question - "does the server have this exact
# message?" - and nothing else (direction is is_outgoing, from own_id):
#   ""          the server has it: incoming, MAM, carbon, or a confirmed
#               send - all the same situation
#   "pending"   ours, sent, not yet confirmed on the server
#   "uploading" ours, attachment HTTP PUT in flight (XEP-0363)
#   "failed"    ours, didn't reach the server (retryable)
#
# Incoming stanzas: live (OnMessage/ingestLive) and archived
# (ParseResultNode) stanzas share one ingestion core, Classify:
#   1. Dedup on the envelope ids (server stanza-id / @id), before
#      anything else:
#      1.1 an outgoing message may be confirmed - and its timestamp
#          relocated to the incoming stamp (MAM archive delay or MUC
#          ack live arrival time)
#      1.2 a match against an existing non-outgoing -> discard as duplicate
#      1.3 no id match -> new, carry on
#   2. Decrypt OMEMO
#   3. Classify the contents: a real body is stored and surfaced
#      (<New>); a control stanza (receipt, chat marker, chat state)
#      or other bodyless payload is currently discarded.
# XEP-0334 hints on what we receive: <no-store/>, <no-permanent-store/>
# and <store/> are the sender's word to the servers on the path -- whether
# offline storage and the archive keep the message -- and this module is not
# on that path. Local history is the user's own record of what this device
# showed them, and is kept whatever the hint says: a peer cannot make a
# device forget a message it displayed (that would be disappearing messages
# the user never agreed to), and the row is also what the archive's copy
# dedups against and what a reply, a reaction or a correction resolves to.
# A bodyless stanza -- a chat state (sent with <no-store/>), a receipt, a
# marker -- is never history either way. On what we send the hints are set
# where they belong: <no-store/> on chat states, <store/> on reactions,
# retractions and <displayed/> markers so the archive keeps them; a
# receipt and a <received/> marker go out together, without one
# (SendMarker).
#
# === GUI events ===
#
#   <New>       insert a newly-persisted message; direction (outgoing vs
#               incoming) and checkmark derive from the message dict
#               (is_outgoing / server_status), not the event name
#   <Status>    update a displayed entry's send/receipt state in place
#   <Confirmed> a pending send was acknowledged; rekey if the stamp moved
#   <Reactions> replace a displayed entry's aggregated reaction map
#   <Edited>    re-send a full row to redraw an edited message in place
#   <Retracted> flip a displayed entry to a tombstone (jid + timestamp only)
#   <OwnRead>   our own read watermark moved (this device or another one)
#   <Elsewhere> (bus only, never on the wire) -jid J -at US: another
#               device of ours wrote in J or displayed it, at US (the
#               stanza's trusted stamp, or "" for now)
#   <SentHere>  (bus only) -jid J: a send from this device in J (ReadBySend)
#   <ReadHere>  (bus only) -jid J: the user read J on this device
#               (mark_own_read, chats view), whether the read point moved
#
tacky::type tacky_message {
    option -client -readonly yes

    component messagestore -public messagestore
    # A 1:1 chat's history from the contact's own archive (gwhistory.tcl).
    component gwhistory -public gwhistory

    variable client
    # The room members the last wire stanza BuildMessageStanza made leaves
    # out (omemo last_left_out), read by the caller right after it for the
    # row's omemo_left_out; {} for every other stanza.
    variable BuiltLeftOut {}
    # oid -> the profiles of the OMEMO wire stanza BuildMessageStanza made
    # for it, this instance's, the newest MaxBuiltProfiles kept: what the
    # message's readable record, built after it, names as the encryption
    # (XEP-0380), the profile the wire used. Keyed by the
    # message, so a second wire built before a record names nothing wrong.
    variable BuiltProfiles {}
    typevariable MaxBuiltProfiles 64
    # oid -> the readable record of the OMEMO wire stanza BuildMessageStanza
    # made for it (SealedRecord), the newest MaxBuiltProfiles kept: the wire
    # with its ciphertext opened, what the record of the message stores
    # rather than a second build in the clear (an own file's
    # record showed the SIMS share of a cleartext build, not the XEP-0448
    # one the envelope carried).
    variable BuiltRecords {}
    # Retractions held for OMEMO 2 keys (SendRetraction): a list of
    # {chatJid targetId deadline-ms}, and the timer that gives up on them.
    variable HeldRetractions {}
    variable RetractionTimer ""
    typevariable RetractionHoldMs 30000
    # domain -> 1 or 0: whether its disco#info names SEALED_SIGNALS_FEATURE,
    # "" while asked; this stream's (OnReady starts it over). SealedSignal.
    variable SealedSignalsSeen {}
    typevariable SEALED_SIGNALS_FEATURE https://ns.another.im/push/sealed-signals/0
    typevariable MaxSealedSignalsSeen 1024
    # Signals held for a seal (SendSignal): {chatJid content write
    # deadline-ms} each, and the timer that gives up on them.
    variable HeldSignals {}
    variable SignalTimer ""
    # >0 while FlushHeldSignals runs: a signal it holds again leaves the
    # timer to the flush's end.
    variable SignalFlushing 0
    typevariable SignalHoldMs 15000
    typevariable MaxHeldSignals 256
    variable PendingRetry
    # tag -> the ids of the tagged calls in flight under it (TagStart)
    variable ActiveTags
    # call id -> {tag onerror}: a tagged call not answered yet
    variable TagCalls
    variable TagSeq 0

    # The most emoji one reactor's set keeps (ParseReaction).
    typevariable MaxReactions 20
    # What a request only the server can answer says while the host says
    # there is no network (NoSession).
    typevariable NotConnected "the account is not connected"

    # Syncs that have emitted <CatchupStarted> and still owe a
    # <CatchupDone>, keyed by room chat jid or "" for the account archive;
    # the value is the run's number (CatchupSeq), which every callback of
    # the run carries. mam.tcl keeps a query alive across a drop, so a run
    # settled by a drop or a resume can still be answered after the next
    # run of the same key has started: CatchupCurrent tells its callbacks
    # apart, and they stop there rather than walk on beside the new run.
    variable CatchupInFlight
    variable CatchupSeq 0
    # Chats whose top-hole fetch (`history` on opening a chat) is in
    # flight, chat jid -> 1.
    variable TopFetching {}
    # 1 while a peek page (the account archive's newest, or a joined
    # room's, read before the walk brings what came before it) is filed:
    # its rows are the newest and come before the older ones the walk
    # brings, so an
    # OMEMO row may be opened out of order within the ratchet's skip, or
    # kept sealed (unreadable `sealed`) for the walk to open in order
    # (DecryptPhase, omemo.tcl).
    variable PeekLive 0
    # 1 while a page paged back into (IngestMamBatch) is filed: ahead of
    # its turn too while the account's run is in flight.
    variable HistoryBack 0
    # The rows a correction landed on while the archive page being filed
    # was read (CatchupPage, IngestMamBatch): {chat,rowTs 1 ..}. A page's
    # results come oldest first, so a later correction on it with the same
    # stamp as one applied before it on the page is the newer (EditTieWins).
    variable PageEdits {}
    # The account run in flight: chat -> the rows its pages stored so far.
    # A run that ends normally tells each chat its <CatchupDone>
    # (SettleCatchup); one a drop or a resume settles short tells them
    # from here (CatchupSettled), so what its early pages stored is still
    # alerted on, though the next run starts past it.
    variable RunCounts {}
    # A forward walk asks for its next page as soon as a page's <fin/> names
    # the cursor, before that page is processed, so the round trip runs
    # while this side stores and decrypts (OnCatchup, OnMucCatchupForward).
    # The asked page's answer is handled only after the processing that
    # follows it returns -- one thread, and the processing never enters the
    # event loop -- and picks up what that processing left here: key ""
    # (the account) or the room chat jid -> {run page acc}, the walk's
    # accumulator with the page it was left for.
    variable AheadAcc {}

    # What the archive's chat markers moved while a sync was running, told
    # once when it settles rather than as each page lands: a
    # `displayed` covers every message up to the one it names, so a walk
    # past a few of them told the same rows over and over, each one a
    # redraw. The store is written at once; only the events wait.
    # chat -> timestamp -> remote_status, and chat -> our read point.
    variable SyncStatus {}
    variable SyncOwnRead {}
    # Room readers moved while a sync runs, {chat {reader row}}, told as
    # <Readers> when it settles (FlushSyncMarkers).
    variable SyncReaders {}
    # 1 while OnReady or OnResumed closes the old run and opens the next:
    # a settle in between is not the sync's end, and flushes nothing.
    variable Restarting 0
    # XEP-0231 thumbnails an archived row named while its chat was quiet,
    # {chatJid from cid targetId author idx mime} each, asked once it is
    # not (FlushQuiet): the host draws a walk's rows at its end, and the
    # sender's device may have gone by then, which MayFetchThumbnail asks
    # again. At most MaxHeldThumbs, the newest kept: a long walk of
    # thumbnailed rows asks no more than that many IQs at its settle, and
    # the rows past it keep the share without the small picture.
    variable HeldThumbs {}
    typevariable MaxHeldThumbs 200
    # 1 while a page of a sync is processed (PageMemo): what its rows set
    # off is an archived row's doing (HoldsForArchived).
    variable InPage 0

    # The account catch-up (LIVENESS.md §4-§5). With a message in the store
    # it is two phases under one bracket. The PEEK first: the archive's
    # newest page (PeekPageMax, `-before` the end; the server holds it to
    # its own page size, ejabberd 250, Prosody 50), stored and told at
    # once, so the newest messages draw within one round trip, an `older`
    # hole per chat below what it brought where the archive between is
    # unknown (PlacePeekHoles) so paging back fills on demand. A page that
    # brought no message of a peer -- our other device's markers,
    # receipts and own messages, which a read-up on the phone leaves as
    # the archive's newest, and its OMEMO rows kept sealed -- draws
    # nothing, so the page before it is asked, up to PeekPagesMax pages,
    # until one brings a peer's row. When a page reaches the anchor the
    # archive is contiguous and the run is over. Else the WALK: the
    # archive *forward* from the newest 1:1
    # server id, page after page until the server says complete, with no
    # cap: nothing between the last stored message and now is left to the
    # server's queue; the peek's rows come again as duplicates, in order,
    # and the sweep of each page proves the holes false. Without a stored
    # message -- a new account -- it is the first walk: the last 30 days
    # newest-first, this many pages of 50 at most, `older` holes bounding
    # what it did not reach so each chat pages back on demand.
    typevariable MaxCatchupPages 20
    # How many JIDs StrangerDropped keeps, and how many new ones it takes
    # in an hour (StrangerDroppedPerHour): a flood from rotating JIDs past
    # that is not remembered, so it neither pushes out the JIDs held before
    # it nor writes the store for each of its stanzas.
    typevariable StrangerDroppedMax 256
    typevariable StrangerDroppedPerHour 32
    # StrangerDropped's list, read from the store once (StrangerRead), the
    # JID dropped least recently first, held as a dict (JID -> 1) in that
    # order; and the stamps (seconds) of the
    # JIDs it took in the last hour.
    variable StrangerList {}
    variable StrangerRead 0
    variable StrangerTaken {}
    typevariable PeekPageMax 250
    typevariable PeekPagesMax 3
    # The forward walk's end is the server's `complete` -- and, against a
    # server that never says it, a `last`
    # that repeats or points back at a page already walked, or this many
    # pages (20,000 stanzas at 50 a page) as the last resort. Either settles
    # the run as stopped short, <CatchupDone> saying why in -reason.
    typevariable MaxForwardPages 400
    # What a forward walk (the account's and a room's) asks for a page.
    # ejabberd's mod_mam answers up to 250; Prosody holds a page to its
    # max_archive_query_results (50 by default) and says it is not
    # complete, and the walk carries on from `last` whatever the size. A
    # page is a round trip, which on a phone is the walk's cost as much as
    # the processing: 2,000 missed messages are 8 pages rather than 40.
    typevariable ForwardPageMax 250
    # How many stranger-dropped results one account run keeps for a later
    # page that may show we wrote to their sender (HoldStranger).
    typevariable StrangerHeldMax 500
    # How far back a walk from a stamp of ours with no stored row to
    # continue after starts when our server's clock offset was never
    # learnt (ServerBound): the skew it forgives.
    typevariable ServerSkewWidenUs [expr {2 * 3600 * 1000000}]
    # How far a measured offset (XEP-0202, OnServerTime) may be from 0, or
    # from the one in hand, and count as the same (settle_offset).
    typevariable OffsetDeadbandUs [expr {5 * 1000000}]
    # The largest offset believed, measured or kept (plausible_offset).
    typevariable OffsetMaxUs [expr {12 * 3600 * 1000000}]
    typevariable FirstWalkWindowUs [expr {30 * 86400 * 1000000}]
    # The first walk's first page waits at most this long for the bookmarks
    # fetch to answer (with rooms, with none or with an error:
    # bookmarks:<Fetched>), so the rooms appear before the account archive
    # floods the list (CHATLIST.md §3); the query itself goes at the
    # <Ready> (FirstWalk). 0 processes the page as it comes, which is what
    # the suites set.
    typevariable FirstWalkWaitMs 3000
    # Where the forward walk starts when the anchor has no id the archive
    # knows: this far before the newest 1:1 timestamp.
    typevariable AnchorMarginUs [expr {5 * 60 * 1000000}]
    # A row stored this long after the room was last heard is not the one
    # it was heard with (OnMucLeft, MucWalkStart: the room's Touch comes
    # just before its row is stored).
    typevariable OutSlackUs 2000000
    # How far below the anchor the forward walk after a peek that did not
    # reach it goes on from (StartWalk): what a server delivering out of
    # the archive's order (several processes) may have archived before the
    # anchor and not delivered yet when the link dropped.
    typevariable ReorderMarginUs [expr {10 * 1000000}]
    # When the link was last heard alive before the latest drop (liveness
    # heard_wall, conn status last_heard_ms), in microseconds, as last
    # written to the store (module_state message/link_heard, NoteLinkHeard);
    # 0 for none written by this process.
    variable LinkHeardStoredUs 0
    # How many stored ids a walk tries, newest first, when the archive no
    # longer knows the one it continues after (ProbeIds), before it reads
    # from the archive's start.
    typevariable RewalkProbesMax 20
    # How far below the refused id's stamp the first of them is (ProbeIds):
    # a stored row stamped just under it may be one the archive holds
    # after it, ours and the server's clocks apart, and a walk after that
    # one would skip what lies between. As PendingMarginUs, the skew the
    # walk forgives; what it costs is the rows of that span read again.
    typevariable ProbeMarginUs [expr {30 * 60 * 1000000}]
    # How far before the oldest send still pending a forward walk (the
    # account's, a room's) starts. A pending row is stamped by this
    # device's clock and its archive copy by the server's, so the margin
    # is the skew the walk forgives; what it costs is a page of messages
    # already stored, walked again.
    typevariable PendingMarginUs [expr {30 * 60 * 1000000}]
    # An OMEMO send parked for keys (NeverLeft) that RetryPending still
    # finds parked at this many connects, once it is at least this old,
    # fails as `encrypt` rather than waiting for good: a peer whose device
    # lists never come (a gateway that answers its PEP with a passing
    # error, or not at all) would hold one pending for good. Warming
    # retries within a connect do not count
    # (message-omemo-warming-ticks-keep-row-pending).
    typevariable ParkedMaxPasses 3
    typevariable ParkedMinAgeUs [expr {10 * 60 * 1000000}]

    # LiveStamp's windows: whether our server's delay stamps are the
    # offline flush's (OfflineWindow, with the timer that ends it), and the
    # rooms whose join history is still arriving (room bare JID -> 1).
    variable OfflineWindow 0
    variable OfflineTimer ""
    # When the open window (offline or resume) began, and when the last
    # message or presence came in, in milliseconds (OfflineWindowTick).
    variable WindowOpenMs 0
    variable LastInboundMs 0
    # The resume window (LiveStamp): whether what the server resends on a
    # resumed stream is arriving, and when the session it resumes began
    # (microseconds, "" before the first fresh <Ready>).
    variable ResumeWindow 0
    variable SessionStartUs ""
    # When the link last dropped (the first <Interrupted>/<Disconnect> since
    # the last <Ready> or <Resumed>), and, for the stream a resume brought
    # back, that drop: the server resends what it queued after it and what
    # we had not acked just before it, so a resent stamp much older than
    # the drop is no queued stanza's, however long ago the session began
    # (SessionStartUs alone, after days of resumes, covered days).
    variable DropUs ""
    variable ResumeFloorUs ""
    variable JoinHistory {}
    # The offline and resume windows end OfflineWindowMs after the last
    # stanza that came in, not after they opened: what the server hands
    # over (its offline flush, or a resumed stream's queue, which ejabberd
    # stamps Resent from our domain) may sit behind thousands of presences
    # that take the client longer than that to work through, and the
    # stamped messages behind them are the ones that matter. A stream that
    # never goes quiet ends them after OfflineWindowCapMs all the same.
    typevariable OfflineWindowMs 15000
    typevariable OfflineWindowCapMs [expr {10 * 60 * 1000}]
    # How far before the resumed session's start a resent stamp may fall,
    # and before the offline floor a flushed one: the server's clock and
    # ours need not agree.
    typevariable ResumeSkewUs [expr {5 * 60 * 1000000}]
    # The offline window's floor (TrustedStamp): when this device was last
    # active on the account before this session, in microseconds. Nothing
    # the server stored offline predates our previous session's last
    # activity, so a server-looking stamp from before it (less the skew)
    # is a peer's and not the row time. Read from the store at <Ready>
    # (module_state message/activity, which NoteActivity writes at every
    # <Ready>, <Resumed> and drop and, at most once a minute, on live
    # traffic, so a run that dies without a drop still leaves a floor
    # close to its end); on the first session, with none stored, it is
    # the session's start less OfflineFloorBoundUs, as far back as the
    # first walk reads the archive anyway. The moment written is the
    # last the link was known alive (LinkHeardUs): a phone that slept
    # notices the drop at its wake, hours after the link died, and a
    # floor written then refused every stamp of the flush that followed.
    variable OfflineFloorUs ""
    # The backdating bound of both windows (TrustedStamp):
    # when the previous stream was last heard alive (StoredLinkHeard, what
    # the drop stored), moved onto the server's clock by its offset and less
    # BackdateMarginUs, or less ResumeSkewUs with no offset learnt; "" with
    # no stored moment. What the server stored offline or queued for a
    # resume came after the link last spoke, so a stamp naming our server
    # or account from before it is a peer's (HeardFloor).
    variable HeardFloorUs ""
    typevariable BackdateMarginUs [expr {60 * 1000000}]
    variable ActivityStoredUs 0
    typevariable OfflineFloorBoundUs [expr {30 * 86400 * 1000000}]
    # Rows stored at their arrival time while the process slept -- the
    # kernel's buffer, read at the wake -- carry a stamp hours late; the
    # archive has the right one. From the drop that followed a sleep, the
    # moment the link was last heard and the moment of the drop, the span
    # the wake's rows are stamped in (Relocate; the walks start before it:
    # DoCatchup, the rooms' MucCatchupForward), "" after a drop with no
    # sleep; and which walks have started from it since (the account's
    # once, each room once), as a resumed stream walks again.
    variable SuspectFromUs ""
    variable SuspectUntilUs ""
    variable SuspectWalked 0
    variable SuspectRoomsDone {}
    # The rooms' forward walks, run behind the account's and a few at a
    # time (PumpRoomWalks) rather than one per joined room at once beside
    # it. A room's walk start, taken at its join before its newest page
    # (the peek) stores anything: room chat jid -> {mode after|start value
    # cursor sweepFloor}. The rooms whose peek left a gap, waiting for a
    # walk: room chat jid -> that start, with `peeked` 1 when a peek is
    # above the gap. The rooms walking now, the same. A drop or a fresh
    # stream empties the line (the walks running settle with the rest);
    # the next stream's joins fill it again.
    variable RoomWalkStart {}
    variable RoomWalkQueue {}
    # Each room in that line -> its newest stored stamp ("" for none), read
    # when PumpRoomWalks first weighs the room: the order it picks by, read
    # once a room rather than for every room in line at every pick.
    variable RoomWalkTs {}
    # Rooms that put us out after rows came in that the room did not send
    # us as an occupant (OnMucLeft): room chat jid -> the last time it was
    # heard so (muc HeardAt, microseconds), where its next walk starts
    # (MucWalkStart) rather than after those rows.
    variable RoomOutFrom {}
    variable RoomWalking {}
    # Set while a resumed stream settles the account run it is about to
    # start again: no room walk starts in between.
    variable RoomWalksHeld 0
    # Room walks at once. Each asks its next page ahead, so two keep four
    # room queries in flight beside the account's; one room whose service
    # is slow does not stall the rest; and one thread stores and decrypts
    # every page, so more walks would only interleave and delay the rooms
    # first in line.
    typevariable MaxRoomWalks 2
    typevariable ActivityNoteUs [expr {60 * 1000000}]
    # own_id -> how many RetryPending passes found that OMEMO send still
    # parked (ParkedMaxPasses).
    variable ParkedPasses {}

    # Whether the bookmarks fetch has answered this session
    # (bookmarks:<Fetched>, or a <Changed>).
    variable BookmarksSeen 0
    # The first walk's wait for the bookmarks, while it runs.
    variable FirstWalkTimer ""
    # The gap between the account run's newest page and our initial
    # presence (AskGap). The run's queries go out at the <Ready>, ahead of
    # the initial presence (client.tcl InitialPresence), and the server
    # reads one stream's stanzas in order: the newest page is cut before
    # the session is available, and what the server archives between the
    # two is delivered neither live (no available resource) nor by the
    # page (cut before it came); without an offline store, nowhere at all
    # (the GTK client's check, 2026-11-28: one of 120 messages a contact
    # wrote across the reconnect, never stored). So a run whose newest
    # page was asked before our own presence came back from the server
    # asks once more, after the newest archive id it saw, once it has.
    #   PresenceSeen  1 once the server has reflected this stream's initial
    #                 presence (or GapWaitMs passed, or the stream resumed:
    #                 the session stayed available), 0 from a fresh <Ready>
    #   TopAskedSeen  PresenceSeen as it was when the run's latest query
    #                 that reaches up to now went out
    #   GapAfter      the newest archive id the run's pages brought
    #   GapHeld       {acc complete reason} of a settle waiting for the gap
    #   GapTimer      the wait for the reflection, at most GapWaitMs
    variable PresenceSeen 1
    variable TopAskedSeen 1
    variable GapAfter ""
    variable GapHeld ""
    variable GapTimer ""
    variable GapPages 0
    typevariable GapWaitMs 5000
    # 0 asks no gap query: the unit suites' mock server reflects no
    # presence and answers each query by hand (tests/client/helpers.tcl);
    # the gap's own cases there turn it back on.
    typevariable GapCheck 1
    # The first walk's first page, answered while the wait ran: {acc page
    # mamResult}, processed when the wait ends (FirstWalkWaitOver).
    variable FirstWalkHeld ""
    # Whether a new account's first walk is under way. Its archive was
    # written before this device had OMEMO keys, so what of it this device
    # cannot read never could be: counted in its day's run as anywhere
    # else, with no session repair (Classify, omemo decryptForwarded's
    # skipUnreadable).
    variable FirstWalkLive 0
    # The account run that is the first walk or its continuation
    # (ContinueFirstWalk), "" while none is: its settling never starts
    # another continuation.
    variable FirstWalkRun ""
    # 1 while ingestLive classifies a stanza that arrived undelayed (a
    # WebXDC app's realtime data is told then only, webxdc.tcl Observe, and
    # a meeting invitation rings then only, meetings.tcl Observe).
    variable LiveUndelayed 0
    # Whether the account run under way has already retried an errored
    # page: one retry, then the run settles and the next connect walks
    # again from the same anchor.
    variable CatchupRetried 0
    # The account walk last settled ended complete (SettleCatchup) and no
    # other has started since (CatchupStart): the store holds every 1:1
    # message up to its newest, live ones following on the stream. What
    # lets the client write the call tier's archive cursor (client.tcl
    # CallInboxCursor, callinbox.tcl).
    variable WalkComplete 0
    # 1 once TidyRoomChats ran for this client (SettleCatchup).
    variable RoomChatsTidied 0
    # While an archive page is filed (CatchupPage): bare JID -> whether it
    # is a room we know (IsKnownRoom), asked once a page rather than once a
    # result (a bookmark read each); "" outside a page. Nothing a page files
    # makes a room known or forgets one: a join, a bookmark and a MUC/Sub
    # subscription all wait for the server.
    variable KnownRoomMemo ""
    # XEP-0490 items naming a stanza-id this device does not hold yet, chat
    # -> stanza-id. The node is read at <Ready>, before the archive walk has
    # landed the rows the items point at, so on a fresh device every one
    # would resolve to nothing and every archived message count as unread
    # though another device displayed it. Kept, and resolved again as each
    # catch-up page stores its rows (ResolvePendingMds).
    variable MdsPending
    # XEP-0490: chat -> the stanza-id last published for it by this device,
    # sent or acknowledged (PublishDisplayedAt publishes no item twice); a
    # refusal forgets it, and so does a fresh stream.
    variable MdsPublished {}
    # Room chat -> {stanza-id stamp} of the message the room
    # was last told we displayed (RoomDisplayed), so none is marked twice
    # and no marker goes back behind it.
    variable RoomMarked {}
    # Chat -> the read point it had
    # before this device moved it (mark_own_read, a send of ours:
    # ReadBySend) and no mark_displayed has read since: the 1:1 marker then
    # names the newest received markable message past it, not only the one
    # at the read point, which may be our own. Memory only, taken by the
    # next mark_displayed.
    variable LocalReadFrom {}
    # After 1.2.25, 1:1 chat -> the stamp of the newest message this
    # process sent a displayed marker for, so a look back does not mark it
    # again. Memory only.
    variable Marked1 {}
    # Room -> {chat JID, read stamp}, while a read waits for the room's
    # disco#info to say whether it gets markers (RoomMarkersAllowed).
    variable RoomHeld {}
    # 1 once this stream's fetch of the node (OnReady) was answered: from
    # then on MdsPublished holds every chat's point the node had, as later
    # events and our own publishes moved them (readPointsKnown).
    variable MdsKnown 0
    # 1 once this stream's fetch of the node was
    # answered: its items, or no node (item-not-found and the like); and
    # chat -> the stamp of the newest message of ours a catch-up page holds
    # in a chat with no read point, waiting for that answer
    # (SeedReadPoints). Memory only, both reset at <Ready>.
    variable MdsAnswered 0
    variable SeedOwn {}
    # The number of this stream's fetch of the node while it is out
    # (OnReady), 0 once it was answered in any way (a timeout too): notify
    # holds its catch-up alerts while it is out (ReadPointsPending), since
    # ejabberd answers the archive walk before the PEP fetch made beside
    # it, and a chat another device read through would alert as unread
    # (the owner's report, 2026-12-08: 62 messages answered on the laptop
    # told on the phone). message:<ReadPointsIn> says it was answered.
    variable MdsAsk 0
    variable MdsAsking 0
    # Every item the node's reads brought, applied or not, keyed as
    # callinbox read_points keys one ({jid norm} of the item's id): what
    # readPointsKnown hands the call tier beside MdsPublished, so an item
    # ApplyMdsItems skipped (a `by` naming a third party, a secret chat's)
    # is not new to it at every lock.
    variable MdsSeen {}
    # XEP-0085 §5.1, per 1:1 chat or PM: 1 the peer sends chat states, 0 it
    # answered without one (ChatStatesSupported). Memory only: a peer's
    # client may change, and the next message tells again.
    variable ChatStatesSeen {}
    # Our account's disco#info features (NeedOwnFeatures), {} until known,
    # and whether they are; a joined room's (OnMucRoomInfo), room bare JID
    # -> features, absent until known.
    variable OwnFeatures {}
    variable OwnFeaturesKnown 0
    # Whether our account has an archive (XEP-0313): "" not known yet, 1
    # it answered a catch-up page or our account's disco#info (or the
    # server's) lists urn:xmpp:mam:2, 0 when the disco#info lists it
    # nowhere or a query was refused as a service it does not have
    # (NoArchiveError). Kept across streams; each says again. Under 0 the
    # catch-up asks nothing and places no hole (DoCatchup): a hole the
    # archive can never fill cut the chat's view at it, and paging back
    # past it failed with the archive's error (RVL-TCL M2).
    variable AccountArchive ""
    # Our server's clock less ours (XEP-0202, ServerOffset), "" until
    # learnt or read from the store; whether this session asked, and
    # whether this session's answer is in (ServerOffsetFresh: calls.tcl's
    # stale verdict is exact only then).
    variable ServerOffsetUs ""
    variable ServerOffsetAsked 0
    variable ServerOffsetFresh 0
    # 1 once ServerOffset looked in both stores and found none: every row
    # and every live stanza asks it (FromServerClock, StampWindow), and a
    # server that never answers urn:xmpp:time must not cost each of them
    # the stores' queries. OnServerTime's answer sets ServerOffsetUs.
    variable ServerOffsetLooked 0
    # A measured offset that differs from the one rows are being filed by
    # while an archive run is out (OnServerTime): applied when no run is
    # (ApplyPendingOffset), so one run files every page by one offset.
    variable PendingOffsetUs ""
    variable ArchiveHolesDropped 0
    # The account run's results the stranger rule dropped, kept for a
    # later page of the run that shows we wrote to their sender
    # (HoldStranger): {run R n N held {bareJid {resultNode ...} ...}}.
    variable StrangerHeld {}
    variable OwnFeaturesAsked 0
    variable RoomFeatures {}
    # An album source message's id -> {chat ts} of its row, while the
    # server has not acked it (SourceWrite, AckSources).
    variable SourceOwners {}
    # chat -> 1 where a sealed album's source message waits for keys
    # (SourceWrite's NOT_READY), looked at again when OMEMO says keys came
    # (FlushSealedSources).
    variable SealedWaits {}
    # chat -> the own ids of rows whose caption waits for an album's other
    # files (after_oids, CaptionWaitsOn), and the pending look at them.
    variable CaptionWaits {}
    variable CaptionLook ""
    # Stanza-ids taken while their archive's features were unknown
    # (ArchiveStanzaId): "" for our account's or the room's bare JID ->
    # {chatJid id ...}, demoted if the answer says the ids were not its own.
    variable ProvisionalSids {}
    typevariable MaxProvisionalSids 1000
    # A room's archived messages that carry an occupant id, read before the
    # room vouched for ids or ours there was known (ArchivedOwnOrHold):
    # room chat -> {serverId occupantId ownId ...}, at most
    # MaxProvisionalOwn a room. Kept over a reconnect: the rows stay
    # filed as they were until the room's ids are in.
    variable ProvisionalOwn {}
    typevariable MaxProvisionalOwn 1000
    # Chats (-> 1) where an archive copy carrying another copy's stanza-id
    # was filed before that copy (RearchivedRow): where the scan for it
    # runs.
    variable RearchivedChats {}
    # How long after a send a bounce (type=error with our id) still fails
    # the row once our server has acked it (OnMessage).
    typevariable BounceWindowUs [expr {10 * 60 * 1000000}]
    # Our latest attempt to send each row (WriteOrFail, PmReplay): own id ->
    # {when, on our clock; our full JID then}, memory-only. A refusal that
    # names a send of the row older than this one is no word on it
    # (StaleRefusal). SendTriesMax bounds it.
    variable SendTries {}
    typevariable SendTriesMax 2000
    # The clocks' disagreement a <delay/> on a refusal is forgiven before it
    # counts as older than our latest send (StaleRefusal).
    typevariable StaleRefusalMarginUs 2000000
    # Our reaction sends a bounce may still name (SetReactions,
    # RevertReaction): stanza id -> {chat target target_ts sender label old
    # sent at}, the newest ReactionSendsMax of them.
    variable ReactionSends {}
    typevariable ReactionSendsMax 64
    # Our corrections a bounce may still name (edit, RevertEdit): stanza
    # id -> {chat target_ts edit_ts before at}, the newest EditSendsMax.
    variable EditSends {}
    # XEP-0439: the action a peer last pressed of a message of ours, by
    # {chat message_id}, ActionPicksMax at most (ActionSelected); in memory
    # only, nothing stored.
    variable ActionPicks {}
    typevariable ActionPicksMax 1024
    typevariable EditSendsMax 64
    # The constructor's `preserve_history` sweep (SweepKept), pending.
    variable SweepTimer ""

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        install messagestore using tacky_messagestore $self.messagestore \
            -store [$client store] -account [$client account_id] -client $client \
            -invitecmd [mymethod InviteContent] \
            -sendertrustcmd [mymethod SenderUntrusted]
        install gwhistory using tacky_gwhistory $self.gwhistory \
            -client $client -message $self
        array set PendingRetry {}
        array set ActiveTags {}
        array set TagCalls {}
        set CatchupInFlight [dict create]
        set MdsPending [dict create]
        $client bus subscribe $self sm:<Ack>     [mymethod OnSmAck]
        $client bus subscribe $self sm:<Refused> [mymethod OnSmRefused]
        $client bus subscribe $self muc:<Joined> [mymethod OnMucJoined]
        $client bus subscribe $self muc:<Left>   [mymethod OnMucLeft]
        # A destroyed room is left too, told as <Destroyed> alone, and for
        # good: no -involuntary, so its walk's frontier goes.
        $client bus subscribe $self muc:<Destroyed> [mymethod OnMucLeft]
        $client bus subscribe $self muc:<Subject> [mymethod OnMucSubject]
        $client bus subscribe $self muc:<RoomInfo> [mymethod OnMucRoomInfo]
        # A MUX room's native join says our occupant id in all its
        # channels (MyOccupantIdFor).
        $client bus subscribe $self mux:<Joined> [mymethod SettleProvisionalOwn]
        $client bus subscribe $self messagestore:<Inserted> [mymethod OnInserted]
        $client bus subscribe $self message:<Status> [mymethod OnOwnStatus]
        $client bus subscribe $self omemo:<SessionReady> \
            [mymethod OnOmemoSessionReady]
        # A peer's device_list resolving (to devices or empty) also wakes
        # a blocked send: re-running encrypt either warms further, or
        # TERMINAL-fails on an empty list so the message stops hanging.
        $client bus subscribe $self omemo:<DevicelistResolved> \
            [mymethod OnOmemoSessionReady]
        # omemo's account-level prerequisites (store, own device_list) may
        # land either side of the catchup that drives RetryPending, so
        # retry pending OMEMO sends once they do.
        $client bus subscribe $self omemo:<SelfReady> \
            [mymethod OnOmemoSelfReady]
        # The user switched OMEMO off for a chat: its sends still parked
        # for keys fail (OnOmemoSwitchedOff).
        $client bus subscribe $self omemo:<SwitchedOff> \
            [mymethod OnOmemoSwitchedOff]
        # A notice for the chat (see "Notices").
        $client bus subscribe $self omemo:<LegacySession> \
            [mymethod OnOmemoLegacySession]
        $client bus subscribe $self <Ready>      [mymethod OnReady]
        # Every message and presence holds the offline and resume windows
        # open (OfflineWindowTick).
        $client bus subscribe $self <Message>    [mymethod NoteInbound]
        $client bus subscribe $self <Presence>   [mymethod OnPresenceIn]
        # A resumed stream is a reconnect too (LIVENESS.md §4): the server
        # may have let the session go while we were away, and even one it
        # kept has the archive to answer for the gap; a resume with nothing
        # missed costs one page that answers complete.
        $client bus subscribe $self <Resumed>    [mymethod OnResumed]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        # The session retrying a transport failure by itself: what
        # <Disconnect> never says under -autoreconnect 1. The brackets
        # settle, or a catch-up whose link died blocks the next one.
        $client bus subscribe $self <Interrupted> [mymethod OnDisconnect]
        # The first walk of a new account waits for this (§5).
        $client bus subscribe $self bookmarks:<Changed> [mymethod OnBookmarksChanged]
        $client bus subscribe $self bookmarks:<Fetched> [mymethod OnBookmarksFetched]
        # A stranger the rule dropped messages from, now a contact: their
        # chat's newest archive page (StrangerAdmitted).
        $client bus subscribe $self roster:<Changed> [mymethod OnRosterAdmit]
        # XEP-0490: our other devices' read points arrive as PEP events on
        # this node, and ours go out from mark_displayed.
        $client pubsub handler urn:xmpp:mds:displayed:0 -own-only [mymethod OnMdsEvent]
        $client caps addFeature urn:xmpp:mds:displayed:0+notify
        # What this module reads and writes, so a peer's client knows to
        # send it (XEP-0030 disco, the caps hash): corrections (XEP-0308),
        # retractions (XEP-0424), fallback spans (XEP-0428), styling
        # (XEP-0393), replies (XEP-0461), OOB and SIMS shares (XEP-0066,
        # XEP-0385), mentions (XEP-0372, and XEP-0513's explicit ones with
        # their room-wide #channel group, 0.1.1's #associations, every role
        # and affiliation of which is read, and #hats), a silent message's
        # marker (https://ns.another.im/silent/0, silent-0.md), captions
        # (XEP-0367), contact cards (https://ns.another.im/contact/0; polls.tcl
        # says its own), XEP-0439's quick responses and XEP-0380's marker,
        # which its 3.3 has every entity that reads it advertise.
        foreach feature {urn:xmpp:message-correct:0 urn:xmpp:message-retract:1
                         urn:xmpp:fallback:0 urn:xmpp:styling:0 urn:xmpp:reply:0
                         jabber:x:oob urn:xmpp:sims:1 urn:xmpp:reference:0
                         urn:xmpp:mentions:0 urn:xmpp:mentions:0#channel
                         urn:xmpp:mentions:0#associations urn:xmpp:mentions:0#hats
                         https://ns.another.im/silent/0 urn:xmpp:message-attaching:1
                         https://ns.another.im/contact/0 urn:xmpp:tmp:quick-response
                         urn:xmpp:eme:0} {
            $client caps addFeature $feature
        }
        set WiredNow [dict create]
        # An 'uploading' row from a previous run was never sent (PUT isn't
        # resumable); reconcile it to 'failed' so the user can retry.
        $messagestore failStaleUploads
        # A direct offer from a previous run that never completed is over:
        # its session died with the process (JINGLE-FT.md §9, stream T).
        $messagestore failStaleP2pOffers
        # What the account kept before `preserve_history` was turned off
        # while this client did not exist goes as it starts: deferred, as
        # the file module that drops the files is installed after this one.
        set SweepTimer [tacky::clock after idle [mymethod SweepKept]]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler urn:xmpp:mds:displayed:0}
        if {$FirstWalkTimer ne ""} { tacky::clock after cancel $FirstWalkTimer }
        if {$SweepTimer ne ""} { tacky::clock after cancel $SweepTimer }
        if {$OfflineTimer ne ""} { tacky::clock after cancel $OfflineTimer }
        if {$RetractionTimer ne ""} { tacky::clock after cancel $RetractionTimer }
        if {$SignalTimer ne ""} { tacky::clock after cancel $SignalTimer }
        if {$GapTimer ne ""} { catch {tacky::clock after cancel $GapTimer} }
        catch {tacky::clock after cancel $CaptionLook}
        catch {$gwhistory destroy}
        catch {$messagestore destroy}
    }

    method OnReady {args} {
        # A server's word on sealed signals is asked again on this stream.
        set SealedSignalsSeen {}
        # A fresh stream. The session keeps every stanza it was handed until
        # the server acks it, across a refused resume and a fresh bind as
        # much as across a resume (sm.tcl's replay at the session's
        # Ready): before this <Ready> it has already confirmed what a
        # <failed h/> covered and written the rest to the new stream. So
        # what SM held stays wired -- resending it here too is what put o-6
        # on the wire twice (CHAOS-FINDINGS.md §1). What went out on a
        # stream without SM left the session as it was written; the archive
        # judges that (RetryPending). And what the session just replayed
        # onto a stream without SM is in the same case from now on.
        $self RefreshSmHolds
        set ArchiveJudged {}
        set replayed {}
        dict for {oid held} $WiredNow {
            if {!$held} {
                dict unset WiredNow $oid
            } elseif {!$SmHolds} {
                dict set WiredNow $oid 0
                lappend replayed $oid
            }
        }
        # An album's source message the session just replayed onto a stream
        # without SM went out and nothing will ack it: sent, as SourceWrite
        # takes one written there.
        if {[llength $replayed]} { $self AckSources $replayed }
        # The bookmarks are asked for again on every fresh session.
        set BookmarksSeen 0
        # What the server stored while we were away comes now (LiveStamp),
        # none of it from before the previous session's last activity.
        set SessionStartUs [tacky::clock microseconds]
        set DropUs ""
        set ResumeFloorUs ""
        # Not available at our bare JID until the initial presence, written
        # after this <Ready>, is the server's (AskGap).
        $self GapReset
        set PresenceSeen 0
        set floor [$self StoredActivity]
        set OfflineFloorUs [expr {$floor eq "" ? $SessionStartUs - $OfflineFloorBoundUs : $floor}]
        set HeardFloorUs [$self HeardFloor]
        $self NoteActivity 1
        $self OpenOfflineWindow
        # A bracket left open by a run whose link died -- the rooms rejoin
        # and the account walks again; nothing stale may block either. The
        # room walks waiting go first, so settling a stale one starts none.
        $self DropRoomWalks
        set Restarting 1
        try { $self SettleStale } finally { set Restarting 0 }
        # What our account's services say they do is asked again, when first
        # needed (NeedOwnFeatures).
        set OwnFeatures {}
        set OwnFeaturesKnown 0
        set OwnFeaturesAsked 0
        # Our server's clock against ours, asked at once on every fresh
        # stream (XEP-0202): every stamp the server wrote is moved onto our
        # clock by it (FromServerClock), and the call module's stale verdict
        # is exact once this session's answer is in. Asked before the
        # archive is, so what the walk files is placed by the freshest
        # answer the round trip allows.
        set ServerOffsetAsked 0
        set ServerOffsetFresh 0
        set ServerOffsetLooked 0
        # One measured while the last stream's run was out goes in now,
        # before this stream's run files anything.
        $self ApplyPendingOffset
        $self LearnServerOffset
        # XEP-0490 §4.3: what our other devices displayed while we were away.
        set MdsPublished {}
        set MdsSeen {}
        set MdsKnown 0
        set MdsAnswered 0
        set SeedOwn {}
        # An anonymous account has no other device to
        # have read anything, and no archive of its own to walk (DoCatchup).
        set MdsAsking 0
        if {[catch {$client anonymous} anon] || !$anon} {
            set MdsAsking [incr MdsAsk]
            $client iq request -type get \
                -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:mds:displayed:0
                }] -command [mymethod OnMdsItems $MdsAsking]
        }
        # RetryPending runs from OnCatchup, not here. Catchup confirms
        # whatever the server actually archived, so the retry only has to
        # deal with what genuinely never landed - and by then omemo's
        # store and devicelists have had a full MAM round-trip to warm,
        # where a retry at <Ready> is guaranteed to hit NOT_READY (the
        # message module is constructed before omemo, so its <Ready>
        # handler runs first).
        $self DoCatchup
        # A server with no archive to walk opens no bracket: what was held
        # goes now.
        $self FlushQuiet
    }

    # The stream resumed: the wired set and the rooms stay, the archive is
    # walked for whatever the server let go of meanwhile.
    method OnResumed {args} {
        # What the server queued for us while the link was down comes now,
        # under its own <delay/> (LiveStamp).
        $self NoteActivity 1
        # The session stayed available on the server: no gap.
        $self GapReset
        set ResumeFloorUs $DropUs
        set HeardFloorUs [$self HeardFloor]
        set DropUs ""
        $self OpenOfflineWindow resume
        $self RefreshSmHolds
        set RoomWalksHeld 1
        set Restarting 1
        try { $self CatchupSettled "" 0 } finally {
            set Restarting 0
            set RoomWalksHeld 0
        }
        $self DoCatchup
        $self FlushQuiet
    }

    # Every bracket still open from before this connection, settled with no
    # count: the query behind it was the old stream's.
    method SettleStale {} {
        set open $CatchupInFlight
        dict for {jid _} $open {
            $self CatchupSettled $jid 0
        }
    }

    # Bracket what a run that stopped short of now leaves unknown: a
    # `newer` hole in each 1:1 chat above the run's top $top, or above the
    # chat's newest citizen when that is higher (the rooms are their own
    # archives and bracket themselves), the chats $except names left
    # alone, and so is a chat whose newest is at or above $provenFrom (the
    # peek's floor: above its rows the archive is proven to now). The
    # bracket sits at the top rather than at the chat's own newest because
    # the run's pages proved the account's archive up to the top for every
    # chat, those with no row on them included; a bracket below the top
    # would be inside proven history, where no later walk, anchored at the
    # top or above, sweeps. One bracket per chat: an earlier one above
    # the chat's newest goes first. Pagination reaches the rest; the next
    # connect's walk sweeps what it proves contiguous.
    method PlaceReconnectHoles {{except {}} {top ""} {provenFrom ""}} {
        # Collected before any insert: `hole add` writes to the table this
        # cursor is reading.
        set newest [$messagestore newestArchived]
        foreach {jid newestTs} $newest {
            if {[string match {*\?join} $jid]} continue
            if {$jid in $except} continue
            if {$provenFrom ne "" && $newestTs >= $provenFrom} continue
            $messagestore hole remove $jid newer $newestTs
            if {$top ne "" && $top > $newestTs} { set newestTs $top }
            $messagestore hole add $jid newer $newestTs
        }
    }

    # Put out of a room, we missed whatever it broadcast while we were gone.
    # DoMucCatchup fetches one page on the way back in, so a longer absence
    # still leaves a gap: bracket it with a `newer` hole as a reconnect does,
    # and pagination reaches the rest. A voluntary leave has no gap to record.
    method OnMucLeft {args} {
        array set opts {-jid "" -involuntary 0}
        array set opts $args
        catch {dict unset JoinHistory [jid norm [jid bare $opts(-jid)]]}
        set chatJid $opts(-jid)?join
        dict unset RoomWalkQueue $chatJid
        dict unset RoomWalkTs $chatJid
        if {[dict exists $RoomWalkStart $chatJid]} {
            # Its peek is out and no longer holds the line (PumpRoomWalks).
            dict unset RoomWalkStart $chatJid
            $self PumpRoomWalks
        }
        if {!$opts(-involuntary)} {
            # Left for good as far as this client knows: the walk's
            # frontier goes with the line; a kick keeps it for the rejoin.
            $self RoomFrontier $chatJid clear
            return
        }
        set newestTs [lindex [$messagestore newestArchived $chatJid] 1]
        if {$newestTs eq ""} return
        $messagestore hole add $chatJid newer $newestTs
        # Out since before our newest rows: a room that did not have us
        # (unheard: a removal whose presence was lost, a room process that
        # came back from its database) while another device of the account
        # was in it sent us nothing, and once none was, its MUC/Sub events
        # stored rows above what we missed. A walk after the newest would
        # leave that span unread for good: the hole and
        # the next walk start where the room was last heard as an occupant
        # hears it (muc HeardAt).
        set heard ""
        catch {set heard [$client muc HeardAt [jid norm [jid bare $opts(-jid)]]]}
        if {![string is wide -strict $heard] || $newestTs <= $heard + $OutSlackUs} return
        dict set RoomOutFrom $chatJid $heard
        lassign [$self StoredCursorBelow [list $chatJid] [expr {$heard + $OutSlackUs}]] - - below
        if {$below ne ""} { $messagestore hole add $chatJid newer $below }
    }

    # False when a sync is already running for this key, so a rejoin can't
    # double-query a room.
    method CatchupStart {jid} {
        if {[dict exists $CatchupInFlight $jid]} { return 0 }
        dict set CatchupInFlight $jid [incr CatchupSeq]
        if {$jid eq ""} {
            set RunCounts {}
            set WalkComplete 0
            set GapAfter ""
            set GapHeld ""
            set TopAskedSeen 1
        }
        $client emit message <CatchupStarted> -jid $jid
        return 1
    }

    # The number of the sync for $jid in flight, "" for none.
    method CatchupRun {jid} {
        expr {[dict exists $CatchupInFlight $jid] ? [dict get $CatchupInFlight $jid] : ""}
    }

    # Whether run $run of the sync for $jid is still the one in flight.
    method CatchupCurrent {jid run} {
        expr {[dict exists $CatchupInFlight $jid]
            && [dict get $CatchupInFlight $jid] == $run}
    }

    # Whether a sync that covers this chat is running: the account's, or
    # the room's own.
    method Syncing {chatJid} {
        expr {[dict exists $CatchupInFlight ""]
            || ($chatJid ne "" && [dict exists $CatchupInFlight $chatJid])}
    }

    # Whether what an archived row would have this client say about
    # $chatJid waits: a sync covering the chat runs (a room in line for its
    # walk counts, its peek's page being part of the same sync), or there
    # is no stream to say it on. A module holding such a send flushes it
    # at message:<Settled>, asking again then.
    method Quiet {chatJid} {
        expr {!$Live || [$self Syncing $chatJid] || [$self RoomSyncing $chatJid]}
    }

    # Whether a send an archived row sets off now waits for the settle: the
    # row is a sync's page's and its chat Quiet. A live message during a
    # sync is answered as it comes.
    method HoldsForArchived {chatJid} {
        expr {$InPage && [$self Quiet $chatJid]}
    }

    # A sync has settled on a live stream: the held thumbnails are asked,
    # and the modules holding sends of their own are told
    # (message:<Settled>, the bus's alone). What a sync a drop settles
    # held waits for the next stream's to end.
    method FlushQuiet {} {
        if {!$Live} return
        set thumbs $HeldThumbs
        set HeldThumbs {}
        foreach t $thumbs {
            lassign $t chatJid from cid targetId author idx mime
            if {[$self Quiet $chatJid]} {
                lappend HeldThumbs $t
                continue
            }
            $self FetchThumbnail $chatJid $from $cid $targetId $author $idx $mime
        }
        $client bus publish message:<Settled>
    }

    # Tell what the held markers moved: one <Status> per row at the state it
    # ended in, one <OwnRead> per chat at our furthest read point.
    method FlushSyncMarkers {} {
        set status $SyncStatus
        set own $SyncOwnRead
        set readers $SyncReaders
        set SyncStatus {}
        set SyncOwnRead {}
        set SyncReaders {}
        dict for {chatJid rows} $readers {
            dict for {reader row} $rows {
                $self EmitReader $chatJid $row
            }
        }
        dict for {chatJid rows} $status {
            dict for {ts moved} $rows {
                $client emit message <Status> -jid $chatJid -timestamp $ts {*}$moved
            }
        }
        dict for {chatJid ts} $own {
            $client emit message <OwnRead> -jid $chatJid -timestamp $ts
        }
    }

    # Settled twice when a drop closes the bracket and the query it was
    # waiting on answers later; whichever gets here first wins.
    # $reason, when given, says why a walk ended short of the server's
    # `complete` (`repeating-last`, `page-cap`); a normal end carries none.
    method CatchupSettled {jid count {reason ""}} {
        if {![dict exists $CatchupInFlight $jid]} return
        set settledRun [dict get $CatchupInFlight $jid]
        dict unset CatchupInFlight $jid
        dict unset AheadAcc $jid
        if {![dict size $CatchupInFlight]} { $self ApplyPendingOffset }
        if {$jid eq ""} {
            set FirstWalkLive 0
            # A first page still held belongs to this run (a second
            # <Ready>'s SettleStale): the new stream asks for its own.
            set FirstWalkHeld ""
        }
        $self FlushSyncMarkers
        if {!$Restarting} { $self FlushQuiet }
        if {$jid eq ""} {
            # Settled short (SettleCatchup has emptied it otherwise): each
            # chat its pages stored rows in is told, as a whole run would.
            set counts $RunCounts
            set RunCounts {}
            dict for {chat n} $counts {
                $client emit message <CatchupDone> -jid $chat -count $n
            }
        }
        if {$reason ne ""} {
            $client emit message <CatchupDone> -jid $jid -count $count -reason $reason
        } else {
            $client emit message <CatchupDone> -jid $jid -count $count
        }
        if {[string match {*\?join} $jid]} {
            $self FlushRoomRetry $jid
            $self FlushAttachTails $jid
        }
        # The chats opened this run fill from their contacts' archives now
        # that ours has landed (gwhistory.tcl); not on a drop's settling.
        if {$jid eq "" && $Live} { $gwhistory afterCatchup }
        # The account's walk or a room's has ended: the next rooms in line
        # walk now.
        if {$jid eq "" || [dict exists $RoomWalking $jid]} {
            dict unset RoomWalking $jid
            $self PumpRoomWalks
        }
        # An account run on a live stream that was not the first walk's
        # own: a first walk a drop cut short walks on now (one that failed
        # on its own waits for the next connect, never loops).
        if {$jid eq ""} {
            set wasFirst [expr {$settledRun eq $FirstWalkRun}]
            if {$wasFirst} { set FirstWalkRun "" }
            if {!$wasFirst && $Live && !$Restarting
                    && [llength [$self FirstWalkCursor get]]} {
                tacky::clock after idle [mymethod ContinueFirstWalk]
            }
        }
    }

    # Whether the forward walk may ask the page after $last, or must stop:
    # "" to go on, else the reason. A `last` equal to the cursor just asked
    # with, or one seen earlier in this walk, is an archive going round in
    # circles; $page past MaxForwardPages is one that will not end.
    method ForwardStop {seen after last page} {
        if {$last eq $after || [dict exists $seen $last]} { return repeating-last }
        if {$page >= $MaxForwardPages} { return page-cap }
        return ""
    }

    # The anchor of a forward walk: the newest 1:1 citizen in the store, as
    # {chatJid serverId timestamp newest provenFrom}, newest the store's
    # chat -> newest citizen stamp map the choice was made from, provenFrom
    # the stamp from which the walks since the last complete one have
    # proved the archive (the anchor's own, or a frontier's origin);
    # {"" "" "" {} ""} when there is none (a new account, or one whose
    # store holds rooms alone). The id is what the archive is asked to
    # continue after; the timestamp is the fallback when it has no such
    # id. A walk that did not end (WalkFrontier) anchors where it got to
    # instead: the peek's rows are the newest citizens now, and above the
    # archive the walk has yet to read.
    method CatchupAnchor {} {
        set bestJid ""
        set bestTs ""
        set newest [dict create]
        foreach {jid ts} [$messagestore newestArchived] {
            if {[string match {*\?join} $jid]} continue
            dict set newest $jid $ts
            if {$bestTs eq "" || $ts > $bestTs} {
                set bestJid $jid
                set bestTs $ts
            }
        }
        if {$bestTs eq ""} {
            $self WalkFrontier clear
            return [list "" "" "" {} ""]
        }
        lassign [$self WalkFrontier get] fJid fSid fTs fFrom
        if {$fSid ne "" && $fTs ne "" && $fTs <= $bestTs} {
            return [list $fJid $fSid $fTs $newest $fFrom]
        }
        # A frontier refused (stamped above every stored row) keeps its
        # origin: the walks since the last complete one proved the archive
        # from there to its stamp, above the newest row, so the complete
        # end still takes back the brackets they left.
        set from $bestTs
        if {$fFrom ne "" && $fFrom < $bestTs} { set from $fFrom }
        return [list $bestJid [$messagestore cursorServerId $bestJid after $bestTs] $bestTs $newest $from]
    }

    # Where the account walk has read the archive to, kept in the store
    # (module_state message/walk_frontier) from the run's start (DoCatchup,
    # before the peek is asked) until the walk ends complete: {chatJid
    # serverId timestamp from}, the anchor the walk continues after and
    # then each page's last id and top stamp; the chat is "" once a page
    # has moved it. $from is where the walks since
    # the last complete one began proving the archive (the first of them's
    # anchor), carried unchanged from run to run: the complete end takes
    # back every bracket above it, the spans those walks proved before
    # they dropped included. Without the frontier a drop or a restart
    # between the peek and the walk's end would anchor the next connect at
    # the peek's newest row, above everything the walk had still to read:
    # that archive left to pagination, its OMEMO rows opened out of order.
    #   get           -> {chatJid serverId timestamp from}, or {} for none
    #   set J S T ?F? writes it (F defaults to T)
    #   clear         forgets it
    method WalkFrontier {op args} {
        set acc [$client account_id]
        switch $op {
            get {
                if {[catch {[$client store] module_get_text $acc message walk_frontier} text]
                        || [llength $text] ni {3 4}} { return {} }
                lassign $text jid sid ts from
                if {$sid eq "" || ![string is wide -strict $ts]} { return {} }
                if {![string is wide -strict $from]} { set from $ts }
                return [list $jid $sid $ts $from]
            }
            set {
                lassign $args jid sid ts from
                if {![string is wide -strict $from]} { set from $ts }
                catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                    $acc message walk_frontier [list $jid $sid $ts $from]]]}
            }
            clear {
                # A write only when there is one to forget: the usual run
                # (the peek closed the gap, or the walk found no frontier
                # set) has none.
                if {![llength [$self WalkFrontier get]]} return
                catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
                    $acc message walk_frontier]]}
            }
        }
    }

    # Where a room's forward walk has read the room's archive to, kept in
    # the store (module_state message/walk_frontier/<room chat>) from the
    # room's catch-up start (DoMucCatchup, before its peek is asked) until
    # the walk ends complete, or its peek finds no gap:
    # the walk's start as MucWalkStart shapes it, {mode after|start value
    # sweepFloor}, then each stored page's last id and top stamp. Without
    # it a drop between the peek and the walk's end would let the next
    # join anchor at the peek's rows (the room's newest now): its peek
    # would reach down to them, see no gap, and the span below -- bracketed
    # by the peek's hole, so paging fills it -- would never be walked in
    # order. A voluntary leave forgets it; a kick keeps it for the rejoin.
    #   get      -> {mode M value V sweepFloor T}, or "" for none
    #   set D    writes the start dict D's three keys
    #   clear    forgets it
    method RoomFrontier {roomChatJid op {start ""}} {
        set acc [$client account_id]
        set key walk_frontier/$roomChatJid
        switch $op {
            get {
                if {[catch {[$client store] module_get_text $acc message $key} text]
                        || [llength $text] != 3} { return "" }
                lassign $text mode value ts
                if {$mode ni {after start} || $value eq "" || ![string is wide -strict $ts]} { return "" }
                return [dict create mode $mode value $value sweepFloor $ts]
            }
            set {
                catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                    $acc message $key [list [dict get $start mode] [dict get $start value] \
                        [dict get $start sweepFloor]]]]}
            }
            clear {
                if {[$self RoomFrontier $roomChatJid get] eq ""} return
                catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
                    $acc message $key]]}
            }
        }
    }

    method DoCatchup {} {
        if {![$self CatchupStart ""]} return
        set CatchupRetried 0
        # Whether the account has an archive at all, asked beside the walk
        # (OnOwnFeatures): one known to have none is not asked.
        # An anonymous account's archive is not walked: nothing of the
        # account is kept; its rooms are their own.
        set anon [expr {![catch {$client anonymous} a] && $a}]
        if {$anon} {
            # Taken as an account without one, and not said as a warning.
            set AccountArchive 0
        } else {
            $self NeedOwnFeatures
        }
        if {$AccountArchive eq "0"} {
            $self SettleNoArchive [dict create counts {} mins {} floor "" mode forward \
                run [dict get $CatchupInFlight ""]]
            return
        }
        lassign [$self CatchupAnchor] anchorJid anchorSid anchorTs newest provenFrom
        if {$anchorTs eq ""} {
            $self FirstWalk
            return
        }
        # Where this run starts, written before anything is asked: a run the
        # link cuts before the peek answers wrote no frontier, the messages
        # that came in live meanwhile were the newest stored at the next
        # connect, and that run anchored above the archive still to read --
        # nothing asked for it again, nothing marked it.
        # A stored frontier CatchupAnchor refused (stamped above every row
        # the store holds: its rows are gone) is rewritten too, or live
        # rows that later rise above it would let it anchor a later run
        # past the span this one starts from.
        if {$anchorSid ne "" && [$self WalkFrontier get]
                ne [list $anchorJid $anchorSid $anchorTs $provenFrom]} {
            $self WalkFrontier set $anchorJid $anchorSid $anchorTs $provenFrom
        }
        # The walk proves the archive contiguous from the anchor up for
        # every chat it covers, so the sweep of each page reaches down to
        # the anchor, not only to the page's own oldest (a reconnect hole
        # sits right after the anchor, below the new arrivals). The peek
        # goes first with the walk's cursor already decided (OnPeek).
        set acc [dict create counts {} mins {} floor "" top "" mode peek \
            anchorJid $anchorJid anchorSid $anchorSid anchorTs $anchorTs \
            sweepFloor $anchorTs newest $newest provenFrom $provenFrom \
            run [dict get $CatchupInFlight ""]]
        # A send of ours still pending (written to the last run's stream,
        # never acked) may sit in the archive before the anchor: the peer's
        # answer to it can be the newest row. The walk then starts before
        # it, so its archive copy confirms it before RetryPending judges
        # it, and only what the archive lacks is sent again.
        set pendingTs [$self OldestPendingTs]
        if {$pendingTs ne "" && $pendingTs - $PendingMarginUs < $anchorTs} {
            dict set acc pendingTs $pendingTs
        }
        # Rows read at a wake and stamped there (SuspectFromUs) may be the
        # newest, the anchor among them: the walk starts from before the
        # sleep instead, and their archive copies move them (Relocate).
        if {$SuspectFromUs ne "" && !$SuspectWalked && $SuspectFromUs < $anchorTs} {
            dict set acc suspectTs $SuspectFromUs
        }
        set SuspectWalked 1
        if {$anchorSid ne "" && ![dict exists $acc pendingTs] && ![dict exists $acc suspectTs]} {
            dict set acc after $anchorSid
            # What to try should the archive not know the anchor, read
            # now: the peek's rows and the offline flush's land below the
            # anchor's stamp when the server's clock is behind, and a
            # walk after one of those would skip what lies between.
            dict set acc probes [$self ProbeIds [$self AnchorChat $acc] $anchorTs]
            # The archive's order is not the order the messages reached
            # us: RFC 6120 orders one sender's stanzas only, and a server
            # of several processes (ejabberd, MongooseIM) can archive Bob's
            # message before Alice's and deliver Alice's first. Had the
            # link dropped between the two, Bob's lay before the anchor in
            # the archive and after it in time: the peek brings it while
            # the absence fits its page, and a walk after the anchor never
            # (the MAM fuzzer's r_out_of_order_then_drop_busy). The peek
            # still closes the run on the anchor's id; a walk after it
            # goes on after an older stored row instead (StartWalk), the
            # newest at least ReorderMarginUs below the anchor, re-reading
            # what lies between. Not from a walk's frontier
            # (CatchupAnchor): that is where a walk read to, not a message
            # that came in. Nor when the stream before was heard alive
            # more than the margin after the anchor came (ReorderSettled):
            # such a message was delivered on it then.
            set newestTs [tcl::mathfunc::max 0 {*}[dict values $newest]]
            if {$anchorTs == $newestTs && ![$self ReorderSettled $anchorTs]} {
                lassign [$self StoredCursorBelow [dict keys $newest] \
                    [expr {$anchorTs - $ReorderMarginUs}] $newest] rChat rSid rTs
                if {$rSid ne ""} {
                    dict set acc reorder [list $rChat $rSid $rTs]
                }
            }
        } else {
            set acc [$self CatchupFromStart $acc]
        }
        $self CatchupQuery $acc 1 [mymethod OnPeek $acc 1]
    }

    # A page of the peek: the archive's newest ($page 1), or the one before
    # the page above it. It is filed as a walk's page is (CatchupPage; the
    # newest page told as a room's newest page is: it speaks for everything
    # above its newest row up to now) and the chats it stored rows in are
    # told their <CatchupDone> at once, since a host draws a chat's archived
    # rows at that and not before. Then one of three. The page reached the
    # anchor -- the anchor's own id is on it -- and the walk's cursor is
    # the anchor's id (no pending send or suspect stamp to start from
    # before it): the archive is contiguous from the anchor up, the run
    # settles as a complete walk would, and nothing more is asked. The page put no message of a peer
    # on screen (none stored, none already there and readable) and the
    # archive has more below it: the page before it is asked,
    # until one does or PeekPagesMax have been (a read-up on the phone
    # leaves our own markers and receipts as the archive's newest, and the
    # phone's OMEMO rows under them are sealed; a page of those draws
    # nothing). Else the walk starts from the anchor as it always did; its
    # pages bring the peek's rows again as duplicates and sweep the holes
    # in order. Under the pages an `older` hole per chat below its oldest
    # row where the archive between is unknown (PlacePeekHoles), kept
    # current page by page: the page below proves false the hole a chat
    # got from the page above when it brings the chat's rows or reaches
    # down to its newest stored citizen. The frontier is written with the
    # first page (WalkFrontier). An error is no evidence: the walk starts
    # at once, with its own retry; the pages before it stand. Nothing of
    # the peek judges a pending send (RetryPending runs at the run's
    # settle, over the walk's floor, or the peek's when it closed the gap).
    # An account walk's page to the call module (calls ObserveArchive): a
    # call that came while this device was off the stream, ended or still
    # ringing.
    # $more: a forward walk's page with more pages to come (calls holds a
    # propose it leaves open for the next page's ends).
    method ArchivedCalls {mamResult {more 0}} {
        if {![$client has calls]} return
        if {[catch {$client calls ObserveArchive [dict get $mamResult messages] $more} err]} {
            jlog warn "catch-up: the page's calls not read: $err"
        }
    }

    method OnPeek {acc page mamResult} {
        if {![$self CatchupCurrent "" [dict get $acc run]]} {
            jlog debug "catch-up: the peek of a settled run [dict get $acc run] dropped"
            return
        }
        if {[dict exists $mamResult error]} {
            if {[NoArchiveError $mamResult]} {
                $self SettleNoArchive $acc
                return
            }
            jlog debug "catch-up: the peek's page $page errored; walking from the anchor"
            $self StartWalk $acc
            return
        }
        set AccountArchive 1
        $self ArchivedCalls $mamResult
        $self NoteGapAfter $acc $mamResult
        set ids [dict create]
        foreach resultNode [dict get $mamResult messages] {
            dict set ids [xsearch $resultNode -get @id] 1
        }
        set anchorSid [dict get $acc anchorSid]
        set newest [dict get $acc newest]
        # The page, the holes under it and the frontier go to disk in one
        # commit: the page's rows are the newest citizens the moment they
        # are in, and a client killed between that and the frontier's
        # write would anchor its next walk above the archive still to
        # read, with no hole to say so.
        $messagestore transaction {
            set PeekLive 1
            try {
                lassign [$self CatchupPage $mamResult "" "" [expr {$page == 1}]] \
                    counts floor mins top peers
            } finally {
                set PeekLive 0
            }
            # The anchor's id on the page closes the gap. The server's
            # `complete` alone does not: under the page's start
            # bound (PeekStart) it says only that nothing between the
            # bound and now was left out, and the bound is our clock's.
            # From a stored row below the anchor (CatchupFromStart) that
            # row's id on the page closes it the same way.
            set closed [expr {[dict exists $acc after] && [dict get $acc after] ne ""
                && [dict exists $ids [dict get $acc after]]}]
            if {!$closed} {
                set holes [dict getdef $acc peekHoles {}]
                dict for {jid aboveMin} $holes {
                    if {[dict exists $mins $jid] || ($floor ne "" && [dict exists $newest $jid]
                            && $floor <= [dict get $newest $jid])} {
                        $messagestore hole remove $jid older $aboveMin
                        dict unset holes $jid
                    }
                }
                dict set acc peekHoles [dict merge $holes [$self PlacePeekHoles $newest $floor $mins]]
                $self WalkFrontier set [dict get $acc anchorJid] $anchorSid [dict get $acc anchorTs] \
                    [dict getdef $acc provenFrom ""]
            }
        }
        $self FlushSyncMarkers
        set RunCounts {}
        set peekCounts [dict getdef $acc peekCounts {}]
        dict for {jid n} $counts {
            $client emit message <CatchupDone> -jid $jid -count $n
            dict incr peekCounts $jid $n
        }
        dict set acc peekCounts $peekCounts
        if {$floor ne ""} { dict set acc peekFloor $floor }
        if {$closed} {
            dict set acc mode forward
            dict set acc floor [dict getdef $acc peekFloor ""]
            $self SettleCatchup $acc 1
            return
        }
        set first [dict getdef $mamResult first ""]
        if {$peers == 0 && ![dict get $mamResult complete] && $first ne ""
                && $page < $PeekPagesMax} {
            dict set acc before $first
            $self CatchupQuery $acc [expr {$page + 1}]
            return
        }
        $self StartWalk $acc
    }

    # Whether the reorder re-read below the anchor (DoCatchup's `reorder`)
    # is needed no more: a stream was heard alive (StoredLinkHeard) more
    # than ReorderMarginUs after the anchor, stamped $anchorTs, came. What
    # the server archived before the anchor and delivered after it came
    # within the margin, on that stream, then. The anchor's stamp is ours
    # for a live row and the server's for an archived or delayed one: a
    # server behind ours by its offset (ServerOffset) has it moved on by
    # that much, and with no offset learnt it is not judged (the margin
    # stays; the offset is asked for the next time). No stored moment (a
    # first connect, or an install from before it was kept) keeps it too.
    method ReorderSettled {anchorTs} {
        set heard [$self StoredLinkHeard]
        if {$heard eq ""} { return 0 }
        set off [$self ServerOffset]
        if {$off eq ""} {
            $self LearnServerOffset
            return 0
        }
        set came [expr {$anchorTs + max(0, -$off)}]
        expr {$heard - $came > $ReorderMarginUs}
    }

    # HeardFloorUs for the windows a <Ready> or a <Resumed> opens: the
    # stored last-heard moment, on our clock, less the margin. A believed
    # stamp is moved onto our clock by the server offset before the floor
    # weighs it (trusted_stamp, "One clock"); with no offset learnt it
    # cannot be, so the floor allows the five minutes' skew instead.
    method HeardFloor {} {
        set heard [$self StoredLinkHeard]
        if {$heard eq ""} { return "" }
        if {[$self ServerOffset] eq ""} { return [expr {$heard - $ResumeSkewUs}] }
        expr {$heard - $BackdateMarginUs}
    }

    # The moment NoteLinkHeard last stored, in microseconds, or "".
    method StoredLinkHeard {} {
        if {[catch {[$client store] module_get_text [$client account_id] message link_heard} at]
                || ![string is wide -strict $at] || $at <= 0} {
            return ""
        }
        return $at
    }

    # At a drop: when the link was last heard alive (the session's
    # last_heard_ms, liveness heard_wall), kept in the store for the next
    # catch-up's ReorderSettled, across a restart too. A connection that
    # says nothing of it writes nothing.
    method NoteLinkHeard {} {
        set st {}
        catch {set st [$client conn status]}
        set ms [dict getdef $st last_heard_ms 0]
        if {![string is wide -strict $ms] || $ms <= 0} return
        set us [expr {$ms * 1000}]
        if {$us == $LinkHeardStoredUs} return
        set LinkHeardStoredUs $us
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] message link_heard $us]]}
    }

    # The walk after the peek: the cursor DoCatchup decided, from page 1.
    method StartWalk {acc} {
        dict set acc mode forward
        # From a little below the anchor (DoCatchup's `reorder`): what the
        # server archived before it and delivered after the drop.
        if {[dict exists $acc reorder] && [dict getdef $acc after ""] eq [dict get $acc anchorSid]} {
            lassign [dict get $acc reorder] rChat rSid rTs
            dict set acc after $rSid
            dict set acc sweepFloor $rTs
            # Should the archive not know that row (moderated, expired),
            # the anchor is tried next, as the walk would have started,
            # then the ids below it.
            dict set acc probes [concat [list [dict get $acc anchorSid] [dict get $acc anchorTs]] \
                [dict getdef $acc probes {}]]
        }
        $self CatchupQuery $acc 1
    }

    # An `older` hole below a chat's oldest row on the peek's page, for
    # each chat the page brought rows for whose archive below that row is
    # unknown: the page's floor is above the chat's newest stored citizen
    # (the gap between them was not on the page), or the chat had none. A
    # chat the floor reaches down to was proven contiguous by the page
    # itself, and its reconnect bracket swept with it. $newest is the
    # store's chat -> newest citizen stamp map read before the page was
    # filed (CatchupAnchor). Returns chat -> the stamp the hole was placed
    # below, for the walk's settle to take back (SettleCatchup).
    method PlacePeekHoles {newest floor mins} {
        set placed [dict create]
        dict for {jid minTs} $mins {
            if {[dict exists $newest $jid] && $floor ne "" && $floor <= [dict get $newest $jid]} continue
            $messagestore hole add $jid older $minTs
            dict set placed $jid $minTs
        }
        return $placed
    }

    # The oldest stamp of a send still pending and not on this stream
    # (SM answers for those), or "": for $roomChatJid, that room's; for
    # none, what the account archive holds a copy of -- the 1:1 chats and
    # the rooms we are subscribed to (MUC/Sub), which it archives too.
    # An OMEMO send parked for keys (NeverLeft) has no archive copy to
    # find: walking from before it would read the whole archive since it
    # again at every connect.
    method OldestPendingTs {{roomChatJid ""}} {
        set oldest ""
        foreach msg [$self PendingSends all] {
            set chatJid [dict get $msg chat_jid]
            if {[$self IsWired [dict get $msg own_id]]} continue
            if {[NeverLeft $msg]} continue
            # A secret chat's: never archived (otr.tcl, mtproto.tcl), nothing
            # to look for.
            if {[dict getdef $msg encryption ""] in {otr mtproto}} continue
            if {$roomChatJid ne ""} {
                if {$chatJid ne $roomChatJid} continue
            } elseif {[string match {*\?join} $chatJid]} {
                regsub {\?join$} $chatJid {} roomJid
                if {[catch {$client muc Subscribed $roomJid} sub] || !$sub} continue
            }
            set ts [dict get $msg timestamp]
            if {$ts eq ""} continue
            if {$oldest eq "" || $ts < $oldest} { set oldest $ts }
        }
        return $oldest
    }

    # The chat an account walk's probes come from (ProbeIds): the anchor's,
    # or, for a frontier a page moved (its chat ""), the chat whose newest
    # stored row is the newest at or under the frontier's stamp.
    method AnchorChat {acc} {
        set jid [dict getdef $acc anchorJid ""]
        if {$jid ne ""} { return $jid }
        set anchorTs [dict getdef $acc anchorTs ""]
        if {![string is wide -strict $anchorTs]} { return "" }
        set bestTs ""
        dict for {chat ts} [dict getdef $acc newest {}] {
            if {$ts <= $anchorTs && ($bestTs eq "" || $ts > $bestTs)} {
                set jid $chat
                set bestTs $ts
            }
        }
        return $jid
    }

    # The stored ids a walk tries when the archive answers item-not-found
    # to the one it continues after, as a flat {serverId timestamp ...}
    # list, the first to try first: $chatJid's rows ProbeMarginUs and more
    # below $ts, the ten newest one by one, then further down at a
    # widening step in time, the chat's oldest stored id last,
    # RewalkProbesMax at most. The id refused is nearly always one row the
    # archive dropped -- the room's newest, moderated (XEP-0425), or one
    # retracted -- and the row before it is one the archive still knows:
    # the walk then reads from there, a page of rows it holds already,
    # where from the archive's start it would read the whole room. A spam
    # burst a moderator cleared takes the widening steps. Only when the
    # archive knows none of them, the oldest included, does the walk read
    # from its start: the archive was trimmed past everything stored here,
    # so it starts above it (or it is another archive). ejabberd (26.09)
    # never refuses: its ids are its stamps, and it answers the rows after
    # a dropped one. No stamp bound instead of the start: a live row's
    # stamp is our clock's, and a server an hour behind would have the
    # walk start an hour past what it missed.
    method ProbeIds {chatJid ts} {
        if {$chatJid eq "" || ![string is wide -strict $ts]} { return {} }
        set ts [expr {$ts - $ProbeMarginUs}]
        set out [$messagestore archivedIdsBelow $chatJid $ts 10]
        # Then the newest row a minute below the tenth, four minutes below
        # that, and so on: one indexed read each, a burst of any length
        # crossed in a few.
        set step 60000000
        while {[llength $out] >= 20 && [llength $out] < 2 * ($RewalkProbesMax - 1)} {
            set next [$messagestore archivedIdsBelow $chatJid \
                [expr {[lindex $out end] - $step}] 1]
            if {![llength $next]} break
            lappend out {*}$next
            set step [expr {$step * 4}]
        }
        set oldest [$messagestore archivedIdOldest $chatJid $ts]
        if {[llength $oldest] && [lindex $oldest 0] ne [lindex $out end-1]} {
            lappend out {*}$oldest
        }
        return $out
    }

    # The forward walk from before the anchor: a little before the newest
    # 1:1 timestamp, before the oldest pending send (pendingTs) or before
    # a wake's rows (suspectTs) when that is earlier. That stamp is our
    # clock's, and the archive filters a `start` on its own: a server
    # further behind than the margin left the rows it stamped below the
    # bound off every page, the walk ended complete, its settle swept the
    # holes above the bound and nothing fetched them again (RVL-TCL M1).
    # So the walk continues after a stored row instead, the newest 1:1 row
    # with an archive id at or below the stamp (StoredCursorBelow): the
    # archive answers what it archived after that row, whatever either
    # clock says. Its probes (ProbeIds) answer an item-not-found as the
    # anchor's do. Only a store with no such row -- nothing it holds with
    # an archive id is that old -- starts from the stamp, moved to the
    # server's clock (ServerBound), the archive's order from a start
    # bound being oldest-first, so `-after` paging carries on from the
    # page's last id as it does from a row.
    method CatchupFromStart {acc} {
        set from [expr {[dict get $acc anchorTs] - $AnchorMarginUs}]
        if {[dict exists $acc pendingTs]} {
            set from [expr {min($from, [dict get $acc pendingTs] - $PendingMarginUs)}]
        }
        if {[dict exists $acc suspectTs]} {
            set from [expr {min($from, [dict get $acc suspectTs] - $AnchorMarginUs)}]
        }
        set from [expr {max($from, 0)}]
        lassign [$self StoredCursorBelow [dict keys [dict getdef $acc newest {}]] $from \
                [dict getdef $acc newest {}]] chat sid ts
        if {$sid ne ""} {
            dict unset acc start
            dict set acc after $sid
            dict set acc sweepFloor $ts
            dict set acc probes [$self ProbeIds $chat $ts]
            return $acc
        }
        dict set acc start [FormatTimestampISO [$self ServerBound $from]]
        dict set acc sweepFloor $from
        dict unset acc after
        return $acc
    }

    # A `start` bound for the archive from $us, a stamp of ours: the
    # server's clock is the one the archive filters on, so a server behind
    # ours by its offset (XEP-0202, LearnServerOffset) has the bound moved
    # back by that much; one ahead leaves it (the bound only widens), and
    # with no offset ever learnt it moves back ServerSkewWidenUs. Asks the
    # offset for the next time when this session has not.
    method ServerBound {us} {
        $self LearnServerOffset
        set off [$self ServerOffset]
        if {$off eq ""} {
            set us [expr {$us - $ServerSkewWidenUs}]
        } elseif {$off < 0} {
            set us [expr {$us + $off}]
        }
        expr {max($us, 0)}
    }

    # Our server's clock less ours in microseconds (XEP-0202), as last
    # learnt (this session, or kept from an earlier one in module_state
    # message/server_offset of the account's store, or the copy both tiers
    # keep in accounts.db, call_store_offset); "" when never.
    method ServerOffset {} {
        if {$ServerOffsetUs ne ""} { return $ServerOffsetUs }
        if {$ServerOffsetLooked} { return "" }
        if {![catch {[$client store] module_get_text [$client account_id] message server_offset} v]
                && [plausible_offset $v]} {
            set ServerOffsetUs $v
            return $v
        }
        set cs ""
        catch {set cs [$client cget -call-store]}
        set v [call_store_offset $cs [$client cget -jid]]
        if {$v ne ""} { set ServerOffsetUs $v } else { set ServerOffsetLooked 1 }
        return $v
    }

    # Whether this session's own answer to `caps time` is in: the offset in
    # hand is then this stream's measurement and not an earlier session's,
    # which a clock set since would have outdated (calls.tcl's stale
    # verdict forgives the skew until then).
    method ServerOffsetFresh {} {
        return $ServerOffsetFresh
    }

    # $us, a stamp on our server's clock, on ours: less the offset as last
    # learnt, or as it is when none was ever learnt. What every row time
    # read off a trusted <delay/> or the archive goes through (LiveStamp's
    # header, "One clock").
    method FromServerClock {us} {
        if {$us eq ""} { return "" }
        set off [$self ServerOffset]
        if {$off eq ""} { return $us }
        return [expr {$us - $off}]
    }

    # The inverse: $us, a moment on our clock, on the server's. What a
    # stamp written to be read back by FromServerClock takes (the call
    # tier's kept rows, client.tcl CallInboxReplay).
    method ToServerClock {us} {
        if {$us eq ""} { return "" }
        set off [$self ServerOffset]
        if {$off eq ""} { return $us }
        return [expr {$us + $off}]
    }

    # Ask our server its time once a session (caps time): at every fresh
    # <Ready> (OnReady), and from the walks that must bound by a stamp
    # (ServerBound) on a stream that has not.
    method LearnServerOffset {} {
        if {$ServerOffsetAsked || !$Live} return
        set ServerOffsetAsked 1
        if {[catch {$client caps time -command [mymethod OnServerTime] \
                -onerror [list apply {{e} {}}]}]} return
    }

    method OnServerTime {answer} {
        set held [$self ServerOffset]
        set off [settle_offset [expr {[dict get $answer offset_ms] * 1000}] $held]
        if {$off eq ""} {
            jlog warn "XEP-0202: the server's time is [dict get $answer offset_ms] ms from ours; not believed"
            return
        }
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] message server_offset $off]]}
        set cs ""
        catch {set cs [$client cget -call-store]}
        keep_call_store_offset $cs [$client cget -jid] $off
        # One run files every page by one offset: an answer that moves it
        # while a run is out (the answer and the run's pages race at a
        # fresh stream) waits for the run's end, and until then this
        # session's answer counts as not in (ServerOffsetFresh: the call
        # module's stale verdict keeps forgiving the skew).
        if {[dict size $CatchupInFlight] && $off != ($held eq "" ? 0 : $held)} {
            set PendingOffsetUs $off
            return
        }
        set PendingOffsetUs ""
        set ServerOffsetUs $off
        set ServerOffsetFresh 1
    }

    # The offset a verdict on a moment (calls.tcl: a propose's age) is to
    # use: this session's answer even while it waits for a run's end to
    # move the rows (PendingOffsetUs), else the one in force; "" none.
    method VerdictOffset {} {
        if {$PendingOffsetUs ne ""} { return $PendingOffsetUs }
        return [$self ServerOffset]
    }

    # Whether this session's answer is in, applied to the rows or not.
    method ServerOffsetAnswered {} {
        expr {$ServerOffsetFresh || $PendingOffsetUs ne ""}
    }

    # The offset OnServerTime held for a run's end, in force now.
    method ApplyPendingOffset {} {
        if {$PendingOffsetUs eq "" || [dict size $CatchupInFlight]} return
        set ServerOffsetUs $PendingOffsetUs
        set PendingOffsetUs ""
        set ServerOffsetFresh 1
    }

    # The offset a measurement of $us makes, the one in hand being $old
    # ("" none): 0 within OffsetDeadbandUs of agreement, and $old kept while
    # the measurement is within it of $old. A row's time is the server's
    # stamp less the offset, so the offset must not move by the noise of
    # its measurement (the round trip's asymmetry, a server writing whole
    # seconds): else an archive run whose first pages were filed before
    # this session's answer and the rest after it stores a burst of one
    # chat's messages out of order by the few milliseconds the answer moved
    # it. Agreement to the deadband is no skew to correct, and so is an
    # $old within it of none: this rule never makes one, so it was kept
    # from an earlier build or measurement (180 ms held while the session
    # measured -74 ms filed our own delayed messages 180 ms early,
    # interop#88 bug 5), and held against a measurement now settled to 0
    # it was never let go. It counts as 0, and a measurement within the
    # deadband of none replaces it.
    proc settle_offset {us old} {
        # Past OffsetMaxUs it is no clock skew a device that can still
        # check our server's certificate has, but a server's broken
        # answer (a local time written as UTC): none.
        if {![plausible_offset $us]} { return "" }
        set band $::tacky_message::OffsetDeadbandUs
        if {abs($us) < $band} { set us 0 }
        if {[string is wide -strict $old] && abs($old) < $band} { set old 0 }
        if {[string is wide -strict $old] && abs($us - $old) < $band} { return $old }
        return $us
    }

    # Whether $us is an offset to believe at all (OffsetMaxUs).
    proc plausible_offset {us} {
        expr {[string is wide -strict $us] && abs($us) <= $::tacky_message::OffsetMaxUs}
    }

    # The copy of the offset both tiers keep in accounts.db (module_state
    # message/server_offset of the account's row there), for the call tier,
    # whose client has no message module and no store of the account's
    # (calls.tcl CallTierOffset): the offset in microseconds, or "" when
    # there is no accounts.db, no row, or none kept.
    proc call_store_offset {callStore jid} {
        if {$callStore eq "" || $jid eq ""} { return "" }
        if {[catch {::tacky::callinbox::call_account $callStore $jid} acc] || $acc eq ""} { return "" }
        if {[catch {$callStore module_get_text $acc message server_offset} v]
                || ![plausible_offset $v]} { return "" }
        return $v
    }

    # Write $us there; nothing where there is nowhere to write it.
    proc keep_call_store_offset {callStore jid us} {
        if {$callStore eq "" || $jid eq ""} return
        if {[catch {::tacky::callinbox::call_account $callStore $jid} acc] || $acc eq ""} return
        catch {$callStore commit [list [::tacky::core::storage::op_module_put_text \
            $acc message server_offset $us]]}
    }

    # Of the chats $chats, the stored row with an archive id at or below
    # $ts whose stamp is the newest, as {chatJid serverId timestamp}, {}
    # for none: where a walk from a stamp of ours continues instead
    # (CatchupFromStart, MucWalkStart). A row held as retracted is left
    # out, as ProbeIds leaves it (a moderated row's id is the one the
    # archive dropped).
    #
    # $newest, when given, is the chat -> newest archived stamp map the
    # chats came from (messagestore newestArchived, read just before): no
    # row archivedIdsBelow finds in a chat is newer than its entry there,
    # so the chats are asked newest first and the asking stops at the
    # first whose entry is below the best row found, rather than asking
    # every chat of the store. The answer is the one asking all of them in
    # $chats' order gives: of rows with one stamp, the chat first there.
    method StoredCursorBelow {chats ts {newest ""}} {
        set best {}
        set bestTs ""
        # A chat the map does not name (every chat, with no map) has no
        # bound: asked first, in $chats' order.
        set order {}
        set i 0
        foreach jid $chats {
            lappend order [list $i $jid [dict getdef $newest $jid 9223372036854775807]]
            incr i
        }
        set bestAt ""
        foreach entry [lsort -integer -decreasing -index 2 $order] {
            lassign $entry at jid bound
            if {$bestTs ne "" && $bound < $bestTs} break
            lassign [$messagestore archivedIdsBelow $jid [expr {$ts + 1}] 1] sid sts
            if {$sid eq ""} continue
            if {$bestTs eq "" || $sts > $bestTs || ($sts == $bestTs && $at < $bestAt)} {
                set best [list $jid $sid $sts]
                set bestTs $sts
                set bestAt $at
            }
        }
        return $best
    }

    # A new account's first walk (§5, CHATLIST.md §3): the last 30 days
    # newest-first, asked at the <Ready> like any catch-up, so the query is
    # on the wire ahead of the initial presence (client.tcl InitialPresence)
    # and a server that hands a session its offline store at that presence
    # unless it has asked the archive (Prosody's mod_mam) leaves the backlog
    # to the walk; its first page is processed once the bookmarks fetch has
    # answered, so the rooms appear before the archive floods the list, or
    # after FirstWalkWaitMs without an answer (OnFirstWalkPage). From
    # The query does not wait for the bookmarks, nor the presence for the
    # query: the session would have no available resource meanwhile, and
    # what was sent to its bare JID -- a call's <propose/> above all --
    # would go to the archive or the offline store and never ring
    # (tests/integration/test_calls.tcl).
    method FirstWalk {} {
        if {$BookmarksSeen || $FirstWalkWaitMs <= 0} {
            $self StartFirstWalk
            return
        }
        # A second <Ready> inside the wait (a rebind after a resource
        # conflict) re-arms; the old timer would release a page of its own
        # under the same bracket.
        if {$FirstWalkTimer ne ""} { tacky::clock after cancel $FirstWalkTimer }
        set FirstWalkTimer [tacky::clock after $FirstWalkWaitMs [mymethod FirstWalkWaitOver]]
        $self StartFirstWalk
    }

    method OnBookmarksChanged {args} {
        $self OnRoomMembership {*}$args
        $self OnBookmarksFetched
    }

    # The bookmarks fetch answered (bookmarks.tcl Fetched), whatever it
    # said: an account with no bookmarks gets item-not-found and never a
    # <Changed>, so a walk waiting for that would wait out the whole
    # FirstWalkWaitMs.
    method OnBookmarksFetched {args} {
        set BookmarksSeen 1
        if {$FirstWalkTimer eq ""} return
        tacky::clock after cancel $FirstWalkTimer
        $self FirstWalkWaitOver
    }

    # The wait is over (the bookmarks answered, or FirstWalkWaitMs passed
    # without them): the first page is processed now when it has answered
    # already, else as it comes (OnFirstWalkPage).
    method FirstWalkWaitOver {} {
        set FirstWalkTimer ""
        if {$FirstWalkHeld eq ""} return
        set held $FirstWalkHeld
        set FirstWalkHeld ""
        $self OnCatchup {*}$held
    }

    # The first walk's first page: held while the wait runs, processed
    # otherwise. A page of a run settled meanwhile is OnCatchup's to drop.
    method OnFirstWalkPage {acc page mamResult} {
        if {$FirstWalkTimer ne ""} {
            set FirstWalkHeld [list $acc $page $mamResult]
            return
        }
        $self OnCatchup $acc $page $mamResult
    }

    method StartFirstWalk {} {
        # Settled already (an interruption): the next connect asks.
        if {![dict exists $CatchupInFlight ""]} return
        set FirstWalkLive 1
        set FirstWalkRun [dict get $CatchupInFlight ""]
        set from [expr {[tacky::clock microseconds] - $FirstWalkWindowUs}]
        set acc [dict create counts {} mins {} floor "" mode backward \
            start [FormatTimestampISO $from] run [dict get $CatchupInFlight ""] firstWalk 1]
        # Kept until the walk ends (OnCatchup): a drop or a restart before
        # then leaves it, and a later connect walks on from it.
        $self FirstWalkCursor set "" [dict get $acc start] 0
        $self CatchupQuery $acc 1 [mymethod OnFirstWalkPage $acc 1]
    }

    # Where an unfinished first walk got to, kept in the store
    # (module_state message/first_walk) from its start until it ends:
    # {before start page}, the RSM cursor of its next page ("" for the
    # newest), its `start` bound and the pages it has read. The first walk
    # reads the account's archive newest first; one cut off by a drop, a
    # second <Ready> or the app's end goes on from here, else everything
    # older than the last page it read would never be asked for (the MAM
    # fuzzer's r_first_sync_interrupted).
    #   get        -> {before start page}, or {} for none
    #   set B S P  writes it
    #   clear      forgets it
    method FirstWalkCursor {op args} {
        set acc [$client account_id]
        switch $op {
            get {
                if {[catch {[$client store] module_get_text $acc message first_walk} text]
                        || [llength $text] != 3} { return {} }
                lassign $text before start page
                if {![string is integer -strict $page]} { return {} }
                return [list $before $start $page]
            }
            set {
                catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                    $acc message first_walk $args]]}
            }
            clear {
                if {![llength [$self FirstWalkCursor get]]} return
                catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
                    $acc message first_walk]]}
            }
        }
    }

    # An unfinished first walk, walked on from its cursor: once the run
    # that follows a connect has settled (CatchupSettled), so what came
    # since the walk stopped is read first, as any connect reads it. The
    # same shape as the first walk, its page count carried on, so the two
    # together read no more pages than one first walk would.
    method ContinueFirstWalk {} {
        if {!$Live || [dict exists $CatchupInFlight ""]} return
        set cursor [$self FirstWalkCursor get]
        if {![llength $cursor]} return
        lassign $cursor before start page
        if {$page >= $MaxCatchupPages} {
            $self FirstWalkCursor clear
            return
        }
        if {![$self CatchupStart ""]} return
        set CatchupRetried 0
        set FirstWalkLive 1
        set FirstWalkRun [dict get $CatchupInFlight ""]
        jlog debug "catch-up: the first walk stopped short; walking on before '$before' from page [expr {$page + 1}]"
        set acc [dict create counts {} mins {} floor "" mode backward \
            start $start before $before run $FirstWalkRun firstWalk 1]
        $self CatchupQuery $acc [expr {$page + 1}]
    }

    # One page of the account run, from the cursor $acc carries: `-after`
    # for a forward walk (none on its first page from a start bound),
    # `-before` for the first walk ("" is the newest page); the peek is the
    # newest page, PeekPageMax of it, from a little before the anchor
    # (PeekStart), then the pages before it (`before`, the page above's
    # first id). Asked again
    # with the same $acc, it asks for the same page: the retry.
    method CatchupQuery {acc page {command ""}} {
        # A query that reaches up to now (a forward page, or a newest page
        # with no `before` cursor) asked before our presence is back
        # leaves a gap above it (AskGap).
        if {[$self CatchupMode $acc] eq "forward" || [dict getdef $acc before ""] eq ""} {
            set TopAskedSeen $PresenceSeen
        }
        if {[$self CatchupMode $acc] eq "peek"} {
            if {$command eq ""} { set command [mymethod OnPeek $acc $page] }
            set q [list -max $PeekPageMax -before [dict getdef $acc before ""]]
            set from [$self PeekStart $acc]
            if {$from ne ""} { lappend q -start $from }
            $client mam query {*}$q -command $command
            return
        }
        set q [list -max [expr {[$self CatchupMode $acc] eq "forward" ? $ForwardPageMax : 50}]]
        if {[dict exists $acc start] && [dict get $acc start] ne ""} {
            lappend q -start [dict get $acc start]
        }
        if {[$self CatchupMode $acc] eq "forward"} {
            if {[dict exists $acc after] && [dict get $acc after] ne ""} {
                lappend q -after [dict get $acc after]
            }
        } else {
            set before ""
            if {[dict exists $acc before]} { set before [dict get $acc before] }
            lappend q -before $before
        }
        if {$command eq ""} { set command [mymethod OnCatchup $acc $page] }
        $client mam query {*}$q -command $command
    }

    # The `start` bound of the peek's pages: the walk's own start bound
    # when it has one (CatchupFromStart), else AnchorMarginUs before the
    # anchor's stamp. Unbounded, the newest page would be PeekPageMax rows
    # whatever the absence (250 rows, 600 KB on an account whose own rows
    # carry two OMEMO headers). Bounded, the page holds the rows since a
    # little before the anchor: the anchor's own row among them when the
    # two clocks agree to the margin, and above it only what the absence
    # missed. The margin bounds the cost, it proves nothing: a server
    # clock further off leaves the anchor's id off the page, and the walk
    # from the id follows (OnPeek).
    method PeekStart {acc} {
        if {[dict exists $acc start] && [dict get $acc start] ne ""} {
            return [dict get $acc start]
        }
        # The stored row the walk continues after: the anchor's, or one
        # below it (CatchupFromStart), whose id on the page closes it.
        set anchorTs [dict getdef $acc sweepFloor [dict getdef $acc anchorTs ""]]
        if {$anchorTs eq ""} { return "" }
        return [FormatTimestampISO [expr {max($anchorTs - $AnchorMarginUs, 0)}]]
    }

    # The answer to a page a forward walk asked ahead (OnCatchup): the
    # accumulator is the one the page before left in AheadAcc once it was
    # processed.
    method OnCatchupAhead {run page mamResult} {
        if {![$self TakeAhead "" $run $page acc]} return
        $self OnCatchup $acc $page $mamResult
    }

    # The accumulator a walk's page $page left for the next (AheadAcc) into
    # $accVar, and 1; 0 when there is none for this run and page: the run
    # was settled meanwhile, or the page before it never finished (an error
    # in its processing, which leaves the run open as it always did, until
    # the next connect settles it and walks again).
    method TakeAhead {key run page accVar} {
        upvar 1 $accVar acc
        if {![$self CatchupCurrent $key $run]} { return 0 }
        if {![dict exists $AheadAcc $key]} {
            jlog warn "catch-up $key: page $page answered with nothing left for it; dropped"
            return 0
        }
        lassign [dict get $AheadAcc $key] aheadRun aheadPage acc
        dict unset AheadAcc $key
        if {$aheadRun != $run || $aheadPage != $page} {
            jlog warn "catch-up $key: page $page of run $run answered, page $aheadPage of run $aheadRun left; dropped"
            return 0
        }
        return 1
    }

    # `peek`, `forward` or `backward`; an accumulator without the key (a
    # test's) is the first walk's shape.
    method CatchupMode {acc} {
        if {[dict exists $acc mode]} { return [dict get $acc mode] }
        return backward
    }

    # One page of the account catchup. $acc carries what the earlier pages of
    # this run established (per-chat counts, per-chat oldest, the run's
    # floor) and the cursor the next page continues from; $page is this
    # page's number. A forward walk pages until the server says complete;
    # the first walk stops at MaxCatchupPages.
    method OnCatchup {acc page mamResult} {
        # A page of a run a drop or a resume already settled: the run in
        # flight now (if any) asks for itself. (A test's accumulator has
        # no run and is always current.)
        if {[dict exists $acc run] && ![$self CatchupCurrent "" [dict get $acc run]]} {
            jlog debug "catch-up: page $page of a settled run [dict get $acc run] dropped"
            return
        }
        set mode [$self CatchupMode $acc]
        if {[dict exists $mamResult error]} {
            set cond ""
            if {[dict exists $mamResult error_condition]} {
                set cond [dict get $mamResult error_condition]
            }
            # The anchor is an id this archive does not know: trimmed, and
            # all before it with it, so the archive now starts after it;
            # or from another archive. From the archive's start then: the
            # anchor's stamp would do only were it the server's, and a
            # live row's is ours -- an hour off, the walk would start an
            # hour past what it missed and sweep the holes that marked it.
            if {$mode eq "forward" && $cond eq "item-not-found"
                    && [dict exists $acc after]} {
                # The stored ids before the anchor first (ProbeIds), the
                # archive's start once none of them is known.
                set probes [dict getdef $acc probes {}]
                if {[llength $probes]} {
                    lassign $probes sid ts
                    jlog debug "catch-up: the archive does not know [dict get $acc after]; walking after the stored $sid"
                    dict set acc probes [lrange $probes 2 end]
                    dict set acc after $sid
                    dict set acc sweepFloor $ts
                    dict unset acc seen
                    $self CatchupQuery $acc $page
                    return
                }
                dict unset acc after
                dict set acc start ""
                dict set acc sweepFloor 0
                $self CatchupQuery $acc $page
                return
            }
            # A service the server does not have: no archive to walk, now
            # or at a retry.
            if {[NoArchiveError $mamResult]} {
                $self SettleNoArchive $acc
                return
            }
            # One more try at the same page: a timeout on a link that is
            # in fact up is the usual error here. A link that died has
            # settled this run already (<Interrupted>), and the next
            # connect walks again from the same anchor.
            if {!$CatchupRetried && [dict exists $CatchupInFlight ""]} {
                set CatchupRetried 1
                $self CatchupQuery $acc $page
                return
            }
            # Whatever earlier pages established still stands; only this
            # page's range is unknown. An error on the first page leaves no
            # evidence at all, so RetryPending judges nothing.
            $self SettleCatchup $acc 0
            return
        }

        set AccountArchive 1
        $self NoteGapAfter $acc $mamResult
        $self ArchivedCalls $mamResult [expr {$mode eq "forward"
            && ![dict get $mamResult complete] && [dict getdef $mamResult last ""] ne ""}]
        # A forward walk decides on the next page from the <fin/> alone and
        # asks for it now, ahead of processing this one (AheadAcc).
        set ahead 0
        set stop ""
        if {$mode eq "forward"} {
            set last [dict getdef $mamResult last ""]
            if {![dict get $mamResult complete] && $last ne ""} {
                set stop [$self ForwardStop [dict getdef $acc seen {}] \
                    [dict getdef $acc after ""] $last $page]
                if {$stop eq ""} {
                    dict set acc seen $last 1
                    dict set acc after $last
                    set ahead 1
                    if {[dict exists $acc run]} {
                        $self CatchupQuery $acc [expr {$page + 1}] \
                            [mymethod OnCatchupAhead [dict get $acc run] [expr {$page + 1}]]
                    }
                }
            }
        }

        set sweepFloor ""
        if {[dict exists $acc sweepFloor]} { set sweepFloor [dict get $acc sweepFloor] }
        # A page stored moves the frontier past it (WalkFrontier), in the
        # page's own commit.
        $messagestore transaction {
            set acc [$self MergeCatchupPage $acc \
                [$self CatchupPage $mamResult "" $sweepFloor 0 \
                    [expr {$mode eq "forward" ? [dict getdef $acc peekFloor ""] : ""}]]]
            if {$mode eq "forward" && [dict getdef $acc anchorTs ""] ne "" && $last ne ""
                    && [dict get $acc top] ne ""} {
                $self WalkFrontier set "" $last [dict get $acc top] [dict getdef $acc provenFrom ""]
            }
        }
        if {[dict exists $acc run]} { set RunCounts [dict get $acc counts] }

        if {$mode eq "forward"} {
            if {$ahead} {
                # A test's accumulator, with no run to key the page by,
                # asks after processing, as the walk did before.
                if {![dict exists $acc run]} {
                    $self CatchupQuery $acc [expr {$page + 1}]
                    return
                }
                dict set AheadAcc "" [list [dict get $acc run] [expr {$page + 1}] $acc]
                return
            }
            if {$stop ne ""} {
                jlog warn "catch-up: the archive would not end ($stop at page $page, last $last); stopping short"
                $self SettleCatchup $acc 0 $stop
                return
            }
            # No `last` and not complete is an empty page from a server
            # that would not say so: nothing more to ask for either way.
            $self SettleCatchup $acc [expr {[dict get $mamResult complete] || $last eq ""}]
            return
        }

        if {![$self CatchupIsLast $mamResult $page]} {
            dict set acc before [dict get $mamResult first]
            if {[dict getdef $acc firstWalk 0]} {
                $self FirstWalkCursor set [dict get $acc before] [dict getdef $acc start ""] $page
            }
            $self CatchupQuery $acc [expr {$page + 1}]
            return
        }

        # The first walk has ended: complete, or at its page cap, whose
        # floor holes (SettleCatchup) leave the rest to pagination.
        if {[dict getdef $acc firstWalk 0]} { $self FirstWalkCursor clear }
        $self SettleCatchup $acc [dict get $mamResult complete]
    }

    # False while the archive says more history exists, we have a cursor to
    # ask from, and we haven't walked back far enough already.
    method CatchupIsLast {mamResult page} {
        if {[dict get $mamResult complete]} { return 1 }
        if {$page >= $MaxCatchupPages} { return 1 }
        return [expr {![dict exists $mamResult first]
            || [dict get $mamResult first] eq ""}]
    }

    method MergeCatchupPage {acc pageResult} {
        lassign $pageResult pageCounts pageFloor pageMin pageTop
        set counts [dict get $acc counts]
        dict for {jid n} $pageCounts {
            dict incr counts $jid $n
        }
        dict set acc counts $counts
        set mins [dict get $acc mins]
        dict for {jid ts} $pageMin {
            if {![dict exists $mins $jid] || $ts < [dict get $mins $jid]} {
                dict set mins $jid $ts
            }
        }
        dict set acc mins $mins
        set floor [dict get $acc floor]
        if {$pageFloor ne "" && ($floor eq "" || $pageFloor < $floor)} {
            dict set acc floor $pageFloor
        }
        set top [dict getdef $acc top ""]
        if {$pageTop ne "" && ($top eq "" || $pageTop > $top)} {
            dict set acc top $pageTop
        }
        return $acc
    }

    # Close the whole run at once: one <CatchupDone> per chat carrying every
    # page's share, so notify doesn't alert per page and re-alert on the next.
    method SettleCatchup {acc complete {reason ""}} {
        if {[$self HoldForGap $acc $complete $reason]} return
        set forward [expr {[$self CatchupMode $acc] eq "forward"}]
        set peekHoles [dict getdef $acc peekHoles {}]
        # A walk that reached the peek's page is complete whatever the
        # server said: the peek proved the archive from its floor to now.
        if {$forward && !$complete && [dict getdef $acc peekFloor ""] ne ""
                && [dict getdef $acc top ""] ne ""
                && [dict get $acc top] >= [dict get $acc peekFloor]} {
            set complete 1
            set reason ""
        }
        if {[dict getdef $acc noArchive 0]} {
            # No archive: nothing a hole marks can ever be fetched, so none
            # is placed, and those earlier runs left go (DropArchiveHoles).
            $self DropArchiveHoles
        } elseif {!$complete} {
            if {$forward} {
                # Stopped short of now: what follows the run's top is
                # unknown until the next connect walks again. Not for a
                # chat the peek bracketed: above its rows the archive is
                # proven to now, and below them its hole stands.
                $self PlaceReconnectHoles [dict keys $peekHoles] \
                    [dict getdef $acc top ""] [dict getdef $acc peekFloor ""]
            } else {
                $self PlaceCatchupFloorHoles [dict get $acc mins]
                $self BracketBelowFloor [dict get $acc mins] [dict get $acc floor]
            }
        } elseif {$forward} {
            # The run's pages returned every archived row from where it
            # started (the anchor, or the start bound) to its top, and the
            # peek's page from its floor to now: a hole of any 1:1 chat
            # above the start is a proven false positive. The bracket an
            # earlier run left right after the anchor, even when nothing
            # new arrived for that chat (no page swept it then); one a run
            # that stopped short placed above its top for a chat whose own
            # rows no page of this run brought (a page sweeps only the
            # chats it has rows for, so no sweep reached it); and what the
            # peek bracketed below its rows (a sweep stops short of a hole
            # right at its floor). A run anchored at the frontier reaches
            # down to where the walks before it, dropped, began proving
            # (provenFrom): their pages proved their spans for every chat
            # too, and nothing took their brackets back. The rooms bracket
            # themselves. The chats are those with a row the archive gave
            # (newestArchived's), all swept in one statement.
            set from [dict getdef $acc sweepFloor ""]
            if {$from eq ""} { set from [dict get $acc floor] }
            set origin [dict getdef $acc provenFrom ""]
            if {$origin ne "" && ($from eq "" || $origin < $from)} { set from $origin }
            if {$from ne ""} { $messagestore hole removeAboveArchived $from }
            if {[dict getdef $acc anchorTs ""] ne ""} { $self WalkFrontier clear }
        }
        if {$complete && [dict exists $acc run]
                && [$self CatchupCurrent "" [dict get $acc run]]} {
            set WalkComplete 1
        }
        # The rows still sealed, opened now, are this run's arrivals too.
        set counts [dict get $acc counts]
        dict for {jid n} [$self SettleSealed $complete] { dict incr counts $jid $n }
        # Before the chats' <CatchupDone>: a front end reconciling on that
        # finds the rows' ticks already told.
        $self FlushSyncMarkers
        set RunCounts {}
        set totalCount 0
        dict for {jid n} [dict getdef $acc peekCounts {}] { incr totalCount $n }
        dict for {jid n} $counts {
            $client emit message <CatchupDone> -jid $jid -count $n
            incr totalCount $n
        }
        $self CatchupSettled "" $totalCount $reason
        if {$WalkComplete} { catch {$client CallInboxCursor} }
        # Anything still pending after the archive has had its say either
        # never reached the server or predates what the archive covered.
        $self RetryPending [dict get $acc floor] $complete
        # Captions and album sources of ours whose message the server took
        # while none could follow (FlushAttachTails); a room's go once it is
        # joined (OnMucJoined's walk, FlushRoomRetry).
        $self FlushAttachTails
        # Once per client: a 1:1 chat with a room's own JID back as the
        # room's (TidyRoomChats), with the archive read and the
        # session up for a room's disco#info.
        if {!$RoomChatsTidied} {
            set RoomChatsTidied 1
            if {[catch {$self TidyRoomChats} err]} {
                jlog warn "1:1 chats with rooms not tidied: $err"
            }
        }
    }

    # A walk back that stopped short reached no chat whose newest row is
    # below where it stopped: the offline store's messages, say, which came
    # in while it ran. What the archive holds between such a row and the
    # walk's floor is unknown, and nothing else says so -- the next run
    # anchors above it. A `newer` hole above each such chat's newest row.
    method BracketBelowFloor {mins floor} {
        if {$floor eq ""} return
        foreach {jid ts} [$messagestore newestArchived] {
            if {[string match {*\?join} $jid] || [dict exists $mins $jid]} continue
            if {$ts < $floor} { $messagestore hole add $jid newer $ts }
        }
    }

    # Bound the older edge of what a run that stopped short actually fetched.
    # Belongs to the run, not a page: an intermediate page's oldest sits inside
    # the range the next page goes on to prove contiguous.
    method PlaceCatchupFloorHoles {mins} {
        dict for {jid minTs} $mins {
            $messagestore hole add $jid older $minTs
        }
    }

    # Sync a joined room's own archive - the account archive holds no
    # groupchat, so nothing else syncs a room. Its newest page comes first
    # (the peek), so the room draws within one round trip; without a
    # stored id (the first join) that page is all it gets. With one, a peek
    # that did not reach back to it leaves the span between unknown, and
    # the room's forward walk from the id fills it, in line behind the
    # account's walk and the other rooms' (PumpRoomWalks).
    method DoMucCatchup {roomChatJid} {
        # In line for its walk already: its peek has been, the walk comes.
        if {[dict exists $RoomWalkQueue $roomChatJid]} return
        if {![$self CatchupStart $roomChatJid]} return
        set run [dict get $CatchupInFlight $roomChatJid]
        # A room whose disco#info of this connection lists no archive is
        # not asked for one: its join asked for the history instead (muc
        # ReadRoomHistory), and nothing is bracketed that no walk could
        # fill (RVL-TCL M3).
        regsub {\?join$} $roomChatJid {} roomJid
        if {![catch {$client muc RoomInfoOf $roomJid} info] && [dict get $info fetched]
                && ![dict get $info archived]} {
            $self CatchupSettled $roomChatJid 0 no-archive
            return
        }
        set start [$self MucWalkStart $roomChatJid]
        if {$start eq ""} {
            # The first join's page is read in its turn, not as a peek
            # (OnMucCatchup files it with the phase off): no walk follows
            # it, so an OMEMO row the lookahead refused -- the device's
            # earlier messages to us, in the account's archive, still to
            # come -- would stay sealed with nothing to open it until the
            # account's next complete settle, hours away when that run
            # settled before the page came. Read now it opens or fails as
            # it would have before peeks; the room's own rows before it
            # are none.
            $self MucCatchupPage $roomChatJid $run
            return
        }
        # What its walk tries should the archive not know the id, read
        # before the peek or the join's history stores anything (DoCatchup).
        if {[dict get $start mode] eq "after"} {
            dict set start probes [$self ProbeIds $roomChatJid [dict get $start sweepFloor]]
        }
        dict set RoomWalkStart $roomChatJid $start
        # Kept before anything lands: the join's history, or a peek a drop
        # cuts off, stores rows above the start, and the next stream's
        # MucWalkStart would read those as where the room was read to.
        if {[$self RoomFrontier $roomChatJid get] eq ""} {
            $self RoomFrontier $roomChatJid set $start
        }
        $client mam queryChat $roomChatJid -before {} -max 50 \
            -start [$self RoomPeekStart $start] \
            -command [mymethod OnMucPeek $roomChatJid $run]
    }

    # The `start` bound of a room's peek: the walk's own start from a
    # stamp, else AnchorMarginUs before the stamp of the room's newest
    # stored row. Unbounded, the peek would be the room's newest 50 rows at
    # every join, nearly always rows the store holds already. As the
    # account's (PeekStart), the margin
    # bounds the cost and proves nothing: the id decides (OnMucPeek).
    method RoomPeekStart {start} {
        if {[dict get $start mode] eq "start"} {
            return [FormatTimestampISO [dict get $start value]]
        }
        return [FormatTimestampISO [expr {max([dict get $start sweepFloor] - $AnchorMarginUs, 0)}]]
    }

    # Where a room's forward walk would start, read from the store before
    # the room's peek stores anything (after it, the room's newest is the
    # peek's): {mode after value <id> sweepFloor <its stamp>} past the
    # room's newest stored id (or, from a pending send's or a wake's
    # stamp, past the stored row at or below it), {mode start value
    # <stamp> sweepFloor <stamp>} from a stamp the store holds nothing
    # of the room below, "" when the room has nothing stored.
    method MucWalkStart {roomChatJid} {
        set newestTs [lindex [$messagestore newestArchived $roomChatJid] 1]
        set sid ""
        if {$newestTs ne ""} {
            set sid [$messagestore cursorServerId $roomChatJid after $newestTs]
        }
        # A walk that did not end anchors where it got to (RoomFrontier):
        # the peek's rows are the room's newest now, above the archive the
        # walk has yet to read. One above the room's newest is stale (the
        # rows it stood on are gone) and forgotten.
        set frontier [$self RoomFrontier $roomChatJid get]
        set anchorTs $newestTs
        if {$frontier ne ""} {
            if {$newestTs ne "" && [dict get $frontier sweepFloor] <= $newestTs} {
                set anchorTs [dict get $frontier sweepFloor]
            } else {
                $self RoomFrontier $roomChatJid clear
                set frontier ""
            }
        }
        # A send of ours to the room still pending from the last run: the
        # walk starts before it, as the account's does (DoCatchup), so the
        # room's copy confirms it before the retry, which waits for this
        # walk to settle (FlushRoomRetry), would send it again.
        set pendingTs [$self OldestPendingTs $roomChatJid]
        # The room's rows read at a wake (SuspectFromUs, DoCatchup): the
        # walk starts from before the sleep, once per room and drop.
        set suspectTs ""
        if {$SuspectFromUs ne "" && ![dict exists $SuspectRoomsDone $roomChatJid]
                && $anchorTs ne "" && $SuspectFromUs < $anchorTs} {
            set suspectTs $SuspectFromUs
        }
        dict set SuspectRoomsDone $roomChatJid 1
        # Out of the room unheard since before our newest rows (OnMucLeft):
        # from where it was last heard, once.
        set outTs [dict getdef $RoomOutFrom $roomChatJid ""]
        dict unset RoomOutFrom $roomChatJid
        if {$outTs ne "" && ($anchorTs eq "" || $outTs >= $anchorTs)} { set outTs "" }
        set from ""
        if {$pendingTs ne "" && ($anchorTs eq ""
                || $pendingTs - $PendingMarginUs < $anchorTs)} {
            set from $pendingTs
            if {$anchorTs ne "" && $anchorTs < $from} { set from $anchorTs }
            set from [expr {$from - $PendingMarginUs}]
        }
        if {$suspectTs ne "" && ($from eq "" || $suspectTs - $AnchorMarginUs < $from)} {
            set from [expr {$suspectTs - $AnchorMarginUs}]
        }
        # The rows up to where it was heard came as an occupant's: the walk
        # goes on after the last of them, by its id, which no clock skews.
        if {$outTs ne "" && ($from eq "" || $outTs + $OutSlackUs < $from)} {
            set from [expr {$outTs + $OutSlackUs}]
        }
        if {$frontier ne "" && [dict get $frontier mode] eq "start"
                && ($from eq "" || [dict get $frontier value] < $from)} {
            set from [dict get $frontier value]
        }
        if {$from ne ""} {
            set from [expr {max($from, 0)}]
            # After the room's stored row at or below the stamp rather
            # than from the stamp, which is our clock's: a room whose
            # clock is further behind left the rows it stamped below the
            # bound off the walk, and its peek, complete from the bound,
            # saw no gap (RVL-TCL M1, CatchupFromStart). From the stamp
            # only when the store holds nothing of the room that old.
            lassign [$self StoredCursorBelow [list $roomChatJid] $from] _ csid cts
            if {$csid ne ""} {
                return [dict create mode after value $csid sweepFloor $cts]
            }
            # The bound on the server's clock (ServerBound); the sweep
            # floor stays the store's.
            return [dict create mode start value [$self ServerBound $from] sweepFloor $from]
        }
        if {$frontier ne ""} { return $frontier }
        if {$sid eq ""} { return "" }
        return [dict create mode after value $sid sweepFloor $newestTs]
    }

    # The newest page of a room with a stored id, stored and told at once
    # as a newest page is (CatchupPage's tail), and the room's bracket
    # closed on it, so an open room draws it now rather than after the
    # walk. A page that reaches back to where the walk would start (its
    # id on the page; from a stamp, the archive complete from it) leaves
    # no gap and no walk. Else an `older` hole
    # below it marks the span between, which paging fills on demand until
    # the room's walk, put in line here, comes through it.
    method OnMucPeek {roomChatJid run mamResult} {
        if {![$self CatchupCurrent $roomChatJid $run]} return
        if {![dict exists $RoomWalkStart $roomChatJid]} {
            # Left while the page was in flight (OnMucLeft): nothing to
            # walk, and the bracket closes rather than waits for the next
            # stream.
            $self CatchupSettled $roomChatJid 0
            return
        }
        set start [dict get $RoomWalkStart $roomChatJid]
        dict unset RoomWalkStart $roomChatJid
        if {[dict exists $mamResult error]} {
            # No archive at all: no walk, and no hole it could never fill.
            if {[NoArchiveError $mamResult]} {
                $self RoomFrontier $roomChatJid clear
                $self CatchupSettled $roomChatJid 0 no-archive
                $self PumpRoomWalks
                return
            }
            # No peek: the walk is all the room gets.
            dict set start peeked 0
            dict set RoomWalkQueue $roomChatJid $start
            $self CatchupSettled $roomChatJid 0
            $self PumpRoomWalks
            return
        }
        # Read ahead of its turn, as the account's peek is: an OMEMO row
        # the ratchet may not open out of order stays sealed for the
        # room's walk (DecryptPhase).
        # The page, the hole under it and the walk's frontier in one
        # commit, as the account's peek (OnPeek): the page's rows are the
        # room's newest the moment they are in.
        $messagestore transaction {
            set PeekLive 1
            try {
                lassign [$self CatchupPage $mamResult $roomChatJid "" 1] perChatCount floor mins
            } finally {
                set PeekLive 0
            }
            # From a stored id the page closes the gap by holding it: a
            # live row's stamp is our clock's, and the page's floor the
            # server's, so the two say nothing of order between them --
            # nor does the server's `complete` under the page's start
            # bound, our clock's too (RoomPeekStart).
            if {[dict get $start mode] eq "after"} {
                set gap [expr {[lsearch -exact [lmap r [dict get $mamResult messages] {
                        xsearch $r -get @id}] [dict get $start value]] < 0}]
            } else {
                # From a stamp (a pending send's, a wake's, a stored
                # frontier's): that stamp is our clock's too, so the page
                # closes nothing short of the archive's start; the walk
                # reads on from it and decides.
                set gap [expr {![dict get $mamResult complete] && $floor ne ""}]
            }
            if {$gap} {
                $self PlaceCatchupFloorHoles $mins
                $self RoomFrontier $roomChatJid set $start
            } else {
                $self RoomFrontier $roomChatJid clear
            }
        }
        set n [dict getdef $perChatCount $roomChatJid 0]
        if {$gap} {
            dict set start peeked 1
            # The walk's pages store a row at a stamp the peek's rows hold
            # below the peek's (CatchupPage's peekFloor); a walk resumed
            # from the store after a drop has no floor and lets the
            # stamp's order stand.
            dict set start peekFloor $floor
            # In line before the bracket closes: what RetryPending marked
            # for the room waits for the walk (FlushRoomRetry).
            dict set RoomWalkQueue $roomChatJid $start
        } elseif {[$self CatchupRun ""] eq ""} {
            # No walk follows, and the account's archive -- where the
            # same devices' earlier messages are -- is read: what the page
            # kept sealed is read in its turn now. With the account's run
            # in flight its settle reads them (SettleSealed).
            incr n [dict getdef [$self SettleSealed 1 $roomChatJid] $roomChatJid 0]
        }
        $self CatchupSettled $roomChatJid $n
        # Its walk, or the walks in line that waited for this peek.
        $self PumpRoomWalks
    }

    # Start the room walks in line while there is room for them: none
    # beside the account's walk, whose new 1:1 messages come first; at most
    # MaxRoomWalks at once; the room with the newest message first -- the
    # chat list's order, so the rooms the user looks at fill first. Each
    # walk's settle starts the next (CatchupSettled). None either while a
    # room's peek is still out (RoomWalkStart): its room may hold the
    # newest message, and a join that waits for its disco#info (muc
    # JoinIfExists) peeks late, after the account's walk; the last
    # peek's answer starts the line.
    method PumpRoomWalks {} {
        if {!$Live || $RoomWalksHeld || [dict exists $CatchupInFlight ""]} return
        if {[dict size $RoomWalkStart]} return
        while {[dict size $RoomWalking] < $MaxRoomWalks && [dict size $RoomWalkQueue]} {
            set next ""
            set nextTs ""
            # Each room's stamp read once (RoomWalkTs): the order is a
            # heuristic, and asking the store for every room in line at
            # every pick made a connect's picks quadratic in its rooms.
            dict for {chatJid _} $RoomWalkQueue {
                if {[dict exists $RoomWalkTs $chatJid]} {
                    set ts [dict get $RoomWalkTs $chatJid]
                } else {
                    set ts [$messagestore maxTimestamp $chatJid]
                    dict set RoomWalkTs $chatJid $ts
                }
                if {$next eq "" || ($ts ne "" && ($nextTs eq "" || $ts > $nextTs))} {
                    set next $chatJid
                    set nextTs $ts
                }
            }
            set start [dict get $RoomWalkQueue $next]
            dict unset RoomWalkQueue $next
            dict unset RoomWalkTs $next
            $self DoMucWalk $next $start
        }
    }

    # A room's forward walk, from past its stored id or from a stamp to
    # complete, as the account's is; under a bracket of its own, the
    # peek's having closed.
    method DoMucWalk {roomChatJid start} {
        if {![$self CatchupStart $roomChatJid]} return
        dict set RoomWalking $roomChatJid $start
        set run [dict get $CatchupInFlight $roomChatJid]
        if {[dict get $start mode] eq "start"} {
            $client mam queryChat $roomChatJid \
                -start [FormatTimestampISO [dict get $start value]] -max $ForwardPageMax \
                -command [mymethod OnMucCatchupForward $roomChatJid $run 1 0 "" {}]
            return
        }
        set sid [dict get $start value]
        $client mam queryChat $roomChatJid -after $sid -max $ForwardPageMax \
            -command [mymethod OnMucCatchupForward $roomChatJid $run 1 0 $sid {}]
    }

    # Whether a room's archive is still to be read: its sync runs, or its
    # walk is in line.
    method RoomSyncing {chatJid} {
        expr {[dict exists $CatchupInFlight $chatJid] || [dict exists $RoomWalkQueue $chatJid]}
    }

    # The stream the room walks were lined up on is gone, and the line with
    # it; the walks running settle with the rest (SettleStale).
    method DropRoomWalks {} {
        set RoomWalkStart {}
        set RoomWalkQueue {}
        set RoomWalkTs {}
    }

    # Whether the room's walk running now follows a peek that reached
    # below where it started.
    method RoomWalkPeeked {roomChatJid} {
        expr {[dict exists $RoomWalking $roomChatJid]
            && [dict getdef [dict get $RoomWalking $roomChatJid] peeked 0]}
    }

    method MucCatchupPage {roomChatJid run} {
        $client mam queryChat $roomChatJid -before {} -max 50 \
            -command [mymethod OnMucCatchup $roomChatJid $run]
    }

    # $run is the room sync's number (CatchupInFlight): an answer to a run
    # a drop or a leave settled is dropped, as the account walk's is.
    method OnMucCatchup {roomChatJid run mamResult} {
        if {![$self CatchupCurrent $roomChatJid $run]} return
        if {[dict exists $mamResult error]} {
            $self CatchupSettled $roomChatJid 0 [expr {[NoArchiveError $mamResult] ? "no-archive" : ""}]
            return
        }
        lassign [$self CatchupPage $mamResult $roomChatJid "" 1] perChatCount _ mins
        if {![dict get $mamResult complete]} {
            $self PlaceCatchupFloorHoles $mins
        }
        set n [expr {[dict exists $perChatCount $roomChatJid]
            ? [dict get $perChatCount $roomChatJid] : 0}]
        $self CatchupSettled $roomChatJid $n
    }

    # One page of a room's forward walk; $count is what the earlier pages
    # stored, $after the cursor this page was asked with, $seen the cursors
    # before it (ForwardStop). An id the room's archive does not know
    # (item-not-found) is answered with the newest page instead, as a first
    # join gets -- unless the peek was that page already.
    #
    # The walk is contiguous from its start, so each page sweeps down to
    # there (CatchupPage's sweep floor): the hole the peek left below it
    # goes once a page reaches it. Stopped short after a peek, that hole
    # still brackets what is unknown; without one, a `newer` hole after the
    # room's newest does.
    method OnMucCatchupForward {roomChatJid run page count after seen mamResult} {
        if {![$self CatchupCurrent $roomChatJid $run]} return
        set peeked [$self RoomWalkPeeked $roomChatJid]
        if {[dict exists $mamResult error]} {
            set cond ""
            if {[dict exists $mamResult error_condition]} {
                set cond [dict get $mamResult error_condition]
            }
            if {$cond eq "item-not-found" && $page == 1} {
                if {!$peeked} {
                    $self MucCatchupPage $roomChatJid $run
                    return
                }
                # The id the walk continues after is one the room's
                # archive does not know (trimmed, or the frontier's from
                # another archive): from the archive's start then, as the
                # account's walk does (OnCatchup); from a time already,
                # the walk is over, the peek being the newest page.
                set start [dict get $RoomWalking $roomChatJid]
                if {[dict get $start mode] eq "after"} {
                    # The room's stored ids before it first (ProbeIds):
                    # its newest row moderated, the one before it is still
                    # there.
                    set probes [dict getdef $start probes {}]
                    if {[llength $probes]} {
                        lassign $probes sid ts
                        jlog debug "catch-up $roomChatJid: the archive does not know [dict get $start value]; walking after the stored $sid"
                        dict set RoomWalking $roomChatJid [dict replace $start \
                            value $sid sweepFloor $ts probes [lrange $probes 2 end]]
                        $client mam queryChat $roomChatJid -after $sid -max $ForwardPageMax \
                            -command [mymethod OnMucCatchupForward $roomChatJid $run 1 0 $sid {}]
                        return
                    }
                    dict set RoomWalking $roomChatJid [dict replace $start \
                        mode start value 0 sweepFloor 0]
                    $client mam queryChat $roomChatJid -max $ForwardPageMax \
                        -command [mymethod OnMucCatchupForward $roomChatJid $run 1 0 "" {}]
                    return
                }
                $self CatchupSettled $roomChatJid $count
                return
            }
            if {[NoArchiveError $mamResult]} {
                $self CatchupSettled $roomChatJid $count no-archive
                return
            }
            if {!$peeked} { $self MucStoppedShortHole $roomChatJid }
            $self CatchupSettled $roomChatJid $count
            return
        }
        # The next page is asked for before this one is processed, as the
        # account walk does (AheadAcc); the count it carries on is left
        # there once this page is stored.
        set last [dict getdef $mamResult last ""]
        set stop ""
        set ahead 0
        if {![dict get $mamResult complete] && $last ne ""} {
            set stop [$self ForwardStop $seen $after $last $page]
            if {$stop eq ""} {
                dict set seen $after 1
                set ahead 1
                $client mam queryChat $roomChatJid -after $last -max $ForwardPageMax \
                    -command [mymethod OnMucCatchupAhead $roomChatJid $run [expr {$page + 1}] \
                        $last $seen]
            }
        }
        set sweepFloor ""
        if {[dict exists $RoomWalking $roomChatJid]} {
            set sweepFloor [dict getdef [dict get $RoomWalking $roomChatJid] sweepFloor ""]
        }
        # A page stored moves the frontier past it, in the page's own
        # commit, as the account's walk does.
        set roomPeekFloor ""
        if {[dict exists $RoomWalking $roomChatJid]} {
            set roomPeekFloor [dict getdef [dict get $RoomWalking $roomChatJid] peekFloor ""]
        }
        $messagestore transaction {
            lassign [$self CatchupPage $mamResult $roomChatJid $sweepFloor 0 $roomPeekFloor] perChatCount _ _ top
            if {$last ne "" && $top ne ""} {
                $self RoomFrontier $roomChatJid set [dict create mode after value $last sweepFloor $top]
            }
        }
        if {[dict exists $perChatCount $roomChatJid]} {
            incr count [dict get $perChatCount $roomChatJid]
        }
        if {$ahead} {
            dict set AheadAcc $roomChatJid [list $run [expr {$page + 1}] $count]
            return
        }
        if {$stop ne ""} {
            # The room's archive would not end: stopped short, as an
            # error leaves it.
            jlog warn "catch-up $roomChatJid: the archive would not end ($stop at page $page, last $last); stopping short"
            if {!$peeked} { $self MucStoppedShortHole $roomChatJid }
            $self CatchupSettled $roomChatJid $count $stop
            return
        }
        # The room's archive read through: what its peek kept sealed and
        # the walk did not meet is read in its turn now, and the next join
        # anchors at the room's newest again.
        incr count [dict getdef [$self SettleSealed 1 $roomChatJid] $roomChatJid 0]
        # Read through, the walk proved the room's archive from where it
        # started to now, as a complete account walk does its chats
        # (SettleCatchup): a hole above that start is a false positive.
        # The pages sweep only up to their own newest row, and a kick while
        # the walk ran (a room's restart, 332) left its bracket just above
        # started none, so without this the bracket would stay and the room's
        # page end there (the MAM fuzzer's r_muc_kicked_mid_catchup).
        set walkFloor [dict getdef [dict getdef $RoomWalking $roomChatJid {}] sweepFloor ""]
        if {$walkFloor ne ""} {
            $messagestore hole removeBetween $roomChatJid $walkFloor 9223372036854775807
        }
        $self RoomFrontier $roomChatJid clear
        $self CatchupSettled $roomChatJid $count
    }

    # A room walk with no peek above it stopped short: bracket what
    # follows the room's newest.
    method MucStoppedShortHole {roomChatJid} {
        set newestTs [lindex [$messagestore newestArchived $roomChatJid] 1]
        if {$newestTs ne ""} {
            $messagestore hole add $roomChatJid newer $newestTs
        }
    }

    # The answer to a page a room's forward walk asked ahead: the count is
    # what the page before left in AheadAcc once it was stored.
    method OnMucCatchupAhead {roomChatJid run page after seen mamResult} {
        if {![$self TakeAhead $roomChatJid $run $page count]} return
        $self OnMucCatchupForward $roomChatJid $run $page $count $after $seen $mamResult
    }

    # How far past a chat's own rows on a page its sweep reaches: to $far
    # (the page's floor below them; now above them, for the newest page),
    # the reconnect hole below the chat's new arrivals with it; but no
    # further than $edge, the chat's own end of the page, when the chat
    # holds an archived row between the two that the page did not bring.
    # Were that row's stamp the archive's it would be on the page; it is
    # ours, stored at arrival (a live row, an offline one whose stamp the
    # floor refused), and the hole beside it may mark what the page never
    # reached.
    method PageSweepEdge {jid far edge} {
        if {$far eq "" || $far == $edge} { return $edge }
        lassign [lsort -integer [list $far $edge]] lo hi
        if {[$messagestore citizenBetween $jid $lo $hi]} { return $edge }
        return $far
    }

    # Per-message walk over one catchup page. Stores without emitting <New>
    # (backfill is not an arrival); the in-place patch verdicts still fire,
    # since they correct rows that may already be on screen.
    #
    # $fixedChatJid keys every message to one chat, for a room page whose
    # stanzas carry the room in `from` and can't be routed by envelope.
    # Empty routes per message off the envelope.
    #
    # One archive answered this page, so RSM makes it contiguous from its
    # floor to its top for every chat it covers - not just the chats that
    # happened to dedup against the cache. Any hole a covered chat holds in
    # that span is therefore a proven false positive and gets swept.
    #
    # $sweepFloor, when given, is a lower bound the caller has already
    # proven contiguous up to the page (a forward walk's anchor): the sweep
    # reaches down to it rather than to the page's own oldest.
    #
    # $tail is 1 for a room's newest page (MucCatchupPage, an empty
    # <before/>): nothing newer was archived when it answered, so the page
    # speaks for everything above its newest message too, up to now.
    #
    # $peekFloor, a forward walk's after a peek: the stamp from which the
    # peek's pages stored the archive's newest rows before this page's
    # older ones. A row of this page at or above it whose stamp a stored
    # row already has, one this page has not brought (the peek's), is
    # older than that row and is stored below it (messagestore `store`,
    # before_stored): the archive's order within a page is the results'
    # own, the peek's rows against the walk's is the one place a newer
    # row is stored before an older one with the same stamp.
    #
    # Returns {perChatCount archiveFloor perChatMin archiveTop peerRows},
    # peerRows how many rows of a peer's the page put on screen: stored
    # now, or found stored and readable (a page the peek saw at the last
    # connect); not our own, not one kept sealed. What the peek goes on
    # for. Bounding the older edge is the caller's job, once its whole run
    # has stopped.
    #
    # $replay is 1 for the results the stranger rule held earlier in the
    # run (HoldStranger), filed again once a page showed we wrote to their
    # sender: they bound and sweep nothing (their own page did), and are
    # not held again.
    method CatchupPage {mamResult fixedChatJid {sweepFloor ""} {tail 0} {peekFloor ""} {replay 0}} {
        set PageEdits {}
        set myBareJid [jid bare [$client cget -jid]]
        # Who the page shows we wrote to, judged before any of its results
        # is filed (OwnRecipients): the written-to rule (IsStranger) asks
        # the store at each row, and a newest-first page put a reply ahead
        # of our own older message to its sender (RVL-TCL M4).
        set pageWrote [if {$fixedChatJid eq ""} {
            $self OwnRecipients [dict get $mamResult messages] $myBareJid
        }]
        set perChatCount [dict create]
        set peerRows 0
        # The archive ids this page has brought so far, in its order.
        set seenSids [dict create]
        # Oldest and newest timestamps this page returned: the range the
        # archive just spoke for. Taken over EVERY result node, including
        # the drop/reaction/edit verdicts that skip the citizen loop below
        # - they still bound the page, and a citizen-only minimum would
        # sit above the true floor and over-report non-delivery.
        set archiveFloor ""
        set archiveTop ""
        # Per-chat min/max input timestamps.
        set perChatMin [dict create]
        set perChatMax [dict create]
        # The subscribed rooms' chats the page brought messages for
        # (MUC/Sub): told their tail, never swept or bracketed, as below.
        set roomCopies [dict create]

        # {jid nick ts ...}: the nicks the page's new 1:1 messages carried
        # (CarriedNick), heard once the page is committed.
        set carriedNicks {}

        # One commit for the page rather than one per stored row
        # (messagestore transaction): the page is handled within the
        # <fin/>'s stanza, so it is on disk before that stanza is acked.
        $self PageMemo 1
        try {
        $messagestore transaction {
            foreach resultNode [dict get $mamResult messages] {
                # What the page has gathered before this result: a result
                # that faults bounds and counts nothing, so
                # the holes around it stay for pagination to ask again.
                set chatJid ""
                set gathered [list $seenSids $archiveFloor $archiveTop $perChatMin \
                    $perChatMax $roomCopies $carriedNicks $perChatCount $peerRows]
                # One savepoint a result (messagestore transaction nests):
                # a result that fails to be filed is a bug in the filing,
                # and takes back its own writes only, logged (messagestore
                # Fault), the rest of the page filed and committed; it used
                # to take the whole page back with it. An error of the
                # storage's own (messagestore StorageError: a busy or full
                # file, a disk error) is no bug in the filing and still
                # takes the whole page back: raised, the page is not
                # committed, its frontier not moved, and the next connect
                # walks it again (until it did, the results that met a
                # lock held by a `storage export` were lost for good).
                set code [catch {$messagestore transaction {
                    # One pass: a `continue` below ends the result here, inside
                    # the savepoint (out of the method it would be an error).
                    foreach _ once {
                        set ownRow 0
                        set roomCopy 0
                        set resultSid [xsearch $resultNode -get @id]
                        if {$resultSid ne ""} { dict set seenSids $resultSid 1 }
                        if {$fixedChatJid ne ""} {
                            set chatJid $fixedChatJid
                        } else {
                            set fwdNode [lindex [xsearch $resultNode forwarded \
                                                    -ns urn:xmpp:forward:0] 0]
                            set msgNode [$client ingressAddresses \
                                [lindex [xsearch $fwdNode message] 0]]
                            if {$msgNode eq ""} {
                                jlog warn "MAM: skipping result with unroutable address" \
                                    -stanza $resultNode
                                continue
                            }

                            set fromBare [jid norm [jid bare [xsearch $msgNode -get @from]]]

                            # A PM in the account archive goes to its room/nick chat,
                            # as it does live (PeerChat).
                            if {[string equal -nocase $fromBare $myBareJid]} {
                                set chatJid [$self PeerChat [xsearch $msgNode -get @to] $msgNode]
                                set ownRow 1
                            } else {
                                set chatJid [$self PeerChat [xsearch $msgNode -get @from] $msgNode]
                                # A room-relayed invite goes to the room's chat, as live,
                                # and only where live would have taken it: from a room
                                # we know or the stranger rule admits (muc's
                                # RoomKnownOrAdmitted). One live would have asked the
                                # RoomKnownOrAdmitted). One live would have asked the room about
                                # (VetInvite) is asked too (muc ArchivedInvite), filed once the room
                                # answers as a conference (FileVettedInvites).
                                set inviteChat [$self InviteChat $msgNode]
                                if {$inviteChat ne ""} {
                                    set iFrom [xsearch $msgNode -get @from]
                                    if {![$client muc RoomKnownOrAdmitted $iFrom $msgNode]
                                            && ![$client muc ArchiveVetted $iFrom]} {
                                        if {!$replay && [$client muc ArchivedInvite $iFrom $msgNode $resultNode]} {
                                            jlog debug "MAM: relayed invite from $iFrom waits on the room's answer"
                                        } else {
                                            jlog debug "MAM: relayed invite from $iFrom dropped by the stranger rule"
                                        }
                                        continue
                                    }
                                    set chatJid $inviteChat
                                }
                            }
                            # MUC/Sub: the service archives a subscribed room's messages
                            # under our JID too, so this archive holds them beside the
                            # 1:1 ones (https://docs.ejabberd.im/developer/xmpp-clients-bots/extensions/muc-sub/).
                            # A groupchat from such a room (or ours to it) is filed in
                            # the room's chat, as the room's own archive would file it.
                            # ejabberd keeps the event itself there: the room's
                            # pubsub#event wrapper, from its bare JID, round the
                            # groupchat (MucsubArchived), filed as the groupchat is.
                            if {[$self MucsubArchived $msgNode] ne ""} {
                                set chatJid [jid norm [xsearch $msgNode -get @from]]?join
                                set roomCopy 1
                            } elseif {[xsearch $msgNode -get @type] eq "groupchat"} {
                                set peer [xsearch $msgNode -get [expr {$ownRow ? "@to" : "@from"}]]
                                if {[jid valid $peer]} {
                                    set room [jid norm [jid bare $peer]]
                                    if {[catch {$client muc Subscribed $room} sub] == 0 && $sub} {
                                        set chatJid ${room}?join
                                        set roomCopy 1
                                    }
                                }
                            }
                        }

                        # A JID the account blocks (XEP-0191): live, the server
                        # keeps its messages from us (§3.6), but the archive may
                        # hold some, kept before the block or archived ahead of the
                        # check, and a catch-up or a first walk on a new device
                        # brought them back, stored and alerted on. Not stored, as
                        # a stranger's is not.
                        if {$fixedChatJid eq "" && !$ownRow && !$roomCopy
                                && ![catch {$client blocking covers [xsearch $msgNode -get @from]} blocked]
                                && $blocked} {
                            jlog debug "MAM: message from $fromBare dropped: the account blocks it"
                            set rts [$self FromServerClock [ParseTimestamp [xsearch $fwdNode delay -ns urn:xmpp:delay -get @stamp]]]
                            if {$rts ne "" && ($archiveFloor eq "" || $rts < $archiveFloor)} {
                                set archiveFloor $rts
                            }
                            if {$rts ne "" && ($archiveTop eq "" || $rts > $archiveTop)} {
                                set archiveTop $rts
                            }
                            continue
                        }
                        # megolm/0's to-device message (matrix.tcl, megolm-0 §3) is no
                        # message of a chat: the archive's copy is how a device that
                        # was away gets a room key, from a contact or from a member of
                        # a room alike. Taken there (once: a copy seen live changes
                        # nothing) and never a row, ahead of the stranger rule, which
                        # is about what is stored and shown, as the live chain has it.
                        if {$fixedChatJid eq "" && !$roomCopy && [$client has matrix]
                                && ![catch {$client matrix TakesArchived $msgNode} took] && $took} {
                            set rts [$self FromServerClock [ParseTimestamp [xsearch $fwdNode delay -ns urn:xmpp:delay -get @stamp]]]
                            if {$rts ne "" && ($archiveFloor eq "" || $rts < $archiveFloor)} {
                                set archiveFloor $rts
                            }
                            if {$rts ne "" && ($archiveTop eq "" || $rts > $archiveTop)} {
                                set archiveTop $rts
                            }
                            continue
                        }
                        # The stranger rule (OnMessage) holds for what the archive kept
                        # while we were away as much as for what arrives live: a
                        # stranger's message is not stored, not alerted on and, sealed,
                        # never opened (no pre-key spent, no heartbeat or heal sent
                        # back, which would tell the stranger this account reads).
                        # Our own copies, a subscribed room's, an invite the rule
                        # already judged (RoomKnownOrAdmitted) and a PM from a room we
                        # know pass, as they do live. It still bounds the page.
                        if {$fixedChatJid eq "" && !$ownRow && !$roomCopy
                                && ![dict exists $pageWrote $fromBare]
                                && [$self ArchiveStrangerBlocked $fromBare $chatJid $msgNode]} {
                            jlog debug "MAM: message from $fromBare dropped: no subscription and messages_from_strangers is off"
                            # A page further down this run may hold our message to
                            # them (a walk newest-first): kept until the run ends.
                            if {!$replay} {
                                $self HoldStranger $fromBare $resultNode
                                $self StrangerDropped add $fromBare
                            }
                            set rts [$self FromServerClock [ParseTimestamp [xsearch $fwdNode delay -ns urn:xmpp:delay -get @stamp]]]
                            if {$rts ne "" && ($archiveFloor eq "" || $rts < $archiveFloor)} {
                                set archiveFloor $rts
                            }
                            if {$rts ne "" && ($archiveTop eq "" || $rts > $archiveTop)} {
                                set archiveTop $rts
                            }
                            continue
                        }
                        set r [$self ParseResultNode $resultNode $chatJid $roomCopy]
                        set verdict [dict get $r verdict]
                        if {[dict exists $r timestamp]} {
                            set rts [dict get $r timestamp]
                            if {$rts ne "" && ($archiveFloor eq "" || $rts < $archiveFloor)} {
                                set archiveFloor $rts
                            }
                            if {$rts ne "" && ($archiveTop eq "" || $rts > $archiveTop)} {
                                set archiveTop $rts
                            }
                        }
                        # A reaction/edit/retract updates a stored message's display; it
                        # isn't a citizen and doesn't bound a hole (like drop).
                        if {[$self ApplyPatchVerdict $chatJid $r 1]} continue
                        # drop = displayless new stanza; doesn't bound a hole.
                        if {$verdict eq "drop"} continue

                        set msgTs [dict get $r timestamp]
                        # Our archive holds a room's messages only while we were not
                        # joined to it, so it speaks for no span of the room's chat: a
                        # copy neither sweeps the chat's holes nor places one.
                        if {$roomCopy} {
                            dict set roomCopies $chatJid 1
                        } else {
                            if {![dict exists $perChatMin $chatJid]
                                || $msgTs < [dict get $perChatMin $chatJid]} {
                                dict set perChatMin $chatJid $msgTs
                            }
                            if {![dict exists $perChatMax $chatJid]
                                || $msgTs > [dict get $perChatMax $chatJid]} {
                                dict set perChatMax $chatJid $msgTs
                            }
                        }

                        switch $verdict {
                            confirmed {
                                # pending->"" echo; not an overlap proof
                                $self HandleConfirmation $chatJid \
                                    [list [dict get $r reconciled]]
                            }
                            new {
                                # XEP-0172 §4.3, as live (OnMessage): the archive's
                                # copy of the peer's own message names them too.
                                if {!$ownRow && !$roomCopy} {
                                    set cMsg [lindex [xsearch [lindex [xsearch $resultNode forwarded \
                                        -ns urn:xmpp:forward:0] 0] message] 0]
                                    if {$cMsg ne "" && ![catch {jid norm [jid bare [xsearch $cMsg -get @from]]} cFrom]} {
                                        set cNick [$self CarriedNick $chatJid $cFrom $cMsg]
                                        if {$cNick ne ""} { lappend carriedNicks $cFrom $cNick $msgTs }
                                    }
                                }
                                # A direct file's announcement read here rather than
                                # live goes onto the row its session made, as live.
                                set newMsg [dict get $r msg]
                                if {[$self MergeP2pAnnouncement $chatJid newMsg]} continue
                                if {$peekFloor ne "" && $msgTs >= $peekFloor} {
                                    set at [$messagestore rowAt $chatJid $msgTs]
                                    if {$at ne "" && [dict getdef $at server_id ""] ne ""
                                            && ![dict exists $seenSids [dict get $at server_id]]} {
                                        dict set newMsg before_stored 1
                                    }
                                }
                                set result [$messagestore store [list $newMsg]]
                                # A row kept sealed for the walk to open in order
                                # (the peek's, verdict `sealed`) is no arrival yet.
                                if {[llength [dict get $result inserted]] > 0
                                        && ![dict getdef $r sealed 0]} {
                                    dict incr perChatCount $chatJid
                                    if {!$ownRow} { incr peerRows }
                                }
                            }
                            unreadable {
                                # Counted in its day's run, not in the chat's
                                # catch-up count: nothing to alert about.
                                if {![dict get $r seen]} { $self AbsorbRun $chatJid $r }
                            }
                            duplicate {
                                if {!$ownRow && ![dict getdef $r sealed 0]} { incr peerRows }
                                # Told at the stamp the row has before a
                                # relocation moves it.
                                if {[dict getdef $r sid_filled 0]} {
                                    $self TellServerId $chatJid [dict get $r stored_ts]
                                }
                                if {[dict getdef $r clock server] eq "server"} {
                                    $self Relocate $chatJid $r
                                }
                            }
                            opened {
                                # The walk's copy of a row the peek kept sealed,
                                # opened in order: patched in place, and an
                                # arrival of this page when it reads as a message
                                # (the peek counted the placeholder for nothing).
                                if {[$self ApplyOpened $chatJid $r]} {
                                    dict incr perChatCount $chatJid
                                    if {!$ownRow} { incr peerRows }
                                }
                            }
                        }
                    }
                }} err opts]
                if {$code == 1 && [$messagestore StorageError $err $opts]} {
                    return -options $opts $err
                }
                # A `return` in the result's body leaves the method here, as
                # it reads, with what was filed so far committed; it used
                # to end the result's savepoint alone and go on to the next.
                if {$code == 2} { return -options $opts $err }
                if {$code == 1} {
                    lassign $gathered seenSids archiveFloor archiveTop perChatMin \
                        perChatMax roomCopies carriedNicks perChatCount peerRows
                    if {[catch {xsearch $resultNode -get @id} sid]} { set sid ? }
                    $messagestore Fault "archive result $sid" $err $opts
                    $self FaultPlaceholder $resultNode $chatJid
                }
            }

            # The page speaks for everything from its floor up, so sweep from
            # there rather than from the chat's own oldest message: a reconnect
            # hole sits below the new arrivals that displaced it. The newest page
            # speaks up to now: the hole a kick left sits just above the room's
            # newest message, and when that is the page's newest too (what
            # followed came in live, not archived yet) the page's own span is
            # empty.
            set now [tacky::clock microseconds]
            dict for {jid maxTs} [expr {$replay ? {} : $perChatMax}] {
                set minTs [dict get $perChatMin $jid]
                set sweepFrom [$self PageSweepEdge $jid $archiveFloor $minTs]
                if {$sweepFloor ne "" && $sweepFloor < $sweepFrom} {
                    set sweepFrom $sweepFloor
                }
                set sweepTo $maxTs
                if {$tail && $now > $maxTs} {
                    set sweepTo [$self PageSweepEdge $jid $now $maxTs]
                }
                $messagestore hole removeBetween $jid $sweepFrom $sweepTo
            }

            # A message of ours in the archive moves no read point (XEP-0490
            # §5.1: an outgoing message, by carbon or the archive, SHOULD NOT
            # mark the chat displayed; through 1.2.25 any of ours did, from
            # whatever device, so a bot or a web tab on the account read
            # every chat it wrote in). A send of this device moved it when
            # it was made (ReadBySend), another device's moves it by its
            # XEP-0490 item or displayed marker: the displayed items kept
            # from <Ready> get their chance now, the rows they name may be
            # here.
            $self ResolvePendingMds
            # A chat with no read point at all, for which the node holds no
            # item (a fresh device, a chat only older clients read): the
            # newest message of ours seeds it (SeedReadPoints).
            dict for {jid _} [expr {$replay ? {} : $perChatMax}] {
                if {[dict get [$messagestore ownRead $jid] read_ts] != 0} continue
                set own [$messagestore newestOwnTs $jid]
                if {$own ne ""} { dict set SeedOwn $jid $own }
            }
            $self SeedReadPoints
        }
        } finally {
            $self PageMemo 0
        }

        # What the rule held earlier in the run from someone this page
        # shows we wrote to is no stranger's: filed now, as its page would
        # have filed it with our row stored first.
        if {!$replay && [dict size $pageWrote]} {
            set again [$self TakeStrangerHeld [dict keys $pageWrote]]
            if {[llength $again]} {
                lassign [$self CatchupPage [dict create messages $again complete 0] \
                    "" "" 0 "" 1] againCounts _ _ _ againPeers
                dict for {jid n} $againCounts { dict incr perChatCount $jid $n }
                incr peerRows $againPeers
            }
        }

        foreach {cFrom cNick cTs} $carriedNicks {
            if {[catch {$client nick Heard $cFrom $cNick $cTs} err]} {
                jlog warn "nick: the nick $cFrom carried was not kept: $err"
            }
        }
        $self FlushRuns
        dict for {jid _} [dict merge $perChatMax $roomCopies] {
            $self EmitTail $jid
        }
        return [list $perChatCount $archiveFloor $perChatMin $archiveTop $peerRows]
    }

    # A result CatchupPage could not file (a fault, messagestore Fault)
    # leaves a row in its place in $chatJid, the chat the filing had come
    # to ("" when it faulted before knowing it: then only the log has it):
    # its stamp, sender and archive id, the result as it came in raw_xml,
    # and a notice of type `fault`, which RowToDict reads as a fault row
    # (`fault` filed). Nothing vanishes without a trace, the archive's
    # copy is a duplicate of it at the next walk, and the version that
    # fixes the filing has what it needs to file it. Like any notice it is
    # no chat's last message, unread or alert.
    method FaultPlaceholder {resultNode chatJid} {
        if {$chatJid eq ""} return
        set fwd [lindex [xsearch $resultNode forwarded -ns urn:xmpp:forward:0] 0]
        set ts [$self FromServerClock [ParseTimestamp [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]]]
        if {$ts eq ""} return
        set rawFrom [xsearch [lindex [xsearch $fwd message] 0] -get @from]
        set code [catch {
            $messagestore store [list [dict create timestamp $ts chat_jid $chatJid \
                from_jid [NormalizeAuthorJid $chatJid $rawFrom] \
                from_resource [SplitFromResource $chatJid $rawFrom] \
                body "" server_id [xsearch $resultNode -get @id] own_id "" origin_id "" \
                raw_xml [::tacky::core::xml::write $resultNode] \
                notice [dict create type fault]]]
        } err opts]
        if {$code == 1} {
            if {[$messagestore StorageError $err $opts]} { return -options $opts $err }
            $messagestore Fault "placeholder of archive result [xsearch $resultNode -get @id]" $err $opts
        }
    }

    # A row the peek stored sealed (unreadable `sealed`), opened in order
    # by the walk's copy of it: $verdict is ParseResultNode's `opened`,
    # {timestamp T stored_ts S msg M}. The row's content is replaced in
    # place and the host told, so what it showed as a placeholder reads
    # as the message (omemo.tcl says how a sealed row is opened).
    method ApplyOpened {chatJid verdict} {
    }

    # The run settled: $complete 1 when the archive is read through to now.
    # Rows still sealed are then what this device cannot read, classified
    # as any unreadable row is; a run that stopped short leaves them for
    # the next connect's walk (omemo.tcl says how).
    method SettleSealed {complete} {
    }

    method walkComplete {} { return $WalkComplete }

    # A page of the account archive the call tier walked and sealed
    # (client.tcl CallInboxWalk, callinbox.tcl), its <result/> nodes as
    # they came, filed by CallInboxReplay as a page of our own walk is:
    # the same verdicts, so what is here already is a duplicate and what
    # the full walk brings again is one. It proves nothing of the span
    # around it (no sweep floor, and the walk that follows still starts
    # from the store's own anchor). Returns the new rows per chat, which
    # the replay tells as <CatchupDone>.
    method ReplaySealedPage {results} {
        lassign [$self CatchupPage [dict create messages $results complete 0 \
            first "" last ""] "" ""] counts
        return $counts
    }

    method OnDisconnect {args} {
        # The link's last moment, not this one: a drop noticed at a wake
        # ends a link that died hours before (LinkHeardUs). What was read
        # since the sleep began is stamped at the wake, and the walks look
        # under it (SuspectFromUs).
        lassign [$self LinkHeardUs] heard slept
        if {$DropUs eq ""} { set DropUs $heard }
        set SuspectFromUs [expr {$slept ? $heard : ""}]
        set SuspectUntilUs [expr {$slept ? [tacky::clock microseconds] : ""}]
        set SuspectWalked 0
        set SuspectRoomsDone {}
        # A send from here on waits in the session's queue for the next
        # stream, which holds it whatever that stream offers.
        set Live 0
        $self NoteActivity 1
        $self NoteLinkHeard
        $self CloseOfflineWindow
        # A settle waiting for the gap is the drop's to settle (SettleStale).
        $self GapReset
        set JoinHistory {}
        # The next session asks again (a room's or the server's software may
        # have changed); what was taken on trust from this one stays.
        set RoomFeatures {}
        set ProvisionalSids {}
        array unset PendingRetry
        if {$FirstWalkTimer ne ""} {
            tacky::clock after cancel $FirstWalkTimer
            set FirstWalkTimer ""
        }
        # A first page held for the bookmarks belongs to the run the drop
        # settles (OnCatchup would drop it too).
        set FirstWalkHeld ""
        set FirstWalkLive 0
        # The chats opened so far fill again on the next connection.
        $gwhistory reset
        # The query settles these itself, but not until the session is back -
        # too long to leave a sync showing as running. The rooms rejoin on
        # the next stream and line up again from their peeks.
        $self DropRoomWalks
        $self SettleStale
    }

    # Called on message stanzas that haven't been intercepted by other
    # modules. These are supposed to be 1-1 messages.
    method OnMessage {stanza} {
        set fromBare [jid norm [jid bare [xsearch $stanza -get @from]]]
        set myBare [jid bare [$client cget -jid]]
        set isOwn [expr {$fromBare eq $myBare}]
        if {$isOwn} {
            set chatJid [$self PeerChat [xsearch $stanza -get @to] $stanza]
        } else {
            set chatJid [$self PeerChat [xsearch $stanza -get @from] $stanza]
        }
        # A bounce: the server (or theirs) refused a message of ours, and
        # echoes it with our id and an error. The row goes to failed with the
        # condition as its reason, so a front end can tell a stranger rule
        # (policy-violation, mod_block_strangers) from a network failure.
        # Even after our server's ack (RFC 6120 §8.3): the ack only says our
        # server took it, and the peer's server refuses it after that -- but
        # only within BounceWindowUs of the send: every recipient knows our
        # id, and a bounce of theirs much later must not fail a message
        # long delivered.
        #
        # From our own JID too: a
        # note to self the server refused comes back from our bare JID, and
        # a bounce with no `from` at all is our server's (RFC 6120 §8.1.2.1;
        # the session fills it with our bare JID). Its chat is the one
        # holding a send of ours under that id: the self chat, else the one
        # chat a pending or just acked send of ours with that id is in. The
        # id is ours, minted at random, and the from is our server's
        # stamp, which no peer can forge.
        if {[xsearch $stanza -get @type] eq "error"} {
            set id [xsearch $stanza -get @id]
            if {$isOwn && $id ne ""} {
                set chatJid [$self OwnBounceChat $chatJid $id]
            }
            if {$id ne ""} {
                set serr [stanza_error $stanza]
                set condition [dict get $serr condition]
                if {$condition eq "unknown"} { set condition delivery }
                # XEP-0191 3.5: refused because we block the addressee.
                if {[::tacky_blocking::BlockedError $stanza]} { set condition blocked }
                # A room's private message of ours refused (PmBounced): found
                # by our id in the room's private chats, whatever the
                # room's error names -- Prosody's carries no muc#user <x/>,
                # so it was filed under the room's bare JID and the row
                # stayed sent.
                if {!$isOwn && [$self PmBounced [jid norm [jid bare [xsearch $stanza -get @from]]] \
                        [jid resource [xsearch $stanza -get @from]] $stanza]} return
                # A XEP-0466 negotiation of ours refused (a gateway's
                # not-acceptable): the chat's timer as it was.
                if {[$client has ephemeral]} { catch {$client ephemeral Bounced $chatJid $id [xsearch $stanza -get @from]} }
                # A shared pin of ours refused: the entry as it was (chats.tcl).
                if {[$client has chats]} { catch {$client chats SharedPinBounced $id [xsearch $stanza -get @from]} }
                # A reaction of ours refused: no row to fail, the set reverted.
                if {[$self RevertReaction $chatJid $id]} return
                # A correction of ours refused: the row back as it was.
                if {[$self RevertEdit $chatJid $id $condition [dict get $serr text]]} return
                # The server's own words, when it gave any, are kept with it.
                $self MarkOutgoingFailed $chatJid $id $condition 1 [dict get $serr text]
            }
            return
        }
        # The stranger rule (MEDIA.md §5.4): with messages_from_strangers
        # off, a 1:1 stanza from a bare JID we have no subscription with is
        # dropped whole -- body, chat state, receipt or marker -- and told
        # once as <Blocked>, so a client may count it. What passes mirrors
        # mod_block_strangers's allow rules: a roster contact, a user of a
        # transport we are subscribed to (allow_transports: the sender's
        # domain a bare domain JID in the roster at to or both), a server
        # or component (no node), a joined room (its occupants' PMs are
        # claimed by the MUC module before this), and our own copies. A subscription request is
        # presence and never comes here. The modules ahead of this one in
        # the chain that would answer a stranger on their own -- omemo (a
        # key exchange's reply, a heal) and captcha (a form to the host) --
        # ask StrangerBlocked first and hand what it drops here, sealed or
        # not, so the stranger is told exactly once and exactly so.
        if {!$isOwn && [$self StrangerBlocked $fromBare $stanza]} {
            jlog debug "message from $fromBare dropped: no subscription and messages_from_strangers is off"
            $self StrangerDropped add $fromBare
            $client emit message <Blocked> -from $fromBare -reason stranger
            return
        }
        # XEP-0172 §4.3: a nick the peer's own message carries names a
        # stranger or an unnamed contact (nick.tcl), heard before the row is
        # stored so the chat list's first <Item> for it is named.
        if {!$isOwn} {
            set carried [$self CarriedNick $chatJid $fromBare $stanza]
            if {$carried ne ""} {
                set at [ParseTimestamp [xsearch $stanza delay -ns urn:xmpp:delay -get @stamp]]
                set now [tacky::clock microseconds]
                if {$at eq "" || $at > $now} { set at $now }
                if {[catch {$client nick Heard $fromBare $carried $at} err]} {
                    jlog warn "nick: the nick $fromBare carried was not kept: $err"
                }
            }
        }
        # A marker or receipt is taken; a body beside it is a message all
        # the same, stored as the archive's copy of it is (ParseMarker).
        if {$isOwn} {
            set marker [$self HandleOwnMarker $chatJid $stanza]
        } else {
            set marker [$self HandleMarker $chatJid $stanza]
        }
        if {$marker && [xsearch $stanza body -get body] eq ""} return
        $self ingestLive $chatJid $stanza $isOwn
        if {!$isOwn} {
            $self AutoReceipt $chatJid $stanza
        }
    }

    # The chat a 1:1-shaped stanza is filed under, from the other party's
    # address $peer: room@muc/nick when it is a MUC private message, else
    # the peer's bare JID. The MUC module claims only a joined room's
    # bodied type=chat PMs; everything else from or to an occupant -- its
    # chat states, markers, receipts, reactions and retractions, a
    # type=normal PM, the sent carbon of our own PM from another device,
    # the received carbon for a room joined only there, a PM in the
    # account archive -- reaches here, and filed by bare JID it would open
    # a phantom 1:1 chat with room@muc beside the real room@muc/nick one.
    # A PM is known by the muc#user <x/> the room adds to it (XEP-0045
    # §7.5) or by the peer's bare JID being a room we know.
    # The chat of a bounce from our own JID (OnMessage): $selfChat when a
    # send of ours with that id is there, else the one chat where a send
    # of ours with that id waits or was acked within BounceWindowUs, else
    # $selfChat again (a reaction or a correction to ourselves has no row
    # under its id), which fails nothing that is not there.
    method OwnBounceChat {selfChat id} {
        if {[$messagestore rowByOwnId $selfChat $id] ne ""} { return $selfChat }
        set chats [$messagestore ownIdChats $id \
            [expr {[tacky::clock microseconds] - $BounceWindowUs}]]
        if {[llength $chats] == 1} {lindex $chats 0} else {string cat $selfChat}
    }

    method PeerChat {peer stanza} {
        set bare [jid norm [jid bare $peer]]
        set nick [jid resource $peer]
        if {$nick eq ""} { return $bare }
        if {[llength [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]] > 0
            || [$self IsKnownRoom $bare]} {
            return $bare/$nick
        }
        return $bare
    }

    # The <nick xmlns='http://jabber.org/protocol/nick'/> (XEP-0172 §4.3)
    # a message from $fromBare filed under $chatJid carries, trimmed, when
    # it may name the sender (nick.tcl's header); "" otherwise. Only a 1:1
    # chat with the sender's own bare JID: not a room's groupchat or its
    # relayed copy (a muc#user <x/>), not a PM (filed under room/nick), not
    # anything from a room we know, not our own (the chat is the peer's, the
    # sender us), not an error.
    method CarriedNick {chatJid fromBare msgNode} {
        if {$chatJid eq "" || $chatJid ne $fromBare} { return "" }
        if {[xsearch $msgNode -get @type] ni {chat normal ""}} { return "" }
        if {[llength [xsearch $msgNode x -ns http://jabber.org/protocol/muc#user]]} { return "" }
        if {[$self IsKnownRoom $fromBare]} { return "" }
        string trim [xsearch $msgNode nick -ns http://jabber.org/protocol/nick -get body]
    }

    # A room this client is in or joining, has bookmarked, or is subscribed
    # to (MUC/Sub, muc.tcl).
    method IsKnownRoom {bare} {
        if {$KnownRoomMemo ne "" && [dict exists $KnownRoomMemo $bare]} {
            return [dict get $KnownRoomMemo $bare]
        }
        set known [$self KnownRoom $bare]
        if {$KnownRoomMemo ne ""} { dict set KnownRoomMemo $bare $known }
        return $known
    }

    method KnownRoom {bare} {
        if {[catch {$client muc IsKnown $bare} known] == 0 && $known} { return 1 }
        if {[catch {$client bookmarks Row $bare} bm] == 0 && $bm ne ""} { return 1 }
        if {[catch {$client muc Subscribed $bare} sub] == 0 && $sub} { return 1 }
        return 0
    }

    # The page memos on ($on 1, emptied) or off: IsKnownRoom's here and
    # omemo's IsRoom (RoomMemo).
    # The bare JIDs (normalised) a page of the account archive shows we
    # wrote to: the `to` of each 1:1 message of ours on it with a body or
    # an encrypted payload, the rows messagestore hasOwn finds once
    # stored. The stranger rule admits them for the whole page
    # (CatchupPage), as it does once our row is in the store.
    method OwnRecipients {results myBareJid} {
        set out [dict create]
        foreach resultNode $results {
            set msgNode [lindex [xsearch $resultNode forwarded -ns urn:xmpp:forward:0 message] 0]
            if {$msgNode eq ""} continue
            if {[xsearch $msgNode -get @type] in {groupchat error}} continue
            set from [xsearch $msgNode -get @from]
            set to [xsearch $msgNode -get @to]
            if {![jid valid $from] || ![jid valid $to]} continue
            if {![string equal -nocase [jid norm [jid bare $from]] $myBareJid]} continue
            if {[xsearch $msgNode body] eq "" && [xsearch $msgNode encrypted] eq ""} continue
            dict set out [jid norm [jid bare $to]] 1
        }
        return $out
    }

    # The account run's results the stranger rule dropped (CatchupPage),
    # by sender: a later page of the same run that shows we wrote to the
    # sender files them (TakeStrangerHeld). Kept for the run in flight
    # only, StrangerHeldMax at most; a new run starts empty.
    method HoldStranger {fromBare resultNode} {
        set run [$self CatchupRun ""]
        if {$run eq ""} return
        if {[dict getdef $StrangerHeld run ""] ne $run} {
            set StrangerHeld [dict create run $run n 0 held {}]
        }
        if {[dict get $StrangerHeld n] >= $StrangerHeldMax} return
        dict set StrangerHeld n [expr {[dict get $StrangerHeld n] + 1}]
        set held [dict get $StrangerHeld held]
        dict lappend held $fromBare $resultNode
        dict set StrangerHeld held $held
    }

    # Archived relayed invitations from rooms that answered as conferences
    # once asked (muc ArchivedInvite, OnInviteVetted): filed as their page
    # would have filed them, bounding and sweeping nothing (CatchupPage's
    # replay).
    method FileVettedInvites {resultNodes} {
        $self CatchupPage [dict create messages $resultNodes complete 0] "" "" 0 "" 1
        return
    }

    # The held results of the senders $jids, in the order they came, and
    # forgotten; {} when the run in flight held none of theirs.
    method TakeStrangerHeld {jids} {
        set run [$self CatchupRun ""]
        if {$run eq "" || [dict getdef $StrangerHeld run ""] ne $run} { return {} }
        set held [dict get $StrangerHeld held]
        set out {}
        foreach jid $jids {
            if {![dict exists $held $jid]} continue
            lappend out {*}[dict get $held $jid]
            dict unset held $jid
        }
        dict set StrangerHeld held $held
        return $out
    }

    method PageMemo {on} {
        set InPage $on
        set KnownRoomMemo [expr {$on ? [dict create {} 0] : ""}]
        catch {$client omemo RoomMemo $on}
    }

    # The stranger rule over an account-archive result from $fromBare filed
    # under $chatJid: a room-relayed invite was judged where it was filed
    # (CatchupPage), and a room's PM passes when the room is one we know
    # (bookmarked, joined, joining or subscribed), joined or not yet at
    # catch-up time; the rest as live (StrangerBlocked).
    method ArchiveStrangerBlocked {fromBare chatJid msgNode} {
        if {[IsRoomChatJid $chatJid]} { return 0 }
        if {[string match */* $chatJid] && [$self IsKnownRoom $fromBare]} { return 0 }
        $self StrangerBlocked $fromBare $msgNode
    }

    # The bare JIDs whose messages the stranger rule dropped, live or from
    # the archive, kept in the store (module_state message/stranger_dropped,
    # the newest StrangerDroppedMax): what they wrote stays in the archive,
    # and once one of them is a contact (OnRosterAdmit) their chat's newest
    # page is asked for, so someone who wrote while we were away is not a
    # contact with an empty chat (the MAM fuzzer's r_stranger_then_added).
    #
    # The list is read from the store once and kept here (StrangerList),
    # and written only when a JID joins or leaves it: a JID already held
    # moves to the newest end in memory alone, so a stranger's every stanza
    # costs no store read or commit. A full
    # list gives up the JID dropped least recently, and at most
    # StrangerDroppedPerHour new JIDs are taken in an hour, so a flood from
    # rotating JIDs cannot push out the one who wrote before it.
    #   add J | remove J | has J -> 0/1 | list
    method StrangerDropped {op {jid ""}} {
        set acc [$client account_id]
        if {!$StrangerRead} {
            # In memory a dict, JID -> 1 in the list's order: a JID found
            # and moved to the newest end in place, where a list was
            # searched and built again for every dropped stanza. The store
            # keeps the list.
            if {[catch {[$client store] module_get_text $acc message stranger_dropped} stored]} {
                set stored {}
            }
            set StrangerList [dict create]
            foreach j $stored { dict set StrangerList $j 1 }
            set StrangerRead 1
        }
        switch $op {
            list { return [dict keys $StrangerList] }
            has { return [dict exists $StrangerList $jid] }
            add {
                if {[dict exists $StrangerList $jid]} {
                    dict unset StrangerList $jid
                    dict set StrangerList $jid 1
                    return
                }
                set now [tacky::clock seconds]
                set StrangerTaken [lmap t $StrangerTaken {
                    if {$now - $t >= 3600} continue
                    set t
                }]
                if {[llength $StrangerTaken] >= $StrangerDroppedPerHour} {
                    jlog debug "stranger rule: $jid not remembered, $StrangerDroppedPerHour new JIDs taken this hour"
                    return
                }
                lappend StrangerTaken $now
                dict set StrangerList $jid 1
                while {[dict size $StrangerList] > $StrangerDroppedMax} {
                    DropOldestKey StrangerList
                }
            }
            remove {
                if {![dict exists $StrangerList $jid]} return
                dict unset StrangerList $jid
            }
        }
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            $acc message stranger_dropped [dict keys $StrangerList]]]}
    }

    # roster <Changed>: a JID StrangerDropped holds, now a contact, has its
    # chat's newest archive page asked for, as opening the empty chat would
    # (`history`), so what they wrote while they were a stranger shows. A
    # whole roster read (`clear`) checks every JID held.
    method OnRosterAdmit {args} {
        array set opts {-action "" -jid ""}
        array set opts $args
        if {$opts(-action) eq "remove"} return
        set jids [if {$opts(-action) eq "clear" || $opts(-jid) eq ""} {
            $self StrangerDropped list
        } else {
            list [jid norm [jid bare $opts(-jid)]]
        }]
        foreach jid $jids {
            if {![$self StrangerDropped has $jid]} continue
            if {[catch {$client roster subscription -jid $jid} sub] || $sub ni {to from both}} continue
            # Asked on a live stream only; held until then.
            if {!$Live || $AccountArchive eq "0"} continue
            $self StrangerDropped remove $jid
            jlog debug "$jid is a contact now: asking the archive for what the stranger rule dropped"
            $self QueryServer $jid "" "" 50 list list "" 0 0
        }
    }

    # Whether the stranger rule drops a stanza from $fromBare (see OnMessage).
    # The installation setting `messages_from_strangers` is "0" unless set;
    # "1" is the open door every client had before it.
    method StrangerBlocked {fromBare stanza} {
        # A client with no backend behind it (a bare fixture) has no settings
        # and so no rule; with one, an unset value reads as "0".
        if {[catch {[$client cget -owner] setting get -key messages_from_strangers} v]} { return 0 }
        if {$v ne "" && $v ne "0"} { return 0 }
        $self IsStranger $fromBare $stanza
    }

    # The stranger rule for a call propose (calls.tcl HandleJmiPropose): the
    # installation setting `calls_from_strangers` where it is set, and
    # `messages_from_strangers` where it is not, so a host that never writes
    # the call key keeps one door for both. Who is a stranger is the message
    # rule's own judgement (IsStranger), so the two never disagree on that.
    method CallStrangerBlocked {fromBare stanza} {
        if {[catch {[$client cget -owner] setting get -key calls_from_strangers} v]} { return 0 }
        if {$v eq ""} { return [$self StrangerBlocked $fromBare $stanza] }
        if {$v ne "0"} { return 0 }
        $self IsStranger $fromBare $stanza
    }

    # Whether $fromBare is a stranger to this account for $stanza, whatever
    # the settings say: what mod_block_strangers would not admit.
    method IsStranger {fromBare stanza} {
        # Every type but an error (the bounce of a stanza of ours, which
        # OnMessage handles before this): a headline or a groupchat from a
        # stranger is as unasked-for as a chat.
        if {[xsearch $stanza -get @type] eq "error"} { return 0 }
        # A server or a component (a gateway, a MUC service) has no node.
        if {[string first @ $fromBare] < 0} { return 0 }
        if {[catch {$client muc is_joined -jid $fromBare} joined] == 0 && $joined} { return 0 }
        # A room we are subscribed to (MUC/Sub) is as much ours as a joined one.
        if {[catch {$client muc Subscribed $fromBare} sub] == 0 && $sub} { return 0 }
        if {[$client roster subscription -jid $fromBare] in {to from both}} { return 0 }
        # A transport's user (XEP-0100), as mod_block_strangers's
        # allow_transports: the sender's domain is a bare domain JID in the
        # roster that we are subscribed to (to or both), so the user is
        # registered with that gateway. Its peers need not be roster items
        # with a subscription: a gateway pushing its contacts by XEP-0356
        # roster privilege leaves them at none, and a peer who is not one of
        # the gateway's contacts is not in the roster at all. A gateway that
        # is only subscribed to us (from) or not at all (none) vouches for
        # nobody (roster transportUser, which the subscription
        # auto-approval asks too).
        if {[$client roster transportUser $fromBare]} { return 0 }
        # Someone this account has asked to subscribe to, whose answer is
        # still out: a roster item at none with ask="subscribe" (a host's
        # "Add contact" on a stranger's notice sends that request, and the
        # reply to it must not be dropped while the request waits).
        if {[catch {$client roster askedFor $fromBare} asked] == 0 && $asked} { return 0 }
        # Someone this account has written to in a one-to-one chat: a row
        # of ours in the chat of that bare JID (messagestore hasOwn), sent
        # here or by another device of ours and stored from a carbon or the
        # archive. Their answer is let in, live or at the catch-up. The store is
        # the account's own and asked afresh each time, so nothing here goes
        # stale.
        if {[catch {$messagestore hasOwn [jid norm $fromBare]} wrote] == 0 && $wrote} { return 0 }
        # A MUX service's own headline (mux.tcl ServiceTraffic, since
        # 1.3.0-rc7): a room we just created, a channel we left, a room of
        # a service we are in a room of.
        if {[$client has mux] && [catch {$client mux ServiceTraffic $fromBare $stanza} st] == 0
                && $st} { return 0 }
        return 1
    }

    # XEP-0085 in: a peer's <composing/>, <paused/>, <active/>, <inactive/>
    # or <gone/> beside or instead of a body. Not stored -- typing is not
    # history -- only told: message <ChatState> -jid $chat -state $state,
    # with -nick the occupant's in a room (-jid is room?join there).
    #
    # It also settles §5.1's negotiation for a 1:1 chat or a PM: a state
    # from the peer says its client takes them, and a message with a body
    # and no state at all says it does not, so we stop sending ours.
    #
    # Nobody is typing in a state that comes late -- held offline by the
    # server, a room's history replayed on join (both carry <delay/>) -- or
    # while a sync runs: those still settle the negotiation,
    # but are not told.
    method NoteChatState {chatJid stanza {nick ""}} {
        foreach n [xsearch $stanza * -ns http://jabber.org/protocol/chatstates] {
            set state [dict get $n tag]
            if {$state in {active composing paused inactive gone}} {
                if {![IsRoomChatJid $chatJid]} { $self NoteStatesSeen $chatJid 1 }
                # XEP-0085 §5.5: <gone/> is no state of a room's occupant.
                if {$state eq "gone" && $nick ne "" && [IsRoomChatJid $chatJid]} return
                if {[llength [xsearch $stanza delay -ns urn:xmpp:delay]]
                        || [$self Syncing $chatJid]} return
                if {$nick ne ""} {
                    $client emit message <ChatState> -jid $chatJid -state $state -nick $nick
                } else {
                    $client emit message <ChatState> -jid $chatJid -state $state
                }
                return
            }
        }
        if {![IsRoomChatJid $chatJid] && [xsearch $stanza body -get body] ne ""} {
            $self NoteStatesSeen $chatJid 0
        }
    }

    # What a chat said of chat states, kept for the most recent
    # MaxChatStatesSeen chats (the one noted moves to the newest end): a
    # PM nick or a 1:1 JID each adds one, and anyone can mint those.
    typevariable MaxChatStatesSeen 1024
    method NoteStatesSeen {chatJid v} {
        dict unset ChatStatesSeen $chatJid
        dict set ChatStatesSeen $chatJid $v
        while {[dict size $ChatStatesSeen] > $MaxChatStatesSeen} {
            DropOldestKey ChatStatesSeen
        }
    }

    # XEP-0085 §5.1: whether $chatJid takes chat states -- 1 when it said
    # so (a state of its own, or the chatstates feature in a resource's
    # caps), 0 when it answered a message of ours without one, "" while
    # nothing is known. A room is 1: its occupants' clients each decide.
    method ChatStatesSupported {chatJid} {
        if {[IsRoomChatJid $chatJid]} { return 1 }
        if {[dict exists $ChatStatesSeen $chatJid]} { return [dict get $ChatStatesSeen $chatJid] }
        if {![IsMucChatJid $chatJid] && ![catch {$client caps peerHas [jid bare $chatJid] \
                {http://jabber.org/protocol/chatstates}} has] && $has} {
            return 1
        }
        return ""
    }

    # Whether a message with a body to $chatJid carries <active/> (XEP-0085
    # §5.1): while support is unknown or known, never once the peer showed
    # it has none, and never when the setting is off.
    method WantsActive {chatJid} {
        if {![$self ChatStatesEnabled]} { return 0 }
        return [expr {[$self ChatStatesSupported $chatJid] ne "0"}]
    }

    # send_chat_states setting; unset means on. Gates outgoing chat states.
    method ChatStatesEnabled {} {
        if {[catch {[$client cget -owner] setting get -key send_chat_states} v]} {
            return 1
        }
        return [expr {$v ne "0"}]
    }

    # chat_state -chat $chatJid -state composing|paused|active|inactive|gone
    # XEP-0085 out: a bodyless message with the state and a no-store hint,
    # so no archive keeps a keystroke. Nothing is stored here either. Silent
    # when the setting turns it off, to a room we are not in, and to a 1:1
    # peer (or a PM's occupant) not known to take them (§5.1: a standalone
    # notification only once the peer said it does; until then our
    # messages' <active/> asks). Like a receipt, it goes only to a party
    # that sees our presence (IfMarkerParty): typing says we are online and
    # at the chat. <gone/> is never sent to a room (§5.5). Each carries an
    # origin-id (XEP-0359), its id.
    tackymethod chat_state {args} {
        array set opts {-chat "" -state ""}
        array set opts $args
        if {$opts(-state) ni {active composing paused inactive gone}} {
            error "chat_state: unknown state \"$opts(-state)\""
        }
        if {![$self ChatStatesEnabled]} return
        if {$opts(-chat) eq ""} return
        # An MTProto secret chat types through its gateway (mtproto.tcl);
        # an OTR one sends no chat state at all.
        if {[$self PrivateChat $opts(-chat)] eq "mtproto"} {
            return [$client mtproto ChatState $opts(-chat) $opts(-state)]
        }
        if {[$self SecretChat $opts(-chat)]} return
        set state $opts(-state)
        if {[IsRoomChatJid $opts(-chat)]} {
            regsub {\?join$} $opts(-chat) {} roomJid
            if {$state eq "gone"} return
            if {[catch {$client muc is_joined -jid $roomJid} joined] || !$joined} return
            set rid [new_wire_id]
            $client write [j message -to $roomJid -type groupchat -id $rid {
                j $state -ns http://jabber.org/protocol/chatstates
                j no-store -ns urn:xmpp:hints
                j origin-id -ns urn:xmpp:sid:0 -id $rid
            }]
            return
        }
        if {[$self ChatStatesSupported $opts(-chat)] ne "1"} return
        $self IfMarkerParty $opts(-chat) [list $self WriteChatState $opts(-chat) $state]
    }

    # A 1:1 chat state, once IfMarkerParty let it go.
    method WriteChatState {to state} {
        set rid [new_wire_id]
        $client write [j message -to $to -type chat -id $rid {
            j $state -ns http://jabber.org/protocol/chatstates
            j no-store -ns urn:xmpp:hints
            j origin-id -ns urn:xmpp:sid:0 -id $rid
        }]
    }

    # send_chat_markers setting; unset means on. Gates all outgoing markers.
    method MarkersEnabled {} {
        if {[catch {[$client cget -owner] setting get -key send_chat_markers} v]} {
            return 1
        }
        return [expr {$v ne "0"}]
    }

    # Send a bodyless receipt/marker stanza referencing $refId, one element
    # per namespace in $nss (an XEP-0184 receipt and an XEP-0333 marker for
    # the same message go out as one stanza, as Conversations sends them).
    # Not stored here. A `displayed` carries the <store/> hint, asking the
    # archive to keep it (XEP-0333 §4, XEP-0334): it is how our other
    # devices and a later catch-up learn how far we read (Classify's marker
    # verdict, ApplyMarkerVerdict's own branch). A `received` does not: our
    # own receipt moves nothing on our other devices, the peer's online
    # devices have it live (carbons included), and a receipt kept in the
    # archive per message would be most of a catch-up's stanzas. A server
    # that archives receipts by its own policy (Prosody) still does.
    #
    # Sealed in a :2 envelope where SealedSignal says so ($chatJid the
    # chat; held while it cannot say yet, SendSignal), with the origin-id,
    # the XEP-0380 marker and the <store/> hint beside it, a `received`'s
    # too: the server cannot see what an envelope holds, and XEP-0420's
    # business rules have the sender of one add <store/> outside it
    # (interop#88 bug 4). Only servers that name SEALED_SIGNALS_FEATURE
    # ever get a sealed one.
    method SendMarker {toJid element nss refId {chatJid ""}} {
        set content [lmap ns $nss { j $element -ns $ns -id $refId }]
        set write [list WriteMarker $toJid $element $content [new_wire_id]]
        if {$chatJid eq ""} {
            $self {*}$write ""
            return
        }
        $self SendSignal $chatJid $content $write
    }

    # The marker stanza SendMarker built, sealed in $enc or, "", clear.
    method WriteMarker {toJid element content rid enc} {
        $client write [j message -to $toJid -type chat -id $rid {
            if {$enc ne ""} {
                j origin-id -ns urn:xmpp:sid:0 -id $rid
                j #as-is $enc
                j encryption -ns urn:xmpp:eme:0 -namespace [::xmpp::client::omemo::ns v2]
            } else {
                foreach n $content { j #as-is $n }
                j origin-id -ns urn:xmpp:sid:0 -id $rid
            }
            if {$element eq "displayed" || $enc ne ""} {
                j store -ns urn:xmpp:hints
            }
        }]
    }

    # Whether the other party of a chat can see our presence anyway, the one
    # party a receipt or a marker may go to (XEP-0184 §8, XEP-0333 §6): a
    # receipt says we are online and reading, which a contact without a
    # subscription to our presence must not learn from one. A roster
    # contact subscribed to us (`from` or `both`), a room occupant (a PM: it
    # sees our presence in the room), and ourselves.
    method SeesOurPresence {chatJid} {
        if {[IsMucChatJid $chatJid] || [$self IsSelfChat $chatJid]} { return 1 }
        if {[catch {$client roster subscription -jid [jid bare $chatJid]} sub]} { return 0 }
        return [expr {$sub in {from both}}]
    }

    # {*}$cmd when a receipt or a marker may go to the other party of
    # $chatJid: one that sees our presence (SeesOurPresence), at once, or,
    # a user of a gateway the account is
    # registered with (roster transportUser: the domain a roster item at
    # to or both, as XEP-0100 registration leaves it) whose domain says it
    # is one (a disco identity of category gateway, roster IfGateway: asked
    # once a session, the disco module's shared answer). Such a user stays
    # at none (tackygram pushes its Telegram contacts by XEP-0356 roster
    # privilege), so the chats read here would stay unread on Telegram,
    # where the gateway reads a chat on our <displayed/>; the gateway is
    # the user's own bridge, so a marker to it tells nobody new that we are
    # online. Anyone else gets nothing.
    method IfMarkerParty {chatJid cmd} {
        if {[$self SeesOurPresence $chatJid]} {
            {*}$cmd
            return
        }
        set bare [jid bare $chatJid]
        if {[catch {$client roster transportUser $bare} tu] || !$tu} return
        if {[catch {$client roster IfGateway [jid domain $bare] $cmd list} err]} {
            jlog debug "markers: [jid domain $bare] not asked whether it is a gateway: $err"
        }
    }

    # Reply with a `received` marker if a live 1:1 message asked for one
    # (XEP-0184 <request> / XEP-0333 <markable>). Read is GUI-driven. The
    # receipt goes to the full JID the message came from (XEP-0184 §5): the
    # device that asked is the one waiting.
    #
    # Not for a carbon (XEP-0280 §11, XEP-0184 §5): a received carbon is
    # the copy of what another of our devices got, and that device answers
    # it; a second receipt would say this one had it too. Nor to a party
    # that cannot see our presence and is no gateway's user (IfMarkerParty).
    method AutoReceipt {chatJid stanza} {
        if {![$self MarkersEnabled]} return
        if {![catch {$client IsCarbon} carbon] && $carbon ne ""} return
        set refId [xsearch $stanza -get @id]
        if {$refId eq ""} return
        set to [xsearch $stanza -get @from]
        if {$to eq "" || ![jid valid $to]} { set to $chatJid }
        set nss {}
        if {[llength [xsearch $stanza request -ns urn:xmpp:receipts]] > 0} {
            lappend nss urn:xmpp:receipts
        }
        if {[llength [xsearch $stanza markable -ns urn:xmpp:chat-markers:0]] > 0} {
            lappend nss urn:xmpp:chat-markers:0
        }
        if {[llength $nss]} {
            $self IfMarkerParty $chatJid [list $self SendMarker $to received $nss $refId $chatJid]
        }
    }

    # A bodyless XEP-0184 receipt / XEP-0333 chat marker from the peer
    # advances outgoing messages' remote_status (delivered/read), one
    # <Status> per row that moved. Returns 1 if the stanza was a marker
    # (consumed here), else 0 so OnMessage falls through to ingestLive.
    # A 'displayed' outranks a co-present 'received', and covers every
    # message up to its target rather than just the one it names.
    method HandleMarker {chatJid stanza} {
        set targetId [xsearch $stanza displayed \
            -ns urn:xmpp:chat-markers:0 -get @id]
        if {$targetId ne ""} {
            set tier read
        } else {
            set tier ""
            foreach ns {urn:xmpp:receipts urn:xmpp:chat-markers:0} {
                set targetId [xsearch $stanza received -ns $ns -get @id]
                if {$targetId ne ""} {
                    set tier delivered
                    break
                }
            }
        }
        if {$tier eq ""} { return 0 }
        foreach row [$messagestore markRemoteStatus $chatJid $targetId $tier] {
            $client emit message <Status> -jid $chatJid \
                -timestamp [dict get $row timestamp] {*}[StatusMoved $row]
        }
        if {$tier eq "read"} {
            set at [$self TrustedStamp $chatJid $stanza]
            $self PeerRead $chatJid $targetId [expr {$at eq "" ? [tacky::clock microseconds] : $at}] 0
        }
        return 1
    }

    # A 1:1 chat's peer is
    # its one reader, as a room's occupants are theirs: a `displayed`
    # marker of theirs naming our message $targetId moves their read point
    # (chat_reader, reader jid:<the chat's bare JID>) to it, with $readAt
    # the marker's own time (its trusted XEP-0203 stamp or the archive's,
    # else its arrival), and tells it as <Readers> (held for a sync's end
    # with $hold). Forward only (messagestore noteReader). A room's private
    # chat keeps none: its one reader is the row's remote_status.
    method PeerRead {chatJid targetId readAt hold} {
        if {[IsRoomChatJid $chatJid] || [catch {jid resource $chatJid} res] || $res ne ""} return
        set ts [$messagestore ownTargetTs $chatJid $targetId]
        if {$ts eq ""} return
        set moved [$messagestore noteReader $chatJid jid:$chatJid "" $chatJid $ts $readAt]
        if {$moved eq ""} return
        set moved [$self PeerReaderRow $chatJid $moved]
        if {$hold} {
            dict set SyncReaders $chatJid [dict get $moved reader] $moved
        } else {
            $self EmitReader $chatJid $moved
        }
    }

    # A 1:1 reader's row as told: its nick the name the roster gives the
    # peer, else the JID's localpart, else the JID; real_jid the peer's
    # bare JID.
    method PeerReaderRow {chatJid row} {
        set name ""
        catch {set name [$client roster nameOf $chatJid]}
        if {$name eq ""} { catch {set name [jid username $chatJid]} }
        if {$name eq ""} { set name $chatJid }
        dict merge $row [dict create nick $name real_jid $chatJid]
    }

    # The XEP-0184 receipt or XEP-0333 marker a bodyless stanza carries, as a
    # `marker` verdict {tier read|delivered target_id own}, or "". In a room
    # only a `displayed` counts, one occupant's (RoomMarker).
    method ParseMarker {chatJid msgNode ts} {
        if {[xsearch $msgNode body -get body] ne ""} { return "" }
        if {[IsRoomChatJid $chatJid]} { return [$self RoomMarker $chatJid $msgNode $ts] }
        set targetId [xsearch $msgNode displayed -ns urn:xmpp:chat-markers:0 -get @id]
        set tier read
        if {$targetId eq ""} {
            set tier delivered
            foreach ns {urn:xmpp:receipts urn:xmpp:chat-markers:0} {
                set targetId [xsearch $msgNode received -ns $ns -get @id]
                if {$targetId ne ""} break
            }
        }
        if {$targetId eq ""} { return "" }
        set from [xsearch $msgNode -get @from]
        set own [expr {$from ne "" && [jid valid $from]
            && [jid norm [jid bare $from]] eq [jid norm [jid bare [$client cget -jid]]]}]
        dict create verdict marker timestamp $ts tier $tier target_id $targetId own $own
    }

    # An occupant's XEP-0333 `displayed` marker in a room, as a `marker`
    # verdict with `room 1`: the room's stanza-id it names (XEP-0333 §5:
    # in a groupchat the id is the one the room gave, XEP-0359) and who
    # sent it, as the reader key chat_reader keeps (messagestore
    # noteReader): the XEP-0421 occupant id where the room vouches for it,
    # else the real JID the room shows for the nick, else -- live only, as
    # a nick in history may have been someone else's -- the nick. A
    # receipt (a groupchat has none, XEP-0184 §5.3), the room's own
    # message (no nick) and one that names no one are "".
    method RoomMarker {chatJid msgNode ts} {
        set targetId [xsearch $msgNode displayed -ns urn:xmpp:chat-markers:0 -get @id]
        if {$targetId eq ""} { return "" }
        set from [xsearch $msgNode -get @from]
        if {![jid valid $from]} { return "" }
        set nick [jid resource $from]
        if {$nick eq ""} { return "" }
        set sender [$self resolveSender $chatJid $msgNode]
        set own [dict get $sender is_own]
        set realJid ""
        set reader ""
        if {!$own} {
            set roomJid [jid norm [jid bare $from]]
            set live [expr {![dict getdef $msgNode archived 0]
                && ![llength [xsearch $msgNode delay -ns urn:xmpp:delay]]}]
            set occ [$self OccupantIdOf $msgNode]
            if {$live && ![catch {$client muc occupant -jid $roomJid -nick $nick} o] && $o ne ""} {
                set real [dict getdef $o jid ""]
                if {$real ne "" && [jid valid $real]
                        && ($occ eq "" || [dict getdef $o occupant_id ""] eq $occ)} {
                    set realJid [jid norm [jid bare $real]]
                }
            }
            if {$occ ne ""} {
                set reader occ:$occ
            } elseif {$realJid ne ""} {
                set reader jid:$realJid
            } elseif {$live} {
                set reader nick:$nick
            } else {
                return ""
            }
        }
        dict create verdict marker timestamp $ts tier read target_id $targetId own $own \
            room 1 reader $reader nick $nick real_jid $realJid
    }

    # A room marker verdict (RoomMarker) applied: the reader's read point
    # moved forward (`<Readers>`), and every send of ours up to the message
    # it names read (`<Status>`), the first reader enough. Ours -- another
    # device of ours in the room -- moves nothing here: our read point in a
    # room is XEP-0490's. A target we do not hold is a message before our
    # history: nothing.
    method ApplyRoomMarker {chatJid r hold} {
        if {[dict get $r own]} return
        set targetId [dict get $r target_id]
        set ts [$messagestore serverIdTs $chatJid $targetId]
        if {$ts eq ""} {
            set row [$messagestore rowByOwnId $chatJid $targetId]
            if {$row ne ""} { set ts [dict get $row timestamp] }
        }
        # A room keeping no archive stamps no stanza-id: its markers name
        # the id the message's sender gave it.
        if {$ts eq ""} { set ts [$messagestore unstampedIdTs $chatJid $targetId] }
        if {$ts eq ""} return
        # When they read: the marker's own time (Classify's stamp: the
        # archive's or XEP-0203's, else its arrival).
        set moved [$messagestore noteReader $chatJid [dict get $r reader] \
            [dict get $r nick] [dict get $r real_jid] $ts [dict getdef $r timestamp 0]]
        if {$moved eq ""} return
        if {$hold} {
            dict set SyncReaders $chatJid [dict get $moved reader] $moved
        } else {
            $self EmitReader $chatJid $moved
        }
        foreach row [$messagestore markReadUpTo $chatJid $ts] {
            if {$hold} {
                set t [dict get $row timestamp]
                set was [expr {[dict exists $SyncStatus $chatJid $t]
                    ? [dict get $SyncStatus $chatJid $t] : {}}]
                dict set SyncStatus $chatJid $t [dict merge $was {-remote_status read}]
                continue
            }
            $client emit message <Status> -jid $chatJid \
                -timestamp [dict get $row timestamp] -remote_status read
        }
    }

    # The <Status> arguments of a row markRemoteStatus moved: its new
    # remote_status, and a failure it cleared.
    proc StatusMoved {row} {
        set out [list -remote_status [dict get $row remote_status]]
        if {[dict getdef $row cleared 0]} {
            lappend out -server_status "" -fail_reason ""
        }
        return $out
    }

    method EmitReader {chatJid row} {
        $client emit message <Readers> -jid $chatJid -reader [dict get $row reader] \
            -nick [dict get $row nick] -real_jid [dict get $row real_jid] \
            -timestamp [dict get $row timestamp] -read_at [dict getdef $row read_at 0]
    }

    # A marker verdict applied as its live copy would have been: the peer's
    # moves our rows' remote_status (HandleMarker), ours -- another device's
    # displayed -- our read point (HandleOwnMarker). Our own receipt says
    # only that a device of ours had the peer's message, which moves nothing.
    #
    # From an archive page while a sync runs ($archive), the store moves at
    # once and the events wait for the sync to settle (FlushSyncMarkers).
    method ApplyMarkerVerdict {chatJid r {archive 0}} {
        set hold [expr {$archive && [$self Syncing $chatJid]}]
        if {[dict getdef $r room 0]} { return [$self ApplyRoomMarker $chatJid $r $hold] }
        set targetId [dict get $r target_id]
        if {[dict get $r own]} {
            if {[dict get $r tier] ne "read"} return
            set ts [$messagestore resolveTargetTs $chatJid $targetId]
            if {$ts eq ""} return
            if {!$hold} {
                $self AdvanceOwnRead $chatJid $ts
            } elseif {[$messagestore markOwnRead $chatJid $ts]} {
                dict set SyncOwnRead $chatJid $ts
            }
            return
        }
        foreach row [$messagestore markRemoteStatus $chatJid $targetId [dict get $r tier]] {
            if {$hold} {
                set ts [dict get $row timestamp]
                set was [expr {[dict exists $SyncStatus $chatJid $ts]
                    ? [dict get $SyncStatus $chatJid $ts] : {}}]
                dict set SyncStatus $chatJid $ts [dict merge $was [StatusMoved $row]]
                continue
            }
            $client emit message <Status> -jid $chatJid \
                -timestamp [dict get $row timestamp] {*}[StatusMoved $row]
        }
        if {[dict get $r tier] eq "read"} {
            $self PeerRead $chatJid $targetId [dict getdef $r timestamp 0] $hold
        }
    }

    # A `displayed` marker from our own bare jid is another of our devices
    # reporting how far it has read, so it moves our watermark rather than
    # the peer's remote_status. Returns 1 if the stanza was such a marker
    # (consumed here), else 0 so OnMessage falls through to ingestLive.
    # An unresolvable target id is a message we don't have: no-op.
    method HandleOwnMarker {chatJid stanza} {
        set targetId [xsearch $stanza displayed \
            -ns urn:xmpp:chat-markers:0 -get @id]
        if {$targetId eq ""} { return 0 }
        set ts [$messagestore resolveTargetTs $chatJid $targetId]
        if {$ts ne ""} { $self AdvanceOwnRead $chatJid $ts }
        # When that device read, by the stamp the server put on a copy it
        # held (TrustedStamp), so a replayed old marker starts no grace.
        $client bus publish message:<Elsewhere> -jid $chatJid \
            -at [$self TrustedStamp $chatJid $stanza]
        return 1
    }

    # Live-stanza entry point. Called from OnMessage (1:1 DMs) and from the
    # MUC module (groupchat with room@muc?join, PMs with room@muc/nick).
    # Builds the {serverId ownId originId} triple off the stanza (live
    # messages carry their own stanza-id; an own echo's @id is passed
    # explicitly via isOwn, or $ownId when the caller knows it otherwise)
    # then funnels into the shared Classify core.
    method ingestLive {chatJid stanza {isOwn 0} {ownId ""}} {
        # XEP-0085: a peer's or an occupant's state, beside a body or alone;
        # ours (an echo, a carbon) says nothing we do not know.
        if {!$isOwn} {
            set nick [if {[IsRoomChatJid $chatJid]} {jid resource [xsearch $stanza -get @from]}]
            $self NoteChatState $chatJid $stanza $nick
        }
        # The session is alive this moment (the next offline floor).
        $self NoteActivity
        # XEP-0439: a press of a button of ours, no message of the chat.
        if {!$isOwn && ![IsRoomChatJid $chatJid]
                && [xsearch $stanza -get @type] in {chat normal ""}
                && [xsearch $stanza body] eq ""} {
            set sel [lindex [xsearch $stanza action-selected -ns urn:xmpp:tmp:quick-response] 0]
            if {$sel ne ""} {
                $self ActionSelected $chatJid $stanza $sel
                return
            }
        }
        # Asked before LiveStamp, which may close the window it reads.
        set trusted [$self TrustedStamp $chatJid $stanza]
        set ts [$self LiveStamp $chatJid $stanza]
        # A trusted stamp is the server's word on when (moved onto our
        # clock, LiveStamp's header "One clock"); anything else is our
        # arrival time (messagestore's PatchWins compares a correction's or
        # reaction's time on one clock).
        if {$trusted ne ""} {
            set tsClock server
            $messagestore noteArchiveTs $chatJid $ts
        } else {
            set tsClock local
        }
        set idArgs {}
        if {$isOwn} {
            if {$ownId eq ""} { set ownId [xsearch $stanza -get @id] }
            set idArgs [list -own_id $ownId]
        }
        set ids [$self ExtractEnvelopeIds $stanza $chatJid {*}$idArgs]
        # Ours with no id (a carbon of another client of the account that
        # sends none): ours all the same, by its origin-id or its archive id
        # as the archive's copy is (ExtractEnvelopeIds), else by an id minted
        # here, so it is never filed as come to us -- an incoming row of our
        # own words, and a notification for what we just sent elsewhere.
        if {$isOwn && [lindex $ids 1] eq ""} {
            set own [lindex $ids 2]
            if {$own eq "" && [lindex $ids 0] ne ""} { set own archive:[lindex $ids 0] }
            if {$own eq ""} { set own own:[new_wire_id] }
            lset ids 1 $own
        }
        # Realtime data of a WebXDC app and a meeting invitation are told
        # only as they arrive, never from a stanza the server held (any
        # <delay/>).
        set held [llength [xsearch $stanza delay -ns urn:xmpp:delay]]
        set LiveUndelayed [expr {!$held}]
        set verdict [$self Classify $chatJid $stanza $ts $ids $tsClock]
        set LiveUndelayed 0
        # History a room replays on join, or what the server kept while we
        # were away, is not news: no call invite rings for it. Only a stamp
        # TrustedStamp believes says so; a <delay/> is the sender's to
        # write, and any sender's would otherwise silence its own ring.
        dict set verdict delayed [expr {$trusted ne ""}]
        $self DispatchLive $chatJid $verdict
        # A message the server held for us (its offline store: a <delay/>
        # from our domain, whatever stamp it carries) is from the past:
        # what the archive took in after it, sent while another of our
        # devices was online, is unknown until a catch-up or a page reaches
        # past it. A hole above it says so; the next stored row bounds it.
        # A <delay/> anyone else wrote -- a sender's own, our other
        # device's from our bare JID -- says nothing of the archive: the
        # message came live, and a hole above a row it backdated cut every
        # row below off the chat's newest page.
        if {[dict get $verdict verdict] eq "new" && $held
                && ![IsRoomChatJid $chatJid] && [$self ServerHeld $stanza]} {
            set sid [dict getdef [dict get $verdict msg] server_id ""]
            if {$sid ne ""} {
                set at [$messagestore serverIdTs $chatJid $sid]
                # Moved down to just above it when the gap already holds
                # one (an `older` hole a capped walk left below the row
                # above): a sweep judges a hole by its own stamp, and one
                # from a floor between the two would take the only mark
                # of what lies just above this row.
                if {$at ne ""} {
                    $messagestore hole remove $chatJid newer $at
                    $messagestore hole add $chatJid newer $at
                }
            }
        }
    }

    # Whether a <delay/> on the stanza is our server's (from our domain):
    # the mark of its offline store (XEP-0160) on what it held for us.
    method ServerHeld {stanza} {
        set myJid [$client cget -jid]
        if {$myJid eq ""} { return 0 }
        set domain [string tolower [jid domain $myJid]]
        foreach by [xsearch $stanza delay -ns urn:xmpp:delay -gather @from] {
            if {[jid valid $by] && [string tolower $by] eq $domain} { return 1 }
        }
        return 0
    }

    # MUC/Sub (ejabberd, urn:xmpp:mucsub:0): a message of a room we are
    # subscribed to, unwrapped by the mucsub module from the room's event
    # (https://docs.ejabberd.im/developer/xmpp-clients-bots/extensions/muc-sub/).
    # $stanza is the room's <message type='groupchat' from='room/nick'/>.
    # It is the room's message as a joined room's live one is: the same
    # chat (room?join), the same row, the same events, the same patches,
    # decrypted the same way, deduplicated on the room's stanza-id against
    # the live copy and both archives' -- only our presence in the room is
    # missing, so what is ours is told by our send's origin-id (SubscribedOwnId).
    # A room we are joined to meanwhile sends its live traffic, and a copy
    # that still comes this way goes the live way.
    method OnSubscribedRoomMessage {room stanza {released 0}} {
        if {[catch {jid norm [jid bare $room]} room]} return
        set from [xsearch $stanza -get @from]
        if {![jid valid $from] || [jid norm [jid bare $from]] ne $room} {
            jlog debug "mucsub message of $room from \"$from\" dropped"
            return
        }
        if {[xsearch $stanza -get @type] ne "groupchat"} return
        set nick [jid resource $from]
        if {[catch {$client muc is_joined -jid $room} joined] == 0 && $joined} {
            $client muc OnGroupchatMessage $room $nick $stanza
            return
        }
        # A subject-only message is the subject node's news.
        if {[llength [xsearch $stanza subject]] > 0 && [xsearch $stanza body -get body] eq ""} {
            $client muc OnSubscribedSubject $room $stanza
            return
        }
        # What the room vouches for (occupant ids, stanza-ids) is asked of
        # it once, as a join asks it.
        catch {$client muc SubRoom $room}
        # And what it says is waited for: before it the room vouches for no
        # occupant id, and a message read then keeps none for good.
        if {!$released && ![catch {$client muc HoldForSubRoomInfo $room \
                [mymethod OnSubscribedRoomMessage $room $stanza 1]} held] && $held} {
            return
        }
        set stanza [$client omemo decryptRoomMessage $room $stanza]
        if {$stanza eq ""} return
        set ownId [$self SubscribedOwnId $room $stanza]
        $self ingestLive ${room}?join $stanza [expr {$ownId ne ""}] $ownId
    }

    # The own id of a subscribed room's message when it is ours, else "".
    # Ours is what carries the origin-id of a send of ours in the room's
    # chat still pending (the service's echo of it: muc.tcl learns our
    # occupant id off the one that confirms the send; an origin-id is any
    # occupant's to copy, so a confirmed send's is no proof), what carries
    # our occupant id where the room vouches for them, or, in a room that
    # stamps none, what comes from the nick we subscribed with, which the
    # service holds for us as a joined room does an occupant's.
    method SubscribedOwnId {room stanza} {
        set chatJid ${room}?join
        set originId [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
        if {$originId ne ""} {
            set row [$messagestore rowByOwnId $chatJid $originId]
            if {$row ne "" && [dict get $row server_status] eq "pending"} {
                catch {$client muc NoteSubscribedOccupantId $room [$self OccupantIdOf $stanza]}
                return $originId
            }
        }
        set id [xsearch $stanza -get @id]
        if {$id eq ""} { set id $originId }
        set occ [$self OccupantIdOf $stanza]
        if {$occ ne ""} {
            set myOcc [$self MyOccupantIdFor $room]
            return [if {$myOcc ne "" && $occ eq $myOcc} {string cat $id} else {string cat ""}]
        }
        set myNick [$self MyNickFor $room]
        if {$myNick ne "" && [jid resource [xsearch $stanza -get @from]] eq $myNick} {
            return $id
        }
        return ""
    }

    # The row time of a live stanza: its XEP-0203 <delay/> only when the
    # party that can vouch for it wrote the stamp *and* the stanza came the
    # way that party's stamps come -- and never later than now. A <delay
    # from=.../> is the sender's to write and nothing authenticates it, so
    # the name alone vouches for nothing: a 1:1 peer writing our server's
    # domain would otherwise backdate its message to 1970 and bury it, or
    # pin it as the chat's last with 2099 and, once read, move read_ts past
    # every later message. So:
    #   our server's domain  only inside the offline window (OfflineWindow):
    #                        the flush of XEP-0160 offline storage right
    #                        after a fresh session's initial presence; and
    #                        never earlier than our previous session's last
    #                        activity (OfflineFloorUs, less ResumeSkewUs),
    #                        as nothing older was stored for us: the window
    #                        alone would let a peer bury its message under
    #                        the whole history while it lasts after every
    #                        connect
    #   our server's domain  only inside the resume window (ResumeWindow):
    #   or our own account   the XEP-0198 queue a resumed stream resends,
    #                        which Prosody stamps with our bare JID and
    #                        ejabberd with our domain; and never earlier
    #                        than the resumed session began, nor than the
    #                        drop the resume ends (ResumeFloorUs), each less
    #                        ResumeSkewUs, as nothing older was queued for it
    #                        In both windows, never earlier than
    #                        the previous stream was last heard alive less a
    #                        minute (HeardFloorUs, on the server's clock), as
    #                        what the server held for us came after it: a
    #                        peer could otherwise still backdate its message
    #                        to anywhere after the floors above
    #   the room             only for a room's own groupchat during its join
    #                        history (JoinHistory), between our self-presence
    #                        and the subject that ends the history (XEP-0045
    #                        §7.2.15); never for a PM
    #   our own account      only on a stanza from our own account
    # The archive's stamp is the other trusted one, and MAM reads it off the
    # <forwarded/> the archive wrote (ParseResultNode), not here. Anything
    # else is the arrival time. A stamp we cannot parse is no stamp either:
    # the store does arithmetic on what it gets, so it gets now rather than
    # ParseTimestamp's "".
    #
    # One clock. A row's time is on this device's clock, whichever way the
    # row came: a message that came live is stamped as it arrives, our own
    # as it is sent (the stamp doubles as the row's id), and a stamp our
    # server or the archive wrote -- the server's clock -- is moved onto
    # ours by the offset XEP-0202 measured (ServerOffset, server less
    # device; FromServerClock, trusted_stamp's server_offset_us) where it
    # becomes a row time or an age. Taken as written, a trusted stamp from
    # a server two minutes off the phone's clock would file a sticker that
    # arrived while the app was away under the messages that arrived live
    # before it, and a propose the server held ten seconds would read as
    # 130 seconds old and be missed without ringing (calls.tcl TrustedAge).
    # The device's clock is the domain, not the server's, because our own
    # sends are stamped by it and could not be moved (the stamp is their
    # id), and because it is the clock the person reads the times against.
    # With no offset ever learnt (the first session, a server without
    # urn:xmpp:time) a stamp is taken as written. Rows already stored are
    # not moved.
    #
    # A 1:1 message that carries no trusted stamp -- none at all, the
    # peer's own, or a server-looking one refused by a floor -- is live,
    # and ends the offline and resume windows (LiveStamp). That is already
    # "any 1:1 message from a non-server party", stamped or not: the test
    # is the absence of a stamp the server wrote, not of a <delay/>. A
    # stamp the server did write keeps the window open, and must: the
    # flush is made of those.
    method LiveStamp {chatJid stanza} {
        set now [tacky::clock microseconds]
        set myJid [$client cget -jid]
        if {$myJid eq ""} { return $now }
        set stamp [$self TrustedStamp $chatJid $stanza]
        # A message the history or the flush did not stamp is live, so what
        # it bracketed is over: the room's history has ended, and the server
        # has handed over what it stored while we were away.
        if {$stamp eq ""} {
            set rawFrom [xsearch $stanza -get @from]
            set fromBare [if {[jid valid $rawFrom]} {jid norm [jid bare $rawFrom]}]
            if {[string match {*\?join} $chatJid]} {
                dict unset JoinHistory [jid norm [jid bare [regsub {\?join$} $chatJid {}]]]
            } elseif {$fromBare ne [jid norm [jid bare $myJid]]
                    && ([catch {$client replaying} replayed] || !$replayed)} {
                # A row the call tier kept is no live message.
                $self CloseOfflineWindow
            }
            return $now
        }
        return $stamp
    }

    # LiveStamp's trusted <delay/> alone, in microseconds and never later
    # than now, or "" when the stanza has none; it changes nothing, so a
    # module that reads a stanza before this one does (tacky_omemo, for the
    # time a device was last heard from) asks the same question. The rule is
    # trusted_stamp's, over this module's windows (StampWindow).
    method TrustedStamp {chatJid stanza} {
        set myJid [$client cget -jid]
        if {$myJid eq ""} { return "" }
        return [trusted_stamp $stanza [jid bare $myJid] [$self StampWindow $chatJid]]
    }

    # The windows LiveStamp's rule reads, as trusted_stamp takes them, for a
    # stanza filed under $chatJid.
    method StampWindow {chatJid} {
        dict create chat $chatJid \
            offline $OfflineWindow offline_floor_us $OfflineFloorUs \
            resume $ResumeWindow session_start_us $SessionStartUs \
            resume_floor_us $ResumeFloorUs heard_floor_us $HeardFloorUs \
            join [dict keys $JoinHistory] server_offset_us [$self ServerOffset]
    }

    # The rule of LiveStamp's header as a proc of the stanza, our own bare
    # JID and the windows open, so a module with no message module beside it
    # asks it too: the call tier's calls (calls.tcl, "The call tier"), which
    # keeps windows of its own over the same rule, and judges a propose that
    # waited in offline storage longer than a ring by the stamp this module
    # would believe. WINDOW is a dict, every key optional:
    #   chat              the chat the stanza is filed under, the sender's
    #                     bare JID when absent or "" (room?join for a room's)
    #   offline           1 while the offline window is open, with
    #   offline_floor_us  the previous session's last activity ("" none)
    #   resume            1 while the resume window is open, with
    #   session_start_us  when the resumed session began, and
    #   resume_floor_us   the drop the resume ends ("" for either: none)
    #   heard_floor_us    the moment, on our clock, no believed stamp of
    #                     either window may precede once moved onto our
    #                     clock (the previous stream last heard, less the
    #                     margin; "" none)
    #   join              the rooms whose join history is still arriving
    #   server_offset_us  our server's clock less ours (XEP-0202), "" when
    #                     never learnt: a stamp believed is moved onto our
    #                     clock by it before the floors weigh it and before
    #                     it is answered (LiveStamp's header, "One clock")
    # An empty one believes only our own account's stamp on its own stanza.
    proc trusted_stamp {stanza ownBare {window {}}} {
        set now [tacky::clock microseconds]
        if {$ownBare eq ""} { return "" }
        set w [dict merge {chat "" offline 0 offline_floor_us "" resume 0
            session_start_us "" resume_floor_us "" heard_floor_us "" join {} server_offset_us ""} $window]
        set skew $::tacky_message::ResumeSkewUs
        set off [dict get $w server_offset_us]
        if {![string is wide -strict $off]} { set off 0 }
        set myBare [jid norm [jid bare $ownBare]]
        set domain [string tolower [jid domain $ownBare]]
        set rawFrom [xsearch $stanza -get @from]
        set fromBare [if {[jid valid $rawFrom]} {jid norm [jid bare $rawFrom]}]
        set chatJid [dict get $w chat]
        if {$chatJid eq ""} { set chatJid $fromBare }
        set offline [string is true -strict [dict get $w offline]]
        set offlineFloor [dict get $w offline_floor_us]
        set sessionStart [dict get $w session_start_us]
        set resumeFloor [dict get $w resume_floor_us]
        set heardFloor [dict get $w heard_floor_us]
        set trusted {}
        if {[string match {*\?join} $chatJid]} {
            # Only the MUC module hands in a room chat (?join).
            set room [jid norm [jid bare [regsub {\?join$} $chatJid {}]]]
            if {$room in [dict get $w join]} { lappend trusted $room }
        } else {
            if {$offline} { lappend trusted $domain }
            if {$fromBare eq $myBare} { lappend trusted $myBare }
        }
        # The resumed queue's stamps, from our domain or our bare JID on
        # anyone's stanza, only while the window lasts.
        set resumed {}
        if {[string is true -strict [dict get $w resume]]
                && ![string match {*\?join} $chatJid]} {
            set resumed [list $domain $myBare]
        }
        foreach d [xsearch $stanza delay -ns urn:xmpp:delay] {
            set by [xsearch $d -get @from]
            if {$by eq "" || ![jid valid $by]} continue
            set by [jid norm [jid bare $by]]
            set ts [ParseTimestamp [xsearch $d -get @stamp]]
            # One before 1970 is none the store can keep (it would file the
            # row at the epoch), so it is no stamp, as an unreadable one.
            if {$ts eq "" || $ts < 0} continue
            # The stamp is on the server's clock; the floors, the row times
            # and the ages are on ours.
            set ts [expr {$ts - $off}]
            if {$by ni $trusted} {
                if {$by ni $resumed} continue
                if {$sessionStart ne "" && $ts < $sessionStart - $skew} continue
                if {$resumeFloor ne "" && $ts < $resumeFloor - $skew} continue
                if {$heardFloor ne "" && $ts < $heardFloor} continue
            } elseif {$by eq $domain && $offline
                      && (($offlineFloor ne "" && $ts < $offlineFloor - $skew)
                          || ($heardFloor ne "" && $ts < $heardFloor))} {
                # Before the previous session's last activity, or before
                # its stream was last heard: not the flush's, so a peer's.
                # The next <delay/> may still be.
                continue
            }
            return [expr {min($ts, $now)}]
        }
        return ""
    }

    # The offline window (LiveStamp): opened by a fresh session's <Ready>,
    # closed by the first live 1:1 message that carries no server stamp, by
    # OfflineWindowMs with nothing coming in (or OfflineWindowCapMs in
    # all), or by a drop. A resumed stream has none (the server kept the
    # session, and nothing was stored offline for it) but opens the resume
    # window instead (kind resume), which ends the same ways.
    method OpenOfflineWindow {{kind offline}} {
        $self CloseOfflineWindow
        if {$kind eq "resume"} {
            set ResumeWindow 1
        } else {
            set OfflineWindow 1
        }
        set WindowOpenMs [tacky::clock milliseconds]
        set LastInboundMs $WindowOpenMs
        set OfflineTimer [tacky::clock after $OfflineWindowMs [mymethod OfflineWindowTick]]
    }

    method NoteInbound {args} {
        set LastInboundMs [tacky::clock milliseconds]
    }

    # A presence in: the window's clock (NoteInbound), and our own initial
    # presence reflected by the server, from which on the session is
    # available and everything sent to it comes live (AskGap).
    method OnPresenceIn {stanza args} {
        $self NoteInbound
        if {$PresenceSeen} return
        if {[xsearch $stanza -get @type] ne ""} return
        if {[catch {expr {[jid norm [xsearch $stanza -get @from]] eq [jid norm [$client cget -jid]]}} own]
                || !$own} return
        $self GapPresenceSeen
    }

    method GapReset {} {
        set PresenceSeen 1
        set GapHeld ""
        if {$GapTimer ne ""} {
            tacky::clock after cancel $GapTimer
            set GapTimer ""
        }
    }

    method GapPresenceSeen {} {
        set PresenceSeen 1
        if {$GapTimer ne ""} {
            tacky::clock after cancel $GapTimer
            set GapTimer ""
        }
        if {$GapHeld ne ""} { $self AskGap }
    }

    # Whether the settle of the account run waits for the gap query
    # (GapHeld): the run's newest page was asked before the server had our
    # presence. It is asked once the presence is back (GapPresenceSeen), or
    # after GapWaitMs without it (a server that does not reflect it), and
    # its rows are filed as a walk's page, inside the same bracket: one
    # <CatchupDone> per chat counts them with the run's.
    method HoldForGap {acc complete reason} {
        if {!$GapCheck || $TopAskedSeen || $reason ne "" || ![dict exists $acc run]
                || ![$self CatchupCurrent "" [dict get $acc run]]
                || [dict getdef $acc noArchive 0]} { return 0 }
        set GapHeld [list $acc $complete $reason]
        set GapPages 0
        if {$PresenceSeen} {
            $self AskGap
        } elseif {$GapTimer eq ""} {
            set GapTimer [tacky::clock after $GapWaitMs [mymethod GapPresenceSeen]]
        }
        return 1
    }

    # The newest archive id a page of the run brought, for the gap query:
    # a forward page's last, or the last of a newest page (no `before`).
    method NoteGapAfter {acc mamResult} {
        set last [dict getdef $mamResult last ""]
        if {$last eq ""} return
        if {[$self CatchupMode $acc] eq "forward" || [dict getdef $acc before ""] eq ""} {
            set GapAfter $last
        }
    }

    # The gap query: the account archive after the newest id the run saw
    # (else the run's own cursor or start bound), forward to its end. What
    # the run stored already, and what came live since, are duplicates.
    method AskGap {} {
        lassign $GapHeld acc complete reason
        set after $GapAfter
        if {$after eq ""} { set after [dict getdef $acc after ""] }
        if {$after eq ""} { set after [dict getdef $acc anchorSid ""] }
        set q [list -max $ForwardPageMax]
        if {$after ne ""} {
            lappend q -after $after
        } else {
            set start [dict getdef $acc start ""]
            if {$start eq ""} { set start [$self PeekStart $acc] }
            if {$start eq ""} {
                # Nothing to ask from: the run had no cursor at all.
                set GapHeld ""
                set TopAskedSeen 1
                $self SettleCatchup $acc $complete $reason
                return
            }
            lappend q -start $start
        }
        set TopAskedSeen 1
        $client mam query {*}$q -command [mymethod OnGap [dict get $acc run] $after]
    }

    method OnGap {run after mamResult} {
        if {![$self CatchupCurrent "" $run] || $GapHeld eq ""} return
        lassign $GapHeld acc complete reason
        if {[dict exists $mamResult error]} {
            # What the gap holds is unknown: a forward run is settled as
            # one that stopped short (a `newer` hole above its top, the
            # frontier kept), so the next connect walks it.
            jlog warn "catch-up: the gap query after '$after' failed; settling short"
            set GapHeld ""
            if {[$self CatchupMode $acc] eq "forward"} { set complete 0 }
            $self SettleCatchup $acc $complete $reason
            return
        }
        $self ArchivedCalls $mamResult
        $messagestore transaction {
            lassign [$self CatchupPage $mamResult "" "" 0 ""] pageCounts - - pageTop
        }
        # The page's counts and top join the run's; not its floor or its
        # oldest rows, which speak for the run's own span (RetryPending,
        # the floor holes).
        set counts [dict get $acc counts]
        dict for {jid n} $pageCounts { dict incr counts $jid $n }
        dict set acc counts $counts
        set top [dict getdef $acc top ""]
        if {$pageTop ne "" && ($top eq "" || $pageTop > $top)} { dict set acc top $pageTop }
        set RunCounts $counts
        set last [dict getdef $mamResult last ""]
        incr GapPages
        if {![dict get $mamResult complete] && $last ne "" && $last ne $after
                && $GapPages < $MaxForwardPages} {
            set GapAfter $last
            set GapHeld [list $acc $complete $reason]
            $self AskGap
            return
        }
        set GapHeld ""
        $self SettleCatchup $acc $complete $reason
    }

    # The window's timer: it ends the window once the stream has been quiet
    # for OfflineWindowMs, or once it has lasted OfflineWindowCapMs, and
    # otherwise looks again when the quiet would be long enough. A timer
    # event is served between the deliverer's batches (client.tcl), so a
    # replay still being worked through has just moved LastInboundMs.
    method OfflineWindowTick {} {
        if {$OfflineTimer ne ""} { tacky::clock after cancel $OfflineTimer }
        set OfflineTimer ""
        set now [tacky::clock milliseconds]
        set quiet [expr {$now - $LastInboundMs}]
        if {$quiet >= $OfflineWindowMs || $now - $WindowOpenMs >= $OfflineWindowCapMs} {
            $self CloseOfflineWindow
            return
        }
        set wait [expr {min($OfflineWindowMs - $quiet, $WindowOpenMs + $OfflineWindowCapMs - $now)}]
        set OfflineTimer [tacky::clock after $wait [mymethod OfflineWindowTick]]
    }

    method CloseOfflineWindow {} {
        set OfflineWindow 0
        set ResumeWindow 0
        if {$OfflineTimer ne ""} {
            tacky::clock after cancel $OfflineTimer
            set OfflineTimer ""
        }
    }

    # The store's record of when this device was last active on the
    # account (NoteActivity), in microseconds, or "" when none was ever
    # written: the first session of this device, or an install from before
    # the record was kept.
    method StoredActivity {} {
        if {[catch {[$client store] module_get_text [$client account_id] message activity} at]
                || ![string is wide -strict $at] || $at <= 0} {
            return ""
        }
        return $at
    }

    # Record that the session is alive now, for the next fresh session's
    # offline floor (OfflineFloorUs). Forced at the session's own events;
    # live traffic refreshes it at most once an ActivityNoteUs, so a long
    # run costs one write a minute and not one a stanza.
    method NoteActivity {{force 0}} {
        set now [tacky::clock microseconds]
        if {!$force && $now - $ActivityStoredUs < $ActivityNoteUs} return
        set ActivityStoredUs $now
        set at [lindex [$self LinkHeardUs] 0]
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] message activity $at]]}
    }

    # {heard slept}: when the link was last known alive, in microseconds,
    # and whether the process has slept since (the session's word, conn
    # status: last_heard_ms, slept). While it has, what is read is the
    # kernel's buffer from before the sleep as likely as the server's word
    # now, so the moment stands where the link last proved itself; else it
    # is now. Now too for a connection that says nothing of it.
    method LinkHeardUs {} {
        set now [tacky::clock microseconds]
        set st {}
        catch {set st [$client conn status]}
        if {![dict exists $st slept] || ![dict get $st slept]} { return [list $now 0] }
        set heard [dict getdef $st last_heard_ms 0]
        if {![string is wide -strict $heard] || $heard <= 0} { return [list $now 1] }
        return [list [expr {min($heard * 1000, $now)}] 1]
    }

    # A room's join history runs from our self-presence to its subject.
    method OnMucSubject {args} {
        if {[catch {jid norm [jid bare [dict get $args -jid]]} room]} return
        dict unset JoinHistory $room
    }

    # Act on one live message's verdict (from Classify):
    #   confirmed → echo of one of our own pending sends → <Confirmed>
    #   new       → store, then surface. store may still confirm it by the
    #               content fallback (id-less re-delivery of a pending send)
    #               or drop it as a real overlap with an existing citizen.
    #   duplicate → already a citizen; nothing to show.
    #   drop      → displayless (control type / keytransport); nothing.
    # reaction/edit/retract patch a message already stored rather than adding
    # one. 1 when the verdict was one of those and has been applied.
    method ApplyPatchVerdict {chatJid r {archive 0}} {
        switch [dict get $r verdict] {
            marker   { $self ApplyMarkerVerdict $chatJid $r $archive }
            reaction { $self ApplyReactionVerdict $chatJid $r }
            edit     { $self ApplyEditVerdict $chatJid $r }
            retract  { $self ApplyRetractVerdict $chatJid $r }
            sources  { $self ApplySourcesVerdict $chatJid $r }
            call     { $self ApplyCallVerdict $chatJid $r }
            sharedpin { $client chats ApplySharedPin $chatJid $r }
            default  { return 0 }
        }
        return 1
    }

    method DispatchLive {chatJid verdict} {
        if {[$self ApplyPatchVerdict $chatJid $verdict]} return
        switch [dict get $verdict verdict] {
            unreadable {
                if {[dict get $verdict seen]} return
                $self OnUnreadable $chatJid $verdict
            }
            opened { $self ApplyOpened $chatJid $verdict }
            confirmed {
                $self HandleConfirmation $chatJid \
                    [list [dict get $verdict reconciled]]
            }
            duplicate {
                # A room's reflection of ours that SM had confirmed first
                # brought its stanza-id: told at the stamp the row has
                # before a relocation moves it.
                if {[dict getdef $verdict sid_filled 0]} {
                    $self TellServerId $chatJid [dict get $verdict stored_ts]
                }
                # The server's copy of a row stored at a wake (its
                # <delay/> trusted: the flush, the resumed queue).
                if {[dict getdef $verdict delayed 0]} { $self Relocate $chatJid $verdict }
                # Its stanza-id in, what waited for it goes.
                if {[dict getdef $verdict sid_filled 0]} {
                    $self SendAttachTail $chatJid [dict get $verdict stored_ts]
                }
            }
            new {
                set msg [dict get $verdict msg]
                if {[$self MergeP2pAnnouncement $chatJid msg]} return
                set result [$messagestore store [list $msg]]
                set confirmed [dict get $result confirmed]
                if {[llength $confirmed] > 0} {
                    $self HandleConfirmation $chatJid $confirmed
                } else {
                    $self HandleInsertion $chatJid [dict get $result inserted]
                    $self NoteElsewhere $chatJid [dict get $result inserted]
                    # Someone else's group call invite, arriving now: a ring.
                    set inv [dict getdef $msg invite ""]
                    if {$inv ne "" && [dict getdef $inv kind ""] eq "call"
                            && [dict getdef $msg invite_state ""] eq ""
                            && ![dict getdef $verdict delayed 0]
                            && [llength [dict get $result inserted]]} {
                        # An invite to a direct Jingle session rings as a
                        # 1:1 call does (calls <Incoming>).
                        if {[dict getdef $inv room ""] eq ""} {
                            catch {$client calls OnInviteRing $chatJid \
                                [lindex [dict get $result inserted] 0]}
                        } else {
                            catch {$client groupcall OnInvited $chatJid \
                                [lindex [dict get $result inserted] 0]}
                        }
                    }
                }
            }
        }
    }

    # =====================================================================
    # OMEMO messages this device cannot read
    # =====================================================================
    # What OMEMO could not open on this device for a reason it can do
    # nothing about at once -- not encrypted for it (not_for_us: sent
    # before it was added, or by a client that does not trust it yet) or
    # keyed for it and not decrypting (crypto, which omemo.tcl heals on its
    # own), or a room's from a sender it did not name (unknown_sender) --
    # would be a placeholder row each, hundreds of them after a
    # catch-up. Such a message is
    # counted in its chat's run row for its day instead (messagestore
    # absorbUnreadable), whatever brought it: the account's or a room's
    # catch-up, a page paged back, a room's history on join, the offline
    # queue. The stanza was still processed for OMEMO's side effects (a
    # heal, a key exchange answered, a heartbeat); only its row changes. One
    # that arrives live, while online, is news the user can act on -- the
    # sender's client is not encrypting for this device -- and is stored as
    # its placeholder row, unless the chat's newest row is the day's run or
    # a placeholder, from the same sender: then it joins the run, and the
    # placeholder with it (OnUnreadable). A run, or a placeholder, is never
    # a chat's preview, unread or notified (messagestore, notify.tcl). A run
    # is told as <New> when made, <Edited> when it grows and <Removed> plus
    # <New> when it moves to a newer stamp, once per run for a batch
    # (FlushRuns); a placeholder folded into it as <Removed>.

    # chat -> day -> the run's stamp before the batch ("" for one the batch
    # made): the runs a batch touched, told at its end (FlushRuns).
    variable RunTouched {}

    # Count one unreadable verdict's message in its day's run, to be told
    # at the batch's end (FlushRuns).
    method AbsorbRun {chatJid verdict} {
        set r [$messagestore absorbUnreadable $chatJid [dict get $verdict msg] \
            [dict get $verdict reason]]
        $self NoteRun $chatJid $r
    }

    method NoteRun {chatJid r} {
        if {$r eq ""} return
        set day [dict get $r day]
        if {![dict exists $RunTouched $chatJid $day]} {
            dict set RunTouched $chatJid $day [dict get $r before]
        }
    }

    # Tell each run the batch touched: <New> for one it made, <Removed> and
    # <New> for one that moved, <Edited> for one that grew in place; then
    # the chat's tail, which a run may now be.
    method FlushRuns {} {
        set touched $RunTouched
        set RunTouched {}
        dict for {chatJid days} $touched {
            dict for {day before} $days {
                set run [$messagestore runOf $chatJid $day]
                if {$run eq ""} continue
                set ts [dict get $run timestamp]
                set row [lindex [$messagestore get ids $chatJid [list $ts]] 0]
                if {$before eq ""} {
                    $client emit message <New> -jid $chatJid -message $row
                } elseif {$before != $ts} {
                    $client emit message <Removed> -jid $chatJid -timestamp $before \
                        -id [dict get $row id]
                    $client emit message <New> -jid $chatJid -message $row
                } else {
                    $client emit message <Edited> -jid $chatJid -message $row
                }
            }
            $self EmitTail $chatJid
        }
    }

    # A live unreadable verdict (DispatchLive). Delayed -- the offline
    # queue, a room's history on join (ingestLive's `delayed`) -- it is
    # history and joins its day's run. Live, it is its placeholder row,
    # unless the chat's newest row, of the same day and from the same
    # sender, is the run (it joins it) or a placeholder (both go into the
    # run, the placeholder's row leaving the chat as <Removed>).
    method OnUnreadable {chatJid verdict} {
        set msg [dict get $verdict msg]
        if {![dict getdef $verdict delayed 0]} {
            set tail [$messagestore tailRow $chatJid]
            set fold 0
            if {$tail ne ""} {
                set ts [dict get $msg timestamp]
                set from [dict get $msg from_jid]
                lassign [$messagestore dayBounds $ts] lo hi
                set tailTs [dict get $tail timestamp]
                set kind [dict get $tail unreadable]
                if {$tailTs >= $lo && $tailTs < $hi} {
                    if {$kind eq "run"} {
                        set fold [expr {[dict getdef [dict get $tail unreadable_run] last_from ""] eq $from}]
                    } elseif {$kind in {not_for_us crypto unknown_sender}} {
                        set fold [expr {[dict get $tail from_jid] eq $from ? 2 : 0}]
                    }
                }
            }
            if {!$fold} {
                dict set verdict verdict new
                $self DispatchLive $chatJid $verdict
                return
            }
            if {$fold == 2} {
                set gone [$messagestore idAt $chatJid $tailTs]
                set r [$messagestore foldPlaceholder $chatJid $tailTs]
                if {$r ne ""} {
                    $client emit message <Removed> -jid $chatJid -timestamp $tailTs -id $gone
                    $self NoteRun $chatJid $r
                }
            }
        }
        $self AbsorbRun $chatJid $verdict
        $self FlushRuns
    }

    # Echo of a pending outgoing message: messagestore has already flipped
    # server_status pending → '' (server has it) and captured server_id.
    # <Confirmed> always carries newtimestamp - equal to timestamp when the
    # stamp held, or the relocated server ts when it moved, so the GUI rekeys.
    #
    # -server_id is the stanza-id the row holds now: a room's reflection
    # or the archive's copy brings it with the confirmation, an SM ack
    # none (ConfirmOwnIds), and a room's copy that comes after the ack
    # tells it then (TellServerId).
    method HandleConfirmation {chatJid confirmed} {
        foreach c $confirmed {
            $client emit message <Confirmed> -jid $chatJid \
                -timestamp [dict get $c timestamp] \
                -newtimestamp [dict get $c newtimestamp] -server_status "" \
                -server_id [$self ServerIdAt $chatJid [dict get $c newtimestamp]]
        }
        $self EmitTail $chatJid
        # A room's reflection gave a media row of ours the stanza-id its
        # caption and album sources name: they go now (SendAttachTail).
        foreach c $confirmed {
            set ts [dict get $c newtimestamp]
            if {$ts eq ""} { set ts [dict get $c timestamp] }
            $self SendAttachTail $chatJid $ts
        }
    }

    # The stanza-id of the row at $ts, or "".
    method ServerIdAt {chatJid ts} {
        if {$ts eq ""} { return "" }
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq ""} { return "" }
        dict getdef $row server_id ""
    }

    # A room's copy of a send of ours that SM confirmed first (the ack's
    # <Confirmed> had no stanza-id) filled the row's stanza-id in
    # (messagestore reconcile's sid_filled): <Confirmed> again, with it, so
    # a host that names the row by it (a reply's, a thread's root) learns
    # it as the store did.
    method TellServerId {chatJid ts} {
        set sid [$self ServerIdAt $chatJid $ts]
        if {$sid eq ""} return
        $client emit message <Confirmed> -jid $chatJid -timestamp $ts \
            -newtimestamp $ts -server_status "" -server_id $sid
    }

    # =====================================================================
    # Invites
    # =====================================================================
    # An invitation is kept as a message, where it waits on the user's
    # answer, rather than only told as an event gone once seen. Two kinds,
    # in the row's `invite` dict:
    #   room  a group chat's (XEP-0045 mediated, XEP-0249 direct; ParseInvite):
    #         {kind room room R inviter I reason T password P}. A direct one
    #         is the inviter's message, in their 1:1 chat; a relayed one is
    #         the room's, in R?join with the room as from_jid, its inviter
    #         only the room's word -- and it counts as naming us (mentions_me),
    #         since rooms alert only on a mention. The password stays in the
    #         store: `muc accept_invite` uses it, the host never sees it.
    #   call  a group call's (XEP-0482; groupcall.tcl).
    # The content the host draws is {type invite room inviter reason state
    # body}; state is `joined` while the room is bookmarked with autojoin
    # (however that came about), else `declined` once turned down
    # (invite_state), else `pending`. Membership moving re-sends every invite
    # to the room as <Edited> (OnRoomMembership).

    # Whether an OMEMO row's sender device is not trusted now, for
    # messagestore's RowToDict (-sendertrustcmd): omemo's word, the bare JID
    # of a 1:1 sender (a room's row names an occupant, which omemo looks
    # past).
    method SenderUntrusted {fromJid fp} {
        # A Matrix row opened with a session restored from the key backup
        # (matrix.tcl FpOf): its sender is vouched for by
        # nothing.
        if {$fp eq "backup"} { return 1 }
        # A 1.3 beta's OpenPGP row's signer (XEP-0374 or Delta Chat, both
        # removed in 1.3.0): pgp:<OpenPGP fingerprint>, which nothing here
        # vouches for now.
        if {[string match pgp:* $fp]} { return 1 }
        # A Matrix device's key is 43 characters of base64 (matrix.tcl),
        # an OMEMO fingerprint hex.
        if {[string length $fp] == 43 && ![string is xdigit $fp]} {
            if {![$client has matrix] || [catch {$client matrix senderUntrusted $fromJid $fp} r]} { return 0 }
            return $r
        }
        if {[catch {$client omemo senderUntrusted [jid bare $fromJid] $fp} r]} { return 0 }
        return $r
    }

    # A row's content, for messagestore's RowToDict (-invitecmd).
    method InviteContent {row} {
        set inv [dict get $row invite]
        set state [dict get $row invite_state]
        switch -- [dict getdef $inv kind ""] {
            room {
                set room [dict getdef $inv room ""]
                set shown [expr {[$self RoomJoined $room] ? "joined"
                                 : $state eq "declined" ? "declined" : "pending"}]
                return [dict create type invite room $room \
                    inviter [dict getdef $inv inviter ""] \
                    reason [dict getdef $inv reason ""] state $shown \
                    body [dict get $row body]]
            }
            call {
                set room [dict getdef $inv room ""]
                set content [dict create type call_invite room $room \
                    id [dict getdef $inv id ""] inviter [dict getdef $inv inviter ""] \
                    video [dict getdef $inv video 0] \
                    state [if {$state eq ""} {string cat pending} else {string cat $state}] \
                    active [$self InCall $room] body [dict get $row body]]
                # An invite to a direct Jingle session: its
                # sid, the 1:1 call's (calls <Incoming>), and no room.
                if {[dict getdef $inv sid ""] ne ""} {
                    dict set content sid [dict get $inv sid]
                    return $content
                }
                # A MUX voice channel's: whether anyone is in
                # it as its occupancy says, once followed (muxvoice watch).
                if {[dict getdef $inv voice 0]} {
                    dict set content voice 1
                    if {[$client has muxvoice]
                            && ![catch {$client muxvoice Liveness $room} live] && $live ne ""} {
                        dict set content live $live
                    }
                    return $content
                }
                # Whether anyone is in the call: known only once its room
                # has answered, so absent until then.
                set live [$self CallLive [dict get $row chat_jid] [dict get $row timestamp] $room]
                if {$live ne ""} { dict set content live $live }
                return $content
            }
        }
        return [dict create type text body [dict get $row body]]
    }

    # A group call invite (XEP-0482, kind call) is {kind call room R id I
    # inviter J video 0|1 ?clear 1?}, R the call's room and J the inviter's
    # bare JID ("" when the room hides it), clear when it came
    # with no OMEMO around it, so our answers go in the clear too
    # (groupcall InviteClear). Its state is what became of it for us:
    # '' (pending), joined (we went in: SettleCall, or our own invite),
    # declined (groupcall decline, or another device of ours rejected it),
    # missed (its inviter took it back), elsewhere (another device of ours
    # accepted it), ended (we found the call over). The answers to it
    # (accept, reject, retract, left) are no messages: they patch its row
    # (ApplyCallVerdict). Someone else's, arriving live and not from
    # history, rings (groupcall OnInvited, <Invited>).

    # A call invite's row moved by calls.tcl (an invite to a
    # direct Jingle session answered there): $state joined or declined,
    # only while it is pending, and the row re-sent.
    method SetCallInviteState {chat ts state} {
        set at [$messagestore inviteAt $chat $ts]
        if {$at eq "" || [dict get $at state] ne ""} return
        $messagestore setInviteState $chat $ts $state
        $self EmitMessagePatch $chat $ts
    }

    # Whether we are in the call in $room, as a call invite's `active` reads it.
    method InCall {room} {
        if {$room eq "" || [catch {$client groupcall in_call -jid $room} in]} { return 0 }
        return $in
    }

    # A call invite's `live`: whether anyone is in its call, as its room
    # says. Only a chat's newest call is asked about; an older one is over.
    method CallLive {chat ts room} {
        set newest [$messagestore newestInvite $chat call]
        if {$newest eq "" || [lindex $newest 0] != $ts} { return 0 }
        if {[catch {$client groupcall Liveness $room $chat} live]} { return "" }
        return $live
    }

    # A call's rows as they now read, re-sent: its `active` or `live` moved.
    method PatchCallRows {room} {
        foreach row [$messagestore invitesToRoom [jid norm $room] call] {
            $self EmitMessagePatch {*}$row
        }
    }

    # Every still-pending invite to the call in $room becomes $state:
    # joined when we go in, ended when it turns out to be over.
    method SettleCall {room state} {
        foreach row [$messagestore invitesToRoom [jid norm $room] call] {
            lassign $row chat ts
            set at [$messagestore inviteAt $chat $ts]
            if {$at eq "" || [dict get $at state] ne ""} continue
            $messagestore setInviteState $chat $ts $state
            $self EmitMessagePatch $chat $ts
        }
    }

    # An XEP-0482 accept/reject/retract/left naming a call invite stored in
    # this chat. Accept, left and retract mean someone went in or out, so
    # the call's room is asked again (CallLive). Only a pending row moves:
    # its inviter retracting it is a call we missed -- the inviter alone,
    # whoever else in the chat knows its id -- and another device of ours
    # accepting or rejecting it answered it for us.
    method ApplyCallVerdict {chatJid r} {
        set tag [dict get $r tag]
        set own [dict get $r is_own]
        set rows [$messagestore invitesById $chatJid [dict get $r id]]
        if {![llength $rows]} { set rows [$self CallInvitesByRef $chatJid [dict get $r id]] }
        foreach row $rows {
            lassign $row ts state room
            set to ""
            switch -- $tag {
                retract {
                    if {!$own && [$self FromInviter $chatJid $ts $r]} {
                        set to missed
                        # A direct Jingle session's ring stops.
                        if {$room eq ""} {
                            catch {$client calls OnInviteRetracted $chatJid [dict get $r id]}
                        }
                    }
                }
                accept  { if {$own} { set to elsewhere } }
                reject  { if {$own} { set to declined } }
            }
            # Another device of ours answered a direct Jingle session's
            # invite: its ring here stops.
            if {$own && $tag in {accept reject} && $room eq ""} {
                catch {$client calls OnInviteAnsweredElsewhere $chatJid [dict get $r id]}
            }
            set moved [expr {$tag in {accept left retract}}]
            if {$moved && $room ne ""} { catch {$client groupcall ForgetLiveness $room} }
            if {$to ne "" && $state eq ""} {
                $messagestore setInviteState $chatJid $ts $to
                set moved 1
            }
            if {$moved} { $self EmitMessagePatch $chatJid $ts }
        }
    }

    # The id XEP-0482 0.1.0 §3.1 has an answer to the call invite at $ts
    # name, for an invite that carries no id of its own: in a room the
    # room's stanza-id (never the stanza's id), elsewhere its origin-id,
    # else the id attribute it came with. "" when the row has none.
    method CallInviteRef {chatJid ts} {
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq ""} { return "" }
        if {[IsRoomChatJid $chatJid]} { return [dict get $row server_id] }
        foreach k {origin_id own_id} {
            if {[dict get $row $k] ne ""} { return [dict get $row $k] }
        }
        $messagestore wireIdAt $chatJid $ts
    }

    # The call invites an answer naming $id by CallInviteRef's rule points
    # at, as invitesById's {ts state room}.
    method CallInvitesByRef {chatJid id} {
        set out {}
        foreach row [$messagestore rowsByTarget $chatJid $id] {
            set inv [dict get $row invite]
            if {$inv eq "" || [dict getdef $inv kind ""] ne "call"} continue
            set ts [dict get $row timestamp]
            if {[$self CallInviteRef $chatJid $ts] ne $id} continue
            lappend out [list $ts [dict get $row invite_state] [dict getdef $inv room ""]]
        }
        return $out
    }

    # Whether an answer ($r: its sender as resolveSender reads it, and its
    # raw from) comes from whoever posted the invite at $ts: the same bare
    # JID in a 1:1 chat; in a room the same occupant-id where the room
    # vouches for them, else the same real JID where it shows them.
    method FromInviter {chatJid ts r} {
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq ""} { return 0 }
        set rawFrom [dict get $r from]
        if {![IsMucChatJid $chatJid]} {
            return [expr {[jid valid $rawFrom]
                && [jid norm [jid bare $rawFrom]] eq [jid norm [jid bare [dict get $row from_jid]]]}]
        }
        set sid [dict get $r sender_id]
        if {$sid ne "" && [dict get $row occupant_id] ne ""} {
            return [expr {$sid eq [dict get $row occupant_id]}]
        }
        set inviter [dict getdef [dict get $row invite] inviter ""]
        set real [$self CallInviter $chatJid $rawFrom]
        return [expr {$inviter ne "" && $real eq $inviter}]
    }

    # Who sent a call invite, as a bare JID: the contact in a 1:1 chat, the
    # occupant's real JID in a room where it shows, else "".
    method CallInviter {chatJid rawFrom} {
        if {![jid valid $rawFrom]} { return "" }
        if {![IsMucChatJid $chatJid]} { return [jid norm [jid bare $rawFrom]] }
        if {![string match {*\?join} $chatJid]} { return "" }
        set room [jid bare [regsub {\?join$} $chatJid {}]]
        set real [$client muc RealJid $room [jid resource $rawFrom]]
        return [if {$real ne ""} {jid norm [jid bare $real]}]
    }

    # Our own call invite to a contact, as groupcall sent it: a 1:1 chat
    # does not echo it back, so it is stored here, ours (joined when this
    # device is in the call), where the next `groupcall start` in that
    # chat looks for it.
    method StoreOwnInvite {chatJid stanza} {
        dict set stanza attrs from [$client cget -jid]
        set id [xsearch $stanza -get @id]
        set msg [$self ParseMessage $stanza -chat_jid $chatJid \
            -timestamp [tacky::clock microseconds] -server_id "" -own_id $id -origin_id $id]
        if {$msg eq ""} return
        set result [$messagestore store [list $msg]]
        $self HandleInsertion $chatJid [dict get $result inserted] 1
    }

    # Membership, as an invite's state reads it: bookmarked with autojoin.
    method RoomJoined {room} {
        if {$room eq "" || [catch {$client bookmarks autojoin -jid $room} on]} { return 0 }
        return [expr {$on in {1 true}}]
    }

    # A room's membership moved (bookmarks:<Changed>): every invite to it
    # reads another state, wherever it sits. A cleared list touches them all.
    method OnRoomMembership {args} {
        set room [dict getdef $args -jid ""]
        if {$room ne ""} {
            set rows [$messagestore invitesToRoom [jid norm [jid bare $room]] room]
        } else {
            set rows {}
            set db [[$client store] db]
            set acct [$client account_id]
            $db eval {SELECT chat_jid, timestamp, invite FROM chat_message
                WHERE account_id=$acct AND invite_room != '' AND kind='message'} r {
                if {[dict getdef $r(invite) kind ""] eq "room"} {
                    lappend rows [list $r(chat_jid) $r(timestamp)]
                }
            }
        }
        foreach row $rows { $self EmitMessagePatch {*}$row }
    }

    # The chat a room-relayed (mediated) invite belongs in -- room?join --
    # or "" for any other stanza. It comes from the room's bare JID, so
    # filed by sender it would make a 1:1 chat with the room itself. The
    # live path (muc OnInvite) and the account catch-up both file it here,
    # so the archive's copy dedups against the live one.
    method InviteChat {msgNode} {
        set invite [ParseInvite $msgNode]
        if {$invite eq "" || ![dict get $invite relayed]} { return "" }
        return "[dict get $invite room]?join"
    }

    # Once per account store, at the client's start (since 1.2.6; the user's
    # rulings of 2026-11-10 on interop vm/batch-2 and issue 28), what earlier
    # builds left of a room's invite:
    #  - every room invite row's kept stanza and body without the room's
    #    password (RedactInvitePassword; the body's words of it "[hidden]"),
    #    as a row stored now keeps them; the password to join by stays in
    #    the row's invite;
    #  - a plain 1:1 chat with a room's own JID, made when a host opened the
    #    room as a contact and its archive page filed the room's relayed
    #    invite there, removed (clearChat: archived under preserve_history,
    #    as any cleared chat; chatlist <Remove>) when it holds the room's
    #    relayed invites and nothing else and the room is on record (a
    #    bookmark, a room we know or are subscribed to, or rows in its
    #    room?join chat). Anything else in it, or any doubt, keeps it.
    # Marked done in the store (message invites_tidied), so it runs once.
    method TidyInvites {} {
        set store [$client store]
        set acc [$client account_id]
        if {![catch {$store module_get_text $acc message invites_tidied} done]
                && $done ne ""} return
        set redacted 0
        foreach row [$messagestore inviteRows] {
            set invite [dict get $row invite]
            if {[dict getdef $invite kind ""] ne "room"} continue
            set node [RawNode [dict get $row raw_xml]]
            if {$node eq ""} continue
            set pw [dict getdef $invite password ""]
            if {$pw eq ""} {
                set pw [dict getdef [ParseInvite $node] password ""]
            }
            set raw [::tacky::core::xml::write [RedactInvitePassword $node $pw]]
            set body [dict get $row body]
            if {$pw ne ""} { set body [string map [list $pw {[hidden]}] $body] }
            if {$raw eq [dict get $row raw_xml] && $body eq [dict get $row body]} continue
            $messagestore redactInvite [dict get $row chat_jid] [dict get $row timestamp] $body $raw
            incr redacted
        }
        set dropped {}
        foreach chat [$messagestore selfInviteChats] {
            if {![$messagestore onlySelfInvites $chat]} continue
            if {![$self KnownRoom $chat]
                    && [$messagestore count ${chat}?join message] == 0} continue
            set relayed 1
            # The chat's own invites, by the chat (onlySelfInvites said it
            # holds nothing else): never every invite of the account again.
            foreach r [$messagestore selfInviteRowsOf $chat] {
                set node [RawNode [dict get $r raw_xml]]
                if {$node eq "" || [$self InviteChat $node] ne "${chat}?join"} {
                    set relayed 0
                    break
                }
            }
            if {!$relayed} continue
            $messagestore clearChat $chat
            # A view open on it drops its rows (since 1.3.2): kept, they were
            # rows the store had no more, which a read or a delete named.
            $client emit message <Cleared> -jid $chat
            $client chats Forget $chat
            $client chatlist EmitEntry $chat
            lappend dropped $chat
        }
        if {$redacted || [llength $dropped]} {
            jlog inform "invites tidied (since 1.2.6): $redacted kept stanza(s) without the room password, [llength $dropped] 1:1 chat(s) with a room removed[expr {[llength $dropped] ? ": [join $dropped {, }]" : ""}]"
        }
        catch {$store commit [list [::tacky::core::storage::op_module_put_text \
            $acc message invites_tidied 1]]}
    }

    # Once per client after the account archive's first
    # catch-up: a
    # plain 1:1 chat with a room's own JID, which a host made by opening the
    # room's bare JID as a contact's (a call-tier notice that named the room
    # so, an older build's archive page), comes back as the room's. It is
    # one when it holds nothing but the room's relayed invites to itself,
    # its XEP-0158 challenges and our own sends (each went
    # to the room as a 1:1 message, which a room refuses), and the JID is a
    # room: one on record (a bookmark, a
    # room known or subscribed to, rows in its room?join chat), or else, for
    # one holding the room's invites, one whose disco#info answers with a
    # conference identity. Then its invites are filed in room?join as a
    # room's relayed invite is (our words, no password; the state they had,
    # so a pending one is the room's request there, a Join away) and the
    # 1:1 chat is cleared (clearChat: archived under preserve_history) and
    # gone from the chat list (<Remove>). An incoming row of any other kind,
    # or any doubt, keeps it.
    method TidyRoomChats {} {
        set cands [dict create]
        foreach chat [$messagestore selfInviteChats] { dict set cands $chat invites }
        # A room's challenges filed as a contact's messages:
        # disco#info says whether the JID is a room, as for its invites.
        foreach chat [$messagestore selfChallengeChats] {
            if {![dict exists $cands $chat]} { dict set cands $chat invites }
        }
        if {![catch {$client bookmarks Rows} bms]} {
            foreach bm $bms {
                set room [dict getdef $bm jid ""]
                if {$room eq "" || ![jid valid $room]} continue
                set room [jid norm $room]
                if {![dict exists $cands $room] && [$messagestore hasChat $room]} {
                    dict set cands $room known
                }
            }
        }
        # A plain chat with the JID of a room we have rows of (since
        # 1.2.20; a bookmarked one is above): its room traffic comes back
        # too (onlyRoomChatRows $known).
        foreach chat [$messagestore plainChatsOfRooms] {
            if {![dict exists $cands $chat]} { dict set cands $chat known }
        }
        dict for {chat why} $cands {
            set known [expr {[$self KnownRoom $chat] || [$messagestore hasChat ${chat}?join]}]
            if {![$messagestore onlyRoomChatRows $chat $known]} continue
            if {$known} {
                $self RecoverRoomChat $chat
            } elseif {$why eq "invites"} {
                $client iq request -type get -to $chat \
                    -payload [j query -ns http://jabber.org/protocol/disco#info] \
                    -command [mymethod OnRoomChatInfo $chat]
            }
        }
    }

    method OnRoomChatInfo {chat answer} {
        if {[xsearch $answer -get @type] ne "result"} return
        foreach i [xsearch $answer query -ns http://jabber.org/protocol/disco#info identity] {
            if {[xsearch $i -get @category] eq "conference"} {
                # Asked while the chat could have changed: judged again.
                if {[$messagestore onlyRoomChatRows $chat]} { $self RecoverRoomChat $chat }
                return
            }
        }
    }

    # $chat's invites to itself filed in ${chat}?join, as a relayed one is
    # filed there, then $chat cleared and gone from the list (TidyRoomChats).
    method RecoverRoomChat {chat} {
        set roomChat ${chat}?join
        set moved 0
        foreach row [$messagestore selfInviteRowsOf $chat] {
            set invite [dict get $row invite]
            set node [RawNode [dict get $row raw_xml]]
            if {$node eq "" || [$self InviteChat $node] ne $roomChat} continue
            dict set row chat_jid $roomChat
            dict set row body [InviteBody $invite ""]
            dict set row raw_xml [::tacky::core::xml::write \
                [RedactInvitePassword $node [dict getdef $invite password ""]]]
            $messagestore store [list $row]
            incr moved
        }
        # Archived even with preserve_history off: the room's words were
        # never the user's to lose by our tidy.
        set n [$messagestore clearChat $chat 1]
        # As in the invites' tidy: a view open on the 1:1 chat drops its
        # rows (since 1.3.2), whose ids name nothing here any more.
        $client emit message <Cleared> -jid $chat
        $client chats Forget $chat
        $client chatlist EmitEntry $chat
        if {$moved} { $client chatlist EmitEntry $roomChat }
        jlog inform "a 1:1 chat with the room $chat is the room's again (since 1.2.8): $moved invite(s) filed in $roomChat, $n row(s) of the 1:1 chat archived"
    }

    # A call that ended goes into the chat's history as a row of its own
    # kind, the way Dino shows "Outgoing call, 3 minutes" or "Missed call"
    # in the conversation. Written here, never sent: each device files its
    # own row, of the calls it saw and of the account's calls
    # it did not (another device's, or one that came while it was away),
    # read from their JMI messages, live from the carbons or later from the
    # archive (calls.tcl ObserveSibling). The row carries no ids and
    # no body -- it is not a message, dedups nothing, anchors nothing, and is
    # not counted as unread -- and reaches the front ends as a message dict
    # whose content is {type call state direction duration_ms video sid
    # reason}, with the chat's own <New> and <Tail>.
    #   log_call -chat $bareJid -call {state ended direction out duration_ms 12000 video 0 sid S reason ""}
    # Whether the chat of $peer already holds a call row for $sid (calls.tcl
    # ObserveArchive: no second row for a call the call tier's ledger, or a
    # run before a restart, logged).
    method CallLogged {peer sid} {
        $messagestore callLogged [jid norm [jid bare $peer]] $sid
    }

    method log_call {args} {
        array set opts {-chat "" -call {}}
        array set opts $args
        $self LogCall $opts(-chat) $opts(-call)
    }

    # log_call's row, stamped $at (microseconds, never later than now) when
    # it is written later than the call ended: a call the call tier saw,
    # held by the backend until this account's store was open (client.tcl
    # NoteCallRecord, ReplayCallLedger). Now when "".
    method LogCall {chat call {at ""}} {
        set chatJid [jid norm [jid bare $chat]]
        # A room's call row is filed under room?join, the chat every other
        # row of the room lives in.
        if {[string match {*\?join} $chat]} { append chatJid ?join }
        set ts [tacky::clock microseconds]
        if {[string is wide -strict $at] && $at > 0} {
            set ts [expr {min($at, $ts)}]
        }
        set myBare [jid norm [jid bare [$client cget -jid]]]
        set from [if {[dict get $call direction] eq "out"} {string cat $myBare} else {string cat $chatJid}]
        set msg [dict create \
            timestamp $ts chat_jid $chatJid from_jid $from body "" \
            server_status "" call $call]
        set result [$messagestore store [list $msg]]
        set inserted [dict get $result inserted]
        if {![llength $inserted]} return
        set dbMsg [lindex [$messagestore get ids $chatJid $inserted] 0]
        $client emit message <New> -jid $chatJid -message $dbMsg
        $self EmitTail $chatJid
        return [dict get $dbMsg timestamp]
    }

    # Notices. A row tacky writes into a chat's history about the chat
    # itself, not anyone's message: the column `notice` holds its dict, the
    # wire its content (messagestore RowToDict, with an English `body`).
    # Never unread, notified, a chat's preview or its recency, nor backed
    # up; no ids and no sender (from_jid ''); the subscription notices
    # (roster.tcl Notice) do date and preview their chat.
    # One kind:
    #   omemo_session {jid J device D profile legacy direction in}
    #     device D of J, a recipient of the chat, wrote its first message to
    #     us in an OMEMO 0.3 session started since the client did (by its key
    #     exchange, or by our send from its 0.3 bundle, perhaps on an earlier
    #     connection), while the chat's mode is auto
    #     (omemo.tcl LegacyStarted). So the user sees a device writing in
    #     0.3: one that could speak OMEMO 2 but writes 0.3, or a new 0.3-only
    # device. Once per session start, not per message, and once per
    # chat and sender per connection (J's first such device in
    #     the chat; J's others are not told), at the device's first message,
    # never at our send nor for a key transport or
    #     a call's seal; a room's private message is told in its room/nick
    #     chat. `direction` is always `in`, kept for the wire.
    method OnOmemoLegacySession {args} {
        set chatJid [dict get $args -chat]
        set notice [dict create type omemo_session jid [dict get $args -jid] \
            device [dict get $args -device] profile legacy \
            direction [dict get $args -direction]]
        set msg [dict create timestamp [tacky::clock microseconds] chat_jid $chatJid \
            from_jid "" body "" server_status "" notice $notice]
        set inserted [dict get [$messagestore store [list $msg]] inserted]
        if {![llength $inserted]} return
        $client emit message <New> -jid $chatJid \
            -message [lindex [$messagestore get ids $chatJid $inserted] 0]
        $self EmitTail $chatJid
    }

    # The account's logged calls, newest first, as message dicts (their
    # content is the call record: state, direction, duration_ms, video, sid,
    # reason). -limit rows, -before a stamp to page back from.
    method call_history {args} {
        array set opts {-limit 50 -before ""}
        array set opts $args
        return [$messagestore callRows $opts(-limit) $opts(-before)]
    }

    # A row stored at its arrival time when the server had written it long
    # before -- the kernel's buffer read at a wake, hours after it came --
    # moves to the server's stamp once the archive, or the server's own
    # <delay/> on a copy it held for us, says it: a row stamped in the
    # wake's span (SuspectFromUs to SuspectUntilUs) later than the server's
    # stamp by more than the clocks' disagreement (ResumeSkewUs) is stamped
    # at the wake, not when it came. A row stamped outside that span keeps
    # its stamp whatever the archive's copy says: a send of ours is stamped
    # when we sent it, and the archive's copy of it only names it. The host
    # hears <Removed> for the old key and <New> for the row where it belongs.
    method Relocate {chatJid verdict} {
        if {$SuspectFromUs eq ""} return
        set storedTs [dict get $verdict stored_ts]
        set ts [dict get $verdict timestamp]
        if {$ts eq "" || $storedTs eq "" || $storedTs - $ts <= $ResumeSkewUs} return
        if {$storedTs < $SuspectFromUs || $storedTs > $SuspectUntilUs} return
        set newTs [$messagestore relocate $chatJid $storedTs $ts]
        if {$newTs eq "" || $newTs == $storedTs} return
        $client emit message <Removed> -jid $chatJid -timestamp $storedTs \
            -id [$messagestore idAt $chatJid $newTs]
        set row [lindex [$messagestore get ids $chatJid [list $newTs]] 0]
        if {$row ne ""} { $client emit message <New> -jid $chatJid -message $row }
        $self EmitTail $chatJid
    }

    # $ownSend 1: the row is a send of this device's (a forward, our own
    # call invite, a send of a secret or encrypted Matrix chat), which reads
    # the chat (ReadBySend). A carbon or a room's
    # echo of another device's send is not (XEP-0490 §5.1): that device's
    # own XEP-0490 item moves the read point here.
    method HandleInsertion {chatJid inserted {ownSend 0}} {
        if {[llength $inserted] == 0} return
        set dbMsg [lindex [$messagestore get ids $chatJid $inserted] 0]
        # A caption folded as it was stored (FoldCaption): its media row
        # was told already.
        if {$dbMsg eq ""} return
        if {$ownSend && [dict get $dbMsg is_outgoing]} {
            $self ReadBySend $chatJid [dict get $dbMsg timestamp]
        }
        # An XEP-0490 item that named this message before it got here (a
        # sibling read it first, or a server with no archive to walk).
        $self ResolvePendingMds $chatJid
        $client emit message <New> -jid $chatJid -message $dbMsg
        $self EmitTail $chatJid
    }

    # Move the watermark, emitting only on a real move.
    # A live message of ours that is no echo of a send here: another
    # device of the account wrote in the chat just now. Bus only, for
    # notify's grace period; a live displayed marker of ours says the same
    # from HandleOwnMarker. Archive pages are history and say nothing
    # about now; and a carbon the server held (a resumed queue, the offline
    # flush) is from when its row is stamped, which notify weighs.
    method NoteElsewhere {chatJid inserted} {
        if {[llength $inserted] == 0} return
        set dbMsg [lindex [$messagestore get ids $chatJid $inserted] 0]
        if {$dbMsg eq "" || ![dict get $dbMsg is_outgoing]} return
        $client bus publish message:<Elsewhere> -jid $chatJid \
            -at [dict get $dbMsg timestamp]
    }

    method AdvanceOwnRead {chatJid ts} {
        if {![$messagestore markOwnRead $chatJid $ts]} { return 0 }
        $client emit message <OwnRead> -jid $chatJid -timestamp $ts
        return 1
    }

    # A send of this device at $ts: writing here means we have read what
    # was above, so the read point moves to it, and where that passes
    # messages of the other side (a reply from a notification) they are
    # read as mark_displayed reads them: the
    # XEP-0333 displayed for the newest received markable one, by the same
    # rules (the setting, a 1:1 peer that sees our presence, a room that
    # takes our markers), and the XEP-0490 item for our other devices. A
    # secret chat's read point moves alone. Messages a mark_own_read of
    # this device passed with no mark_displayed since (LocalReadFrom) are
    # passed by the send too: a host that reads with mark_own_read alone
    # and replies left our other devices unread through all of it
    # (2026-12-08).
    method ReadBySend {chatJid ts} {
        # The user is at this device (notify's grace period ends).
        $client bus publish message:<SentHere> -jid $chatJid
        set before [dict get [$messagestore ownRead $chatJid] read_ts]
        if {![$self AdvanceOwnRead $chatJid $ts]} return
        if {[$self PrivateChat $chatJid] ne ""} return
        set from [dict getdef $LocalReadFrom $chatJid $before]
        set own [if {![IsMucChatJid $chatJid]} {jid bare [$client cget -jid]}]
        if {![llength [$messagestore inboundRowsBetween $chatJid $from $ts $own 1]]} return
        if {![dict exists $LocalReadFrom $chatJid]} { dict set LocalReadFrom $chatJid $before }
        # By its id (1.3.0: no -timestamp); a stamp with no row reads nothing.
        set id [$messagestore idAt $chatJid $ts]
        if {$id ne ""} { $self mark_displayed -chat $chatJid -id $id }
    }

    # Whether this device moved the read point of $chatJid (mark_own_read)
    # past messages no mark_displayed has read since (chats.tcl Read, which
    # then reads them though its view moves nothing).
    method ReadUnmarked {chatJid} { dict exists $LocalReadFrom $chatJid }

    # own_id -> held for sends handed to the session and not yet settled:
    # held 1 when the session keeps the stanza for ack or replay (a stream
    # with SM, or no stream yet: its queue waits for the next), 0 when it
    # went out on a stream without SM and nothing keeps it. The session
    # replays what it holds on every later stream, resumed or bound afresh,
    # so only the 0s leave at a fresh <Ready>. Deliberately memory-only:
    # the session's queue lives no longer than this process, so a restart
    # starts empty and a stale row can never look in flight. Pruned as
    # rows settle.
    variable WiredNow
    # own_id -> the aesgcm:// url of an encrypted sticker's fallback copy
    # (PrepareStickerFallback), "" when its upload failed and the sticker
    # goes with its name for a body; StickerPrep holds the own_ids whose
    # upload is under way. Memory-only, as WiredNow: after a restart a
    # sticker still pending uploads its copy again.
    variable StickerFallbacks {}
    variable StickerPrep {}
    # own_id -> 1 while a sent row waits on its XEP-0511 preview (linkmeta
    # WaitFor, SEND_WAIT_MS at most): RowParts builds nothing of it until
    # LinkPreviewReady sends it. Memory-only: after a restart it goes
    # without waiting.
    variable LinkWaits {}
    # own_id -> {chat_jid timestamp} of a send of ours held off the wire in
    # this process: parked for keys (NOT_READY), waiting on its link preview
    # or its sticker's fallback, a forward's file going up again, or held
    # behind one of those. A chat's sends leave in the order they were made
    # behind one of those. A chat's sends leave in the order they were
    # made: a send to a chat with an
    # earlier one held is held too, and the held ones go, oldest first, as
    # each before them leaves or fails (FlushHeld). Memory-only, as
    # WiredNow: after a restart RetryPending sends what is pending in
    # order. Entries whose row is no longer waiting are pruned on sight.
    variable Held {}
    # own_id -> {chat_jid stanza}: a room's private message kept off the
    # wire until this client is in the room (PmHeld). Memory-only.
    variable PmWaiting {}
    # own_id -> 1: a private message muc's gate let through (PmIn), written
    # once without asking it again (PmHeld).
    variable PmPass {}
    # own_id -> 1 for a pending OMEMO send that left the device (not
    # NeverLeft) and that this session's RetryPending (or a room's
    # FlushRoomRetry) has judged, after the archive, to send again: the
    # keys' events may retry it from then on (PendingSends' omemo scopes),
    # not before. Emptied at each fresh stream (OnReady), memory-only.
    variable ArchiveJudged {}
    # chat_jid -> 1 while FlushHeld walks that chat (a send it makes
    # flushes nothing again).
    variable Flushing {}
    # Whether the current stream has SM (the session's sm_enabled, read at
    # each <Ready>/<Resumed>), and whether there is a current stream.
    variable SmHolds 0
    variable Live 0

    method RefreshSmHolds {} {
        set Live 1
        set SmHolds 0
        catch {set SmHolds [string is true -strict [dict get [$client conn status] sm_enabled]]}
    }

    method MarkWired {oid} {
        dict set WiredNow $oid [expr {$SmHolds || !$Live}]
        dict unset Held $oid
    }

    # Hold our row $oid at $ts in $chatJid off the wire (Held).
    method Hold {chatJid oid ts} {
        if {$oid ne "" && $ts ne ""} { dict set Held $oid [list $chatJid $ts] }
    }

    # Whether a held row is still waiting to go: pending or uploading, and
    # not on the wire.
    method StillHeld {chatJid oid} {
        if {[$self IsWired $oid]} { return 0 }
        set row [$messagestore rowByOwnId $chatJid $oid]
        expr {$row ne "" && [dict get $row server_status] in {pending uploading}}
    }

    # Whether a send of ours to $chatJid earlier than $ts (other than $oid)
    # is held off the wire: one made after it must wait behind it.
    method HeldBefore {chatJid ts {oid ""}} {
        dict for {o v} $Held {
            lassign $v c t
            if {$c ne $chatJid || $o eq $oid || $t >= $ts} continue
            if {![$self StillHeld $c $o]} {
                dict unset Held $o
                continue
            }
            return 1
        }
        return 0
    }

    # The held sends to $chatJid go, oldest first, while each can: one
    # still waiting for something of its own (keys, a preview, an upload)
    # keeps the rest behind it. Run when a held row left or failed, and
    # before a fresh send, so a row whose wait ended another way (deleted,
    # confirmed) holds nothing up.
    method FlushHeld {chatJid} {
        if {[dict exists $Flushing $chatJid]} return
        set held {}
        dict for {o v} $Held {
            lassign $v c t
            if {$c eq $chatJid} { lappend held [list $t $o] }
        }
        if {![llength $held]} return
        dict set Flushing $chatJid 1
        try {
            foreach h [lsort -integer -index 0 $held] {
                set o [lindex $h 1]
                if {![dict exists $Held $o]} continue
                if {![$self StillHeld $chatJid $o]} {
                    dict unset Held $o
                    continue
                }
                set row [$messagestore rowByOwnId $chatJid $o]
                # A file still going up holds the rest; its upload sends it.
                if {[dict get $row server_status] ne "pending"} break
                $self RetrySend [dict create chat_jid $chatJid \
                    body [dict get $row body] own_id $o \
                    encryption [dict get $row encryption] \
                    reply_id [dict get $row reply_id] reply_to [dict get $row reply_to] \
                    timestamp [dict get $row timestamp] \
                    omemo_profiles [dict get $row omemo_profiles]]
                if {[dict exists $Held $o]} break
            }
        } finally {
            dict unset Flushing $chatJid
        }
    }
    # Whether a stanza written now is kept by the session for SM's ack or
    # replay (MarkWired's held).
    method WriteHeld {} { expr {$SmHolds || !$Live} }
    method ClearWired {oid} { dict unset WiredNow $oid }
    method IsWired {oid} { return [dict exists $WiredNow $oid] }

    # Per-call cap on demote-and-retry steps; demotion makes progress durable
    # across calls, so the cap only bounds one history call's blast radius.
    typevariable MaxCursorRetries 5

    # Pages one history fill will walk while nothing displayable turns up.
    typevariable MaxFillPages 20

    # Compute (msgType, toJid, fromJid, fromRes) from a chat jid.
    # MUC chats use the `?join` suffix tacky uses internally for the
    # "self as room member" identity.
    method DeriveAddressing {chatJid} {
        if {[string match {*\?join} $chatJid]} {
            set msgType groupchat
            regsub {\?join$} $chatJid {} toJid
            set nick [$self MyNickFor $toJid]
            return [list $msgType $toJid $toJid/$nick ""]
        }
        return [list chat $chatJid \
            [jid bare [$client cget -jid]] \
            [jid resource [$client cget -jid]]]
    }

    # {receipt markers}: whether a message to $chatJid asks for an XEP-0184
    # receipt and XEP-0333 markers. A bare JID's contact is asked both, as
    # any of its devices may answer. A full JID -- a room's private chat
    # (room@service/nick), or one resource -- is asked each only where its
    # caps list the feature, or while they are unknown (no caps, a ver not
    # resolved): XEP-0184 §5.2 and XEP-0333 §3 have the sender find out
    # first and ask nothing of an entity without it.
    method SignalsAsked {chatJid} {
        set res [jid resource $chatJid]
        if {$res eq ""} { return {1 1} }
        set bare [jid bare $chatJid]
        set feats unknown
        if {[$self IsKnownRoom $bare]} {
            if {[catch {$client muc OccupantFeatures $bare $res} feats]} { set feats unknown }
        } elseif {![catch {$client presence resources -jid $bare} rs] && [dict exists $rs $res]} {
            set info [dict get $rs $res client]
            if {$info ne ""} { set feats [list known [dict get $info features]] }
        }
        if {[lindex $feats 0] ne "known"} { return {1 1} }
        set f [lindex $feats 1]
        list [expr {"urn:xmpp:receipts" in $f}] [expr {"urn:xmpp:chat-markers:0" in $f}]
    }

    # What `extra` may not bring into BuildMessageStanza: a ciphertext, an
    # SCE envelope or an
    # XEP-0380 hint, which are the encryption's own and would make one
    # message carry a second, or a plaintext one pass for sealed; and the
    # XEP-0334 hints, which are the server's and this builder's to set -- a
    # <no-store/> would keep an encrypted message out of the archive and
    # offline storage, and inside an envelope no server reads it anyway.
    # Top-level nodes only: a <forwarded/> wrapper's inner message is the
    # original's, whatever it carried.
    proc ForeignExtra {extra} {
        foreach node $extra {
            set tag [dict get $node tag]
            set ns [dict get $node ns]
            if {$tag eq "encrypted"
                    || ($tag eq "envelope" && $ns eq "urn:xmpp:sce:1")
                    || ($tag eq "encryption" && $ns eq "urn:xmpp:eme:0")
                    || $ns eq "urn:xmpp:hints"} {
                return "<$tag xmlns='$ns'/>"
            }
        }
        return ""
    }

    # The OMEMO versions a wire stanza of BuildMessageStanza went out in, for
    # the row's omemo_profiles: the profile of each <encrypted/> it carries
    # (omemo.tcl profileOf), best first -- `v2`, `legacy`, both for a double
    # envelope, or nothing for a stanza in the clear or none at all.
    proc StanzaProfiles {stanza} {
        if {$stanza eq ""} { return {} }
        set ps [lmap n [xsearch $stanza encrypted] {::xmpp::client::omemo::profileOf $n}]
        lmap p {v2 legacy} { if {$p ni $ps} continue; set p }
    }

    # The readable record of an OMEMO wire stanza: the stanza with its
    # ciphertext opened, as a reader of it has it -- the body and, when an
    # OMEMO 2 element went out, the nodes its envelope sealed ($sealed) in
    # place of the <encrypted/> elements, and XEP-0384's fallback <body/>
    # left out; everything that went beside the ciphertext as it went (the
    # XEP-0380 marker, the hints, a 0.3 reader's pointers and share
    # metadata). The decrypted-equivalent of the wire, as an incoming
    # message's record is (omemo.tcl SynthesisePlain).
    proc SealedRecord {stanza body sealed} {
        set kids {}
        set opened 0
        foreach c [dict get $stanza children] {
            switch -- [dict get $c tag] {
                encrypted {
                    if {!$opened} {
                        # The stanza's own <body/>, in its namespace as the
                        # cleartext build wrote it: hosts read it as <body>.
                        lappend kids [j body -body $body] {*}$sealed
                        set opened 1
                    }
                }
                body {}
                default { lappend kids $c }
            }
        }
        dict set stanza children $kids
        return $stanza
    }

    # Build a <message> for an outbound message, in one of two forms:
    #   wire      what goes on the network. OMEMO is the <encrypted/>
    #             payload, XEP-0384's fallback <body/> (FALLBACK_BODY, never
    #             the text), an XEP-0380 marker naming OMEMO and a <store/>
    #             hint. Encrypting can throw TACKY_OMEMO_NOT_READY
    #             (transient - leave pending, retry on <SessionReady>) or
    #             TACKY_OMEMO_TERMINAL (don't retry).
    #   readable  the cleartext record stored in raw_xml (debug). OMEMO keeps
    #             the real body + EME marker and the fallback; never encrypts,
    #             never throws. Once a wire stanza of the message was built
    #             (BuiltRecords), the record is that stanza opened
    #             (SealedRecord): what was sealed, the share as XEP-0448
    #             inside an OMEMO 2 envelope included.
    # Plaintext is identical in both modes.
    #
    #   chatJid  destination chat (peer to OMEMO-encrypt for; wire only)
    #   body     readable text; for a reply, includes the `> quoted` prefix
    #   oid      origin id (= row's own_id); matches the echo/ack back
    #   msgType  'chat' or 'groupchat'
    #   toJid    address the stanza is sent to
    #   encMode  'omemo' or '' for plaintext (caller decides)
    #   replyId  XEP-0461 reply target id, or '' when not a reply
    #   replyTo  author of the replied-to message
    #   fbEnd    length of the quote prefix in $body (XEP-0428 fallback span)
    #   oobUrl   XEP-0066 <x> share url, or '' for no attachment. Cleartext,
    #            so an OMEMO send keeps the url in the encrypted body instead.
    #   share    the attachment dict for SIMS / XEP-0447, or {} for none
    #   extra    ready-made nodes that are the message's own content -- a
    #            forward's <forwarded/> wrapper and its XEP-0428 marker --
    #            appended `#as-is`. Content, not pointers: on an OMEMO wire
    #            they ride inside the envelope with the body and the share,
    #            and never beside the ciphertext, since what they say (the
    #            forwarded text, its author) is exactly what is being
    #            encrypted. The legacy profile has no envelope and drops
    #            them; its reader gets the stand-in body, which says the
    #            same thing as text.
    #   thread   XEP-0201 thread id, or '' for a message on the timeline; a
    #            pointer like <reply/>, and placed like one. threadParent is
    #            its `parent` attribute, the thread this one branched from.
    #   more     a dict of what fewer messages need:
    #            attach_to  ID: a caption (XEP-0367): <attach-to id=ID/> and
    #                       the XEP-0428 whole-body fallback for
    #                       urn:xmpp:sfs:0, pointers placed as <reply/> is
    #                       (inside an OMEMO 2 envelope, beside a legacy
    #                       ciphertext, where anotherim-desktop reads them);
    #            nobody 1:  no <body/> at all (an album's announcement, a
    #                       vote), in the clear only;
    #            outside L: nodes that go beside any encryption, never in it
    #                       (the <store/> hint, https://ns.another.im/push-hint/0);
    #            fallback_body T: the OMEMO fallback body in place of
    #                       FALLBACK_BODY (a sealed album's);
    #
    # OMEMO fail-closed: the wire form encrypts or throws, never cleartext.
    # See security invariant #2 in tacky/xmpp/modules/omemo.tcl.
    method BuildMessageStanza {mode chatJid body oid msgType toJid encMode \
            {replyId ""} {replyTo ""} {fbEnd 0} {replaceId ""} {oobUrl ""} \
            {share {}} {extra {}} {thread ""} {threadParent ""} {more {}}} {
        set omemo   [expr {$encMode eq "omemo"}]
        set encWire [expr {$omemo && $mode eq "wire"}]
        if {$mode eq "wire"} { set BuiltLeftOut {} }
        set foreign [ForeignExtra $extra]
        if {$foreign ne ""} {
            return -code error -errorcode {TACKY_MESSAGE BAD_EXTRA} \
                "BuildMessageStanza: $foreign is not message content"
        }
        # The XEP-0308 correction hint, the XEP-0461 reply pointer and the
        # XEP-0201 thread, built apart because where they go depends on the
        # profile (below).
        set pointers {}
        set replaceNode ""
        set replyNode ""
        set fallbackNode ""
        set threadNode ""
        if {$replaceId ne ""} {
            set replaceNode [j replace -ns urn:xmpp:message-correct:0 -id $replaceId]
            lappend pointers $replaceNode
        }
        if {$replyId ne ""} {
            set replyNode [j reply -ns urn:xmpp:reply:0 -to $replyTo -id $replyId]
            lappend pointers $replyNode
            # XEP-0428: the quote the body starts with. Its offsets index the
            # body it travels with, so under OMEMO 2 it rides inside the
            # envelope beside the cleartext it measures; under the legacy
            # profile beside the ciphertext, where legacy readers look for
            # it, and the ratchet still covers the quote itself.
            if {$fbEnd > 0} {
                set fallbackNode [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                    j body -start 0 -end $fbEnd
                }]
                lappend pointers $fallbackNode
            } elseif {$replaceId ne ""} {
                # A correction of a reply names its reply again (a reader
                # that takes a correction for the whole message keeps the
                # link) and an empty quote: its words are what the composer
                # held, so a `>` line at their start is the author's own,
                # not a quote for the reader to strip.
                set fallbackNode [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                    j body -start 0 -end 0
                }]
                lappend pointers $fallbackNode
            }
        }
        set attachNodes {}
        set attachTo [dict getdef $more attach_to ""]
        if {$attachTo ne ""} {
            set attachNodes [list \
                [j attach-to -ns urn:xmpp:message-attaching:1 -id $attachTo] \
                [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]
            lappend pointers {*}$attachNodes
        }
        set nobody [expr {[string is true -strict [dict getdef $more nobody 0]] && !$omemo}]
        set outside [dict getdef $more outside {}]
        if {$thread ne ""} {
            if {$threadParent ne "" && $threadParent ne $thread} {
                set threadNode [j thread -parent $threadParent -body $thread]
            } else {
                set threadNode [j thread -body $thread]
            }
            # <thread/> is jabber:client, which a child of <message/> inherits
            # on the wire; inside a XEP-0420 envelope every payload names its
            # namespace, so the copy that goes there says so.
            lappend pointers [dict replace $threadNode ns jabber:client]
        }
        # The peer signals: XEP-0085's <active/> (we are here, in the
        # conversation, its section 5.1) and, to a 1:1 peer, the requests
        # for delivery and read markers (XEP-0184/0333); to a room's
        # occupants the request for read markers alone, a
        # groupchat having no receipts (XEP-0184 §5.3), in every room,
        # public ones too: it only asks, and whether an occupant answers is
        # their client's choice (ours answers private rooms alone unless
        # room_markers_public says so, RoomMarkersAllowed), so our readers
        # are counted wherever someone sends them. Not the server's
        # (XEP-0420 section 9: only its Table 2 stands outside an
        # envelope), so under OMEMO 2 they ride inside, where our reader
        # takes them too (omemo.tcl SynthesisePlain), and beside the
        # ciphertext only for a 0.3 reader, which has nowhere else to look.
        set signals {}
        if {[$self WantsActive $chatJid]} {
            lappend signals [j active -ns http://jabber.org/protocol/chatstates]
        }
        if {$msgType eq "chat"} {
            # To a full JID (a room's private chat) only what the partner's
            # caps list, or both while they are unknown (XEP-0184 §5.2:
            # SHOULD NOT request a receipt from an entity known not to
            # support it).
            lassign [$self SignalsAsked $chatJid] askReceipt askMarkers
            if {$askReceipt} { lappend signals [j request -ns urn:xmpp:receipts] }
            if {$askMarkers} { lappend signals [j markable -ns urn:xmpp:chat-markers:0] }
        } elseif {$msgType eq "groupchat"} {
            lappend signals [j markable -ns urn:xmpp:chat-markers:0]
        }
        set encNodes {}
        set pointersInside 0
        set pointersOutside [expr {!$encWire}]
        if {$encWire} {
            # A share rides inside the envelope as XEP-0447 with its XEP-0448
            # key (OMEMO 2 only; the legacy profile has no envelope, and its
            # readers take the aesgcm:// body). The pointers ride inside too,
            # which is where XEP-0420 puts them and the only place a reader
            # following it takes them from (omemo.tcl's SynthesisePlain, ours
            # included). Under the legacy profile `encrypt` leaves the extras
            # out, and the pointers go beside the ciphertext instead -- the
            # one place a legacy reader looks, which is every legacy client's
            # convention and this module's on the way in. So does the share's
            # metadata (`legacyOutside`, below). A double envelope (a peer
            # with a device on the legacy list alone, omemo.tcl EncryptDual)
            # has them in both places: inside for the :2 readers, who take
            # nothing from beside the ciphertext, and beside it for the
            # legacy ones.
            set inside {}
            if {[dict size $share] > 0} {
                set inside [$self EncryptedShareNodes $share]
            }
            # A direct file's body is the share's fallback inside the
            # envelope as it is in the clear (below): a reader that has
            # the share shows its file row alone, not the words beside it.
            # An uploaded file's body inside is its aesgcm:// url, the
            # share's stand-in too: XEP-0447 §3 has the fallback marked whenever
            # there is one, else a reader honouring XEP-0428 might show the url,
            # its key with it, as a caption. Once: a sticker's
            # content brings its own (StickerFallbackWire).
            set shareFile [expr {[llength [lmap n $inside {
                if {[dict get $n tag] ne "file-sharing"} continue; set n }]] > 0}]
            set marked [expr {[llength [lmap n $extra {
                if {[dict get $n tag] ne "fallback" || [xsearch $n -get @for] ne "urn:xmpp:sfs:0"} continue
                set n }]] > 0}]
            if {[dict size $share] > 0 && ([dict getdef $share p2p 0] || $shareFile) && !$marked} {
                lappend inside [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]
            }
            # XEP-0466's timer is content too (its section 5: in the wrapper
            # when there is one), so the server does not learn it from an
            # OMEMO 2 message; the copy a 0.3 reader needs goes beside the
            # ciphertext at the write (WriteOrFail).
            set ttl [$self SendTimer $chatJid $oid $more]
            if {$ttl > 0} { lappend inside [ephemeral::node $ttl] }
            set encNodes [$client omemo encrypt_message $chatJid $body \
                [list {*}$inside {*}$extra {*}$pointers {*}$signals]]
            # Whom a room send leaves out, for the row (BuiltLeftOut).
            set BuiltLeftOut [$client omemo last_left_out]
            set profiles [lmap n $encNodes {::xmpp::client::omemo::profileOf $n}]
            dict unset BuiltProfiles $oid
            dict set BuiltProfiles $oid $profiles
            while {[dict size $BuiltProfiles] > $MaxBuiltProfiles} {
                DropOldestKey BuiltProfiles
            }
            set pointersInside [expr {"v2" in $profiles}]
            set pointersOutside [expr {"legacy" in $profiles}]
            # What the envelope holds beside the body, for the record: the
            # nodes handed to encrypt_message when an OMEMO 2 element went
            # out (0.3 seals the body alone).
            set sealed [expr {$pointersInside
                ? [list {*}$inside {*}$extra {*}$pointers {*}$signals] : {}}]
        } elseif {$omemo && [dict exists $BuiltRecords $oid]} {
            # The readable record of a message whose wire stanza was built:
            # that stanza with its ciphertext opened (SealedRecord), so
            # View XML shows what was sealed, not a build of its own.
            return [dict get $BuiltRecords $oid]
        }
        # The legacy profile has no envelope, so a share's metadata would
        # never reach the peer: a voice note would arrive as a bare file. It
        # rides beside the ciphertext
        # as the pointers do -- the metadata alone: no thumbnail (its bytes
        # would be the picture in clear), no hash (a fingerprint of the
        # plaintext), and no source, since the source is the aesgcm:// body
        # the ratchet covers and a reader takes it from there (omemo.tcl
        # LEGACY_OUTSIDE). The server learns the name and the size of a
        # file whose upload it already saw.
        #
        # Not as XEP-0447, though: a reader of that XEP takes any
        # <file-sharing/> as the whole story -- Dino's HTTP-file reader
        # steps aside for one, and its SFS reader, finding no source, keeps
        # nothing -- and the sourceless share meant for our own readers would
        # leave it with the body as text. So an uploaded share's metadata rides as
        # XEP-0385 SIMS (`LegacySimsNode`), which the legacy readers we
        # know ignore in favour of the aesgcm:// body, and our own reader
        # takes with the body as its source (ExtractSimsAttachments).
        #
        # A direct file's announcement under the legacy profile carries
        # its body alone, the text saying a file was offered: the receiver's
        # row is the one its session-initiate made, as Conversations makes
        # it, and nothing of the file stands beside the ciphertext. Only
        # the bare XEP-0358 <jinglepub/> does (no name, no size, no type:
        # the session id the initiate already showed the server), so the
        # device the session went to puts the message's ids on that row
        # rather than showing the text beside it (MergeP2pAnnouncement).
        #
        # The installation setting `legacy_file_metadata` (since 1.2.1; off
        # unless "1") chooses: off, nothing of an uploaded share stands beside
        # a legacy ciphertext, its aesgcm:// body alone, so a 0.3 reader shows
        # a file with no name and a voice note as a plain file. At "1", the
        # name, the size, the media type and a note's length go in the clear,
        # to the peer's server and into both archives. Our own server learns
        # the size and the kind, not the name, from the upload slot request
        # (upload_hidden_slot `name`). A direct file's bare <jinglepub/> names
        # no file (the session id alone) and is sent whatever the setting says.
        set legacyShare [expr {$encWire && [dict size $share] > 0 && $pointersOutside}]
        set legacyOutside [expr {$legacyShare && [$self LegacyFileMetadata]}]
        set stanza [j message -to $toJid -type $msgType -id $oid {
            # XEP-0359: the id a room or an archive keeps for us is its own
            # stanza-id; the origin-id is ours, the same on every copy (the
            # echo, the carbon, the archive's), and what dedup and a peer's
            # reference hold on to. The server's business, so it stays
            # outside an OMEMO envelope (omemo.tcl SERVER_SIDE).
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            # A MUC PM (room@muc/nick, the only chat JID with a resource)
            # says so with an empty muc#user <x/> (XEP-0045 §7.5): what a
            # server goes by for its carbons and archive, and what the
            # occupant's client files it under. The server's business, so
            # never inside an envelope.
            if {$msgType eq "chat" && [string first / $chatJid] >= 0} {
                j x -ns http://jabber.org/protocol/muc#user
            }
            if {$replaceNode ne "" && $pointersOutside} { j #as-is $replaceNode }
            if {$encWire} {
                # Legacy first, then :2, as the old stack sent a double
                # envelope; a reader picks its own (omemo.tcl FindEncrypted).
                foreach encNode $encNodes { j #as-is $encNode }
                # XEP-0384's fallback: a client that cannot read
                # OMEMO shows this text rather than nothing, and a server
                # or push service that only counts messages with a body
                # sees one. Our own reader never shows it: the decrypted
                # text replaces it, or a placeholder does when the payload
                # does not open (omemo.tcl SynthesisePlain). A message with
                # no payload -- a heal, a heartbeat, a key transport -- is
                # omemo.tcl's and has none.
                j body -body [dict getdef $more fallback_body $::xmpp::client::omemo::FALLBACK_BODY]
                # XEP-0380: the marker naming the method, OMEMO 2's whenever
                # the :2 element is there, else 0.3's. Our own reader goes
                # by the <encrypted/> and never reads the marker beside it
                # (omemo.tcl ForeignEncryption). No name: both namespaces
                # are XEP-0380's own, for which it says none is sent.
                j encryption -ns urn:xmpp:eme:0 -namespace \
                    [::xmpp::client::omemo::ns [expr {$pointersInside ? "v2" : "legacy"}]]
                # XEP-0334: keep it, archive and offline storage alike.
                j store -ns urn:xmpp:hints
            } else {
                # The readable record keeps its marker and the real text.
                # Nothing is encrypted here: the marker names the profile
                # the wire stanza of this message went out in, built just
                # before it (BuiltProfiles), OMEMO 2's whenever its element
                # was there as on the wire; 0.3's for a
                # record written before any wire stanza (an upload's,
                # which RetrySend rewrites once the wire is built).
                if {$omemo} {
                    j encryption -ns urn:xmpp:eme:0 -namespace \
                        [::xmpp::client::omemo::ns [expr {
                            "v2" in [dict getdef $BuiltProfiles $oid {}] ? "v2" : "legacy"}]]
                }
                if {!$nobody} { j body -body $body }
            }
            if {$pointersOutside} {
                foreach n $attachNodes { j #as-is $n }
            }
            foreach n $outside { j #as-is $n }
            if {$replyId ne "" && $pointersOutside} {
                j #as-is $replyNode
                if {$fallbackNode ne ""} { j #as-is $fallbackNode }
            }
            if {$threadNode ne "" && $pointersOutside} { j #as-is $threadNode }
            # Never beside a ciphertext: under OMEMO the url is the
            # encrypted body's, and a cleartext copy would give it away.
            if {$oobUrl ne "" && !$encWire} {
                j x -ns jabber:x:oob { j url -body $oobUrl }
                # XEP-0428: a body that is the url stands in for the OOB,
                # as for the XEP-0447 share below. Not an
                # aesgcm:// one's, which file_never_plain sends as it is.
                if {!$nobody && $body eq $oobUrl && ![is_media_key_url $oobUrl]} {
                    j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body }
                }
            }
            # The content nodes the caller brought (`extra`); on an OMEMO
            # wire they went inside the envelope above.
            if {!$encWire} {
                foreach node $extra { j #as-is $node }
            }
            # A file sent directly (XEP-0447 with a Jingle source): the
            # share whose one source is the session, as XEP-0358's
            # <jinglepub/>, the thumbnail's bytes beside it as an upload's
            # are, and the body as the fallback -- no OOB, no SIMS, since
            # there is no url to fetch.
            if {[dict size $share] > 0 && [dict getdef $share p2p 0] && !$encWire} {
                foreach node [$self P2pShareNodes $share] { j #as-is $node }
                j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
            }
            if {$legacyShare && [dict getdef $share p2p 0]} {
                j #as-is [jinglepub_node $share]
            } elseif {$legacyOutside} {
                j #as-is [$self LegacySimsNode $share]
            }
            # XEP-0385, beside the OOB rather than instead of it. A client
            # that reads SIMS gets the name, the size, the media type and the
            # thumbnail; one that does not sees the same share it always saw,
            # which is why the <body> and the <x/> above stay exactly as they
            # were. `ExtractAttachments` prefers this one on the way back in.
            if {[dict size $share] > 0 && ![dict getdef $share p2p 0] && !$encWire
                    && !$omemo && [is_media_key_url [dict getdef $share url ""]]} {
                # An encrypted share without OMEMO (file_never_plain, since
                # 1.2.9): the aesgcm:// body and OOB, and at most the
                # metadata a legacy OMEMO share would carry beside its
                # ciphertext (legacy_file_metadata) and, since 1.3.0, the
                # host's tiny PNG (thumb_tiny_parts: at most 32 px and 2 KiB)
                # with the original's pixel size. The key travels in the
                # clear in this same message, so a ~1 KB 32 px picture
                # leaks nothing new. Never the JPEG thumbnail, whose bytes
                # are the picture, nor the plaintext's hash, nor a XEP-0447
                # or SIMS source repeating the key. As SIMS, sourceless, not
                # a sourceless XEP-0447 (see `legacyOutside` above): Dino
                # keeps to the body, our reader takes the body as its
                # source (ExtractSimsAttachments) and the PNG as att.thumb.
                set meta [$self LegacyFileMetadata]
                set tiny [thumb_tiny_parts [dict getdef $share thumb_png ""]]
                if {$meta || [llength $tiny]} {
                    j #as-is [$self LegacySimsNode $share $meta $tiny]
                }
            } elseif {[dict size $share] > 0 && ![dict getdef $share p2p 0] && !$encWire} {
                # `#as-is`, because `j` accumulates into its *caller's* frame:
                # a method emitting `j` calls of its own builds a detached node
                # and appends nothing here. Which is what `#as-is` is for --
                # the OMEMO payload above arrives the same way. The file's
                # sha-256 is read once, for both <file/>s.
                dict set share sha256 [$self ShareHash $share]
                foreach shareNode [$self ShareNodes $share] {
                    j #as-is $shareNode
                }
                # XEP-0447 beside both, for the same reason as SIMS beside the
                # OOB: a reader of this one gets the metadata and the
                # thumbnail, everyone else sees what they always saw. The
                # <body> is the url, so XEP-0428 says so to this one's readers.
                j #as-is [$self SfsNode $share "" 1 1]
                j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
            }
            # The peer signals (above): in the clear only without an
            # envelope, or for a 0.3 reader of this message.
            if {$pointersOutside} {
                foreach n $signals { j #as-is $n }
            }
        }]
        if {$encWire} {
            dict unset BuiltRecords $oid
            dict set BuiltRecords $oid [SealedRecord $stanza $body $sealed]
            while {[dict size $BuiltRecords] > $MaxBuiltProfiles} {
                DropOldestKey BuiltRecords
            }
        }
        return $stanza
    }

    # The SIMS <reference> and, when there is a thumbnail, the XEP-0231 <data/>
    # carrying its bytes -- as a list of ready-made nodes for the caller to
    # insert with `j #as-is`.
    #
    # The thumbnail is re-checked here rather than trusted from the row: this
    # is the last point before a wire, and `thumb_data_parts` refuses anything
    # that is not base64 of a type we would have rendered ourselves.
    method ShareNodes {share} {
        set share [dict merge {thumb "" thumb_width 0 thumb_height 0 desc ""} $share]
        lassign [$self ThumbParts $share] cid tMime tData
        set url  [dict get $share url]
        set name [dict get $share name]
        set mime [dict get $share mime]
        set size [dict get $share size]
        set desc [dict get $share desc]
        # XEP-0385 4.1: the file's hash, the one SfsNode carries (interop
        # C13), and its description.
        set hash [$self ShareHash $share]
        set nodes [list [j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    if {$mime ne ""} { j media-type -body $mime }
                    if {$name ne ""} { j name -body $name }
                    if {[string is entier -strict $size]} { j size -body $size }
                    if {$desc ne ""} { j desc -body $desc }
                    if {$hash ne ""} { j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $hash }
                    if {$cid ne ""} {
                        # width/height are optional in XEP-0264, so a sender
                        # that did not measure says nothing rather than 0.
                        set dims {}
                        foreach {opt key} {-width thumb_width -height thumb_height} {
                            set v [dict get $share $key]
                            if {[string is entier -strict $v] && $v > 0} {
                                lappend dims $opt $v
                            }
                        }
                        j thumbnail -ns urn:xmpp:thumbs:1 -uri "cid:$cid" \
                            -media-type $tMime {*}$dims
                    }
                    if {[dict getdef $share kind ""] eq "animation"} { j #as-is [AnimationNode] }
                }
                j sources {
                    j reference -ns urn:xmpp:reference:0 -type data -uri $url
                }
            }
        }]]
        if {$cid ne ""} {
            lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
        }
        return $nodes
    }

    # The share's metadata beside a legacy ciphertext (BuildMessageStanza's
    # `legacyOutside`): XEP-0385 with the name, the size, the media type and
    # a note's <length/>, and nothing else -- no thumbnail (its bytes would
    # be the picture in clear; a share in the clear's tiny PNG, $tiny below,
    # aside), no <sources/> (the source is the aesgcm://
    # body the ratchet covers; ExtractSimsAttachments takes it from there).
    # SIMS rather than XEP-0447 because a reader of that XEP treats any
    # <file-sharing/> as the share and, finding no source, shows nothing but
    # the body's text (Dino).
    #
    # SIMS has no disposition, and our reader takes a sourceless SIMS that
    # carries a <length/> as a note (ExtractSimsAttachments). So the length
    # goes only with a note: a clip or a song sent with its running time
    # (the hosts measure every video's) would otherwise come back to our
    # own readers as a video note or a voice note.
    # The installation setting legacy_file_metadata (BuildMessageStanza's
    # `legacyOutside`): "1" puts an uploaded share's metadata beside a
    # legacy ciphertext; unset or anything else keeps it back.
    method LegacyFileMetadata {} {
        set v ""
        catch {set v [tacky_setting_get $client legacy_file_metadata 0]}
        expr {$v eq "1"}
    }

    # The installation setting file_never_plain (since 1.2.9; "0" off,
    # unset or anything else on): every file we upload is encrypted
    # (XEP-0454), its aesgcm:// url carrying the key, in a chat without
    # OMEMO too -- one-to-one, a room, a channel -- so the server keeps
    # no file in the clear. Without OMEMO the url, key and all, goes in
    # the clear: it keeps the file from the server's disk, not from
    # whoever reads the message (the server's operator included). Off,
    # such a chat uploads in the clear.
    method NeverPlainFiles {} {
        set v ""
        catch {set v [tacky_setting_get $client file_never_plain 1]}
        expr {$v ne "0"}
    }

    # Whether a file sent in a chat of $encMode goes up encrypted: under
    # OMEMO, else as file_never_plain says.
    method UploadEncrypt {encMode {chatJid ""}} {
        expr {$encMode eq "omemo" || [$self NeverPlainFiles]}
    }

    # How much of an encrypted file's name and type its upload slot hides
    # (`file upload -hide`, upload_hidden_slot; since 1.3.0): `1` all of
    # it -- a random name with no
    # extension and application/octet-stream -- for a message of
    # OMEMO 2 alone (omemo EnvelopeAlone), whose envelope carries the name
    # and type; `name` the name alone, the random name keeping the file's
    # extension and the slot its type, for an OMEMO message any device gets
    # under 0.3 (or whose lists are not all known yet): 0.3 seals the body
    # alone, and Conversations and Gajim tell a picture only by the url's
    # extension and the type the server serves; `0` nothing, for a file
    # encrypted only by file_never_plain in a chat with neither, whose
    # message goes in the clear with the url as the file's only name.
    method UploadHide {encMode {chatJid ""}} {
        if {$encMode ne "omemo"} { return 0 }
        if {$chatJid ne "" && ![catch {$client omemo EnvelopeAlone $chatJid} alone] && $alone} {
            return 1
        }
        return name
    }

    # UploadHide for a file sent to $chatJid by the chat's mode now (a
    # forward's, a sticker's fallback).
    method UploadHideNow {chatJid} {
        lassign [$self DeriveAddressing $chatJid] msgType
        $self UploadHide [$self OutgoingEncMode $chatJid $msgType] $chatJid
    }

    # The chat `file upload -peer` is told, for a file that goes to the
    # chat's gateway's own upload service when it has one (since 1.2.11):
    # a chat with no encryption of its own. That upload is in the clear
    # whatever file_never_plain says -- the gateway is the recipient's
    # side, and nothing of the file lands on our server; an OMEMO chat's
    # file goes encrypted to our own service
    # as ever, since the gateway could not read the message that carries
    # its key.
    method UploadPeer {chatJid encMode} {
        if {$encMode eq ""} {string cat $chatJid}
    }

    # $meta 0 leaves the metadata out (an encrypted share in the clear
    # with legacy_file_metadata off). $tiny, a {base64 width height} of
    # thumb_tiny_parts, adds that PNG inline as the <file/>'s XEP-0264
    # thumbnail, with the original's XEP-0446 <width/> and <height/> when
    # the share knows them, so a reader draws the blurred preview in the
    # bubble's real box: only for the share file_never_plain sends in a
    # chat without OMEMO, whose key is in the clear beside it.
    method LegacySimsNode {share {meta 1} {tiny {}}} {
        set share [dict merge {url "" name "" mime "" size "" duration 0 kind "" \
            width 0 height 0} $share]
        set name [dict get $share name]
        set mime [dict get $share mime]
        set size [dict get $share size]
        set duration [expr {[dict get $share kind] in {voice video_note} ? [dict get $share duration] : 0}]
        return [j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    if {$meta} {
                        if {$mime ne ""} { j media-type -body $mime }
                        if {$name ne ""} { j name -body $name }
                        if {[string is entier -strict $size]} { j size -body $size }
                        if {[string is entier -strict $duration] && $duration > 0} {
                            j length -body $duration
                        }
                    }
                    if {[llength $tiny]} {
                        foreach key {width height} {
                            set v [dict get $share $key]
                            if {[string is entier -strict $v] && $v > 0} { j $key -body $v }
                        }
                        lassign $tiny pngB64 pngW pngH
                        j thumbnail -ns urn:xmpp:thumbs:1 -uri "data:image/png;base64,$pngB64" \
                            -media-type image/png -width $pngW -height $pngH
                    }
                    if {$meta && [dict get $share kind] eq "animation"} { j #as-is [AnimationNode] }
                }
            }
        }]
    }

    # The XEP-0264 thumbnail a share carries, as {cid mime base64}, or {} when
    # it has none or nothing we would render (thumb_data_parts refuses the
    # rest). Re-checked here rather than trusted from the row: this is the
    # last point before a wire.
    method ThumbParts {share} {
        set share [dict merge {thumb ""} $share]
        lassign [thumb_data_parts [dict get $share thumb]] tMime tData
        if {$tData eq ""} { return {} }
        return [list [::tacky::bob::cid [binary decode base64 $tData]] $tMime $tData]
    }

    # XEP-0447 <file-sharing/>: XEP-0446 metadata -- media type, name, size,
    # the sha-256 when the file is ours to read (XEP-0300, base64), the
    # thumbnail by cid -- and one source: the url as <url-data/> (XEP-0103),
    # or, when $encrypted is a node, that XEP-0448 <encrypted/> in its place.
    # The thumbnail's bytes are not here: the caller that put the <data/>
    # beside SIMS already has them on the stanza, and the encrypted caller
    # adds its own inside the envelope. $withSources 0 leaves the
    # <sources/> out: the share beside a legacy ciphertext, whose source is
    # the body (BuildMessageStanza's `legacyOutside`). $dataThumb 1 names
    # the thumbnail a second time, inline as a data: URI when it is small
    # (an album announcement's, an upload's in the clear or sealed).
    method SfsNode {share {encrypted ""} {withSources 1} {dataThumb 0}} {
        set share [dict merge {thumb_width 0 thumb_height 0 kind "" type file path "" \
            url "" name "" mime "" size "" duration 0 date 0 desc "" width 0 height 0 \
            sfs_id ""} $share]
        lassign [$self ThumbParts $share] cid tMime
        set url  [dict get $share url]
        set name [dict get $share name]
        set mime [dict get $share mime]
        set size [dict get $share size]
        set hash [$self ShareHash $share]
        # The thumbnail inline as well, when it is small: at most 16 KiB
        # (21848 base64 characters), the cap MergeThumbnail reads with. An
        # album announcement's (anotherim-desktop reads data: URIs only) and,
        # an upload's share in the clear and inside the OMEMO 2
        # envelope: Dino and Kaidan draw a data: thumbnail and no cid: one.
        set dataUri ""
        if {$dataThumb} {
            lassign [thumb_data_parts [dict getdef $share thumb ""]] dMime dData
            if {$dData ne "" && [string length $dData] <= 21848} {
                set dataUri "data:$dMime;base64,$dData"
            }
        }
        # XEP-0264's optional width and height, for either thumbnail.
        set dims {}
        foreach {opt key} {-width thumb_width -height thumb_height} {
            set v [dict get $share $key]
            if {[string is entier -strict $v] && $v > 0} { lappend dims $opt $v }
        }
        # The host's small PNG (thumb_png, thumb_png_parts) first, wherever
        # this share names a thumbnail at all: Dino 0.5 draws only a
        # data:image/png one, the first it reads (interop #66). Never where
        # no JPEG thumbnail goes: an aesgcm:// share in the clear carries
        # only a tiny PNG, in SIMS (BuildMessageStanza, LegacySimsNode).
        set png {}
        if {$cid ne ""} {
            set png [thumb_png_parts [dict getdef $share thumb_png ""]]
        }
        # `inline` is what a reader draws in place -- a picture, a voice or
        # video note -- and `attachment` a file it offers to save.
        set inline [expr {[dict get $share type] eq "image" \
            || [dict get $share kind] in {voice video_note}}]
        set disposition [expr {$inline ? "inline" : "attachment"}]
        # XEP-0447's id: what a later <sources/> for this file names
        # (SendLateSources, and a reader's ParseLateSources).
        set idAttr [expr {[dict get $share sfs_id] ne "" ? [list -id [dict get $share sfs_id]] : {}}]
        return [j file-sharing -ns urn:xmpp:sfs:0 -disposition $disposition {*}$idAttr {
            j file -ns urn:xmpp:file:metadata:0 {
                if {$mime ne ""} { j media-type -body $mime }
                if {$name ne ""} { j name -body $name }
                # XEP-0446: the file's date (XEP-0082), its description, and
                # an image's or a video's size in pixels, when known.
                set date [dict get $share date]
                if {[string is entier -strict $date] && $date > 0} {
                    j date -body [clock format $date -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                }
                if {[dict get $share desc] ne ""} { j desc -body [dict get $share desc] }
                foreach key {width height} {
                    set v [dict get $share $key]
                    if {[string is entier -strict $v] && $v > 0} { j $key -body $v }
                }
                if {[string is entier -strict $size]} { j size -body $size }
                # XEP-0446 <length/>: a note's or a clip's running time in
                # milliseconds, so a reader draws a player with its length
                # before fetching anything (`ExtractSfsAttachments` reads it).
                set duration [dict get $share duration]
                if {[string is entier -strict $duration] && $duration > 0} {
                    j length -body $duration
                }
                if {$hash ne ""} { j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $hash }
                if {[llength $png]} {
                    lassign $png pngB64 pngW pngH
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri "data:image/png;base64,$pngB64" \
                        -media-type image/png -width $pngW -height $pngH
                }
                if {$cid ne ""} {
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri "cid:$cid" \
                        -media-type $tMime {*}$dims
                }
                if {$dataUri ne ""} {
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri $dataUri \
                        -media-type $dMime {*}$dims
                }
                if {[dict get $share kind] eq "animation"} { j #as-is [AnimationNode] }
            }
            # A directly sent file's one source is its Jingle session
            # (XEP-0447 §2.1's <jinglepub/>): its bytes went to one device.
            if {$withSources && [dict getdef $share p2p 0]} {
                j sources { j #as-is [jinglepub_node $share] }
            } elseif {$withSources} {
                j sources {
                    if {$encrypted ne ""} {
                        j #as-is $encrypted
                    } else {
                        j url-data -ns http://jabber.org/protocol/url-data -target $url
                    }
                }
            }
        }]
    }

    # A share's sha-256 (base64): the hash the send took (an album's, a
    # host's for a url file), else the file's own when it is ours to read,
    # else "" (XEP-0447 allows a share without one).
    method ShareHash {share} {
        set hash [dict getdef $share sha256 ""]
        set path [dict getdef $share path ""]
        if {$hash eq "" && $path ne "" && [file isfile $path]} {
            catch { set hash [sha256_file_b64 $path] }
        }
        return $hash
    }

    # XEP-0448: the <encrypted/> source for a share whose url is aesgcm://
    # -- the key and iv in its fragment become base64 children, the https
    # form of the url the inner source. "" for any other url.
    # An aescbc:// url (a Kaidan share forwarded, file.tcl) goes back out as
    # the aes-256-cbc-pkcs7 source it came as.
    method EsfsSource {aesgcmUrl} {
        set cipher urn:xmpp:ciphers:aes-256-gcm-nopadding:0
        set parsed [aesgcm_parse $aesgcmUrl]
        if {$parsed eq ""} {
            set parsed [aescbc_parse $aesgcmUrl]
            set cipher urn:xmpp:ciphers:aes-256-cbc-pkcs7:0
        }
        if {$parsed eq ""} { return "" }
        lassign $parsed httpsUrl iv key
        set keyB64 [binary encode base64 $key]
        set ivB64  [binary encode base64 $iv]
        return [j encrypted -ns urn:xmpp:esfs:0 -cipher $cipher {
            j key -body $keyB64
            j iv -body $ivB64
            j sources -ns urn:xmpp:sfs:0 {
                j url-data -ns http://jabber.org/protocol/url-data -target $httpsUrl
            }
        }]
    }

    # A direct file's share (XEP-0447 with its <jinglepub/> source) and,
    # when it has a thumbnail, the XEP-0231 <data/> with its bytes, as an
    # uploaded share's stanza carries them: in the clear in a plain chat,
    # inside the OMEMO 2 envelope in an encrypted one, where they are the
    # only way the picture reaches a JET receiver (whose session-initiate
    # names no thumbnail, the description crossing the server in clear).
    method P2pShareNodes {share} {
        set nodes [list [$self SfsNode $share]]
        lassign [$self ThumbParts $share] cid tMime tData
        if {$cid ne ""} {
            lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
        }
        return $nodes
    }

    # What rides inside the OMEMO 2 envelope beside the aesgcm:// body: the
    # XEP-0447 share with its XEP-0448 source, and the thumbnail's bytes --
    # encrypted with the rest, so nothing of the picture is in the clear.
    # {} for a share that is not an aesgcm:// one, which has no key to carry
    # (a forward of one into an OMEMO chat describes it itself: ForwardWire).
    method EncryptedShareNodes {share} {
        if {[dict getdef $share p2p 0]} {
            return [$self P2pShareNodes $share]
        }
        set enc [$self EsfsSource [dict get $share url]]
        if {$enc eq ""} { return {} }
        set nodes [list [$self SfsNode $share $enc 1 1]]
        lassign [$self ThumbParts $share] cid tMime tData
        if {$cid ne ""} {
            lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
        }
        return $nodes
    }

    # Intended encryption for a fresh outbound message to $chatJid:
    # 'omemo' when it's a 1:1 chat with OMEMO enabled for that peer, or a
    # room's groupchat with OMEMO on for the room (omemo.tcl: a
    # members-only, non-anonymous room, on unless switched off), else ''
    # (plaintext). The omemo module owns the per-chat toggle.
    # The chat with oneself (Saved messages) is no
    # exception: the omemo module seals every message for the sending
    # device too (its session with itself), so a device with no other
    # still encrypts a note to itself, and a send that cannot be sealed
    # fails -- never goes in clear on a guess: an error and a retry.
    method OutgoingEncMode {chatJid msgType} {
        if {$msgType in {chat groupchat} && [$client omemo IsEnabled $chatJid]} {
            return omemo
        }
        return ""
    }

    # Whether a chat JID is the account's own bare JID: the chat with oneself.
    method IsSelfChat {chatJid} {
        return [expr {[jid norm [jid bare $chatJid]] eq
            [jid norm [jid bare [$client cget -jid]]]}]
    }

    # Durable message send — store before transmit, confirm on echo/ack.
    #
    # 1. Generate a unique ID, build the stanza (may need OMEMO).
    # 2. Persist to DB. server_status='pending' if we wrote to the wire
    #    or expect to retry; 'failed' if the build said TERMINAL.
    # 3. Emit <New> so the GUI can display immediately (optimistic).
    # 4. Write stanza to server if one exists.
    #
    # OMEMO cold-cache path: encrypt throws TACKY_OMEMO_NOT_READY,
    # message persists pending without going on the wire, warming runs
    # in the background, OnOmemoSessionReady drives a retry. Reuses
    # the existing pending-row machinery rather than a separate
    # outbox/queue.
    #
    # Confirmation (pending → "", server has it) happens via two paths:
    #   MUC:  server echoes the message back with our id; the echo hits
    #         `ingestLive`, where `reconcile` finds the pending row and
    #         flips it to ''.
    #   1:1:  SM ack confirms the server received the stanza; `OnSmAck`
    #         calls `confirmByOwnIds` on the messagestore.
    # Both paths emit <Status> so the GUI can show the checkmark.
    #
    # On reconnect, `RetryPending` resends any still-pending messages
    # with the same id, so the echo/ack cycle can complete.
    #
    # -thread $id ?-thread_parent $id? puts the message in a XEP-0201 thread
    # (THREADS.md §2). A message in a thread replies to the thread's root --
    # the message whose id the thread id is, when it is stored here -- unless
    # the caller named a -reply_to_id of its own: a reader without threads
    # then sees it as a reply to the message it belongs under, and one with
    # XEP-0428 alone sees the quote.
    #
    # -mentions {{begin B end E uri xmpp:...} ...} marks mentions:
    # code-point offsets into -body, end exclusive, each naming who is
    # mentioned by an xmpp: URI (a contact's bare JID, a room occupant's
    # room@service/nick). They are checked before anything is stored (an
    # error names the first that is out of the body or not an xmpp: JID),
    # stored with the row, and sent with the offsets moved past a reply's
    # quote, which the wire body starts with: each as a XEP-0372
    # <reference type='mention'/> and, since 1.0.5, a XEP-0513 <mention/>
    # beside it naming the person by the caller's occupant_id or jid, else
    # by the occupant id of whoever is in the room under the uri's nick
    # (where the room vouches for ids), else by their real JID (where the
    # room shows it), else, for a uri that names no room occupant, by its
    # bare JID; a room occupant known by none of these gets the reference
    # alone (ResolveMentions). kind `everyone` and kind `role` (role
    # moderator, participant or visitor) mention the room or a role in it
    # as XEP-0513 groups (#channel, #moderators, ...), with no reference:
    # their begin and end are optional (none, or 0 and 0, marks no span)
    # and so is their uri, which the row keeps as xmpp:<room>; outside a
    # room they are an error. noping and active are read off what arrives,
    # never sent.
    #
    # Answers the stored row's timestamp (the key its <New> carries), so a
    # host can match the bubble it drew while waiting.
    tackymethod send {args} {
        set args [$self RowArgs $args 0 -reply_to_id -reply_ts]
        array set opts {-mentions {} -silent 0 -at "" -link_preview 1}
        array set opts $args
        CheckThreadParent opts
        # XEP-0439: the buttons the message offers, checked
        # before anything is stored (QuickFromArgs).
        set quick [QuickFromArgs send [if {[info exists opts(-responses)]} {string cat $opts(-responses)}] \
            [if {[info exists opts(-actions)]} {string cat $opts(-actions)}]]
        array unset opts -responses
        array unset opts -actions
        set quick [$self QuickRoute send $opts(-chat) $quick opts]
        # XEP-0511 (linkmeta.tcl): 0 sends no preview of a link in the body.
        set linkPreview [expr {![string is boolean -strict $opts(-link_preview)]
            || $opts(-link_preview)}]
        unset opts(-link_preview)
        set silent [expr {[string is true -strict $opts(-silent)] && $opts(-silent)}]
        # Scheduled (schedule.tcl): refused now when the chat cannot be.
        set at $opts(-at)
        if {$at ne "" && $at != 0} {
            $client schedule Check $opts(-chat) $at
        } else {
            set at ""
        }
        set private [$self PrivateChat $opts(-chat)]
        if {$private ne ""} { return [$client $private Send {*}[ReplyTsOut [array get opts]]] }
        set opts(-mentions) [XmlTextMentions $opts(-body) $opts(-mentions)]
        set opts(-body) [XmlText $opts(-body)]
        # An encrypted Matrix chat (matrix.tcl): Megolm through its gateway.
        if {[$self MatrixRoutes $opts(-chat)]} {
            return [$client matrix Send {*}[ReplyTsOut [array get opts]]]
        }
        set mentions [$self ResolveMentions $opts(-chat) \
            [CheckMentions $opts(-body) $opts(-mentions)]]

        set ts [tacky::clock microseconds]
        set oid [new_wire_id]

        lassign [$self DeriveAddressing $opts(-chat)] \
            msgType toJid fromJid fromRes

        set replyId ""
        set replyTo ""
        set wireBody $opts(-body)
        set fbEnd 0
        set encMode [$self OutgoingEncMode $opts(-chat) $msgType]
        set thread [if {[info exists opts(-thread)]} {string cat $opts(-thread)}]
        set threadParent [if {[info exists opts(-thread_parent)]} {string cat $opts(-thread_parent)}]
        if {$thread ne "" && (![info exists opts(-reply_ts)] || $opts(-reply_ts) eq "")} {
            set root [$messagestore rowByTarget $opts(-chat) $thread]
            if {$root ne ""} { set opts(-reply_ts) [dict get $root timestamp] }
        }
        if {[info exists opts(-reply_ts)] && $opts(-reply_ts) ne ""} {
            lassign [$self BuildReplyTarget $opts(-chat) $opts(-reply_ts)] \
                replyId replyTo quoteBody quoteEnc
            # The quote goes out under OMEMO too: the encrypted body starts
            # with it, and its XEP-0428 fallback rides with the pointers
            # (inside the OMEMO 2 envelope; BuildMessageStanza), so a reader
            # without XEP-0461 still sees what is answered. A reply in the
            # clear to an encrypted message quotes nothing of it (the app's
            # QA, BUG_89: the quote put the words, or a file's aesgcm:// URL
            # with its key, on the server); its <reply/> alone says what is
            # answered. Nor is anything quoted when there is nothing to say.
            if {$replyId ne "" && $quoteBody ne ""
                    && ($encMode ne "" || $quoteEnc eq "")} {
                lassign [reply::quote $quoteBody] quote fbEnd
                set wireBody $quote$opts(-body)
            }
        }
        # A caption (internal -attach_ts, SendAttachTail and set_caption):
        # attached to our media row at that stamp by the id it is known by
        # (XEP-0367: its stanza-id in a room, else its origin-id), its row
        # folded into that one. Under encryption the push hint goes beside
        # the envelope, where the push service can read it.
        set attachTs [if {[info exists opts(-attach_ts)]} {string cat $opts(-attach_ts)}]
        set attachRef ""
        set more {}
        if {$attachTs ne ""} {
            set target [$self MessageRowAt $opts(-chat) $attachTs]
            if {$target ne ""} {
                set attachRef [if {[IsRoomChatJid $opts(-chat)]} {
                    dict get $target server_id
                } elseif {[dict get $target origin_id] ne ""} {
                    dict get $target origin_id
                } else {
                    dict get $target own_id
                }]
            }
            # Internal (SendAttachTail, an album sent file by file): the
            # caption names the last file's message, not the row's own.
            if {$attachRef ne "" && [info exists opts(-attach_ref)] && $opts(-attach_ref) ne ""} {
                set attachRef $opts(-attach_ref)
            }
            if {$attachRef eq ""} { error "send: nothing to attach the caption to" }
            set attachTs [dict get $target timestamp]
            dict set more attach_to $attachRef
            # Not on one that answers someone or names someone: the push
            # service pushes those, which it cannot see under encryption.
            if {$encMode ne "" && $replyId eq "" && ![llength $mentions]} {
                dict set more outside [list [content::no_push_node caption]]
            }
        }
        # Content, like the body: inside an OMEMO envelope with it.
        set extra [MentionNodes $mentions $fbEnd]
        # send_location's place (internal: no host sends -location).
        set location [if {[info exists opts(-location)]} {string cat $opts(-location)}]
        if {$location ne ""} {
            lappend extra [GeolocNode $location] \
                [content::fallback_node http://jabber.org/protocol/geoloc]
        }
        # A card, a poll (internal -content): its nodes
        # (the element and its XEP-0428 fallback) are content, inside an
        # OMEMO envelope with the body; its columns go on the row.
        set contentOpt [if {[info exists opts(-content)]} {string cat $opts(-content)}]
        lappend extra {*}[dict getdef $contentOpt nodes {}]
        # Hints beside any encryption (a poll's <store/>).
        if {[dict exists $contentOpt outside]} {
            dict set more outside [concat [dict getdef $more outside {}] [dict get $contentOpt outside]]
        }
        # stickers send's sticker (internal: no host sends -sticker), a dict
        # {pack ID attachment ATT}: its <sticker/> and XEP-0447 share are
        # content, inside an OMEMO envelope with the body (StickerNodes);
        # the row's body is its name, the wire's its fallback.
        # In a room the <sticker/> names our bare JID (StickerJid): the
        # room's occupants cannot tell whose node the pack is on.
        set sticker [if {[info exists opts(-sticker)]} {string cat $opts(-sticker)}]
        set stickerAtts ""
        set stickerUri ""
        # An encrypted sticker waits for its fallback's upload (below).
        set stickerLater 0
        if {$sticker ne ""} {
            set stickerAtt [dict get $sticker attachment]
            set stickerAtts [list $stickerAtt]
            set ownBare [jid bare [$client cget -jid]]
            lappend extra {*}[StickerNodes [dict get $sticker pack] $stickerAtt \
                [StickerJid $opts(-chat) $ownBare]]
            if {[dict get $sticker pack] ne ""} {
                set stickerUri [StickerPackUri $ownBare urn:xmpp:stickers:0 [dict get $sticker pack]]
            }
            # The fallback a reader without XEP-0449 draws (StickerFallbackWire):
            # in the clear the picture's own url, as body and OOB; under OMEMO
            # an aesgcm:// copy, uploaded first (PrepareStickerFallback), with
            # RetrySend sending the row once it is there.
            if {$encMode eq ""} {
                lassign [StickerFallbackWire $stickerAtt $wireBody 1] fbBody fbNodes
                lappend extra {*}$fbNodes
                # The url stands for the whole body, a reply's quote with it:
                # a sticker answers by its <reply/> alone, as a retry's does
                # (RowParts), never by a quote span over the url.
                if {$fbBody ne $wireBody} { set fbEnd 0 }
                set wireBody $fbBody
            } elseif {$at eq ""} {
                set stickerLater 1
            }
        }
        # XEP-0511: a preview of the body's first https link, under
        # `link_previews` `always` (linkmeta ForSend): content, inside an
        # OMEMO 2 envelope with the body. One still being fetched holds the
        # stanza (LinkPreviewReady, SEND_WAIT_MS at most) unless the send is
        # scheduled or a reply (whose quote a rebuild would lose): those go
        # with what is at hand. Nothing is fetched for a send that could not
        # carry it -- fetching tells the site our address -- so under OMEMO
        # only when the recipients would get an OMEMO 2 envelope (omemo
        # CarriesContent): not under 0.3 alone, nor while the chat's keys
        # are still to come. A secret chat or an encrypted Matrix one went
        # its own way above, with no preview.
        # XEP-0439's buttons (QuickWire): their lines after the words, the
        # elements and the fallback naming those lines as content.
        if {$quick ne ""} {
            lassign [QuickWire $wireBody $quick] wireBody qNodes
            lappend extra {*}$qNodes
        }
        set linkMeta ""
        set linkLater ""
        if {$linkPreview && $sticker eq "" && $location eq "" && $contentOpt eq ""
                && $attachTs eq "" && [$client has linkmeta]
                && ($encMode eq ""
                    || (![catch {$client omemo CarriesContent $opts(-chat)} c] && $c))} {
            set fs {}
            catch {set fs [$client linkmeta ForSend $opts(-body)]}
            switch -- [lindex $fs 0] {
                ready { set linkMeta [lindex $fs 1] }
                wait {
                    if {$at eq "" && $replyId eq ""} { set linkLater [lindex $fs 1] }
                }
            }
        }
        lappend extra {*}[linkmeta::nodes $linkMeta]
        set stanza ""
        set leftOut {}
        set status "pending"
        set failReason ""
        set failText ""
        # An encrypted sticker is built later, by RetrySend once its
        # fallback's upload has answered (below), and so is a message whose
        # link preview is still being fetched, and one behind an earlier
        # send to the chat still held off the wire (Held): it goes after
        # it (FlushHeld). Nothing is encrypted for it until then.
        set behind 0
        if {$at eq ""} {
            $self FlushHeld $opts(-chat)
            set behind [$self HeldBefore $opts(-chat) $ts]
        }
        # A scheduled message names no timer (ScheduledWire).
        if {$at ne ""} { dict set more eph_ttl 0 }
        if {!$stickerLater && $linkLater eq "" && !$behind} {
            try {
                set stanza [$self BuildMessageStanza wire \
                    $opts(-chat) $wireBody $oid $msgType $toJid $encMode \
                    $replyId $replyTo $fbEnd "" "" {} $extra $thread $threadParent $more]
                set leftOut $BuiltLeftOut
            } trap TACKY_OMEMO_NOT_READY {emsg} {
                # A scheduled message is built once, now: there is no row
                # to park (the warming the encrypt started lets the next
                # try through).
                if {$at ne ""} {
                    return -code error -errorcode {SCHEDULE NOT_READY} \
                        "the chat's encryption is not ready yet: try again in a moment"
                }
                # Stays pending; warming kicks via encrypt side effect.
                jlog debug "send $opts(-chat): OMEMO not ready ($emsg), parking pending oid=$oid"
            } trap TACKY_OMEMO_TERMINAL {emsg} {
                if {$at ne ""} {
                    return -code error -errorcode {SCHEDULE ENCRYPT} $emsg
                }
                jlog debug "send $opts(-chat): OMEMO terminal ($emsg), marking failed oid=$oid"
                set status "failed"
                set failReason "encrypt"
                set failText $emsg
            }
        }

        set msg [dict create \
            timestamp $ts \
            chat_jid $opts(-chat) \
            from_jid $fromJid \
            from_resource $fromRes \
            body $opts(-body) \
            server_id "" \
            own_id $oid \
            origin_id $oid \
            reply_id $replyId \
            reply_to $replyTo \
            reply_fallback [expr {$replyId ne ""}] \
            thread $thread \
            thread_parent $threadParent \
            raw_xml [expr {$stanza eq "" ? "" \
                : [::tacky::core::xml::write [$self BuildMessageStanza readable $opts(-chat) \
                    $wireBody $oid $msgType $toJid $encMode \
                    $replyId $replyTo $fbEnd "" "" {} $extra $thread $threadParent $more]]}] \
            mentions $mentions \
            server_status $status \
            encryption $encMode \
            omemo_profiles [StanzaProfiles $stanza] \
            omemo_left_out $leftOut \
            fail_reason $failReason \
            fail_text $failText \
            location $location \
            attachments $stickerAtts \
            sticker [expr {$sticker ne ""}] \
            sticker_pack [if {$sticker ne ""} {dict get $sticker pack}] \
            sticker_pack_uri $stickerUri \
            attach_to $attachRef \
            attached_ts [expr {$attachTs eq "" ? 0 : $attachTs}] \
            silent $silent \
            link_metadata $linkMeta \
            quick $quick]
        set msg [dict merge $msg [dict getdef $contentOpt columns {}]]

        # A scheduled message goes to its scheduler, not the stream, and its
        # row to scheduled_message, not the history (schedule.tcl).
        if {$at ne ""} {
            set key [$client schedule Hold $opts(-chat) $msg $stanza $at]
            return $key
        }

        set result [$messagestore store [list $msg]]
        set inserted [dict get $result inserted]
        set newTs [lindex $inserted 0]
        if {$attachTs ne ""} {
            # A caption is hidden: its media row is what changed.
            $self EmitMessagePatch $opts(-chat) $attachTs
        } else {
            set dbMsg [lindex [$messagestore get ids $opts(-chat) $inserted] 0]
            $client emit message <New> \
                -jid $opts(-chat) -message $dbMsg
            $self EmitTail $opts(-chat)
        }
        # Writing here means we have read what was above (ReadBySend).
        $self ReadBySend $opts(-chat) $newTs

        if {$stanza eq "" && $status eq "pending"} {
            $self Hold $opts(-chat) $oid $newTs
        }
        if {$stanza ne ""} {
            $self MarkWired $oid
            $self WriteOrFail $opts(-chat) $oid $stanza
        } elseif {$stickerLater} {
            $self RetrySend [dict create chat_jid $opts(-chat) body $opts(-body) \
                own_id $oid encryption $encMode reply_id "" reply_to ""]
        } elseif {$linkLater ne ""} {
            dict set LinkWaits $oid 1
            $client linkmeta WaitFor $linkLater [mymethod LinkPreviewReady $opts(-chat) $oid]
        }
        return $newTs
    }

    # A sent row's XEP-0511 preview is there ($lms, {} for none: failed, or
    # the wait was over): kept on the row and drawn, then the row goes as
    # any held row does (RetrySend), if it is still pending and not on the
    # wire (a flush may have sent it without the preview meanwhile).
    method LinkPreviewReady {chatJid oid lms} {
        dict unset LinkWaits $oid
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row eq "" || [dict get $row server_status] ne "pending" || [$self IsWired $oid]} return
        if {[llength $lms]} {
            $messagestore setLinkMetadata $chatJid [dict get $row timestamp] $lms
            $self EmitMessagePatch $chatJid [dict get $row timestamp]
        }
        $self RetrySend $row
    }

    # A received message's XEP-0511 previews as shown (linkmeta Received):
    # "" for none, or without the module (a call-tier client).
    method ReceivedLinks {msgNode body} {
        if {![$client has linkmeta]} { return "" }
        $client linkmeta Received $msgNode $body
    }

    # Look up the replied-to row and resolve its reply id (reply::pick_id).
    # Returns {replyId author quote encryption}: the quote feeds the wire
    # fallback, the row's body, or for a file its caption or name, as the
    # reply_body of messagestore's ReplyMedia, never the URL its body
    # carries (an aesgcm:// one holds the key); the row's encryption says
    # whether it may go in the clear.
    method BuildReplyTarget {chatJid ts} {
        set row [$self MessageRowAt $chatJid $ts]
        if {$row eq ""} { return [list "" "" "" ""] }
        set replyId [reply::pick_id [IsRoomChatJid $chatJid] \
            [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id] \
            [$self RoomStampsIds $chatJid] [expr {[dict get $row server_status] eq ""}]]
        set quote [dict get $row body]
        lassign [ReplyMedia $row [$messagestore captionText $chatJid $row]] kind words
        if {$kind ne ""} { set quote $words }
        return [list $replyId [dict get $row from_jid] $quote \
            [dict getdef $row encryption ""]]
    }

    # The text of the message a received reply answers, as a sender quotes
    # it (its body, or a file's caption or name: BuildReplyTarget's
    # quote), or "" while that message is not stored here.
    method ReplyTargetText {chatJid replyId replyTo} {
        set ts [$messagestore resolveReply $chatJid $replyId $replyTo]
        if {$ts eq ""} { return "" }
        set row [$self MessageRowAt $chatJid $ts]
        if {$row eq "" || [dict getdef $row retracted 0]} { return "" }
        set text [dict get $row body]
        lassign [ReplyMedia $row [$messagestore captionText $chatJid $row]] kind words
        if {$kind ne ""} { set text $words }
        return $text
    }

    # Whether a room's stanza-ids name its messages, for reply::pick_id:
    # 1 for a chat that is no room, SidTrust's 1, 0 or "" for one. A room
    # that vouches for none (a room keeping no archive) is answered by the
    # message's own id instead, and so is any room's message that was
    # filed with none (the row settled, server_status "": Prosody's rooms
    # with archiving off, which list urn:xmpp:sid:0 all the same).
    method RoomStampsIds {chatJid} {
        if {![IsRoomChatJid $chatJid]} { return 1 }
        regsub {\?join$} $chatJid {} room
        if {[catch {jid norm [jid bare $room]} room]} { return "" }
        $self SidTrust $room
    }

    # A thread's parent is another thread: RFC 6121 5.2.5 says the two
    # MUST differ, so a call naming the thread as its own parent is refused
    # before anything is stored.
    proc CheckThreadParent {optsVar} {
        upvar 1 $optsVar o
        set t [if {[info exists o(-thread)]} {string cat $o(-thread)}]
        set p [if {[info exists o(-thread_parent)]} {string cat $o(-thread_parent)}]
        if {$p ne "" && $p eq $t} {
            error "thread_parent is the thread itself"
        }
    }

    # {thread thread_parent} of a stored row, or two empties for none: what a
    # rebuild of the row's stanza (a retry, an upload that finished, an edit)
    # hands BuildMessageStanza so the message stays in its thread.
    proc RowThread {row} {
        list [dict getdef $row thread ""] [dict getdef $row thread_parent ""]
    }

    # A location share (XEP-0080 User Location): a <geoloc/> in the message
    # with lat, lon, accuracy and text, and a geo: URI (RFC 5870, the
    # accuracy as its u=) as the body every other client shows -- the body
    # Conversations sends alone. It goes the way `send` does (stored first,
    # inside the OMEMO envelope in an encrypted chat, retried with its
    # <geoloc/>), and its row carries content type `location` {lat lon
    # accuracy text}. Answers the row's timestamp, as `send` does.
    tackymethod send_location {args} {
        set loc [dict create]
        # A name and an address (content-spec.md §1.2): the
        # XEP-0080 <description/> and <text/>, and the body "Name, Address"
        # over the geo: URI.
        foreach {k lo hi} {lat -90 90 lon -180 180} {
            set v [dict getdef $args -$k ""]
            if {![string is double -strict $v] || [catch {expr {double($v)}} v]
                    || $v != $v || $v < $lo || $v > $hi} {
                error "message send_location: -$k must be decimal degrees in $lo..$hi"
            }
            dict set loc $k $v
        }
        set acc [dict getdef $args -accuracy ""]
        if {$acc ne ""} {
            if {![string is double -strict $acc] || [catch {expr {double($acc)}} acc]
                    || $acc != $acc || $acc < 0 || $acc > 1e9} {
                error "message send_location: -accuracy must be metres, 0 or more"
            }
        }
        dict set loc accuracy $acc
        set address [string range [string trim [dict getdef $args -address ""]] 0 255]
        set text [string trim [dict getdef $args -text ""]]
        dict set loc text [if {$address ne ""} {string cat $address} else {string cat $text}]
        set name [string range [string trim [dict getdef $args -name ""]] 0 255]
        if {$name ne ""} { dict set loc description $name }
        $self send -acc [dict get $args -acc] -chat [dict get $args -jid] \
            -body [LocationBody $loc] -location $loc -silent [dict getdef $args -silent 0]
    }

    # A contact card (https://ns.another.im/contact/0, docs/protocol/contact-0.md, since
    # 1.1.5; reserved at 0.9.9-alpha6): a <contact/> with the JID, name and
    # phones, inside the OMEMO envelope in an encrypted chat, and its
    # fallback body. Its row carries content type `contact` {jid name tel}.
    # Answers the row's timestamp, as `send` does.
    tackymethod send_contact {args} {
        set card [content::contact_card [dict getdef $args -contact_jid ""] \
            [dict getdef $args -name ""] [dict getdef $args -tel {}]]
        if {$card eq ""} { error "message send_contact: a card names a JID or a phone" }
        $self send -chat [dict get $args -jid] -body [content::contact_body $card] \
            -silent [dict getdef $args -silent 0] \
            -content [dict create nodes [list [content::contact_node $card] \
                [content::fallback_node https://ns.another.im/contact/0]] columns [dict create contact $card]]
    }

    # Attachment send (XEP-0363 + XEP-0066), optimistic + progress:
    #   1. store now as 'uploading' (attachment path = local file, url still
    #      empty) and emit <New> so it shows immediately;
    #   2. hand the file to the file module, which PUTs it and reports bytes
    #      via `file <Update>` (keyed by the message id);
    #   3. on success promote to 'pending' with the public URL + OOB stanza and
    #      transmit (echo/ack then confirms);
    #   4. on failure mark 'failed' (the file module's <Update> shows it).
    #
    # `-url` in place of `-path` is the same send with steps 1 and 2 already
    # done by the caller, and `-name`/`-size`/`-mime` are what it knows about
    # a file we never saw. A browser is the case: it holds a `File` rather than
    # a path and has an HTTP client of its own, so it asks `message upload_slot`
    # for the slot, uploads, and arrives here with the public url. Everything
    # from step 3 on -- the OOB stanza, the OMEMO branch, the stored row and
    # every status that follows -- is what must not be written twice, and is
    # not.
    #
    # -caption TEXT (since 1.1.5): words shown under the file, sent after it
    # as a message of their own attached to it (XEP-0367 with the XEP-0428
    # whole-body fallback for urn:xmpp:sfs:0), anotherim-desktop's form:
    # held on the row (`attach`, state wait) until the file's
    # message is out -- in a room until its reflection brings the stanza-id
    # the caption names -- then sent by SendAttachTail and folded into the
    # row (FoldCaption). -reply_to_id goes on the caption when there is one,
    # else on the file's own message. A scheduled file (-at) takes its
    # caption as a message of its own a second after it, unattached.
    #
    # Answers the stored row's timestamp, as `send` does.
    tackymethod send_file {args} {
        set args [$self RowArgs $args 0 -reply_to_id -reply_ts]
        array set opts {-chat "" -path "" -url "" -name "" -size "" -mime "" \
            -thumb "" -thumb-width 0 -thumb-height 0 -thumb-png "" -kind "" -duration 0 \
            -width 0 -height 0 -desc "" -caption "" -reply_ts "" -hash "" \
            -thread "" -thread_parent "" -silent 0 -at "" -mentions {} -caption_after {} \
            -animation 0}
        array set opts $args
        CheckThreadParent opts
        set chatJid $opts(-chat)
        # -animation 1 (since 1.3.0, docs/protocol/animation-0.md): a GIF,
        # a WebM or an MP4 to be drawn playing, muted and looping; its
        # share's <file/> carries the hint. Anything else is refused now.
        set animation [expr {[string is true -strict $opts(-animation)] && $opts(-animation)}]
        if {$animation} {
            if {[catch {AnimationMime $opts(-path) $opts(-url) $opts(-name) $opts(-mime) \
                    $opts(-kind)} animMime]} {
                error "send_file: $animMime"
            }
            set opts(-kind) animation
            set opts(-mime) $animMime
        }
        set silent [expr {[string is true -strict $opts(-silent)] && $opts(-silent)}]
        set caption [string trim [XmlText $opts(-caption)]]
        set at $opts(-at)
        if {$at ne "" && $at != 0} {
            $client schedule Check $chatJid $at
        } else {
            set at ""
        }
        # An MTProto secret chat carries files, encrypted its own way.
        if {[$self PrivateChat $chatJid] eq "mtproto"} {
            return [$client mtproto SendFile {*}[ReplyTsOut [array get opts]]]
        }
        # An encrypted Matrix chat carries files its own way (the Matrix
        # EncryptedFile inside the Megolm event, matrix.tcl SendFile).
        # The animation hint is XMPP's: a Matrix chat takes the
        # clip as the video or picture file it is (an MTProto secret chat,
        # above, sends it as Telegram's animated document).
        if {$animation} { set opts(-kind) "" }
        if {[$self MatrixRoutes $chatJid]} {
            return [$client matrix SendFile {*}[ReplyTsOut [array get opts]]]
        }
        if {$animation} { set opts(-kind) animation }
        $self RefuseSecret $chatJid "a file"
        # A file of no bytes is refused before any row: a host whose bridge
        # lost the bytes on the way (Android's file_put once handed over an
        # empty file) would otherwise send an empty attachment for good.
        if {$opts(-url) eq "" && $opts(-path) ne "" && [file isfile $opts(-path)]
                && [file size $opts(-path)] == 0} {
            error "send_file: the file is empty: [file tail $opts(-path)]"
        }
        # A scheduled file is uploaded, never sent directly: nobody may be
        # there to take it when it goes.
        set target [if {$at eq ""} {$self P2pTarget $chatJid $opts(-path)}]
        set sentAt [tacky::clock microseconds]
        set oid [new_wire_id]
        lassign [$self DeriveAddressing $chatJid] msgType toJid fromJid fromRes
        set encMode [$self OutgoingEncMode $chatJid $msgType]
        set att [ShareAttachment -path $opts(-path) -name $opts(-name) \
            -size $opts(-size) -mime $opts(-mime) -url $opts(-url) \
            -thumb $opts(-thumb) -thumb-width $opts(-thumb-width) \
            -thumb-height $opts(-thumb-height) -thumb-png $opts(-thumb-png) \
            -kind $opts(-kind) -duration $opts(-duration) \
            -width $opts(-width) -height $opts(-height) -desc $opts(-desc)]
        if {$animation} { dict set att mime $animMime }
        if {[ValidSha256 $opts(-hash)]} { dict set att sha256 $opts(-hash) }
        # The reply: on the caption when there is one, else on the file's own
        # message (XEP-0461, no quote: the body is the file's url).
        set replyId ""
        set replyTo ""
        set attach ""
        # The caption's mentions, checked now as `send` checks
        # them, so a bad one sends nothing; they ride on the caption.
        set mentions [CaptionMentions $opts(-caption) $caption $opts(-mentions)]
        if {$caption ne "" && $at eq ""} {
            set attach [dict create state wait form file caption $caption \
                reply_ts $opts(-reply_ts) silent $silent mentions $mentions]
            # Internal (send_album): the own ids of the album's other
            # files, whose messages the caption follows too.
            if {[llength $opts(-caption_after)]} {
                dict set attach after_oids $opts(-caption_after)
            }
        } elseif {$opts(-reply_ts) ne ""} {
            lassign [$self BuildReplyTarget $chatJid $opts(-reply_ts)] replyId replyTo
        }
        set msg [dict create \
            timestamp $sentAt chat_jid $chatJid \
            from_jid $fromJid from_resource $fromRes \
            body "" server_id "" own_id $oid origin_id $oid raw_xml "" \
            encryption $encMode \
            attachments [ShareAttachments $att ""] \
            reply_id $replyId reply_to $replyTo reply_fallback [expr {$replyId ne ""}] attach $attach \
            thread $opts(-thread) thread_parent $opts(-thread_parent) \
            server_status uploading silent $silent]
        # Scheduled: the upload and the submit are schedule.tcl's; a caption
        # follows as a message of its own.
        if {$at ne ""} {
            set key [$client schedule HoldFiles $chatJid $msg \
                [list [dict replace $att url $opts(-url)]] [list $opts(-path)] $encMode $at]
            if {$caption ne ""} {
                $self send -chat $chatJid -body $caption -silent $silent -mentions $mentions \
                    -reply_ts $opts(-reply_ts) -at [expr {$at + 1000000}]
            }
            return $key
        }
        set inserted [dict get [$messagestore store [list $msg]] inserted]
        set ts [lindex $inserted 0]
        set dbMsg [lindex [$messagestore get ids $chatJid $inserted] 0]
        $client emit message <New> -jid $chatJid -message $dbMsg
        $self EmitTail $chatJid
        $self ReadBySend $chatJid $ts
        if {$opts(-url) ne ""} {
            # Steps 1 and 2 were the caller's; this is step 3 reached at once,
            # by the same method the file module would have reached it by.
            $self OnUploaded $chatJid $oid $ts $att $encMode $opts(-url)
            return $ts
        }
        # A file goes direct when DirectTarget names a device (JINGLE-FT.md
        # §0.1, §3.2); otherwise it uploads, the target being "" there.
        if {$target ne "" && [$client jinglefile send -id $ts -chat $chatJid -oid $oid \
                -to $target -path $opts(-path) -att $att \
                -encrypt [expr {$encMode eq "omemo"}] \
                -command [mymethod OnP2pOutcome $chatJid $oid $ts $att $encMode $opts(-path) ""]]} {
            return $ts
        }
        # A file the server is known to take no upload of (no service, or
        # over its limit) is not tried: its end is the failed
        # upload's at once, direct or the host's choice (OnUploadDone).
        # Not for a chat at a gateway, whose own service may take it
        # (file AtGateway): the file module finds out.
        if {$opts(-path) ne "" && [file isfile $opts(-path)]
                && !($encMode eq "" && [$client file AtGateway $chatJid])} {
            set wire [expr {[file size $opts(-path)]
                + ([$self UploadEncrypt $encMode $chatJid] ? 16 : 0)}]
            if {[$self UploadImpossible $wire]} {
                $self OnUploadDone $chatJid $oid $ts $opts(-path) $att $encMode 1 "" \
                    [$self UploadImpossibleText $wire]
                return $ts
            }
        }
        $self StartUpload $chatJid $oid $ts $opts(-path) $att $encMode
        return $ts
    }

    # --- Albums ---------------------------------------------------------------
    #
    # send_album -chat CHAT -files LIST ?-caption TEXT? ?-reply_to_id ID?
    #            ?-thread T? ?-thread_parent P? ?-silent 0|1? ?-at AT?
    # Several files as one album. Each element of LIST is what send_file
    # takes, as a dict without the dashes: path or url, name, size, mime,
    # thumb, thumb-width, thumb-height, kind, duration, width, height, and
    # (for a url) hash, the file's SHA-256 in base64.
    #
    # In the clear, anotherim-desktop's form, N+2
    # stanzas: every file is uploaded first, one after another under the
    # row's id (what `file <Update>` reports progress by); then
    #   1. the announcement, the row's own message: no body, a XEP-0447
    #      <file-sharing id=Fi/> per file with its XEP-0446 metadata, always
    #      a sha-256 (the desktop shows no album without), its thumbnail by
    #      cid and, when small, inline as a data: URI (the desktop reads
    #      only those), no <sources/>; <store/>, origin-id, markers;
    #   2. per file, once the announcement is out -- in a room once its
    #      reflection brought the stanza-id they name -- a source message
    #      (SendAttachTail): body url and OOB for a client without
    #      XEP-0447, <attach-to/> the announcement and <sources id=Fi/>,
    #      its id an alias of the row (so a reaction to it lands there, and
    #      retracting the album retracts it);
    #   3. the caption as a message of its own attached to the announcement
    #      (send's -attach_ts), folded into the row.
    # A room that does not advertise both urn:xmpp:sid:0 and urn:xmpp:mam:2
    # (the desktop's test that a message there can be referenced; XEP-0045's
    # muc#stable_id, MongooseIM's word for the stanza-ids, does for the
    # first), or a url
    # file without a hash, sends the files one by one (send_file) instead,
    # the caption attached to the last. Into an OMEMO chat whose every
    # device, the recipients' and our own other ones, reads OMEMO 2 (omemo
    # EnvelopeAlone: mode modern, or auto with no device written in 0.3)
    # the album keeps its form sealed: each file uploaded encrypted, as an
    # OMEMO chat's
    # single file is, then the same N+2 messages, each an OMEMO 2 message:
    # the announcement's shares, hashes and thumbnails, each source's
    # <attach-to/> and XEP-0448 <encrypted/> source (SealedSourceStanza)
    # and the caption inside the envelope; beside it only the server's
    # elements (ids, <store/>, the push hint) and the fallback body, the
    # announcement's naming an encrypted album of N files (the count is in
    # the clear, as the N source messages show it anyway; a client without
    # OMEMO shows N+2 fallback texts). Sources that wait for keys go when
    # OMEMO has them (FlushSealedSources); `resend -plaintext` refuses the
    # album, and an encrypted file's source never goes in the clear
    # (SourceWrite). A source that cannot be sealed at all fails the row
    # with its sources kept (SourceFailed), so the album never looks sent
    # with its files missing on the other side, and `retry` then sends
    # the sources alone (ResendSources). The row is encrypted `omemo`, and a
    # retry of one not out yet rebuilds and seals the announcement (RowParts). Into any other
    # encrypted chat -- one with a device on OMEMO 0.3, which has no
    # envelope to carry an announcement -- each file goes as a message of
    # its own, the caption one encrypted message attached to the last. In
    # a one-to-one chat that is still one row here (form `files`): its
    # own message the first file's, the others and the caption following
    # it as an album's sources do (SendAttachTail, FileSourceStanza), each
    # an alias of the row. In a room each file is a send_file row of its
    # own, the caption on the last.
    # Should a device on 0.3 turn up
    # between the send and the last upload, its element of each message
    # seals the body alone: it gets the files' urls and the caption, and
    # an empty announcement. Sent file by file, the caption goes once every file's
    # message is out or failed (after_oids). A scheduled album keeps the
    # one-message form (AlbumWire).
    #
    # Answers the album row's stamp (the last file's when they went one by
    # one as rows of their own; a scheduled album's key).
    tackymethod send_album {args} {
        set args [$self RowArgs $args 0 -reply_to_id -reply_ts]
        array set opts {-chat "" -files {} -caption "" -thread "" -thread_parent "" \
            -silent 0 -at "" -reply_ts "" -mentions {}}
        array set opts $args
        CheckThreadParent opts
        set chatJid $opts(-chat)
        set silent [expr {[string is true -strict $opts(-silent)] && $opts(-silent)}]
        set at $opts(-at)
        if {$at ne "" && $at != 0} {
            $client schedule Check $chatJid $at
        } else {
            set at ""
        }
        $self RefuseSecret $chatJid "an album"
        set files $opts(-files)
        if {[llength $files] < 2} {
            error "send_album: an album is two files or more"
        }
        foreach f $files {
            if {[dict getdef $f url ""] eq "" && [dict getdef $f path ""] eq ""} {
                error "send_album: a file names neither a path nor a url"
            }
            set path [dict getdef $f path ""]
            if {[dict getdef $f url ""] eq "" && [file isfile $path] && [file size $path] == 0} {
                error "send_album: the file is empty: [file tail $path]"
            }
            # A file's `animation` 1, as send_file's -animation.
            if {[AlbumAnimation $f] && [catch {AnimationMime $path [dict getdef $f url ""] \
                    [dict getdef $f name ""] [dict getdef $f mime ""] [dict getdef $f kind ""]} why]} {
                error "send_album: $why"
            }
        }
        lassign [$self DeriveAddressing $chatJid] msgType toJid fromJid fromRes
        set encMode [$self OutgoingEncMode $chatJid $msgType]
        set caption [string trim [XmlText $opts(-caption)]]
        set mentions [CaptionMentions $opts(-caption) $caption $opts(-mentions)]
        # Every file's SHA-256, now: a path is read here (its copy may be gone
        # once it is up), a url's is the host's.
        set hashes {}
        set hashless 0
        foreach f $files {
            set h ""
            if {[dict getdef $f url ""] eq ""} {
                catch {set h [sha256_file_b64 [dict get $f path]]}
            } elseif {[ValidSha256 [dict getdef $f hash ""]]} {
                set h [dict get $f hash]
            }
            if {$h eq ""} { set hashless 1 }
            lappend hashes $h
        }
        set room [IsRoomChatJid $chatJid]
        set referable [expr {!$room || (([$client muc MayHave $toJid urn:xmpp:sid:0]
                || [$client muc MayHave $toJid http://jabber.org/protocol/muc#stable_id])
            && [$client muc MayHave $toJid urn:xmpp:mam:2])}]
        # An encrypted Matrix chat likewise: each file its own event.
        # So too an album of encrypted files while file_never_plain is on:
        # one we upload (a path) or one the host uploaded
        # encrypted (an aesgcm:// url). An album's announcement in the
        # clear is the files' thumbnails and hashes, which an encrypted
        # file keeps to itself.
        # An OMEMO chat whose every device, the recipients' and our own
        # other ones, would be written in OMEMO 2 alone (omemo
        # EnvelopeAlone) keeps the album form, sealed:
        # the announcement, the source messages and the caption each in an
        # OMEMO 2 envelope, the files uploaded encrypted. One with a device
        # on OMEMO 0.3, which has no envelope to carry an announcement,
        # goes file by file.
        # Not a file we upload for a chat behind a registered gateway:
        # it goes to the gateway's
        # own service in the clear when it has one (AlbumNext passes the
        # chat), so the album keeps its form; one the gateway does not
        # take goes to our service encrypted (AlbumNext's -encrypt) and
        # the announcement is the gateway's to read anyway.
        set sealed [expr {$encMode ne ""}]
        set envelope [expr {$encMode eq "omemo" && $at eq "" && [$client has omemo]
            && ![catch {$client omemo EnvelopeAlone $chatJid} alone] && $alone}]
        if {$envelope} { set sealed 0 }
        if {!$sealed && !$envelope && [$self NeverPlainFiles]} {
            set atGateway [$client file AtGateway [$self UploadPeer $chatJid $encMode]]
            foreach f $files {
                set u [dict getdef $f url ""]
                if {($u eq "" && !$atGateway) || [is_media_key_url $u]} { set sealed 1 }
            }
        }
        # An OMEMO one-to-one chat that has a device on 0.3: the files go
        # one by one on the wire, each as send_file sends one, the caption
        # attached to the last; here the album stays one row (form
        # `files`: AlbumSend, SendAttachTail), as in a plain chat. Kept
        # as three rows, the sender's own chat showed the album as three
        # pictures (interop#88 bug 9). A room's go as their own rows
        # still: the caption there names the last file's stanza-id, which
        # only its reflection brings.
        set byFile [expr {$at eq "" && $sealed && $encMode eq "omemo" && !$room
            && ![$self MatrixRoutes $chatJid]}]
        if {$at eq "" && !$byFile && ($sealed || $hashless || !$referable
                || [$self MatrixRoutes $chatJid])} {
            # One by one, the caption attached to the last, a reply on the
            # caption (or the first file when there is no caption).
            # The caption waits for every file's message, not only the
            # last's: each file uploads on its own, and an earlier one
            # finishing late would go after the caption.
            set n [llength $files]
            set i 0
            set ts ""
            set oids {}
            foreach f $files h $hashes {
                incr i
                set fargs [list -chat $chatJid -thread $opts(-thread) \
                    -thread_parent $opts(-thread_parent) -silent $silent]
                dict for {k v} $f { if {$k ne "hash"} { lappend fargs -$k $v } }
                if {$h ne ""} { lappend fargs -hash $h }
                if {$i == $n && $caption ne ""} {
                    lappend fargs -caption $caption -reply_ts $opts(-reply_ts) -mentions $mentions \
                        -caption_after $oids
                } elseif {$i == 1 && $caption eq ""} {
                    lappend fargs -reply_ts $opts(-reply_ts)
                }
                set ts [$self send_file {*}$fargs]
                set row [$messagestore rowAt $chatJid $ts]
                if {$row ne ""} { lappend oids [dict get $row own_id] }
            }
            return $ts
        }
        set atts {}
        foreach f $files h $hashes {
            set sargs {}
            foreach k {path url name size mime thumb thumb-width thumb-height \
                    thumb-png kind duration width height} {
                if {[dict exists $f $k]} { lappend sargs -$k [dict get $f $k] }
            }
            set att [ShareAttachment {*}$sargs]
            if {[AlbumAnimation $f]} {
                dict set att kind animation
                dict set att mime [AnimationMime [dict getdef $f path ""] [dict getdef $f url ""] \
                    [dict getdef $f name ""] [dict getdef $f mime ""] [dict getdef $f kind ""]]
            }
            dict set att url [dict getdef $f url ""]
            if {$h ne ""} { dict set att sha256 $h }
            lappend atts $att
        }
        set sentAt [tacky::clock microseconds]
        set oid [new_wire_id]
        if {$at ne ""} {
            # Scheduled: the one-message form (AlbumWire), the caption its body.
            set msg [dict create \
                timestamp $sentAt chat_jid $chatJid \
                from_jid $fromJid from_resource $fromRes \
                body $caption server_id "" own_id $oid origin_id $oid raw_xml "" \
                encryption $encMode attachments $atts \
                thread $opts(-thread) thread_parent $opts(-thread_parent) \
                server_status uploading silent $silent mentions $mentions]
            if {$sealed} {
                # Into an OMEMO chat (or any, file_never_plain) each file is scheduled as itself, the
                # caption a second after them; the answer is the last file's
                # key.
                set key ""
                foreach f $files {
                    set fargs [list -chat $chatJid -thread $opts(-thread) \
                        -thread_parent $opts(-thread_parent) -silent $silent -at $at]
                    dict for {k v} $f { if {$k ne "hash"} { lappend fargs -$k $v } }
                    set key [$self send_file {*}$fargs]
                }
                if {$caption ne ""} {
                    $self send -chat $chatJid -body $caption -silent $silent -mentions $mentions \
                        -at [expr {$at + 1000000}]
                }
                return $key
            }
            return [$client schedule HoldFiles $chatJid $msg $atts \
                [lmap f $files {dict getdef $f path ""}] "" $at]
        }
        # A reply rides on the caption; with none, on the announcement.
        set replyId ""
        set replyTo ""
        set replyTs $opts(-reply_ts)
        if {$caption eq "" && $replyTs ne ""} {
            lassign [$self BuildReplyTarget $chatJid $replyTs] replyId replyTo
            set replyTs ""
        }
        set attach [dict create state wait form [expr {$byFile ? "files" : "album"}] \
            caption $caption reply_ts $replyTs silent $silent mentions $mentions]
        set msg [dict create \
            timestamp $sentAt chat_jid $chatJid \
            from_jid $fromJid from_resource $fromRes \
            body "" server_id "" own_id $oid origin_id $oid raw_xml "" \
            reply_id $replyId reply_to $replyTo \
            encryption [expr {$envelope || $byFile ? "omemo" : ""}] attachments $atts attach $attach \
            thread $opts(-thread) thread_parent $opts(-thread_parent) \
            server_status uploading silent $silent]
        set inserted [dict get [$messagestore store [list $msg]] inserted]
        set ts [lindex $inserted 0]
        set dbMsg [lindex [$messagestore get ids $chatJid $inserted] 0]
        $client emit message <New> -jid $chatJid -message $dbMsg
        $self EmitTail $chatJid
        $self ReadBySend $chatJid $ts
        $self AlbumNext $chatJid $oid $ts
        return $ts
    }

    # The album's next file without a url goes up; with none left, the
    # album goes out.
    method AlbumNext {chatJid oid ts} {
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row eq "" || [dict get $row server_status] ne "uploading"} return
        set atts [dict getdef $row attachments {}]
        set i 0
        foreach att $atts {
            if {[dict getdef $att url ""] eq ""} {
                # The chat's gateway's own service when it has one (R1-24 of
                # the gateway review: the album's files went to our
                # server in the clear); else ours, encrypted only under
                # file_never_plain, which keeps an album in the clear only
                # for a chat at a gateway (send_album's `sealed`). An album
                # sealed in OMEMO 2 envelopes (encryption `omemo`) goes
                # encrypted to ours, as an OMEMO chat's single file does.
                set enc [dict getdef $row encryption ""]
                $client file upload -id $ts -path [dict getdef $att path ""] \
                    -name [dict getdef $att name ""] -encrypt [$self UploadEncrypt $enc $chatJid] \
                    -hide [$self UploadHide $enc $chatJid] \
                    -peer [$self UploadPeer $chatJid $enc] \
                    -command [mymethod OnAlbumUploaded $chatJid $oid $ts $i] \
                    -onerror [mymethod OnAlbumUploadError $chatJid $oid $ts $i]
                return
            }
            incr i
        }
        $self AlbumSend $chatJid $oid $ts
    }

    # One file of an album is up: its url goes on its attachment, and the
    # next one follows. A file that failed fails the row; retry_upload
    # takes it up again from the first file still without a url.
    method OnAlbumUploadError {chatJid oid ts i err} {
        $self OnAlbumUploaded $chatJid $oid $ts $i "" $err
    }

    method OnAlbumUploaded {chatJid oid ts i url {text ""}} {
        if {$url eq ""} {
            $self FailUpload $chatJid $oid $ts $text
            return
        }
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row eq ""} return
        set atts [dict getdef $row attachments {}]
        lset atts $i [dict replace [lindex $atts $i] url $url]
        $messagestore setP2pRow $chatJid $ts -attachments $atts
        $self EmitMessagePatch $chatJid $ts
        $self AlbumNext $chatJid $oid $ts
    }

    # Every file is up: the album's announcement goes out (the desktop's
    # form, AlbumAnnouncement; an older row the one-message form,
    # AlbumWire), and the row turns pending as any upload's does. The
    # sources and the caption follow it (AfterWrite, SendAttachTail).
    # An album sealed in OMEMO 2 envelopes (encryption `omemo`)
    # goes as an OMEMO single file does once it is up:
    # RetrySend builds the announcement (RowParts, AlbumAnnouncement) and
    # encrypts it, the row pending until the keys are there.
    method AlbumSend {chatJid oid ts} {
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row eq ""} return
        set atts [dict getdef $row attachments {}]
        set caption [dict get $row body]
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        lassign [RowThread $row] thread threadParent
        if {[dict getdef [dict get $row attach] form ""] eq "files"} {
            # File by file (send_album's `files`): the row's own message is
            # the first file's, as send_file's in an OMEMO chat (OnUploaded):
            # its url the body, sealed by RetrySend (RowParts takes the
            # first attachment as the share of an encrypted row). The other
            # files and the caption follow it (AfterWrite, SendAttachTail).
            set first [lindex $atts 0]
            set url [dict get $first url]
            $messagestore markUploaded $chatJid $oid $url \
                [::tacky::core::xml::write [$self BuildMessageStanza readable $chatJid $url $oid \
                    $msgType $toJid omemo [dict get $row reply_id] [dict get $row reply_to] 0 "" "" \
                    $first {} $thread $threadParent]] \
                $atts omemo
            $self EmitMessagePatch $chatJid $ts
            $client emit message <Status> -jid $chatJid \
                -timestamp $ts -server_status pending
            $self RetrySend [dict create chat_jid $chatJid body $url \
                own_id $oid encryption omemo reply_id [dict get $row reply_id] \
                reply_to [dict get $row reply_to]]
            return
        }
        if {[dict get $row encryption] eq "omemo"} {
            lassign [$self AlbumAnnouncement $atts omemo] body extra more
            $messagestore markUploaded $chatJid $oid $caption \
                [::tacky::core::xml::write [$self BuildMessageStanza readable $chatJid $body $oid \
                    $msgType $toJid omemo [dict get $row reply_id] [dict get $row reply_to] 0 "" "" {} \
                    $extra $thread $threadParent $more]] \
                $atts omemo
            $self EmitMessagePatch $chatJid $ts
            $client emit message <Status> -jid $chatJid \
                -timestamp $ts -server_status pending
            $self RetrySend [dict create chat_jid $chatJid body $caption \
                own_id $oid encryption omemo reply_id [dict get $row reply_id] \
                reply_to [dict get $row reply_to]]
            return
        }
        set more {}
        if {[dict getdef [dict get $row attach] form ""] eq "album"} {
            lassign [$self AlbumAnnouncement $atts] body extra more
        } else {
            lassign [$self AlbumWire $atts $caption] body extra
        }
        set stanza [$self BuildMessageStanza wire $chatJid $body $oid \
            $msgType $toJid "" [dict get $row reply_id] [dict get $row reply_to] 0 "" "" {} \
            $extra $thread $threadParent $more]
        $messagestore markUploaded $chatJid $oid $caption [::tacky::core::xml::write $stanza] \
            $atts ""
        $self EmitMessagePatch $chatJid $ts
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status pending
        $self MarkWired $oid
        $self WriteOrFail $chatJid $oid $stanza
        $self AfterWrite $chatJid $oid
    }

    # The announcement of an album in the desktop's form, as {body nodes
    # more} for BuildMessageStanza: no body; per file a <file-sharing/> with
    # its id, its metadata, its sha-256 and its thumbnail (by cid, and inline
    # when small: ThumbParts, SfsNode's dataThumb), and no <sources/>; the
    # thumbnails' bytes (XEP-0231) once each; the <store/> hint. Sealed
    # ($encMode omemo) all of it rides in the OMEMO 2
    # envelope with an empty body -- kept, not left out: our readers
    # take a :2 envelope with no <body/> for a signal (omemo
    # NoteSignal), and one that carries a XEP-0466 timer for the timer's
    # sealed negotiation, which is no row at all; another client may draw
    # the empty body as an empty message -- BuildMessageStanza adding the <store/>
    # beside it, and the fallback body beside the ciphertext says an album
    # of N files came.
    method AlbumAnnouncement {atts {encMode ""}} {
        set nodes {}
        set cids {}
        foreach att $atts {
            lappend nodes [$self SfsNode $att "" 0 1]
            lassign [$self ThumbParts $att] cid tMime tData
            if {$cid ne "" && $cid ni $cids} {
                lappend cids $cid
                lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
            }
        }
        if {$encMode eq "omemo"} {
            return [list "" $nodes [dict create fallback_body [format \
                $::xmpp::client::omemo::FALLBACK_ALBUM [llength $atts]]]]
        }
        return [list "" $nodes [dict create nobody 1 \
            outside [list [j store -ns urn:xmpp:hints]]]]
    }

    # What an album of the older form put on the wire beside what
    # BuildMessageStanza adds for any send, as {body nodes}: the stand-in
    # body (the caption, a blank line, every url on a line of its own), a
    # <file-sharing/> per file with its source and its thumbnail's bytes
    # (XEP-0231), and the XEP-0428 range over the urls. Still the form of a
    # scheduled album, whose message is built once and handed over whole;
    # RetrySend rebuilds it from such a row.
    method AlbumWire {atts caption} {
        set urls [join [lmap a $atts { dict get $a url }] \n]
        if {$caption ne ""} {
            set body "$caption\n\n$urls"
            set start [expr {[string length $caption] + 2}]
        } else {
            set body $urls
            set start 0
        }
        set end [string length $body]
        set nodes {}
        set cids {}
        foreach att $atts {
            lappend nodes [$self SfsNode $att]
            lassign [$self ThumbParts $att] cid tMime tData
            if {$cid ne "" && $cid ni $cids} {
                lappend cids $cid
                lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
            }
        }
        lappend nodes [expr {$start == 0
            ? [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]
            : [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 {
                  j body -start $start -end $end
              }]}]
        return [list $body $nodes]
    }

    # --- The caption and the sources after a send (XEP-0367) -------------
    #
    # A media row of ours whose caption or album sources are still to go
    # carries `attach` {state wait form file|album caption C reply_ts R
    # silent S}. They go once its message is out: in a one-to-one chat at
    # once after it is written (AfterWrite), in a room once its reflection
    # gave it the stanza-id they name (HandleConfirmation), and on a connect
    # for a row the server took meanwhile (OnReady). The state turns `sent`
    # with the source messages' ids (`src_ids`), which `retract` retracts
    # with the album.

    # A message of ours was written: its caption and sources follow at once
    # in a one-to-one chat.
    method AfterWrite {chatJid oid} {
        if {[IsRoomChatJid $chatJid]} return
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row eq "" || [dict get $row attach] eq ""} return
        if {[dict get $row server_status] eq "failed"} return
        $self SendAttachTail $chatJid [dict get $row timestamp]
    }

    method SendAttachTail {chatJid ts} {
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row retracted] || [dict get $row own_id] eq ""} return
        set attach [dict get $row attach]
        if {$attach eq "" || [dict getdef $attach state ""] ne "wait"} return
        # An album's caption goes after every file's message (send_album):
        # one still uploading holds it, and its message going out (or its
        # failure) looks again (OnOwnStatus).
        foreach o [dict getdef $attach after_oids {}] {
            set other [$messagestore rowByOwnId $chatJid $o]
            if {$other ne "" && [dict get $other server_status] eq "uploading"} {
                $self CaptionWaitsOn $chatJid [dict get $row own_id]
                return
            }
        }
        if {[IsRoomChatJid $chatJid]} {
            # The room's stanza-id is what anything attached names.
            set ref [dict get $row server_id]
            if {$ref eq ""} return
        } else {
            set ref [dict get $row origin_id]
            if {$ref eq ""} { set ref [dict get $row own_id] }
        }
        set silent [string is true -strict [dict getdef $attach silent 0]]
        dict set attach state sent
        # Each source message is kept on the row (`src_pending`, {id sfs_id
        # url ref}) until the server acks it (AckSources): one a stream lost
        # without resume took with it -- or a restart -- goes again, the
        # same id, on the next connect (FlushAttachTails), as a row's
        # retry does.
        set srcs {}
        if {[dict getdef $attach form ""] eq "album"} {
            # A sealed album's sources (encryption `omemo`) name an
            # encrypted file's url too: their envelope carries its key.
            set sealed [expr {[dict get $row encryption] eq "omemo"}]
            foreach att [dict get $row attachments] {
                set url [dict getdef $att url ""]
                set sfsId [dict getdef $att sfs_id ""]
                if {$sfsId eq "" || ![is_remote_attachment_url $url]
                        || ([is_media_key_url $url] && !$sealed)} continue
                set id [sfs_new_id]
                lappend srcs [dict create id $id sfs_id $sfsId url $url ref $ref]
                # A reaction or a reply to it (a client that shows it as a
                # url message) is the album's.
                $messagestore addAlias $chatJid $id $ref
            }
            dict set attach src_ids [lmap s $srcs { dict get $s id }]
            dict set attach src_pending $srcs
        } elseif {[dict getdef $attach form ""] eq "files"} {
            # File by file: every file after the first is a message of its
            # own, as send_file sends one (FileSourceStanza), `idx` its
            # attachment; its id an alias of the row, so a reaction, a
            # reply or the archive's copy of it is the album's, and
            # retracting the album retracts it. The caption names the last.
            set i 0
            foreach att [dict get $row attachments] {
                if {[incr i] == 1} continue
                set url [dict getdef $att url ""]
                if {$url eq ""} continue
                set id [new_wire_id]
                lappend srcs [dict create id $id idx [expr {$i - 1}] url $url ref $ref]
                $messagestore addAlias $chatJid $id $ref
            }
            dict set attach src_ids [lmap s $srcs { dict get $s id }]
            dict set attach src_pending $srcs
        }
        set caption [dict getdef $attach caption ""]
        set replyTs [dict getdef $attach reply_ts ""]
        set mentions [dict getdef $attach mentions {}]
        dict unset attach caption
        dict unset attach mentions
        $messagestore setAttach $chatJid $ts $attach
        foreach s $srcs { $self SourceWrite $chatJid $ts $s $silent }
        if {$caption ne ""} {
            set last [if {[dict getdef $attach form ""] eq "files" && [llength $srcs]} {
                list -attach_ref [dict get [lindex $srcs end] id]
            }]
            $self send -chat $chatJid -body $caption -attach_ts $ts {*}$last \
                -reply_ts $replyTs -silent $silent -mentions $mentions
        }
    }

    # A caption held for an album's other files (SendAttachTail): looked at
    # again when a row of the chat leaves `uploading`.
    method CaptionWaitsOn {chatJid oid} {
        set waits [dict getdef $CaptionWaits $chatJid {}]
        if {$oid ni $waits} { dict set CaptionWaits $chatJid [linsert $waits end $oid] }
    }

    # A status of one of our rows: where a caption waits in that chat, it is
    # looked at once the event's own work is done (the row's message is
    # written in the same turn as its <Status>).
    method OnOwnStatus {args} {
        set chatJid [dict getdef $args -jid ""]
        if {![dict exists $CaptionWaits $chatJid]} return
        if {[dict getdef $args -server_status ""] eq "uploading"} return
        if {$CaptionLook eq ""} {
            set CaptionLook [tacky::clock after idle [mymethod LookAtCaptions]]
        }
    }

    method LookAtCaptions {} {
        set CaptionLook ""
        set waits $CaptionWaits
        set CaptionWaits {}
        dict for {chatJid oids} $waits {
            foreach oid $oids {
                set row [$messagestore rowByOwnId $chatJid $oid]
                if {$row eq "" || [dict getdef [dict get $row attach] state ""] ne "wait"} continue
                # Its own message not out yet: its own write sends the
                # caption (AfterWrite, HandleConfirmation).
                if {[dict get $row server_status] ni {pending ""}} continue
                if {[IsRoomChatJid $chatJid] && [dict get $row server_id] eq ""} continue
                $self SendAttachTail $chatJid [dict get $row timestamp]
            }
        }
    }

    # Our own media rows the server took while no tail could follow (a room's
    # reflection after a restart, a one-to-one send acked meanwhile): their
    # caption and sources go now. Those of $chatJid, a room whose walk has
    # settled (CatchupSettled), or of every chat with "" (the account's
    # settle): a room's settle read every chat's such rows before, once per
    # room.
    method FlushAttachTails {{chatJid ""}} {
        set only $chatJid
        # Source messages the server never acked and no stream holds: again.
        foreach row [$messagestore attachSourcesPending $only] {
            set chatJid [dict get $row chat_jid]
            # A failed album's sources go on the user's retry alone
            # (SourceFailed, ResendSources).
            if {[dict get $row server_status] eq "failed"} continue
            if {[IsRoomChatJid $chatJid]} {
                regsub {\?join$} $chatJid {} roomJid
                if {[catch {$client muc is_joined -jid $roomJid} j] || !$j} continue
            }
            set attach [dict get $row attach]
            set silent [string is true -strict [dict getdef $attach silent 0]]
            foreach s [dict getdef $attach src_pending {}] {
                if {[$self IsWired [dict get $s id]]} continue
                $self SourceWrite $chatJid [dict get $row timestamp] $s $silent
            }
        }
        foreach row [$messagestore attachWaiting $only] {
            set chatJid [dict get $row chat_jid]
            if {[IsRoomChatJid $chatJid]} {
                regsub {\?join$} $chatJid {} roomJid
                if {[catch {$client muc is_joined -jid $roomJid} j] || !$j} continue
            }
            $self SendAttachTail $chatJid [dict get $row timestamp]
        }
    }

    # One source message of an album of ours (XEP-0447 §4.2, the desktop's
    # form): body url and OOB for a client without XEP-0447, <attach-to/>
    # the announcement, <sources id/>, the push hint and <store/>. Wired
    # like a row's message, and its ack is waited for (AckSources). A
    # sealed album's (SealedSourceStanza) goes in an OMEMO 2 envelope.
    method SourceWrite {chatJid ts src silent} {
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        set id [dict get $src id]
        set url [dict get $src url]
        set row [$messagestore rowAt $chatJid $ts]
        if {$row ne "" && [dict get $row encryption] eq "omemo"} {
            if {[catch {
                if {[dict exists $src idx]} {
                    $self FileSourceStanza $chatJid $msgType $toJid $row $src
                } else {
                    $self SealedSourceStanza $chatJid $msgType $toJid $src
                }
            } stanza opts]} {
                if {[lindex [dict get $opts -errorcode] 0] eq "TACKY_OMEMO_NOT_READY"} {
                    # Kept in src_pending: it goes once OMEMO has the keys
                    # (FlushSealedSources), or on the next connect
                    # (FlushAttachTails).
                    jlog debug "album $chatJid: a source message waits for keys: $stanza"
                    dict set SealedWaits $chatJid 1
                } else {
                    # No key will come for it now (a device turned
                    # untrusted): not sent, and the album fails (SourceFailed).
                    jlog warn "album $chatJid: a source message cannot be sealed: $stanza"
                    $self SourceFailed $chatJid $ts $id "a file of the album could not be encrypted: $stanza"
                }
                return
            }
        } elseif {[is_media_key_url $url]} {
            # An encrypted file's url carries its key: never in the clear,
            # whatever became of its row (gone, or no longer encrypted).
            jlog warn "album $chatJid: an encrypted file's source is not sent in the clear"
            $self SourceFailed $chatJid $ts $id "a file of the album is not sent without encryption"
            return
        } else {
            set stanza [$self PlainSourceStanza $msgType $toJid $src]
        }
        if {$silent} { set stanza [WithSilent $stanza] }
        $self SourceOut $chatJid $ts $id $stanza
    }

    # The source message in the clear (the desktop's form).
    method PlainSourceStanza {msgType toJid src} {
        set url [dict get $src url]
        return [j message -to $toJid -type $msgType -id [dict get $src id] {
            j body -body $url
            j x -ns jabber:x:oob { j url -body $url }
            if {![is_media_key_url $url]} {
                j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body }
            }
            j attach-to -ns urn:xmpp:message-attaching:1 -id [dict get $src ref]
            j sources -ns urn:xmpp:sfs:0 -id [dict get $src sfs_id] {
                j url-data -ns http://jabber.org/protocol/url-data -target $url
            }
            # XEP-0447 3.3: the url body is the share's fallback, as
            # send_file marks it.
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
            j no-push -ns https://ns.another.im/push-hint/0 -kind sources
            j store -ns urn:xmpp:hints
        }]
    }

    # A sealed album's source message: in its OMEMO 2
    # envelope the url as the body, <attach-to/> the announcement, the
    # <sources id/> with the file's XEP-0448 <encrypted/> source (its key)
    # or, for a url in the clear, its <url-data/>, and the XEP-0428 mark
    # that the body stands in for the share; beside the ciphertext the
    # fallback body, the marker, the push hint and <store/>. Raises as
    # encrypt_message does.
    method SealedSourceStanza {chatJid msgType toJid src} {
        set id [dict get $src id]
        set url [dict get $src url]
        set inside [list \
            [j attach-to -ns urn:xmpp:message-attaching:1 -id [dict get $src ref]] \
            [expr {[is_media_key_url $url]
                ? [j sources -ns urn:xmpp:sfs:0 -id [dict get $src sfs_id] {
                      j #as-is [$self EsfsSource $url] }]
                : [j sources -ns urn:xmpp:sfs:0 -id [dict get $src sfs_id] {
                      j url-data -ns http://jabber.org/protocol/url-data -target $url }]}] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]
        set encNodes [$client omemo encrypt_message $chatJid $url $inside]
        set v2 [expr {"v2" in [lmap n $encNodes {::xmpp::client::omemo::profileOf $n}]}]
        return [j message -to $toJid -type $msgType -id $id {
            foreach n $encNodes { j #as-is $n }
            j body -body $::xmpp::client::omemo::FALLBACK_BODY
            j encryption -ns urn:xmpp:eme:0 -namespace \
                [::xmpp::client::omemo::ns [expr {$v2 ? "v2" : "legacy"}]]
            j no-push -ns https://ns.another.im/push-hint/0 -kind sources
            j store -ns urn:xmpp:hints
        }]
    }

    # A file of an album sent file by file (SendAttachTail, form `files`):
    # the message send_file sends for an OMEMO chat's file (OnUploaded,
    # RetrySend), its url the body and its share inside the encryption.
    # Raises as BuildMessageStanza does.
    method FileSourceStanza {chatJid msgType toJid row src} {
        set att [lindex [dict get $row attachments] [dict get $src idx]]
        set url [dict get $src url]
        lassign [RowThread $row] thread threadParent
        return [$self BuildMessageStanza wire $chatJid $url [dict get $src id] \
            $msgType $toJid omemo "" "" 0 "" "" [dict replace $att url $url] {} \
            $thread $threadParent {}]
    }

    # A source message that cannot go now. Its row, when there still is
    # one, keeps it in src_pending and fails, fail_reason `encrypt` with
    # $text, so the album never looks delivered with its files missing on
    # the other side; `retry` sends the sources again (ResendSources). A
    # source whose row is gone is dropped.
    method SourceFailed {chatJid ts id text} {
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row own_id] eq ""} {
            dict set SourceOwners $id [list $chatJid $ts]
            $self AckSources [list $id]
            return
        }
        set failed [$messagestore markFailed $chatJid [dict get $row own_id] encrypt 1 $text]
        if {$failed ne ""} {
            $client emit message <Status> -jid $chatJid -timestamp $ts \
                -server_status failed -fail_reason encrypt -error $text
        }
    }

    # `retry` of an album whose announcement is out and whose sources
    # failed (SourceFailed): the sources go again, the announcement not;
    # the row is the server's again once none fails.
    method ResendSources {chatJid row} {
        set ts [dict get $row timestamp]
        set oid [dict get $row own_id]
        $messagestore retryPending $chatJid $ts
        $client emit message <Status> -jid $chatJid -timestamp $ts \
            -server_status pending -fail_reason ""
        set attach [dict get $row attach]
        set silent [string is true -strict [dict getdef $attach silent 0]]
        foreach src [dict getdef $attach src_pending {}] {
            if {[$self IsWired [dict get $src id]]} continue
            $self SourceWrite $chatJid $ts $src $silent
        }
        if {[llength [$messagestore confirmByOwnIds [list $oid]]]} {
            $client emit message <Status> -jid $chatJid -timestamp $ts -server_status ""
        }
    }

    # Sealed sources that waited for keys (SourceWrite) go now: omemo said
    # a session, a device list or our own account is ready. Each chat once
    # per look; one still not ready waits again.
    method FlushSealedSources {} {
        if {![dict size $SealedWaits]} return
        set chats [dict keys $SealedWaits]
        set SealedWaits {}
        foreach row [$messagestore attachSourcesPending] {
            set chatJid [dict get $row chat_jid]
            if {$chatJid ni $chats || [dict get $row encryption] ne "omemo"
                    || [dict get $row server_status] eq "failed"} continue
            if {[IsRoomChatJid $chatJid]} {
                # A room not joined: its join's catch-up sends them
                # (FlushAttachTails).
                regsub {\?join$} $chatJid {} roomJid
                if {[catch {$client muc is_joined -jid $roomJid} j] || !$j} continue
            }
            set attach [dict get $row attach]
            set silent [string is true -strict [dict getdef $attach silent 0]]
            foreach src [dict getdef $attach src_pending {}] {
                if {[$self IsWired [dict get $src id]]} continue
                $self SourceWrite $chatJid [dict get $row timestamp] $src $silent
            }
        }
    }

    # A source message goes out, wired like a row's message.
    method SourceOut {chatJid ts id stanza} {
        dict set SourceOwners $id [list $chatJid $ts]
        $self MarkWired $id
        if {[catch {$client write $stanza} err]} {
            $self ClearWired $id
            jlog warn "album $chatJid: a source message was not sent: $err"
        } elseif {![$self WriteHeld]} {
            # A live stream without SM: nothing will ever ack it, and no row
            # of the archive settles a source (it is a patch of the
            # announcement), so written is sent -- else every connect would write
            # it again, forever. The cost is
            # the one a plain message has there: a stream lost under it.
            $self AckSources [list $id]
        }
    }

    # The server acked these message ids (ConfirmOwnIds), or they went out
    # on a stream without SM (SourceWrite, OnReady): the source messages
    # among them are off their row's src_pending.
    method AckSources {ids} {
        set byRow [dict create]
        foreach id $ids {
            if {![dict exists $SourceOwners $id]} continue
            dict lappend byRow [dict get $SourceOwners $id] $id
            dict unset SourceOwners $id
        }
        dict for {key acked} $byRow {
            lassign $key chatJid ts
            set row [$messagestore rowAt $chatJid $ts]
            if {$row eq "" || [dict get $row attach] eq ""} continue
            set attach [dict get $row attach]
            dict set attach src_pending [lmap s [dict getdef $attach src_pending {}] {
                if {[dict get $s id] in $acked} continue
                set s
            }]
            $messagestore setAttach $chatJid $ts $attach
        }
    }

    # set_caption -chat CHAT -id ID -caption TEXT: set, change or
    # remove the caption of a media row of ours (since 1.1.5). One still to
    # go (attach) is changed in place; an attached one is corrected
    # (XEP-0308), or retracted when TEXT is empty; with none, a new caption
    # message is attached to the row. Answers the caption row's stamp, ""
    # when there is none.
    tackymethod set_caption {args} {
        set args [$self RowArgs $args]
        array set opts {-chat "" -timestamp "" -caption "" -mentions {}}
        array set opts $args
        set chatJid $opts(-chat)
        $self RefuseSecret $chatJid "a caption"
        set row [$self MessageRowAt $chatJid $opts(-timestamp)]
        if {$row eq "" || [dict get $row own_id] eq "" || [dict get $row retracted]
                || ![llength [dict get $row attachments]]} {
            error "set_caption: no file of ours at that stamp"
        }
        set ts [dict get $row timestamp]
        set caption [string trim [XmlText $opts(-caption)]]
        set mentions [CaptionMentions $opts(-caption) $caption $opts(-mentions)]
        set attach [dict get $row attach]
        if {$attach ne "" && [dict getdef $attach state ""] eq "wait"} {
            dict set attach caption $caption
            dict set attach mentions $mentions
            $messagestore setAttach $chatJid $ts $attach
            $self EmitMessagePatch $chatJid $ts
            return ""
        }
        set cap [$messagestore captionOf $chatJid $ts]
        if {$cap ne ""} {
            if {$caption eq ""} {
                $self retract -chat $chatJid -id [dict get $cap id]
                return ""
            }
            # A correction carries no mentions (XEP-0308 corrections never do here).
            $self edit -chat $chatJid -id [dict get $cap id] -body $caption
            return [dict get $cap timestamp]
        }
        if {$caption eq ""} { return "" }
        if {[IsRoomChatJid $chatJid] && [dict get $row server_id] eq ""} {
            error "set_caption: the file has not reached the room yet"
        }
        return [$self send -chat $chatJid -body $caption -attach_ts $ts \
            -silent [dict get $row silent] -mentions $mentions]
    }

    # --- Direct transfers (JINGLE-FT.md) ------------------------------------

    # The full JID a direct transfer of the file at $path to $chatJid goes
    # to, or "" for an upload (DirectTarget).
    method P2pTarget {chatJid path} {
        if {$path eq "" || ![file isfile $path]} { return "" }
        return [$self DirectTarget $chatJid [file size $path]]
    }

    # p2p_target -chat CHAT ?-size N?: the same answer for a host that
    # uploads its own bytes (the browser), so it knows whether to hand the
    # file to send_file -path or upload as it always did. -size stands in
    # for the file's size when there is no path yet.
    tackymethod p2p_target {args} {
        array set opts {-chat "" -size 0}
        array set opts $args
        set size $opts(-size)
        if {![string is entier -strict $size]} { set size 0 }
        return [$self DirectTarget $opts(-chat) $size]
    }

    # The policy. A file goes direct only in a one-to-one chat with a
    # contact (a roster subscription either way: never a room, a room's
    # occupant, oneself or a stranger), to the contact's device that
    # advertises XEP-0234 and a transport we share (jinglefile `target`).
    # An OMEMO chat goes direct only over an encrypting transport, JET
    # (XEP-0391), with a profile both ends speak: never plaintext p2p in an
    # encrypted chat; without one it uploads, under its own aesgcm. Any
    # failure on the way falls back to the upload (OnP2pOutcome).
    #
    # And only when chosen: the setting `file_transfer_p2p` "1" sends
    # direct where the rest allows; unset or anything else only where an
    # upload cannot go (UploadImpossible): a server with no upload service,
    # or a file over its limit.
    method DirectTarget {chatJid size {fallback 0}} {
        if {!$fallback && [tacky_setting_get $client file_transfer_p2p 0] ne "1"
                && !([$self DirectFallback] && [$self UploadImpossible $size])} {
            return ""
        }
        if {[IsMucChatJid $chatJid] || [$self IsSelfChat $chatJid]} { return "" }
        if {[string first @ $chatJid] < 0 || [string first / $chatJid] >= 0} { return "" }
        set bare [jid bare $chatJid]
        if {[catch {$client roster subscription -jid $bare} sub]
                || $sub ni {to from both}} {
            return ""
        }
        lassign [$self DeriveAddressing $chatJid] msgType
        set encrypt [expr {[$self OutgoingEncMode $chatJid $msgType] eq "omemo"}]
        return [$client jinglefile target $bare $size $encrypt]
    }

    # Whether the file module knows an upload of $size cannot go: the
    # server, probed this session, has no XEP-0363 service, or one whose
    # limit $size is over. Not probed yet is not known: an upload is tried,
    # and its failure comes back to OnUploadDone. UploadServicesForTest,
    # when set, stands for `file services` (the suites' seam, as
    # HostUploadsForTest is).
    typevariable UploadServicesForTest ""
    method UploadImpossible {size} {
        if {$UploadServicesForTest ne ""} {
            set s $UploadServicesForTest
        } elseif {[catch {$client file services} s]} {
            return 0
        }
        if {![dict getdef $s discovered 0]} { return 0 }
        if {[dict getdef $s upload ""] eq ""} { return 1 }
        set max [dict getdef $s upload_max 0]
        expr {$max > 0 && $size > $max}
    }

    # The words of an upload UploadImpossible said cannot go, as the row's
    # error: the file module's own for a file over the limit it knows.
    method UploadImpossibleText {size} {
        if {$UploadServicesForTest ne ""} {
            set s $UploadServicesForTest
        } elseif {[catch {$client file services} s]} {
            set s {}
        }
        if {[dict getdef $s upload ""] eq ""} { return "no upload service advertised by server" }
        return "file exceeds server limit ($size > [dict getdef $s upload_max 0])"
    }

    # The installation setting file_direct_fallback (since 1.2.9; "0" off,
    # unset or anything else on): a file whose upload failed, for any
    # reason but the user's cancel, goes direct at once where the chat
    # allows (OnUploadDone). Off, the row fails and its <Status> says
    # whether `send_direct` can send it (-direct), for the host to ask.
    method DirectFallback {} {
        set v ""
        catch {set v [tacky_setting_get $client file_direct_fallback 1]}
        expr {$v ne "0"}
    }

    # Whether a failed upload's row may be offered to go direct, for its
    # <Status> -direct: "" where it never is -- a room or its occupant,
    # oneself, a stranger, a user of a gateway (XEP-0100: Telegram's,
    # Matrix's), whose files a device of theirs never takes --, "1" when
    # a device of the contact can take a file of $size now
    # (DirectTarget), "0" when none can (none online, or none taking
    # XEP-0234; in an OMEMO chat none taking JET). Nothing waits for a
    # device to come online: a direct send needs one there.
    method DirectOffer {chatJid size} {
        if {[IsMucChatJid $chatJid] || [$self IsSelfChat $chatJid]} { return "" }
        if {[string first @ $chatJid] < 0 || [string first / $chatJid] >= 0} { return "" }
        set bare [jid bare $chatJid]
        if {![catch {$client roster transportUser $bare} gw] && $gw} { return "" }
        if {[catch {$client roster subscription -jid $bare} sub] || $sub ni {to from both}} {
            return ""
        }
        expr {[$self DirectTarget $chatJid $size 1] ne "" ? 1 : 0}
    }

    # Whether this build can PUT a file itself: the backend's transfer backend
    # moves files (`builtin` or `host`, TRANSFER.md), not `none` or
    # `memory` -- the browser worker, whose page keeps its own upload seam. A backend that has
    # no transfer object (a bare front end in a suite) is taken to upload.
    # HostUploadsForTest, when set, is the answer: the suites use it to play
    # the browser without a second backend.
    typevariable HostUploadsForTest ""
    method HostUploads {} {
        if {$HostUploadsForTest ne ""} { return $HostUploadsForTest }
        set backend [$client cget -owner]
        if {[catch {$backend transfer cget -backend} mode]} { return 1 }
        return [expr {$mode ni {none memory}}]
    }

    # The end of a direct send (jinglefile.tcl): `ok URL SID PEER` and the
    # file is announced (§3.7); `failed REASON FALLBACK` and the same row
    # goes on as an upload when the transport was the fault -- here when
    # this build uploads, else the host is asked (<UploadNeeded>, and
    # `uploaded` finishes the row); `cancelled` or a refusal marks the row
    # failed, with `declined` as its reason when the peer said no.
    # $why: the words of the upload this direct send stands in for (an
    # upload the server took no part of, OnUploadDone), "" for a send that
    # went direct first. That upload is not tried again, and its words stay
    # on the row should the direct send fail too.
    method OnP2pOutcome {chatJid oid ts att encMode path why outcome args} {
        switch -- $outcome {
            ok {
                lassign $args url sid peer
                $self SendAnnouncement $chatJid $oid $ts $att $encMode $url $sid $peer
            }
            failed {
                lassign $args reason fallback
                if {$fallback && $why eq ""} {
                    if {[$self HostUploads]} {
                        $self StartUpload $chatJid $oid $ts $path $att $encMode 0
                    } else {
                        # -jid as every message event names the chat, and
                        # -chat as the page reads it (JINGLE-FT.md §9, J).
                        $client emit message <UploadNeeded> -jid $chatJid -chat $chatJid \
                            -timestamp $ts -path $path
                    }
                    return
                }
                if {$fallback} {
                    # The upload it stood in for could not go: that is why.
                    $self FailUpload $chatJid $oid $ts $why
                    return
                }
                $self MarkP2pSendFailed $chatJid $oid $ts $reason $why
            }
            cancelled { $self MarkP2pSendFailed $chatJid $oid $ts cancelled $why }
        }
    }

    method MarkP2pSendFailed {chatJid oid ts reason {text ""}} {
        if {[$messagestore rowByOwnId $chatJid $oid] eq ""} return
        $messagestore markUploadFailed $chatJid $oid $text
        $messagestore setP2pRow $chatJid $ts -fail_reason $reason
        set extra [expr {$text ne "" ? [list -error $text] : {}}]
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status failed -fail_reason $reason {*}$extra
    }

    # uploaded -chat CHAT -id ID -url URL: a host that PUT the bytes
    # itself after <UploadNeeded> finishes the same row, exactly as the
    # file module's upload would have.
    tackymethod uploaded {args} {
        set args [$self RowArgs $args]
        array set opts {-chat "" -timestamp "" -url ""}
        array set opts $args
        set chatJid $opts(-chat)
        # A secret chat's uploads are its module's own: a plaintext share
        # of one (name, size, type, thumbnail, the plaintext's hash) never
        # goes to its JID.
        $self RefuseSecret $chatJid "a file"
        set row [lindex [$messagestore get ids $chatJid [list $opts(-timestamp)]] 0]
        if {$row eq "" || [dict get $row server_status] ne "uploading"
                || ![dict exists $row content] || [dict get $row content type] ne "media"} {
            error "uploaded: no upload in progress at $opts(-timestamp)"
        }
        set att [dict remove [lindex [dict get $row content attachments] 0] url]
        set encMode [dict getdef $row encryption ""]
        $self OnUploaded $chatJid [dict get $row own_id] [dict get $row timestamp] \
            $att $encMode $opts(-url)
        return
    }

    # send_direct -chat CHAT -id ID (since 1.2.9): a file of ours whose
    # upload failed goes straight to the contact's device instead
    # (JINGLE-FT.md), the host's answer to a failed <Status> that said
    # -direct 1. The same row goes on: `uploading`, then the transfer's
    # `file <Update>`s, and the announcement once it is done; a direct
    # send that fails too leaves the row failed with the upload's words.
    # Refused (an error) for a row that is no failed file of ours with
    # its file on this device, an album, and a chat no device of which
    # can take it now (DirectOffer: a room, a gateway's user, a stranger,
    # a contact with no capable device online).
    tackymethod send_direct {args} {
        set args [$self RowArgs $args]
        array set opts {-chat "" -timestamp ""}
        array set opts $args
        set chatJid $opts(-chat)
        $self RefuseSecret $chatJid "a file"
        set row [lindex [$messagestore get ids $chatJid [list $opts(-timestamp)]] 0]
        if {$row eq "" || [dict get $row server_status] ne "failed"
                || [dict get $row own_id] eq ""
                || ![dict exists $row content] || [dict get $row content type] ne "media"} {
            error "send_direct: no failed file at $opts(-timestamp)"
        }
        set atts [dict get $row content attachments]
        if {[llength $atts] != 1} { error "send_direct: an album goes by upload only" }
        set att [dict remove [lindex $atts 0] url]
        set path [dict getdef $att path ""]
        if {$path eq "" || ![file isfile $path]} {
            error "send_direct: the file is not on this device"
        }
        set size [file size $path]
        if {[$self DirectOffer $chatJid $size] ne "1"} {
            error "send_direct: no device of [jid bare $chatJid] can take the file directly now"
        }
        set target [$self DirectTarget $chatJid $size 1]
        set oid [dict get $row own_id]
        set ts [dict get $row timestamp]
        set encMode [dict getdef $row encryption ""]
        set why [dict getdef $row error ""]
        if {$why eq ""} { set why "the upload failed" }
        $messagestore markUploading $chatJid $oid
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status uploading -fail_reason ""
        if {![$client jinglefile send -id $ts -chat $chatJid -oid $oid \
                -to $target -path $path -att $att \
                -encrypt [expr {$encMode eq "omemo"}] \
                -command [mymethod OnP2pOutcome $chatJid $oid $ts $att $encMode $path $why]]} {
            $self FailUpload $chatJid $oid $ts $why
            error "send_direct: the direct transfer could not start"
        }
        return $ts
    }

    # The announcement of a file sent directly: the row's own stanza, so
    # history, carbons, the archive and the peer's other devices know a
    # file was sent. XEP-0447 with XEP-0446 metadata and the session as
    # its source (<jinglepub from=our full JID id=SID/>, XEP-0358), the
    # thumbnail's bytes, and a fallback body saying a file was offered
    # directly; inside the OMEMO 2 envelope in an OMEMO chat. A legacy
    # OMEMO peer's element carries the body alone (BuildMessageStanza):
    # the row on the device that took the file is its session-initiate's.
    method SendAnnouncement {chatJid oid ts att encMode url sid peer} {
        set ownRow [$messagestore rowByOwnId $chatJid $oid]
        # The row is gone (`delete`): nothing of it is announced.
        if {$ownRow eq ""} return
        $self RefuseSecret $chatJid "a file"
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        lassign [RowThread $ownRow] thread threadParent
        set share [dict replace $att url $url p2p 1 p2p_sid $sid p2p_to $peer \
            p2p_from [$client cget -jid]]
        set body [p2p_fallback_body [dict get $share name]]
        if {$encMode eq "omemo"} {
            $messagestore markUploaded $chatJid $oid $url \
                [::tacky::core::xml::write [$self BuildMessageStanza readable $chatJid $body $oid \
                    $msgType $toJid omemo "" "" 0 "" "" $share {} $thread $threadParent]] \
                [list $share] omemo
            # The row again, its attachment now under the p2p: url, as
            # OnUploaded does: a status alone carries no attachment, and the
            # sender's host could not open its own file until something
            # else redrew the row (#47).
            $self EmitMessagePatch $chatJid $ts
            $client emit message <Status> -jid $chatJid \
                -timestamp $ts -server_status pending
            $self RetrySend [dict create chat_jid $chatJid body $body \
                own_id $oid encryption omemo reply_id "" reply_to ""]
            return
        }
        set stanza [$self BuildMessageStanza wire $chatJid $body $oid \
            $msgType $toJid "" "" "" 0 "" "" $share {} $thread $threadParent]
        $messagestore markUploaded $chatJid $oid $url [::tacky::core::xml::write $stanza] \
            [list $share] ""
        $self EmitMessagePatch $chatJid $ts
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status pending
        $self MarkWired $oid
        $self WriteOrFail $chatJid $oid $stanza
    }

    # insert_p2p_offer -chat CHAT -from FULL -att DICT -encryption omemo|""
    # ?-sender_fp FP?: the row an incoming offer makes (jinglefile.tcl),
    # answered with its timestamp. An incoming row: no own id, so
    # is_outgoing is 0. CHAT is the sender's bare JID. FP is the key of the
    # device that opened a JET offer's secret: the row is flagged
    # untrusted_sender while the user does not trust it, as a message from
    # it is. The key is the device row's bytes, kept as the text a message
    # row's is (a pure byte array would bind as a BLOB).
    method insert_p2p_offer {args} {
        array set opts {-chat "" -from "" -att {} -encryption "" -sender_fp ""}
        array set opts $args
        set chatJid $opts(-chat)
        set msg [dict create \
            timestamp [tacky::clock microseconds] chat_jid $chatJid \
            from_jid [jid bare $opts(-from)] from_resource [jid resource $opts(-from)] \
            body "" server_id "" own_id "" origin_id "" raw_xml "" \
            encryption $opts(-encryption) sender_fp [encoding convertfrom iso8859-1 $opts(-sender_fp)] \
            attachments [list $opts(-att)] \
            server_status ""]
        set inserted [dict get [$messagestore store [list $msg]] inserted]
        if {![llength $inserted]} { error "the offer's row was not stored" }
        set ts [lindex $inserted 0]
        set dbMsg [lindex [$messagestore get ids $chatJid $inserted] 0]
        $client emit message <New> -jid $chatJid -message $dbMsg
        $self EmitTail $chatJid
        return $ts
    }

    # mark_p2p_received -chat -id -url ?-verified 0|1?: the offer's row
    # has its file, its bytes checked against a hash the sender gave (or a
    # JET tag) or, -verified 0, kept with none to check them by.
    method mark_p2p_received {args} {
        set args [$self RowArgs $args]
        array set opts {-chat "" -timestamp "" -url "" -verified 1}
        array set opts $args
        set row [$messagestore rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq ""} return
        set atts [dict get $row attachments]
        set att [lindex $atts 0]
        dict set att url $opts(-url)
        dict set att p2p_state received
        dict set att verified [expr {$opts(-verified) ? 1 : 0}]
        $messagestore setP2pRow $opts(-chat) $opts(-timestamp) \
            -body $opts(-url) -attachments [lreplace $atts 0 0 $att]
        $self EmitMessagePatch $opts(-chat) $opts(-timestamp)
    }

    # MarkP2pRetry -chat -timestamp -sid SID: an offer's row whose file is
    # asked for again (jinglefile.tcl, Request): in flight once more under
    # the new session, its old ending cleared.
    method MarkP2pRetry {args} {
        array set opts {-chat "" -timestamp "" -sid ""}
        array set opts $args
        set row [$messagestore rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq ""} return
        set atts [dict get $row attachments]
        set att [lindex $atts 0]
        if {$att eq ""} return
        dict set att p2p_state ""
        dict set att p2p_sid $opts(-sid)
        $messagestore setP2pRow $opts(-chat) $opts(-timestamp) -attachments [lreplace $atts 0 0 $att]
        $messagestore clearFailReason $opts(-chat) $opts(-timestamp)
        $self EmitMessagePatch $opts(-chat) $opts(-timestamp)
    }

    # MarkP2pThumb -chat -timestamp -thumb DATAURI: the offer's XEP-0264
    # thumbnail, fetched after its row was made (jinglefile.tcl), unless the
    # row has one.
    method MarkP2pThumb {args} {
        array set opts {-chat "" -timestamp "" -thumb ""}
        array set opts $args
        set row [$messagestore rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq "" || $opts(-thumb) eq ""} return
        set atts [dict get $row attachments]
        set att [lindex $atts 0]
        if {$att eq "" || [dict getdef $att thumb ""] ne ""} return
        dict set att thumb $opts(-thumb)
        $messagestore setP2pRow $opts(-chat) $opts(-timestamp) -attachments [lreplace $atts 0 0 $att]
        $self EmitMessagePatch $opts(-chat) $opts(-timestamp)
    }

    # mark_p2p_state -chat -id -state declined|cancelled|failed|expired:
    # the offer's row will never get its file; the state is its fail_reason
    # and the attachment's p2p_state.
    method mark_p2p_state {args} {
        set args [$self RowArgs $args]
        array set opts {-chat "" -timestamp "" -state failed}
        array set opts $args
        set row [$messagestore rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq ""} return
        set atts [dict get $row attachments]
        set att [lindex $atts 0]
        dict set att p2p_state $opts(-state)
        $messagestore setP2pRow $opts(-chat) $opts(-timestamp) \
            -attachments [lreplace $atts 0 0 $att] -fail_reason $opts(-state)
        $self EmitMessagePatch $opts(-chat) $opts(-timestamp)
    }

    # The announcement of a file this device received directly: the row
    # the offer made takes the message's ids, its stanza and, when the row
    # has none, the share's thumbnail (a JET offer names none; the
    # announcement brings it inside the OMEMO 2 envelope) rather than a
    # second row being inserted. The session is the share's <jinglepub/>
    # (or an older build's <p2p/>), or under the legacy OMEMO profile,
    # whose element carries the body alone, the bare <jinglepub/> beside
    # it (BuildMessageStanza). Only from the device the session was with:
    # anyone else naming its sid merges nothing. Under the legacy profile
    # the marker stands outside the ciphertext (omemo.tcl LEGACY_OUTSIDE),
    # where the server could graft it onto any later message of the peer's;
    # such an announcement is merged only when its decrypted text is the
    # fallback body the row's file gives (p2p_fallback_body), and any other
    # is the message it is, its marker taken off ($msgVar's dict, which the
    # caller stores). 1 when merged.
    method MergeP2pAnnouncement {chatJid msgVar} {
        upvar 1 $msgVar msg
        set sid ""
        set pubFrom ""
        set share {}
        foreach att [dict getdef $msg attachments {}] {
            if {[catch {dict size $att}]} continue
            if {[dict getdef $att p2p 0] && [dict getdef $att url ""] eq ""} {
                set sid [dict getdef $att p2p_sid ""]
                set pubFrom [dict getdef $att p2p_from ""]
                set share $att
                break
            }
        }
        if {$sid eq "" && [llength [dict getdef $msg attachments {}]] == 0} {
            lassign [dict getdef $msg jinglepub {}] sid pubFrom
        }
        if {$sid eq ""} { return 0 }
        set where [$client jinglefile RowForSid $sid]
        if {$where eq ""} { return 0 }
        lassign $where rowChat ts peer
        if {$rowChat ne $chatJid} { return 0 }
        set author [dict getdef $msg from_jid ""]
        if {[dict getdef $msg from_resource ""] ne ""} {
            append author /[dict get $msg from_resource]
        }
        if {$peer ne "" && [jid norm $author] ne [jid norm $peer]} { return 0 }
        if {$pubFrom ne "" && $peer ne "" && [jid norm $pubFrom] ne [jid norm $peer]} { return 0 }
        # A JET file's row takes only an encrypted announcement: one in the
        # clear (which anyone the peer's server lets speak as the peer could
        # write) would put its ids and its picture on an encrypted file.
        set row [$messagestore rowAt $chatJid $ts]
        if {$row ne "" && [dict getdef $row encryption ""] eq "omemo"
                && [dict getdef $msg encryption ""] ne "omemo"} {
            return 0
        }
        if {[dict getdef $msg omemo_profiles ""] eq "legacy"} {
            set rowAtt [expr {$row eq "" ? "" : [lindex [dict get $row attachments] 0]}]
            set text [RawBody [dict getdef $msg raw_xml ""]]
            if {$rowAtt eq "" || [catch {dict size $rowAtt}]
                    || $text ne [p2p_fallback_body [dict getdef $rowAtt name ""]]} {
                set msg [WithoutP2pMarker $msg $text]
                return 0
            }
        }
        set attOpts {}
        set atts [expr {$row eq "" ? {} : [dict get $row attachments]}]
        set att [lindex $atts 0]
        set changed 0
        if {$att ne "" && [dict getdef $share thumb ""] ne "" && [dict getdef $att thumb ""] eq ""} {
            foreach k {thumb thumb_width thumb_height} {
                if {[dict exists $share $k]} { dict set att $k [dict get $share $k] }
            }
            set changed 1
        }
        # A JET file's name and type came in the session-initiate, in clear
        # (name_unauthenticated, jinglefile.tcl); the announcement sealed in
        # the envelope (OMEMO 2: the share is inside it) is the sender's own
        # word and replaces them.
        if {$att ne "" && [dict getdef $att name_unauthenticated 0]
                && [dict getdef $msg encryption ""] eq "omemo"
                && [dict getdef $msg omemo_profiles ""] ne "legacy"
                && [dict getdef $share name ""] ne ""} {
            dict set att name [dict get $share name]
            if {[dict getdef $share mime ""] ne ""} { dict set att mime [dict get $share mime] }
            dict set att name_unauthenticated 0
            set changed 1
        }
        if {$changed} { set attOpts [list -attachments [lreplace $atts 0 0 $att]] }
        $messagestore setP2pRow $chatJid $ts \
            -server_id [dict getdef $msg server_id ""] \
            -origin_id [dict getdef $msg origin_id ""] \
            -raw_xml [dict getdef $msg raw_xml ""] {*}$attOpts
        $self EmitMessagePatch $chatJid $ts
        return 1
    }

    # A slot, and whether to encrypt into it.
    #
    # For a host that uploads its own bytes (see `file slot`). The two answers
    # come together because asking for them apart is how a client gets it
    # wrong: a chat switched to OMEMO between the two questions would put the
    # file on the server in the clear. Only this module knows the chat's mode,
    # so only this module may say.
    #
    # `-size` is the plaintext size. What goes up when encrypting is 16 bytes
    # longer -- XEP-0454 is AES-256-GCM and the tag rides with the ciphertext
    # -- and the slot is asked for that, since the server enforces the size it
    # was told against the body it receives.
    #
    # `-at` (since 1.2.11) says the file is for a scheduled send (send_file
    # -url -at): such a file never goes to the chat's gateway, which would
    # have to keep it until it goes (as `file upload -peer` is never told
    # for a scheduled file); the account's own service as for any chat.
    # `-own 1` (since 1.2.14) asks the account's own service whatever the
    # gateway serves: a host's retry after its PUT to the gateway failed.
    method upload_slot {args} {
        array set opts {-chat "" -name "" -size 0 -mime "" -at "" -own 0 \
            -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client message upload_slot \
                $opts(-command) $opts(-onerror)]
        set chatJid $opts(-chat)
        lassign [$self DeriveAddressing $chatJid] msgType
        set encMode [$self OutgoingEncMode $chatJid $msgType]
        # Refused here, before the tag below makes an empty file 16 bytes
        # that `file slot` would ask a slot for.
        if {$opts(-size) == 0} {
            $client file SlotFailed $opts(-onerror) "file is empty"
            return
        }
        set mime $opts(-mime)
        if {$mime eq ""} { set mime [attachment_mime $opts(-name)] }
        # A chat at a gateway whose JID takes uploads itself: its slot, the
        # file in the clear (UploadPeer); the account's own
        # service when the gateway has none or gives none.
        set peer [$self UploadPeer $chatJid $encMode]
        if {$opts(-at) ne "" && $opts(-at) != 0} { set peer "" }
        # A host's own fallback after its PUT to the gateway failed: the
        # account's service, never the gateway.
        if {[string is true -strict $opts(-own)]} { set peer "" }
        if {[$client file AtGateway $peer]} {
            $client file GatewayService $peer [mymethod OnGatewayForSlot \
                $chatJid $encMode $opts(-name) $opts(-size) $mime $opts(-command) $opts(-onerror)]
            return
        }
        $self OwnUploadSlot $chatJid $encMode $opts(-name) $opts(-size) $mime \
            $opts(-command) $opts(-onerror)
    }

    method OnGatewayForSlot {chatJid encMode name size mime cmd ecb service max} {
        if {$service eq ""} {
            $self OwnUploadSlot $chatJid $encMode $name $size $mime $cmd $ecb
            return
        }
        $client file SlotAt $service $max $name $size $mime \
            [mymethod OnUploadSlot 0 $cmd] \
            [mymethod OnGatewaySlotRefused $service $chatJid $encMode $name $size $mime $cmd $ecb] \
            gateway
    }

    # The gateway gave no slot: the account's own service, as if it had
    # none. Over its limit is the file's own fault and is said as it is,
    # the gateway's own <file-too-large/> too (R1-24 of the gateway
    # review): sent through our service, the file would bounce when the
    # gateway fetched it.
    method OnGatewaySlotRefused {service chatJid encMode name size mime cmd ecb why} {
        if {[string match "file exceeds gateway limit*" $why]} {
            {*}$ecb $why
            return
        }
        set tooLarge [$client file GatewayTooLarge $why $size]
        if {$tooLarge ne ""} {
            {*}$ecb $tooLarge
            return
        }
        jlog inform "upload slot: $service at its gateway gave none ($why); the account's own service instead"
        $self OwnUploadSlot $chatJid $encMode $name $size $mime $cmd $ecb
    }

    # A slot of the account's own service for upload_slot.
    method OwnUploadSlot {chatJid encMode name size mime cmd ecb} {
        # Under OMEMO, and with file_never_plain on in any
        # chat: the host encrypts into the slot (XEP-0454).
        set encrypt [$self UploadEncrypt $encMode $chatJid]
        # A plain file's slot names its name and type, as `file upload`
        # asks for one. An encrypted file for a sealed message (OMEMO:
        # UploadHide) names neither (as `file upload -hide`
        # asks for its own: upload_hidden_slot): a random name with no
        # extension and application/octet-stream, the Content-Type the
        # host's PUT states (the slot's `content_type`). The real name and
        # type go only inside the envelope, from send_file's -name and -mime.
        if {$encrypt} { incr size 16 }
        if {$encrypt} {
            set hide [$self UploadHide $encMode $chatJid]
            if {$hide ne "0"} { lassign [upload_hidden_slot $hide $name $mime] name mime }
        }
        $client file slot -name $name -size $size -mime $mime \
            -onerror $ecb \
            -command [mymethod OnUploadSlot $encrypt $cmd]
    }

    method OnUploadSlot {encrypt cmd slot} {
        if {$cmd eq ""} return
        {*}$cmd [dict replace $slot encrypt $encrypt]
    }

    # upload_file -chat CHAT -path PATH ?-name NAME? -id ID (since
    # 1.3.0-beta5): a file put up ahead of its send, as a composer does
    # the moment a file is picked, with no row written and nothing sent.
    # The upload is the one send_file -path would make for the chat now
    # (StartUpload's): encrypted as UploadEncrypt says, to the chat's
    # gateway's service where UploadPeer names one, the account's upload
    # service otherwise; under the host's ID (a negative number, so
    # neither a row's stamp nor one NewTransfer counts out), so `file
    # <Update>` reports it by that and `file cancel -id` stops it. Answers {url
    # hash encrypt}: the url (aesgcm:// when encrypted) for a send_file
    # -url or a send_album file later, the plaintext's SHA-256 for its
    # -hash, and whether it went up encrypted -- which the host checks
    # against upload_encrypt when it sends, since the chat's encryption
    # may have been turned on or off meanwhile. Refused at once
    # ({MESSAGE UPLOAD_FILE ROUTE}) for a chat whose files go another
    # way: a direct transfer to the contact's device (P2pTarget), an
    # MTProto secret chat or a Matrix chat; and an OTR secret
    # chat as send_file refuses it. Nothing on the server is deleted when
    # the host drops the file instead (XEP-0363 has no delete): the url
    # is simply never sent.
    method upload_file {args} {
        array set opts {-chat "" -path "" -name "" -id "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client message upload_file \
                $opts(-command) $opts(-onerror)]
        set chatJid $opts(-chat)
        set path $opts(-path)
        if {![string is entier -strict $opts(-id)]} { error "upload_file: -id is required, a number" }
        foreach {routed why} [list \
                [expr {[$self PrivateChat $chatJid] eq "mtproto"}] "an MTProto secret chat" \
                [$self MatrixRoutes $chatJid] "a Matrix chat" \
                [expr {[$self P2pTarget $chatJid $path] ne ""}] "a direct transfer"] {
            if {$routed} {
                return -code error -errorcode {MESSAGE UPLOAD_FILE ROUTE} \
                    "upload_file: the file goes as $why, at send_file"
            }
        }
        $self RefuseSecret $chatJid "a file"
        if {![file isfile $path] || ![file readable $path]} {
            $client file SlotFailed $opts(-onerror) "file not readable"
            return
        }
        if {[file size $path] == 0} {
            $client file SlotFailed $opts(-onerror) "file is empty"
            return
        }
        lassign [$self DeriveAddressing $chatJid] msgType
        set encMode [$self OutgoingEncMode $chatJid $msgType]
        set encrypt [$self UploadEncrypt $encMode $chatJid]
        # Read now: the host may drop its copy once the url is in hand.
        set hash ""
        catch {set hash [sha256_file_b64 $path]}
        $client file upload -id $opts(-id) -path $path -name $opts(-name) \
            -encrypt $encrypt -hide [$self UploadHide $encMode $chatJid] \
            -peer [$self UploadPeer $chatJid $encMode] \
            -command [mymethod OnFileUploaded $opts(-command) $opts(-onerror) $hash $encrypt] \
            -onerror $opts(-onerror)
    }

    method OnFileUploaded {cmd ecb hash encrypt url} {
        if {$url eq ""} {
            $client file SlotFailed $ecb "the upload failed"
            return
        }
        if {$cmd eq ""} return
        {*}$cmd [dict create url $url hash $hash encrypt $encrypt]
    }

    # upload_encrypt -chat CHAT (since 1.3.0-beta5): whether a file for
    # the chat goes up encrypted now (UploadEncrypt), so a host holding a
    # file upload_file put up earlier knows whether its url still fits:
    # one put up in the clear for a chat now encrypted, or the other way,
    # is uploaded again rather than sent.
    tackymethod upload_encrypt {args} {
        array set opts {-chat ""}
        array set opts $args
        lassign [$self DeriveAddressing $opts(-chat)] msgType
        return [$self UploadEncrypt [$self OutgoingEncMode $opts(-chat) $msgType] $opts(-chat)]
    }

    # The transfer id is the message id (== own_id == timestamp), so the GUI,
    # which keys an outgoing attachment by its message id, correlates upload
    # progress without a handshake. Progress/terminal state reach the GUI via
    # the file module's `file <Update>` event; OnUploaded is the internal
    # completion that turns the GET URL into the actual outgoing stanza.
    method StartUpload {chatJid oid ts path att encMode {direct 1}} {
        $client file upload -id $ts -path $path -name [dict getdef $att name ""] \
            -encrypt [$self UploadEncrypt $encMode $chatJid] \
            -hide [$self UploadHide $encMode $chatJid] \
            -peer [$self UploadPeer $chatJid $encMode] \
            -command [mymethod OnUploadDone $chatJid $oid $ts $path $att $encMode $direct] \
            -onerror [mymethod OnUploadError $chatJid $oid $ts $path $att $encMode $direct]
    }

    # The file module's words for a failed upload (-onerror): the same end
    # as OnUploadDone's with no url, the words kept on the row.
    method OnUploadError {chatJid oid ts path att encMode direct err} {
        $self OnUploadDone $chatJid $oid $ts $path $att $encMode $direct "" $err
    }

    # A row whose upload failed: failed, fail_reason `upload`, and the
    # words it failed with kept as its `error` (Message) and told in the
    # <Status>, so a host can say why rather than only that.
    method FailUpload {chatJid oid ts {text ""} {direct ""}} {
        # Told only when a row changed: one retracted or moved on meanwhile
        # is not failed now.
        if {![$messagestore markUploadFailed $chatJid $oid $text]} return
        set extra [expr {$text ne "" ? [list -error $text] : {}}]
        # Whether `send_direct` can send it (DirectOffer), when asked.
        if {$direct ne ""} { lappend extra -direct $direct }
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status failed -fail_reason upload {*}$extra
        # A forward's file that was holding later sends (Held) failed.
        if {[dict exists $Held $oid]} {
            dict unset Held $oid
            $self FlushHeld $chatJid
        }
    }

    # An upload's end. One that failed, for any reason but a cancel (the
    # user's, never sent another way), goes direct where the chat allows,
    # once -- never again after a direct send that fell back to it
    # ($direct 0) -- when file_direct_fallback is on (DirectFallback, the
    # default); else, and where no device can take it, the row fails with
    # its <Status> saying whether `send_direct` can still send it
    # (DirectOffer).
    method OnUploadDone {chatJid oid ts path att encMode direct url {text ""}} {
        if {$url eq "" && $direct && $text ne "cancelled" && $path ne "" && [file isfile $path]} {
            set size [file size $path]
            set why [if {$text ne ""} {string cat $text} else {string cat "the upload failed"}]
            if {[$self DirectFallback]} {
                set target [$self DirectTarget $chatJid $size 1]
                if {$target ne "" && [$client jinglefile send -id $ts -chat $chatJid -oid $oid \
                        -to $target -path $path -att $att \
                        -encrypt [expr {$encMode eq "omemo"}] \
                        -command [mymethod OnP2pOutcome $chatJid $oid $ts $att $encMode $path $why]]} {
                    return
                }
            }
            $self FailUpload $chatJid $oid $ts $text [$self DirectOffer $chatJid $size]
            return
        }
        $self OnUploaded $chatJid $oid $ts $att $encMode $url $text
    }

    method OnUploaded {chatJid oid ts att encMode url {text ""}} {
        if {$url eq ""} {
            $self FailUpload $chatJid $oid $ts $text
            return
        }
        set ownRow [$messagestore rowByOwnId $chatJid $oid]
        # The row is gone (`delete`): nothing of it is sent.
        if {$ownRow eq ""} return
        $self RefuseSecret $chatJid "a file"
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        lassign [RowThread $ownRow] thread threadParent
        # A file sent as a reply (send_file -reply_to_id with no caption).
        set replyId [if {$ownRow ne ""} {dict get $ownRow reply_id}]
        set replyTo [if {$ownRow ne ""} {dict get $ownRow reply_to}]
        # OMEMO: the aesgcm:// fragment carries the media key, so the URL must
        # ride inside the OMEMO body, never a cleartext OOB. RetrySend encrypts
        # it and parks the row pending if the session isn't ready yet.
        if {$encMode eq "omemo"} {
            $messagestore markUploaded $chatJid $oid $url \
                [::tacky::core::xml::write [$self BuildMessageStanza readable $chatJid $url $oid \
                    $msgType $toJid omemo $replyId $replyTo 0 "" "" [dict replace $att url $url] {} \
                    $thread $threadParent]] \
                [ShareAttachments $att $url] omemo
            # The row again, now with the url on its attachment: a host that
            # let the local copy go with the upload (MEDIA.md §0.5) has
            # nothing else to fetch the picture by, and a status alone
            # carries no attachment.
            $self EmitMessagePatch $chatJid $ts
            $client emit message <Status> -jid $chatJid \
                -timestamp $ts -server_status pending
            $self RetrySend [dict create chat_jid $chatJid body $url \
                own_id $oid encryption omemo reply_id $replyId reply_to $replyTo]
            return
        }
        # Plaintext share: the url is both the body and the XEP-0066 <x>.
        # The share dict is the SIMS envelope's contents, and is given only
        # here. The OMEMO branch above emits no OOB and no SIMS: both would be
        # cleartext beside an encrypted body, and a XEP-0264 thumbnail in the
        # clear is a preview of the picture the user asked us to encrypt.
        set stanza [$self BuildMessageStanza wire $chatJid $url $oid \
            $msgType $toJid "" $replyId $replyTo 0 "" $url [dict replace $att url $url] {} \
            $thread $threadParent {}]
        $messagestore markUploaded $chatJid $oid $url [::tacky::core::xml::write $stanza] \
            [ShareAttachments $att $url] ""
        $self EmitMessagePatch $chatJid $ts
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status pending
        # In flight from here, so RetryPending doesn't send it twice.
        $self MarkWired $oid
        $self WriteOrFail $chatJid $oid $stanza
        $self AfterWrite $chatJid $oid
    }

    # pending_uploads: every row of ours whose file is still only on this
    # device -- `uploading`, or `failed` with retry_upload still to come --
    # with the path it would be sent from, oldest first. A host that keeps
    # a copy of each file it sends, so a failed upload can be retried after
    # a restart, bounds those copies by a size and removes the oldest; this
    # names the ones it must keep, since without the file there is nothing
    # to retry from. A row whose attachment names no path (a url the host
    # uploaded itself, a direct transfer's) is left out: nothing of it is
    # on disk to keep.
    tackymethod pending_uploads {args} {
        set out {}
        foreach row [$messagestore pendingUploads] {
            # One entry per file kept: an album names several.
            foreach att [dict getdef $row attachments {}] {
                set path [dict getdef $att path ""]
                if {$path eq ""} continue
                lappend out [dict create chat [dict get $row chat_jid] \
                    timestamp [dict get $row timestamp] path $path \
                    server_status [dict get $row server_status]]
            }
        }
        # A scheduled message's files (schedule.tcl), until they are up:
        # held in scheduled_message, never in the history.
        if {[$client has schedule]} {
            lappend out {*}[$client schedule PendingUploads]
            set out [lsort -command {apply {{a b} {
                expr {[dict get $a timestamp] - [dict get $b timestamp]}
            }}} $out]
        }
        return $out
    }

    # Re-attempt a failed upload using the local file recorded on the row. A
    # missing source surfaces as a `file <Update>` failed (file upload checks
    # readability), so no separate guard is needed here.
    tackymethod retry_upload {args} {
        set args [$self RowArgs $args]
        array set opts $args
        set chatJid $opts(-chat)
        if {[$self PrivateChat $chatJid] eq "mtproto"} {
            return [$client mtproto RetryUpload $chatJid $opts(-timestamp)]
        }
        if {[$self MatrixRoutes $chatJid]} {
            return [$client matrix RetryUpload $chatJid $opts(-timestamp)]
        }
        $self RefuseSecret $chatJid "a file"
        set ts $opts(-timestamp)
        set row [lindex [$messagestore get ids $chatJid [list $ts]] 0]
        if {$row eq "" || ![dict exists $row content] \
            || [dict get $row content type] ne "media"} return
        set atts [dict get $row content attachments]
        # An album goes on from its first file still without a url.
        if {[llength $atts] > 1} {
            set oid [dict get $row own_id]
            $messagestore markUploading $chatJid $oid
            $client emit message <Status> -jid $chatJid \
                -timestamp $ts -server_status uploading -fail_reason ""
            $self AlbumNext $chatJid $oid [dict get $row timestamp]
            return
        }
        set att [lindex $atts 0]
        # The host's small PNG (thumb_png) is no field of the host's view
        # above; the stored row keeps it for this retry (SfsNode, and the
        # tiny thumbnail of a share in the clear, LegacySimsNode).
        set rawAtt [lindex [dict getdef [$messagestore rowAt $chatJid $ts] attachments {}] 0]
        if {[catch {dict get $rawAtt thumb_png} png] == 0 && $png ne ""} {
            dict set att thumb_png $png
        }
        set path [dict get $att path]
        # Nothing to retry from: the bytes were uploaded by whoever sent this
        # and we never had a copy. Retrying would mark the row failed for a
        # reason that says "file not readable", which is true and useless.
        if {$path eq ""} return
        # A file the contact declined is theirs to take or not: a retry offers
        # it to their device again and waits
        # for their Accept, as the first offer did, and never puts it on a
        # server for them to get without one. No device of theirs can be
        # offered it now: refused, the row left declined.
        if {[dict get $row server_status] eq "failed"
                && [dict getdef $row fail_reason ""] eq "declined"} {
            return [$self ReofferDeclined $chatJid $row $att $path]
        }
        set oid [dict get $row own_id]
        set encMode [dict getdef $row encryption ""]
        $messagestore markUploading $chatJid $oid
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status uploading -fail_reason ""
        $self StartUpload $chatJid $oid $ts $path [dict remove $att url] $encMode
    }

    # retry_upload's declined file offered directly again: a new session
    # (jinglefile send), the row `uploading` until the contact accepts or
    # says no again (OnReofferOutcome).
    method ReofferDeclined {chatJid row att path} {
        if {![file isfile $path]} {
            error "retry_upload: the declined file is not on this device"
        }
        set target [$self DirectTarget $chatJid [file size $path] 1]
        if {$target eq ""} {
            error "retry_upload: the contact declined the file, and no device of [jid bare $chatJid] can be offered it now"
        }
        set att [dict remove $att url]
        set oid [dict get $row own_id]
        set ts [dict get $row timestamp]
        set encMode [dict getdef $row encryption ""]
        $messagestore markUploading $chatJid $oid
        # Kept on the stored row while the offer runs: a restart that cuts
        # it off leaves the file declined (failStaleUploads), not an upload.
        $messagestore setP2pRow $chatJid $ts -fail_reason declined
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status uploading -fail_reason ""
        if {![$client jinglefile send -id $ts -chat $chatJid -oid $oid \
                -to $target -path $path -att $att \
                -encrypt [expr {$encMode eq "omemo"}] \
                -command [mymethod OnReofferOutcome $chatJid $oid $ts $att $encMode]]} {
            $self MarkP2pSendFailed $chatJid $oid $ts declined
            error "retry_upload: the direct transfer could not start"
        }
        return $ts
    }

    # The end of a declined file's new offer: announced once the contact
    # took it, as any direct send is; else the row is declined again,
    # whatever ended it -- a transport that failed, a cancel, a device gone
    # -- with those words beside it. Never an upload: that is how the file
    # reached the contact without their Accept (#38).
    method OnReofferOutcome {chatJid oid ts att encMode outcome args} {
        if {$outcome eq "ok"} {
            lassign $args url sid peer
            $messagestore clearFailReason $chatJid $ts
            $self SendAnnouncement $chatJid $oid $ts $att $encMode $url $sid $peer
            return
        }
        set reason [lindex $args 0]
        if {$outcome eq "cancelled"} { set reason cancelled }
        $self MarkP2pSendFailed $chatJid $oid $ts declined \
            [if {$reason ni {declined decline ""}} {string cat $reason}]
    }

    method OnSmAck {args} {
        set stanzas [dict get $args -stanzas]
        set ownIds {}
        foreach stanza $stanzas {
            if {[dict get $stanza tag] ne "message"} continue
            set oid [xsearch $stanza -get @id]
            if {$oid ne ""} {
                lappend ownIds $oid
            }
        }
        if {[llength $ownIds] == 0} return
        $self ConfirmOwnIds $ownIds
    }

    # A message stanza queued while no stream was ready that the next
    # stream refused at its flush and dropped (session.tcl Refused): over
    # that server's XEP-0478 limit, which can be smaller than the one the
    # send was checked against (the 256 KiB fallback offline, or the last
    # stream's). No ack will ever come, so the row fails as WriteOrFail
    # fails one the session refuses at the call, too-large with the
    # session's text. And one the server ended a stream over (a stream
    # error's condition, session.tcl Offending), which the session does not
    # write again: failed with that condition, as a bounce is with its
    # stanza error's. A refusal for any other reason leaves the row pending
    # for the next retry, which meets the refusal at the call.
    method OnSmRefused {args} {
        set text [dict getdef $args -error ""]
        if {[string is true -strict [dict getdef $args -too_large 0]]} {
            set reason too-large
        } else {
            # The server ended the stream over it: the stream error's
            # condition is the reason, as a bounce's is.
            set reason [dict getdef $args -condition ""]
            if {$reason eq ""} return
        }
        foreach stanza [dict get $args -stanzas] {
            if {[dict get $stanza tag] ne "message"} continue
            set oid [xsearch $stanza -get @id]
            if {$oid eq ""} continue
            $self ClearWired $oid
            foreach chatJid [$messagestore pendingChatsOf $oid] {
                if {$reason eq "too-large"} {
                    jlog warn "message to $chatJid not sent: too large for the server ($text)"
                } else {
                    jlog warn "message to $chatJid not sent again: the server ended the stream over it ($text)"
                }
                $self MarkOutgoingFailed $chatJid $oid $reason 0 $text
            }
        }
    }

    # Rows of ours settled as the server's: SM acked their stanzas, or
    # (otr.tcl) a secret chat's went out on a stream without SM, where
    # nothing will ever ack it and no archive keeps a copy to judge it by.
    method ConfirmOwnIds {ownIds} {
        # Acked means SM has let go of it: no longer in flight, whether or
        # not it turns out to match a row we were tracking.
        foreach oid $ownIds {
            $self ClearWired $oid
        }
        # An album's source messages (SendAttachTail) are no rows.
        $self AckSources $ownIds
        set confirmed [$messagestore confirmByOwnIds $ownIds]
        foreach c $confirmed {
            # SM-ack never relocates the row (confirmByOwnIds keeps its ts),
            # so newtimestamp == timestamp.
            $client emit message <Confirmed> -jid [dict get $c chat_jid] \
                -timestamp [dict get $c timestamp] \
                -newtimestamp [dict get $c timestamp] -server_status "" \
                -server_id [$self ServerIdAt [dict get $c chat_jid] [dict get $c timestamp]]
        }
    }

    # Pending sends as RetrySend-shaped dicts, by scope:
    #   all          every pending row (reconnect retry)
    #   parked-omemo pending OMEMO not in flight that never left
    #                (NeverLeft), or that this session's RetryPending judged
    #                to send again (ArchiveJudged)
    #   peer-omemo   parked-omemo narrowed to $peerJid
    # The omemo scopes drop rows SM is still holding: re-sending one would
    # duplicate it. That's a WiredNow lookup rather than a WHERE clause -
    # in-flight is per-connection state, so it isn't in the table. They drop
    # too a row whose stanza was built and went (omemo_profiles set) but is
    # not wired now -- a restart's or a fresh session's -- until
    # RetryPending judged it: whether the server has it is the archive's to
    # say (after the catch-up), else the keys' events of the new
    # connection would send it again before the walk had found it, and
    # the peer read it twice (test_flaky_send.tcl
    # flaky-omemo-restart-while-out).
    method PendingSends {scope {peerJid ""}} {
        switch $scope {
            all          { set rows [$messagestore pendingSends] }
            parked-omemo { set rows [$messagestore pendingSends omemo] }
            peer-omemo   { set rows [$messagestore pendingSends omemo $peerJid] }
        }
        set pending {}
        foreach row $rows {
            if {$scope ne "all" && ([$self IsWired [dict get $row own_id]]
                    || (![NeverLeft $row]
                        && ![dict exists $ArchiveJudged [dict get $row own_id]]))} continue
            lappend pending [dict create \
                chat_jid [dict get $row chat_jid] body [dict get $row body] \
                own_id [dict get $row own_id] encryption [dict get $row encryption] \
                reply_id [dict get $row reply_id] reply_to [dict get $row reply_to] \
                timestamp [dict get $row timestamp] \
                omemo_profiles [dict get $row omemo_profiles]]
        }
        return $pending
    }

    # Whether a pending send never left this device: an OMEMO row no stanza
    # was built for yet (parked for keys, NOT_READY), whose omemo_profiles
    # are empty until one is (send, RetrySend, the forward; a media row's
    # goes through RetrySend). No archive holds a copy of it.
    proc NeverLeft {msg} {
        expr {[dict getdef $msg encryption ""] eq "omemo"
            && [dict getdef $msg omemo_profiles ""] eq ""}
    }

    # Decide what to do with each still-pending send, now that catchup has
    # confirmed everything the server actually archived.
    #
    # $archiveFloor is the oldest timestamp that catchup returned ("" if it
    # returned nothing or errored); $complete is its RSM complete flag. The
    # page covers [archiveFloor, now] contiguously, so:
    #   inside that range  - the archive would have shown the message and
    #                        didn't, so the server never got it: re-send.
    #   older than it      - outside the evidence. We can't tell whether it
    #                        was delivered, so stop guessing and mark it
    #                        failed for the user to judge.
    #   complete archive   - nothing is outside the evidence; never fail.
    #   no floor at all    - no evidence; retry, fail nothing.
    # A send that never left (NeverLeft) is outside all of it: the archive
    # cannot hold it, so its encryption is tried again, until ParkedMaxPasses
    # connects have found it parked (ParkedTooLong).
    method RetryPending {{archiveFloor ""} {complete 0}} {
        foreach msg [$self PendingSends all] {
            set chatJid [dict get $msg chat_jid]
            # Written to the current stream: SM owns it for ack or replay,
            # so it isn't ours to re-send or judge.
            if {[$self IsWired [dict get $msg own_id]]} continue
            set neverLeft [NeverLeft $msg]
            if {$neverLeft && [$self ParkedTooLong $msg]} continue
            # MUC messages must wait for room join. The account archive
            # holds no room traffic, so the floor can't speak to them; the
            # room's own walk (DoMucCatchup) confirms what the room has. A
            # room already joined whose walk has settled takes them now;
            # any other is marked, and what is still pending once its walk
            # settles is sent then (FlushRoomRetry).
            # A room we are subscribed to (MUC/Sub) takes a subscriber's
            # groupchat unjoined, and the account archive this walk read
            # holds its copies: it is sent to now.
            if {[string match {*\?join} $chatJid]} {
                regsub {\?join$} $chatJid {} roomJid
                set joined [expr {[catch {$client muc is_joined -jid $roomJid} j] == 0 && $j}]
                if {($joined && ![$self RoomSyncing $chatJid])
                        || (!$joined && [catch {$client muc Subscribed $roomJid} sub] == 0 && $sub)} {
                    dict set ArchiveJudged [dict get $msg own_id] 1
                    $self RetrySend $msg
                } else {
                    set PendingRetry($roomJid) 1
                }
                continue
            }
            set ts [expr {[dict exists $msg timestamp] \
                ? [dict get $msg timestamp] : 0}]
            if {!$neverLeft && !$complete && $archiveFloor ne "" && $ts < $archiveFloor} {
                jlog debug "RetryPending $chatJid oid=[dict get $msg own_id]:\
                    predates archive floor, marking delivery-failed"
                $self MarkOutgoingFailed $chatJid [dict get $msg own_id] delivery
                continue
            }
            dict set ArchiveJudged [dict get $msg own_id] 1
            $self RetrySend $msg
        }
    }

    # Count one more connect that found $msg parked for keys; at
    # ParkedMaxPasses, once it is ParkedMinAgeUs old, fail it as `encrypt`
    # (the user's retry, or a send in the clear) and answer 1. A send that
    # will never get its keys otherwise stays pending for good.
    method ParkedTooLong {msg} {
        set oid [dict get $msg own_id]
        dict incr ParkedPasses $oid
        set passes [dict get $ParkedPasses $oid]
        set age [expr {[tacky::clock microseconds] - [dict getdef $msg timestamp 0]}]
        if {$passes < $ParkedMaxPasses || $age < $ParkedMinAgeUs} { return 0 }
        jlog warn "message to [dict get $msg chat_jid] oid=$oid: still waiting for\
            OMEMO keys after $passes connects; marking it not sent"
        dict unset ParkedPasses $oid
        $self MarkOutgoingFailed [dict get $msg chat_jid] $oid encrypt 0 \
            "no OMEMO keys for the recipient after $passes connections"
        return 1
    }

    # omemo:<SwitchedOff> -jid J: the user turned OMEMO off for a chat (a
    # room by its bare JID). Its sends still parked for keys would otherwise
    # wait for keys the chat no longer asks for: they fail as `encrypt`, to
    # be sent again (in the clear, or encrypted once it is back on) by the
    # user. One already written stays SM's.
    method OnOmemoSwitchedOff {args} {
        set jid [dict get $args -jid]
        foreach msg [$self PendingSends all] {
            set chatJid [dict get $msg chat_jid]
            if {$chatJid ne $jid && $chatJid ne "${jid}?join"} continue
            if {[$self IsWired [dict get $msg own_id]] || ![NeverLeft $msg]} continue
            jlog debug "OMEMO switched off for $jid: oid=[dict get $msg own_id] marked not sent"
            dict unset ParkedPasses [dict get $msg own_id]
            $self MarkOutgoingFailed $chatJid [dict get $msg own_id] encrypt 0 \
                "encryption was turned off before it could be sent"
        }
        if {[llength $HeldRetractions]} { $self FlushHeldRetractions }
        $self FlushSignalsOf $jid
    }

    # Bus callback for omemo:<SessionReady>/<DevicelistResolved> on
    # $peerJid. Retries pending OMEMO sends to $peerJid still parked off
    # the wire: re-running encrypt either succeeds, stays pending (still
    # warming), or TERMINAL-fails (empty device_list).
    method OnOmemoSessionReady {args} {
        array set opts $args
        set peerJid $opts(-jid)
        set pending [$self PendingSends peer-omemo $peerJid]
        # Said only when there is something to retry: a connect hears this
        # for every contact's device lists, two or three times each.
        if {[llength $pending]} {
            jlog debug "omemo:<SessionReady> $peerJid: [llength $pending] pending omemo send(s) to retry"
        }
        foreach msg $pending {
            $self RetrySend $msg
        }
        if {[llength $HeldRetractions]} { $self FlushHeldRetractions }
        $self FlushSignalsOf $peerJid
        $self FlushSealedSources
    }

    # Called via bus when omemo's account-level state (store + own
    # device_list) is ready. Unlike OnOmemoSessionReady this isn't tied
    # to one peer: retry every pending OMEMO send that never reached the
    # wire, since they were all blocked on the same account prerequisite.
    method OnOmemoSelfReady {args} {
        set pending [$self PendingSends parked-omemo]
        if {[llength $pending]} {
            jlog debug "omemo:<SelfReady>: [llength $pending] pending omemo send(s) to retry"
        }
        foreach msg $pending {
            $self RetrySend $msg
        }
        if {[llength $HeldRetractions]} { $self FlushHeldRetractions }
        if {[llength $HeldSignals]} { $self FlushHeldSignals }
        $self FlushSealedSources
    }

    # Called via bus when a MUC room is joined - sync its archive; the
    # pending retries RetryPending marked for the room go out once that
    # walk settles (FlushRoomRetry), so a send the room already has is
    # confirmed by its copy rather than sent twice. <Joined> fires on the
    # first self-presence, so the archive page races the room's own
    # replay; whichever lands second dedups.
    method OnMucJoined {args} {
        set roomJid [dict get $args -jid]
        # The room's history follows our self-presence (LiveStamp).
        catch {dict set JoinHistory [jid norm [jid bare $roomJid]] 1}
        # Whether the room's stanza-ids are its own (ArchiveStanzaId): muc
        # asks the room's disco#info on joining and tells its answer as
        # <RoomInfo> (OnMucRoomInfo); one already in is taken here.
        if {![catch {jid norm [jid bare $roomJid]} room] && ![dict exists $RoomFeatures $room]
                && ![catch {$client muc room_info -jid $room} info]
                && [dict getdef $info fetched 0]} {
            $self OnMucRoomInfo -jid $room -info $info
        }
        # A read held while we were not in the room (RoomDisplayed).
        if {![catch {jid norm [jid bare $roomJid]} room]} { $self ReleaseRoomMarker $room }
        # Our occupant id there is in now (ArchivedOwnOrHold).
        $self SettleProvisionalOwn
        $self DoMucCatchup ${roomJid}?join
    }

    # The room's walk settled: what RetryPending marked for it and is
    # still pending goes out now, if we are in the room. The rows are read
    # from the store here, not kept from when RetryPending marked the
    # room: one confirmed or failed since (the walk's copy, a resume's SM
    # ack, the room's own echo) is not sent again, and two runs that
    # marked the room send each row once.
    method FlushRoomRetry {roomChatJid} {
        if {[dict exists $RoomWalkQueue $roomChatJid]} return
        regsub {\?join$} $roomChatJid {} roomJid
        if {![info exists PendingRetry($roomJid)]} return
        if {[catch {$client muc is_joined -jid $roomJid} joined] || !$joined} return
        unset PendingRetry($roomJid)
        foreach msg [$self PendingSends all] {
            if {[dict get $msg chat_jid] ne $roomChatJid} continue
            if {[$self IsWired [dict get $msg own_id]]} continue
            dict set ArchiveJudged [dict get $msg own_id] 1
            $self RetrySend $msg
        }
    }

    # An encrypted sticker's fallback: what a reader
    # without XEP-0449 draws is a XEP-0454 share, an aesgcm:// url in the
    # encrypted body, as Conversations sends its own pictures -- the
    # sticker's own https url there would be a link to it, which no such
    # reader draws without an OOB beside it, and an OOB in the clear would
    # tell the server which sticker went. So the picture is uploaded again,
    # encrypted under a key of its own, once per send: the bytes from the
    # file module's copy when it holds one, else fetched from the sticker's
    # url. Then the row is sent (RetrySend), its body the aesgcm:// url, or
    # the sticker's name when no copy could be had or uploaded:
    # a sticker is never held back for its fallback.
    method PrepareStickerFallback {chatJid oid att} {
        if {[dict exists $StickerPrep $oid]} return
        set url [dict get $att url]
        if {![regexp -nocase {^https?://} $url]} {
            $self StickerFallbackDone $chatJid $oid "" ""
            return
        }
        dict set StickerPrep $oid 1
        # The copy keeps the picture's extension: an encrypted upload's slot
        # (upload_hidden_slot) keeps it, with the type, under a
        # random name when a device gets the message under OMEMO 0.3, whose
        # readers draw by the url's extension and the type served; under
        # OMEMO 2 alone it names neither (UploadHide).
        set ext [string tolower [file extension [attachment_basename $url]]]
        if {$ext ni {.png .webp .gif .jpg .jpeg .avif}} {
            set ext [dict getdef {image/png .png image/webp .webp image/gif .gif
                image/jpeg .jpg image/avif .avif} [string tolower [dict getdef $att mime ""]] .png]
        }
        if {[catch {
            set dir [file join [$client cget -cache-dir] attachments sticker-out $oid]
            file delete -force $dir
            file mkdir $dir
        } err]} {
            jlog warn "sticker $oid: no room for its fallback copy ($err); sent with its name"
            $self StickerFallbackDone $chatJid $oid "" ""
            return
        }
        set path [file join $dir sticker$ext]
        if {![catch {$client file plain_copy -url $url} held] && [file isfile $held]
                && ![catch {file copy -force $held $path}]} {
            $self StickerFallbackUpload $chatJid $oid $dir $path
            return
        }
        set owner [$client cget -owner]
        if {[catch {$owner transfer cget -backend} backend] || $backend ni {builtin host}} {
            # A backend that writes no files (the browser worker's) has no
            # copy to encrypt.
            $self StickerFallbackDone $chatJid $oid $dir ""
            return
        }
        if {[catch {
            $owner transfer request -method GET -url $url -file $path \
                -max-bytes 4194304 -timeout 30000 \
                -acc [jid bare [$client cget -jid]] \
                -command [list apply {{self chatJid oid dir path token result} {
                    if {[dict get $result status] eq "ok"
                            && [dict get $result code] >= 200 && [dict get $result code] <= 299
                            && [file isfile $path] && [file size $path] > 0} {
                        $self StickerFallbackUpload $chatJid $oid $dir $path
                    } else {
                        jlog warn "sticker $oid: its picture could not be fetched; sent with its name"
                        $self StickerFallbackDone $chatJid $oid $dir ""
                    }
                }} $self $chatJid $oid $dir $path]
        } err]} {
            jlog warn "sticker $oid: its picture could not be fetched ($err); sent with its name"
            $self StickerFallbackDone $chatJid $oid $dir ""
        }
    }

    method StickerFallbackUpload {chatJid oid dir path} {
        $client file upload -path $path -encrypt 1 -hide [$self UploadHideNow $chatJid] \
            -command [mymethod StickerFallbackDone $chatJid $oid $dir] \
            -onerror [list apply {{self chatJid oid dir why} {
                jlog warn "sticker $oid: its encrypted copy was not uploaded ($why); sent with its name"
                $self StickerFallbackDone $chatJid $oid $dir ""
            }} $self $chatJid $oid $dir]
    }

    # The fallback's end: $url the aesgcm:// copy, or "" for none. The row,
    # still pending, goes out now.
    method StickerFallbackDone {chatJid oid dir url} {
        if {$dir ne ""} { catch {file delete -force $dir} }
        dict unset StickerPrep $oid
        dict set StickerFallbacks $oid [expr {[is_aesgcm_url $url] ? $url : ""}]
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row eq ""} {
            dict unset StickerFallbacks $oid
            return
        }
        $self RetrySend [dict create chat_jid $chatJid body [dict get $row body] \
            own_id $oid encryption [dict get $row encryption] \
            reply_id [dict getdef $row reply_id ""] reply_to [dict getdef $row reply_to ""]]
    }

    # Retry a still-pending message. Uses BuildMessageStanza so OMEMO
    # chats get re-encrypted against the current device_list (the
    # device_list may have changed since the original send; replaying a
    # stored stanza would either leak cleartext or send to a
    # stale recipient set). Honors the row's stamped `encryption` —
    # automatic retries never downgrade an OMEMO message to plaintext
    # even if the per-chat toggle was flipped off in the meantime.
    # Whether a stored row names an aesgcm:// url anywhere it could go out:
    # its body, an attachment, or a forward's header and share.
    proc RowCarriesAesgcm {row} {
        foreach k {body attachments forward} {
            set v [dict getdef $row $k ""]
            if {[string match -nocase *aesgcm://* $v] || [string match -nocase *aescbc://* $v]} { return 1 }
        }
        return 0
    }

    # What a stored row goes out with, rebuilt from it (RetrySend, and a
    # scheduled message's files once they are up, ScheduledWire): a dict
    # {body replyId replyTo share oobUrl extra thread threadParent} for
    # BuildMessageStanza, or "" when an encrypted sticker's fallback had to
    # be uploaded first (PrepareStickerFallback sends the row once it has
    # answered). $msg's body and reply fields are the ones sent; $dbRow the
    # row they belong to ("" for none). With $nofallback such a sticker goes
    # with its name as the body instead (a scheduled one: nothing is uploaded
    # for it).
    method RowParts {chatJid msg dbRow encMode {nofallback 0}} {
        set body [dict get $msg body]
        set oid  [dict get $msg own_id]
        # Preserve the reply linkage across retries. The textual quote
        # fallback isn't reconstructed (the stored body is the clean,
        # unquoted text), so fbEnd stays 0 - 0461-aware peers still see
        # the <reply> reference.
        set replyId [dict getdef $msg reply_id ""]
        set replyTo [dict getdef $msg reply_to ""]
        lassign [$self DeriveAddressing $chatJid] msgType toJid _ _
        # A media row's share goes out with it: as OOB, SIMS and XEP-0447 in
        # the clear, or as XEP-0447 with its XEP-0448 key inside the OMEMO 2
        # envelope.
        set share {}
        set oobUrl ""
        set albumForm [expr {$dbRow ne ""
            && [dict getdef [dict getdef $dbRow attach ""] form ""] eq "album"}]
        set album [expr {$dbRow ne "" && ($encMode eq "" || $albumForm)
            && [llength [dict getdef $dbRow attachments {}]] > 1}]
        # A sticker's share is its own <file-sharing/> beside the
        # <sticker/> (StickerNodes, below), never an OOB or SIMS one.
        set isSticker [expr {$dbRow ne "" && [string is true -strict [dict getdef $dbRow sticker 0]]
            && [dict getdef $dbRow sticker 0]}]
        if {$dbRow ne "" && [dict exists $dbRow attachments] && !$album && !$isSticker} {
            set share [lindex [dict get $dbRow attachments] 0]
            if {[dict size $share] > 0 && [dict get $share url] eq ""} { set share {} }
        }
        # A directly sent file has no url anyone can fetch: no OOB.
        if {[dict size $share] > 0 && $encMode eq "" && ![dict getdef $share p2p 0]} {
            set oobUrl [dict get $share url]
        }
        # A forward keeps its header across a retry: the <forwarded/> wrapper
        # and the stand-in body are rebuilt from the row, as the share is. An
        # OMEMO forward parks NOT_READY like any first send to a peer, so this
        # is the path most of them actually leave by.
        set extra {}
        set more {}
        # An album (send_album) goes out as it first did: the announcement of
        # the desktop's form (AlbumAnnouncement), its sources and caption
        # following it (SendAttachTail); an older row, or a scheduled one,
        # every share and the stand-in body over the caption.
        if {$album && $albumForm} {
            lassign [$self AlbumAnnouncement [dict get $dbRow attachments] $encMode] body extra more
        } elseif {$album} {
            lassign [$self AlbumWire [dict get $dbRow attachments] $body] body extra
        }
        # A caption names what it is attached to (XEP-0367), and under
        # encryption says beside it that it needs no push.
        if {$dbRow ne "" && [dict getdef $dbRow attach_to ""] ne ""} {
            dict set more attach_to [dict get $dbRow attach_to]
            if {$encMode ne "" && $replyId eq "" && [dict getdef $dbRow mentions ""] eq ""} {
                dict set more outside [list [content::no_push_node caption]]
            }
        }
        if {$dbRow ne "" && [dict exists $dbRow forward] \
                && [dict get $dbRow forward] ne ""} {
            lassign [$self ForwardWire [dict get $dbRow forward] $body $share $encMode] \
                body extra
        }
        # The thread the row is in goes out again with it (XEP-0201), and
        # its mentions (XEP-0372, and XEP-0513 as ResolveMentions settled
        # them at the send), which index the stored body the retry sends
        # as it is.
        lassign [RowThread $dbRow] thread threadParent
        # A row waiting on its link preview goes when it is there
        # (LinkPreviewReady).
        if {[dict exists $LinkWaits $oid] && !$nofallback} { return "" }
        if {$dbRow ne ""} {
            lappend extra {*}[MentionNodes [dict getdef $dbRow mentions ""] 0]
            # Its XEP-0511 previews (linkmeta.tcl), as first attached.
            set lms [dict getdef $dbRow link_metadata ""]
            if {![catch {llength $lms}] && [llength $lms]} {
                catch {lappend extra {*}[linkmeta::nodes $lms]}
            }
            # A location share's <geoloc/> (send_location).
            if {[dict getdef $dbRow location ""] ne ""} {
                lappend extra [GeolocNode [dict get $dbRow location]] \
                    [content::fallback_node http://jabber.org/protocol/geoloc]
            }
            # A card, a poll: the element and its
            # fallback, again.
            lappend extra {*}[ContentNodes $dbRow]
            # A sticker's <sticker/> and share (stickers send), and the
            # fallback beside them (StickerFallbackWire): the picture's own
            # url in the clear; under OMEMO the aesgcm:// copy, uploaded
            # first (PrepareStickerFallback, which sends the row again once
            # it has answered), or the name alone when that failed.
            if {$isSticker && [llength [dict get $dbRow attachments]] > 0} {
                set stickerAtt [lindex [dict get $dbRow attachments] 0]
                lappend extra {*}[StickerNodes [dict get $dbRow sticker_pack] \
                    $stickerAtt [StickerJid $chatJid [jid bare [$client cget -jid]]]]
                if {$encMode eq ""} {
                    lassign [StickerFallbackWire $stickerAtt $body 1] body fbNodes
                    lappend extra {*}$fbNodes
                } elseif {[dict exists $StickerFallbacks $oid]} {
                    lassign [StickerFallbackWire [dict replace $stickerAtt \
                        url [dict get $StickerFallbacks $oid]] $body 0] body fbNodes
                    lappend extra {*}$fbNodes
                } elseif {!$nofallback} {
                    $self PrepareStickerFallback $chatJid $oid $stickerAtt
                    return ""
                }
            }
        }

        # The XEP-0439 buttons it offers (send -responses/-actions), their
        # lines after the words again (QuickWire).
        if {$dbRow ne ""} {
            set quick [RowQuick $dbRow]
            if {$quick ne ""} {
                lassign [QuickWire $body $quick] body qNodes
                lappend extra {*}$qNodes
            }
        }
        return [dict create body $body replyId $replyId replyTo $replyTo \
            share $share oobUrl $oobUrl extra $extra thread $thread threadParent $threadParent \
            more $more]
    }

    # A scheduled message's stanza, from its row (schedule.tcl, once its
    # files are up, and for an edit): what RetrySend would build of it, for
    # the scheduler rather than the stream, with its silent marker
    # (SilentEl) and no chat state (it goes hours from now). Throws as
    # BuildMessageStanza does (TACKY_OMEMO_NOT_READY, TACKY_OMEMO_TERMINAL).
    # An encrypted sticker goes with its name as the body: no fallback copy
    # is uploaded for it.
    # Whom the last wire stanza BuildMessageStanza made leaves out
    # (BuiltLeftOut), for a caller outside this module that built it through
    # ScheduledWire (schedule.tcl): the row's omemo_left_out.
    method lastLeftOut {} { return $BuiltLeftOut }

    method ScheduledWire {chatJid row} {
        set encMode [expr {[dict getdef $row encryption ""] eq "omemo" ? "omemo" : ""}]
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        set parts [$self RowParts $chatJid $row $row $encMode 1]
        dict with parts {}
        # A scheduled message names no timer: it leaves hours from now,
        # under whatever the chat's is then.
        dict set more eph_ttl 0
        set stanza [$self BuildMessageStanza wire $chatJid $body [dict get $row own_id] \
            $msgType $toJid $encMode $replyId $replyTo 0 "" $oobUrl $share $extra \
            $thread $threadParent $more]
        return [ScheduledStanza $stanza [dict getdef $row silent 0]]
    }

    method RetrySend {msg} {
        set chatJid [dict get $msg chat_jid]
        set private [$self PrivateChat $chatJid]
        if {$private ne ""} { return [$client $private Resend $msg] }
        if {[dict getdef $msg encryption ""] eq "matrix"
                || [dict getdef [$messagestore rowByOwnId $chatJid [dict get $msg own_id]] encryption ""] eq "matrix"} {
            if {[$client has matrix]} { return [$client matrix Resend $msg] }
            return
        }
        set body    [dict get $msg body]
        set oid     [dict get $msg own_id]
        # double check encryption desire
        set dbRow [$messagestore rowByOwnId $chatJid $oid]
        # A row deleted here (`delete`) before it left is never sent.
        if {$dbRow eq "" && [$messagestore deletedId $chatJid $oid]} {
            jlog debug "RetrySend $chatJid oid=$oid: deleted here, not sent"
            return
        }
        # Only a row still pending goes out, and not while the current
        # stream holds it: one the server confirmed, or one already failed,
        # is past retrying (resend flips a failed row back to pending
        # first), and a wired one is SM's to ack or replay.
        if {$dbRow ne "" && [dict get $dbRow server_status] ne "pending"} {
            jlog debug "RetrySend $chatJid oid=$oid: no longer pending, not sent"
            dict unset StickerFallbacks $oid
            return
        }
        if {[$self IsWired $oid]} {
            jlog debug "RetrySend $chatJid oid=$oid: on the wire already, not sent"
            return
        }
        # Behind an earlier send to the chat still held off the wire: it
        # goes once that one has (FlushHeld).
        set rowTs [expr {$dbRow eq "" ? "" : [dict get $dbRow timestamp]}]
        if {$rowTs ne "" && [$self HeldBefore $chatJid $rowTs $oid]} {
            jlog debug "RetrySend $chatJid oid=$oid: an earlier send is held, waiting behind it"
            $self Hold $chatJid $oid $rowTs
            return
        }
        set dbEnc [if {$dbRow ne ""} {dict get $dbRow encryption}]
        set dictEnc [dict getdef $msg encryption ""]
        set encMode [expr {($dbEnc eq "omemo" || $dictEnc eq "omemo") \
            ? "omemo" : ""}]
        # A row of a 1.3 beta that MLS was to seal, or a Delta Chat send
        # (`openpgp`) that never left: neither is in 1.3, and what the user
        # sent sealed is never sent in the clear on its own; it fails
        # `encrypt` (the user may send it again).
        if {$dbEnc in {mls openpgp}} {
            jlog warn "RetrySend $chatJid oid=$oid: an $dbEnc row, and this build has no $dbEnc sending; failed rather than sent in the clear"
            $self MarkOutgoingFailed $chatJid $oid encrypt
            return
        }
        # The one exception to "never downgrade": a row stamped `omemo` by
        # the default alone, held while the peer's device lists were still
        # to come, whose peer has since shown it has no OMEMO at all
        # (omemo DefaultPlaintext: no choice of the user's for the chat, every
        # list known and empty, no device ever on record). Such a chat is in
        # the clear by default (omemo IsEnabled), and the message goes as
        # the chat does instead of failing for good; the stamp moves with
        # it, so the row is not drawn as encrypted. A chat the user switched
        # on keeps failing closed. Never a row that carries an OMEMO file's
        # aesgcm:// url (its own upload, or a forwarded share): in the clear
        # that url and its key would reach both servers, and the forward's
        # plain path (re-upload, ForwardPlainBody) ran only at the first
        # send; the row fails `encrypt` instead.
        if {$encMode eq "omemo" && $dbRow ne ""
                && ![catch {$client omemo DefaultPlaintext $chatJid} plain] && $plain} {
            if {[RowCarriesAesgcm $dbRow]} {
                jlog warn "RetrySend $chatJid oid=$oid: the peer has no OMEMO and the\
                    row carries an encrypted file's key; failed rather than sent in the clear"
                dict unset StickerFallbacks $oid
                $self MarkOutgoingFailed $chatJid $oid encrypt
                return
            }
            jlog debug "RetrySend $chatJid oid=$oid: peer has no OMEMO and the\
                chat was never switched on; sending in the clear"
            set encMode ""
            $messagestore setEncryption $chatJid [dict get $dbRow timestamp] ""
            $client emit message <Status> -jid $chatJid \
                -timestamp [dict get $dbRow timestamp] -server_status pending \
                -fail_reason "" -encryption ""
        }
        set parts [$self RowParts $chatJid $msg $dbRow $encMode]
        if {$parts eq ""} {
            # Waiting on its link preview or its sticker's fallback.
            $self Hold $chatJid $oid $rowTs
            return
        }
        dict with parts {}
        lassign [$self DeriveAddressing $chatJid] msgType toJid _ _

        jlog debug "RetrySend $chatJid oid=$oid encMode=$encMode"

        # A row stored as `omemo` in a build with no ratchet is not waiting for
        # anything: NOT_READY would park it again, and the warming that clears
        # that parking needs the extension it does not have. Left alone it sits
        # pending for ever and never says so.
        #
        # Failed rather than sent in the clear, deliberately. The row says
        # `omemo` because it was composed under a client that meant to encrypt
        # it, and quietly putting that text on the wire unencrypted is a
        # decision for whoever wrote it, not for a retry loop. Failed is
        # visible, and retyping it is one gesture away.
        if {$encMode eq "omemo" && ![::xmpp::client::omemo::extension_present]} {
            jlog warn "RetrySend $chatJid oid=$oid: stored encrypted, and this                build has no OMEMO; marking failed rather than sending in clear"
            $self MarkOutgoingFailed $chatJid $oid encrypt
            return
        }

        try {
            set stanza [$self BuildMessageStanza wire \
                $chatJid $body $oid $msgType $toJid $encMode \
                $replyId $replyTo 0 "" $oobUrl $share $extra $thread $threadParent $more]
        } trap TACKY_OMEMO_NOT_READY {} {
            # Warming still in flight; the row stays pending and waits for
            # the next tick. Warming is bounded by omemo's own per-device
            # deadline, and a row that never gets out is failed by the
            # archive-floor rule on the next connect - so there's no
            # attempt counter here.
            jlog debug "RetrySend $chatJid oid=$oid: still NOT_READY, staying pending"
            $self Hold $chatJid $oid $rowTs
            return
        } trap TACKY_OMEMO_TERMINAL {emsg} {
            jlog debug "RetrySend $chatJid oid=$oid: TERMINAL, marking failed"
            $self MarkOutgoingFailed $chatJid $oid encrypt 0 $emsg
            return
        }

        jlog debug "RetrySend $chatJid oid=$oid: built stanza, writing to wire"
        # raw_xml is refreshed only as a debug record (readable form, not
        # the wire ciphertext).
        set xml [::tacky::core::xml::write [$self BuildMessageStanza readable \
            $chatJid $body $oid $msgType $toJid $encMode \
            $replyId $replyTo 0 "" $oobUrl $share $extra $thread $threadParent $more]]
        $messagestore setRawXml $chatJid $oid $xml
        # The versions it goes out in this time: a first send parked for keys
        # had none, and a device list may have changed since.
        # So may whom a room send leaves out (omemo_left_out).
        set leftOut $BuiltLeftOut
        set profiles [StanzaProfiles $stanza]
        if {$dbRow ne "" && ($profiles ne [dict getdef $dbRow omemo_profiles ""]
                || $leftOut ne [dict getdef $dbRow omemo_left_out ""])} {
            $messagestore setOmemoProfiles $chatJid [dict get $dbRow timestamp] $profiles
            $messagestore setOmemoLeftOut $chatJid [dict get $dbRow timestamp] $leftOut
            $client emit message <Status> -jid $chatJid \
                -timestamp [dict get $dbRow timestamp] -server_status pending \
                -omemo_profiles $profiles -omemo_left_out $leftOut
        }
        # Marks it in flight, so a later warm tick won't re-send it.
        $self MarkWired $oid
        $self WriteOrFail $chatJid $oid $stanza
        $self AfterWrite $chatJid $oid
        # What was held behind it follows.
        $self FlushHeld $chatJid
    }

    # resend -chat X -id ID ?-plaintext 0|1?
    #
    # User-driven resend of a pending/failed outgoing message, keyed by
    # the GUI's stable (chat_jid, timestamp) id. Default honors the
    # row's stamped `encryption` — "try again, same way". `-plaintext 1`
    # rewrites the stamp to '' and is the ONLY path allowed to downgrade
    # an OMEMO message to cleartext, so a stuck encrypted message can be
    # sent in clear once the user learns the peer can't do OMEMO.
    #
    # Does NOT touch the chat toggle: downgrading one message leaves the
    # chat's default encryption for future messages unchanged. Fire-and-
    # forget; the outcome surfaces via <Status> like any other send.
    method resend {args} {
        set args [$self RowArgs $args]
        array set opts {-plaintext 0}
        array set opts $args
        set chatJid $opts(-chat)
        set ts      $opts(-timestamp)

        set row [$self MessageRowAt $chatJid $ts]
        if {$row eq ""} return
        set oid [dict get $row own_id]
        set body [dict get $row body]
        set enc [dict get $row encryption]
        set replyId [dict get $row reply_id]
        set replyTo [dict get $row reply_to]

        # The downgrade rides the <Status> too: the row's padlock is drawn
        # from the stamp, so a silent rewrite leaves it displayed as
        # encrypted while the body goes out in clear.
        set stamp {}
        # A sealed album (send_album in an OMEMO 2 chat) is never sent again
        # in the clear: its announcement would name every file, its size,
        # type, hash and thumbnail, and its sources, each an encrypted
        # file's url with its key, could not follow.
        # Refused: the row stays as it is, its <Status> saying why. The
        # files' urls decide, not the row's stamp: a row already restamped
        # "" (a store written before the refusal) carries the same keys.
        if {$opts(-plaintext)} {
            set raw [$messagestore rowByOwnId $chatJid $oid]
            # Nor anything into a MUX channel: its service refuses a body
            # without OMEMO (megolm-0 §5.2), and would have read it first
            # (FR13 A1).
            if {$raw ne "" && [$self IsMuxChannel $chatJid]} {
                set why "a channel takes no message without encryption"
                jlog warn "resend $chatJid oid=$oid: $why"
                $messagestore setFailText $chatJid [dict get $raw timestamp] $why
                $client emit message <Status> -jid $chatJid \
                    -timestamp [dict get $raw timestamp] \
                    -server_status [dict get $raw server_status] \
                    -fail_reason [dict getdef $raw fail_reason ""] \
                    -error $why
                return
            }
            if {$raw ne "" && [dict getdef [dict get $raw attach] form ""] in {album files}
                    && [RowCarriesAesgcm $raw]} {
                jlog warn "resend $chatJid oid=$oid: an encrypted album is not sent without encryption"
                # Kept as the row's `error` too, as the <Status> says it.
                $messagestore setFailText $chatJid [dict get $raw timestamp] \
                    "an encrypted album is not sent without encryption"
                $client emit message <Status> -jid $chatJid \
                    -timestamp [dict get $raw timestamp] \
                    -server_status [dict get $raw server_status] \
                    -fail_reason [dict getdef $raw fail_reason ""] \
                    -error "an encrypted album is not sent without encryption"
                return
            }
        }
        # An album whose announcement went and whose sources failed
        # (SourceFailed): the sources go again, not the announcement.
        if {!$opts(-plaintext)} {
            set raw [$messagestore rowByOwnId $chatJid $oid]
            if {$raw ne "" && [dict get $raw server_status] eq "failed"
                    && [dict get $raw fail_reason] eq "encrypt"
                    && [dict getdef [dict get $raw attach] state ""] eq "sent"
                    && [llength [dict getdef [dict get $raw attach] src_pending {}]]} {
                $self ResendSources $chatJid $raw
                return
            }
        }
        if {$opts(-plaintext)} {
            set enc ""
            $messagestore setEncryption $chatJid $ts ""
            set stamp [list -encryption ""]
        }

        # Fresh attempt: drop any in-flight marker (RetrySend re-adds it on
        # write; a still-parked OMEMO retry must stay eligible for
        # <SessionReady>), flip back to pending and clear the prior failure
        # so the GUI shows it in flight; MarkOutgoingFailed re-stamps
        # fail_reason if it fails again.
        $self ClearWired $oid
        dict unset ParkedPasses $oid
        $messagestore retryPending $chatJid $ts
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status pending -fail_reason "" {*}$stamp

        $self RetrySend [dict create \
            chat_jid $chatJid body $body own_id $oid encryption $enc \
            reply_id $replyId reply_to $replyTo user 1]
    }

    # retry -chat X -id ID
    #
    # The clients' retry button: the same as `resend` with the row's stamp
    # honoured (an OMEMO row is encrypted again, never downgraded). A
    # failed upload row goes through retry_upload, since its bytes never
    # left the device. Fire-and-forget; the outcome is the next <Status>.
    # Until 1.3.0 an `-id` that was a number no row had as its id was taken
    # as a stamp (what the clients held before Message.id); it is no row's
    # id now, an error as any unknown id.
    method retry {args} {
        set args [$self RowArgs $args]
        array set opts $args
        set chatJid $opts(-chat)
        set ts $opts(-timestamp)
        set row [$self MessageRowAt $chatJid $ts]
        if {$row eq ""} return
        if {[dict exists $row content] && [dict get $row content type] eq "media"
            && [dict get $row server_status] eq "failed"
            && [dict get $row content attachments] ne ""
            && [dict get [lindex [dict get $row content attachments] 0] url] eq ""} {
            $self retry_upload -chat $chatJid -id [dict get $row id]
            return
        }
        $self resend -chat $chatJid -id [dict get $row id]
    }

    # Write an outgoing message's stanza. One over the server's stanza limit
    # (XEP-0478; the session refuses it with TOO_LARGE, nothing written)
    # would be refused again on every retry and every reconnect, so the row
    # fails with fail_reason too-large instead of staying pending.
    method WriteOrFail {chatJid oid stanza} {
        $self NoteSendTry $oid
        # A room's private message, and since 1.3.0 a groupchat line, waits
        # until this client is in the room (PmHeld).
        if {[$self PmHeld $chatJid $oid $stanza]} return
        # A silent row's every stanza carries the marker (SilentEl): the
        # first send's, a retry's, an upload's.
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row ne "" && [string is true -strict [dict getdef $row silent 0]]} {
            set stanza [WithSilent $stanza]
        }
        # A row sent under a XEP-0466 timer carries it (ephemeral.tcl): an
        # OMEMO 2 message inside its envelope alone (BuildMessageStanza), any
        # other beside its body or ciphertext, where a reader of the clear or
        # of OMEMO 0.3 (alone or in a double envelope) finds it.
        if {$row ne "" && [dict getdef $row eph_ttl 0] > 0 && [StanzaProfiles $stanza] ne "v2"} {
            set stanza [ephemeral::with $stanza [dict get $row eph_ttl]]
        }
        try {
            $client write $stanza
        } trap {TACKY tacky::core 1 ARG TOO_LARGE} {emsg} {
            jlog warn "message to $chatJid not sent: too large for the server ($emsg)"
            $self MarkOutgoingFailed $chatJid $oid too-large 0 $emsg
        }
    }

    # A room's private message (room@service/nick) goes only from a client
    # in the room: a resource that is not (only subscribed over MUC/Sub, or
    # out of the room since a stream that was not resumed) has no role
    # there, and the room refuses it whatever it lets its occupants do
    # (ejabberd: forbidden "You are not allowed to send private
    # messages"), while another device of the account in the room sends
    # fine. muc PmGate says whether it goes now; else it is
    # kept here, off the wire, until the room has us (PmIn, which writes
    # it) or will not (PmOut). 1 when it was kept or failed, 0 to write it.
    # A row sent again while it waits (RetryPending, FlushHeld) replaces
    # the kept stanza and waits with it. Since 1.3.0 a groupchat line
    # (ROOM?join) is kept the same way while a join of the room is out
    # (muc LineGate): written once at the room's self-presence, failed
    # not-in-room with the room's refusal; $replay (the old session's
    # line, PmReplay) is never written to a room with no join of ours.
    method PmHeld {chatJid oid stanza {replay 0}} {
        if {![$client has muc]} { return 0 }
        set line [IsRoomChatJid $chatJid]
        if {$line} {
            set room [regsub {\?join$} $chatJid {}]
        } elseif {[string first / $chatJid] < 0} {
            return 0
        } else {
            set room [jid bare $chatJid]
        }
        if {[dict exists $PmPass $oid]} {
            dict unset PmPass $oid
            return 0
        }
        # The old session's copy held for the room (muc HeldSends) gives way
        # to this send: one write per id.
        catch {$client muc TakeHeldPm $room $oid}
        set waiting [dict exists $PmWaiting $oid]
        dict set PmWaiting $oid [list $chatJid $stanza]
        if {$waiting} {
            $self ClearWired $oid
            return 1
        }
        if {$line} {
            set gate [$client muc LineGate $room \
                [mymethod PmIn $oid] [mymethod PmOut $oid] $replay]
        } else {
            set gate [$client muc PmGate $room \
                [mymethod PmIn $oid] [mymethod PmOut $oid]]
        }
        switch -- $gate {
            go {
                dict unset PmWaiting $oid
                return 0
            }
            refuse {
                dict unset PmWaiting $oid
                $self MarkOutgoingFailed $chatJid $oid not-in-room 0 "You left this room"
                return 1
            }
            absent {
                dict unset PmWaiting $oid
                $self ClearWired $oid
                $self MarkOutgoingFailed $chatJid $oid not-in-room 0 "You are not in this room"
                return 1
            }
        }
        # Off the wire while it waits: a disconnect before the room
        # answers leaves it pending, for RetryPending on the next stream.
        # (A join refused at once has answered PmOut already.)
        if {[dict exists $PmWaiting $oid]} { $self ClearWired $oid }
        return 1
    }

    # The room has us: the kept private message goes, unless its row went
    # meanwhile (deleted, failed, confirmed).
    method PmIn {oid} {
        if {![dict exists $PmWaiting $oid]} return
        lassign [dict get $PmWaiting $oid] chatJid stanza
        dict unset PmWaiting $oid
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row ne "" && [dict get $row server_status] ni {pending uploading}} return
        $self MarkWired $oid
        dict set PmPass $oid 1
        try {
            $self WriteOrFail $chatJid $oid $stanza
        } finally {
            dict unset PmPass $oid
        }
    }

    # A room's private message the old session wrote, held by a fresh one
    # for muc (sm.tcl FreshReplay, HoldRoomPms; muc OnFreshStream): through
    # PmHeld as a send of ours is, so it goes once we are in the room, or
    # its row fails not-in-room when we cannot be. 1 when it was taken
    # (written, kept or failed), 0 when no pending row of ours has its id
    # (muc writes it then). Since 1.3.0 a groupchat line the same way
    # (PmHeld's LineGate, as a replay).
    method PmReplay {node} {
        set oid [xsearch $node -get @id]
        if {$oid eq ""} { return 0 }
        set chats [$messagestore pendingChatsOf $oid]
        if {[llength $chats] != 1} { return 0 }
        set chatJid [lindex $chats 0]
        if {[string first / $chatJid] < 0 && ![IsRoomChatJid $chatJid]} { return 0 }
        $self NoteSendTry $oid
        if {[$self PmHeld $chatJid $oid $node 1]} { return 1 }
        $self MarkWired $oid
        $client write $node
        return 1
    }

    # The old session's private message muc held for a room that will not
    # have us (muc FailHeldPms: the rejoin refused): its pending row fails
    # not-in-room with the room's words, as one typed then would (PmOut).
    # One a send of this session waits for (PmWaiting) is the gate's to
    # answer.
    method PmDropped {node text} {
        set oid [xsearch $node -get @id]
        if {$oid eq "" || [dict exists $PmWaiting $oid]} return
        set chats [$messagestore pendingChatsOf $oid]
        if {[llength $chats] != 1} return
        set chatJid [lindex $chats 0]
        if {[string first / $chatJid] < 0 && ![IsRoomChatJid $chatJid]} return
        $self MarkOutgoingFailed $chatJid $oid not-in-room 0 $text
    }

    # A room's refusal of a private message of ours, matched by our id
    # alone: the room's private chat ($roomJid/<nick>) holding a send of
    # ours under the error's id, pending or acked within BounceWindowUs --
    # the one to $fromNick when the error names one (an occupant's word
    # fails only our message to that nick), any of the room's when it
    # comes from the room's bare JID. What the room echoes does not
    # matter (Prosody's carries no muc#user <x/>), nor whether muc still
    # has the room (a refusal that came after the old stay's <Left> or
    # during the new <Joining>). An error is
    # the row's last word: a later ack or archive copy confirms only a
    # pending row (messagestore). Refused as from outside the room
    # (forbidden, not-acceptable) while this client is not in it now: fail
    # reason `not-in-room`; in it, the room's own rule refused it
    # (allowpm, a visitor's), and the room is asked whether it still has
    # us. 1 when a row was failed, 0 when none matched.
    method PmBounced {roomJid fromNick stanza} {
        set id [xsearch $stanza -get @id]
        if {$id eq "" || $roomJid eq "" || ![$client has muc]} { return 0 }
        set chat ""
        foreach c [$messagestore ownIdChats $id \
                [expr {[tacky::clock microseconds] - $BounceWindowUs}]] {
            if {[IsRoomChatJid $c] || [string first / $c] < 0} continue
            if {[catch {jid norm [jid bare $c]} b] || $b ne $roomJid} continue
            if {$fromNick ne "" && [jid resource $c] ne $fromNick} continue
            set chat $c
            break
        }
        if {$chat eq ""} { return 0 }
        # A refusal relayed for an earlier send of the row fails no later
        # one (StaleRefusal): taken, and nothing changes.
        set stale [$self StaleRefusal $id $stanza]
        if {$stale ne ""} {
            jlog inform "$roomJid: a refusal of our private message $id ignored: $stale"
            return 1
        }
        set serr [stanza_error $stanza]
        set condition [dict get $serr condition]
        if {$condition eq "unknown"} { set condition delivery }
        if {$condition in {forbidden not-acceptable}} {
            if {[$client muc InRoomNow $roomJid]} {
                $client muc PingOnHint $roomJid "a private message of ours was refused"
            } else {
                set condition not-in-room
            }
        }
        jlog debug "$roomJid: our private message $id refused ([dict get $serr condition])"
        dict unset PmWaiting $id
        $self MarkOutgoingFailed $chat $id $condition 1 [dict get $serr text]
        return 1
    }

    # Our attempt to send row $oid now, from the full JID we are bound to
    # (SendTries).
    method NoteSendTry {oid} {
        if {$oid eq ""} return
        dict unset SendTries $oid
        dict set SendTries $oid [list [tacky::clock microseconds] [$client cget -jid]]
        # Past the cap the newest half stays (a dict keeps its order).
        if {[dict size $SendTries] > $SendTriesMax} {
            set SendTries [lrange $SendTries end-[expr {$SendTriesMax - 1}] end]
        }
    }

    # Whether the refusal $stanza (an error under our id $oid) was relayed
    # for an earlier send of the row than our latest (SendTries): the
    # reason as words, "" when it may be the latest's own answer. The row's
    # id is kept when it is sent again (a Retry, a fresh stream's replay),
    # and a server may hand the first send's refusal over again later:
    # MongooseIM 6.10.0 relays a dead session's buffered stanzas, the
    # carbon of that refusal among them, to the account's live session
    # ten seconds on, which failed a retried PM the room had not refused
    # yet (rc11). Two shapes say so:
    #   - a XEP-0280 <received/> carbon of the error addressed to another
    #     full JID of ours than the one the latest send went from: it is
    #     that resource's refusal, of a send of the row from there;
    #   - a <delay/> (the carbon's wrapper's first, UnwrapCarbon) earlier,
    #     on our clock (FromServerClock) and less StaleRefusalMarginUs,
    #     than the latest send: the server held it before that send went.
    # A refusal of the latest send itself has neither, and fails the row
    # as before; so does any refusal of a row this process never sent.
    method StaleRefusal {oid stanza} {
        if {![dict exists $SendTries $oid]} { return "" }
        lassign [dict get $SendTries $oid] at from
        if {[$client IsCarbon] eq "received"} {
            set to [xsearch $stanza -get @to]
            if {$to ne "" && ![catch {jid norm $to} to] && $from ne ""
                    && ![catch {jid norm $from} from] && $to ne $from} {
                return "a carbon of a refusal to $to, not to $from that sent it last"
            }
        }
        set stamp [xsearch $stanza delay -ns urn:xmpp:delay -get @stamp]
        if {$stamp ne ""} {
            set us [ParseTimestamp $stamp]
            if {$us ne "" && [$self FromServerClock $us] < $at - $StaleRefusalMarginUs} {
                return "held by the server since $stamp, before the latest send"
            }
        }
        return ""
    }

    # The room did not take us: the kept private message fails,
    # fail_reason `not-in-room`, with the refusal's words. A stream gone
    # before the answer fails nothing: the row stays pending and
    # RetryPending sends it on the next one, through the gate again.
    method PmOut {oid text} {
        if {![dict exists $PmWaiting $oid]} return
        lassign [dict get $PmWaiting $oid] chatJid
        dict unset PmWaiting $oid
        if {$text eq "Disconnected"} return
        $self MarkOutgoingFailed $chatJid $oid not-in-room 0 $text
    }

    # The XEP-0466 timer a wire stanza of $chatJid's goes under, 0 for none:
    # $more's eph_ttl where the caller names one (a scheduled message, which
    # goes without), else the row's (a retry, an upload done), else the
    # chat's now, which a first send's row is stored with (messagestore
    # EphemeralRow).
    method SendTimer {chatJid oid more} {
        if {[dict exists $more eph_ttl]} { return [dict get $more eph_ttl] }
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row ne ""} { return [dict getdef $row eph_ttl 0] }
        if {![$client has ephemeral] || [catch {$client ephemeral timerOf $chatJid} t]} {
            return 0
        }
        return $t
    }

    # Flip a pending row to failed with a fail_reason category and notify
    # the GUI. `reason` is a category ('encrypt' = OMEMO couldn't produce
    # ciphertext, 'delivery' = the archive says it never landed, 'too-large'
    # = over the stanza size the server takes, WriteOrFail); persisted
    # on the row and carried in the <Status> so the GUI picks the right
    # affordance (e.g. resend-as-plaintext). With `acked` a row our server
    # already acked fails too (a bounce, OnMessage).
    method MarkOutgoingFailed {chatJid oid reason {acked 0} {text ""}} {
        if {$acked} {
            set row [$messagestore rowByOwnId $chatJid $oid]
            if {$row ne "" && [dict get $row server_status] eq ""
                    && [dict get $row timestamp] < [tacky::clock microseconds] - $BounceWindowUs} {
                jlog debug "message: a late bounce of $oid in $chatJid ignored"
                return
            }
            # The peer had it already (a receipt or a marker came first): a
            # bounce after that fails nothing.
            if {$row ne "" && [dict getdef $row remote_status ""] in {delivered read}} {
                jlog debug "message: a bounce of $oid in $chatJid the peer had ignored"
                return
            }
        }
        set ts [$messagestore markFailed $chatJid $oid $reason $acked $text]
        if {$ts eq ""} return
        $self ClearWired $oid
        set extra [expr {$text ne "" ? [list -error $text] : {}}]
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status failed -fail_reason $reason {*}$extra
        # A held one failed: what waited behind it goes now.
        if {[dict exists $Held $oid]} {
            dict unset Held $oid
            $self FlushHeld $chatJid
        }
    }

    # revisions -chat $chatJid -id $id
    # The earlier forms of a message, kept for every correction and
    # retraction (messagestore "Revisions"), oldest first; empty for a
    # message never patched.
    tackymethod revisions {args} {
        set args [$self RowArgs $args]
        array set opts $args
        $messagestore revisions $opts(-chat) $opts(-timestamp)
    }

    # raw_xml -chat $chatJid -id $id -command $cb
    tackymethod raw_xml {args} {
        set args [$self RowArgs $args]
        array set opts $args
        set row [$messagestore rowAt $opts(-chat) $opts(-timestamp)]
        expr {$row eq "" ? "" : [dict get $row raw_xml]}
    }

    # Newest real message timestamp for the chat: the value EmitTail pushes
    # in the message <Tail> event (internal, not a public API method).
    # A fresh query, not the chats-module MaxTimestamps cache: that cache
    # counts hole rows and misses the timestamp UPDATE on MUC-echo
    # confirmation, so it can't answer this authoritatively.
    method max_timestamp {args} {
        array set opts $args
        return [$messagestore maxTimestamp $opts(-chat)]
    }

    # Push the chat's current newest-message timestamp so the GUI tracks the
    # tail without polling. Emitted wherever MAX(timestamp) can change: new
    # inserts and the MUC-echo confirmation rekey (which can move the tail
    # backward, so a fresh authoritative value is required).
    #
    # `-thread` names the scope of that newest message (THREADS.md §3): a host
    # showing one scope apart from the others takes a tail in its own scope
    # and lets one in another pass, since its own newest did not move then.
    # A row in a thread with no root here is the timeline's (messagestore
    # ScopeSql), and its tail is named so.
    method EmitTail {chatJid} {
        set ts [$self max_timestamp -chat $chatJid]
        set thread ""
        if {$ts ne ""} {
            set row [$messagestore rowAt $chatJid $ts]
            set thread [dict getdef $row thread ""]
            if {$thread ne "" && [$messagestore threadRoot $chatJid $thread] eq ""} {
                set thread ""
            }
        }
        $client emit message <Tail> -jid $chatJid -timestamp $ts -thread $thread
    }

    # observe hook: re-emit the current tail so a fresh listener seeds.
    tackymethod pull {args} {
        array set opts $args
        switch -- $opts(-event) {
            <Tail>  { $self EmitTail $opts(-jid) }
            default {
                return -code error \
                    "message pull: event $opts(-event) is not pullable"
            }
        }
    }

    # mark_displayed -chat $chatJid -id $id
    # Send a `displayed` marker for a read message, and publish the read
    # point for our other devices (XEP-0490). The setting send_chat_markers
    # is the peer's side alone: it stops the marker to the peer, never the
    # sync of our own read point, which no one else sees. A room gets one
    # groupchat marker too (since 1.2.20, RoomDisplayed), under the same
    # setting.
    tackymethod mark_displayed {args} {
        set args [$self RowArgs $args]
        array set opts $args
        set readFrom [dict getdef $LocalReadFrom $opts(-chat) ""]
        dict unset LocalReadFrom $opts(-chat)
        set private [$self PrivateChat $opts(-chat)]
        if {$private eq "mtproto"} { return [$client mtproto Displayed $opts(-chat) $opts(-timestamp)] }
        if {$private ne ""} { return [$self SecretRead $opts(-chat) $opts(-timestamp)] }
        set row [$messagestore rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq "" || [dict get $row kind] ne "message"} return
        if {[IsRoomChatJid $opts(-chat)]} {
            $self RoomDisplayed $opts(-chat) $opts(-timestamp)
            $self PublishDisplayedAt $opts(-chat) $opts(-timestamp)
            return
        }
        # Read up to a message of ours that this device's read passed
        # received ones to (a send of ours, a view whose newest is ours):
        # the newest received markable message past where the read point
        # was is the one marked (XEP-0333 §4.2: the most recent received
        # message), as a room's marker looks back (RoomDisplayed), unless
        # this process marked it already (Marked1).
        if {[dict get $row own_id] ne "" && $readFrom ne ""} {
            set own [if {![IsMucChatJid $opts(-chat)]} {jid bare [$client cget -jid]}]
            foreach r [$messagestore inboundRowsBetween $opts(-chat) $readFrom \
                    $opts(-timestamp) $own $RoomMarkLookback] {
                if {![RowMarkable $r]} continue
                set at [dict get $r timestamp]
                if {$at > [dict getdef $Marked1 $opts(-chat) 0]} {
                    set row [$messagestore rowAt $opts(-chat) $at]
                }
                break
            }
        }
        # XEP-0333 §4: a 1:1 marker names the message by its 'id' attribute
        # as it came, which is the origin-id only when the sender made them
        # one (RowStanzaId).
        set markId [RowStanzaId $row]
        # A marker is the recipient's word about the sender's message
        # (XEP-0333): our own row gets none, to the peer or -- in the chat
        # with oneself, where the newest row is ours as often as not -- to
        # ourselves (a <displayed/> for our own id would come straight back).
        # The read point still goes
        # to our other devices below.
        # And only for a message that asked for markers (XEP-0333 §4: a
        # message without <markable/> MUST NOT be marked).
        # And, as a receipt, only to a party that sees our presence anyway
        # or is a gateway's user (IfMarkerParty).
        if {$markId ne "" && [dict get $row own_id] eq "" && [RowMarkable $row]
                && [$self MarkersEnabled]} {
            $self IfMarkerParty $opts(-chat) [list $self SendDisplayed $opts(-chat) $markId \
                [dict get $row timestamp]]
        }
        # XEP-0490: the same read point, to our own other devices through
        # PEP.
        $self PublishDisplayedAt $opts(-chat) $opts(-timestamp)
    }

    # The 1:1 `displayed` marker mark_displayed decided on, naming $markId,
    # the row at $at the newest this process marked (Marked1).
    method SendDisplayed {chatJid markId at} {
        $self SendMarker $chatJid displayed urn:xmpp:chat-markers:0 $markId $chatJid
        if {$at > [dict getdef $Marked1 $chatJid 0]} { dict set Marked1 $chatJid $at }
    }

    # A room read up to $ts tells the room so: one groupchat `displayed`
    # marker (XEP-0333 §5) naming, by the stanza-id the room gave it (in a
    # room keeping no archive, which gives none, by the id its sender gave
    # it: inboundMarkIds), the newest
    # message at or before the read point that is not ours and asked for
    # markers (<markable/>; XEP-0333 §4: one that did not MUST NOT be
    # marked), looking back over at most RoomMarkLookback messages past
    # those of clients that ask for none. A marker covers every message
    # before it, so its sender and everyone else there who counts readers
    # (message readers) sees us among them. Under the same setting as a
    # 1:1 marker (send_chat_markers), once per message and never behind
    # the last one sent (RoomMarked); with the <store/> hint, as a 1:1
    # `displayed` has, for the occupants' devices that were away to learn
    # it from the room's archive. A gateway's room gets it as any room
    # does, as a gateway's contact gets a 1:1 marker: a Telegram gateway,
    # a Matrix gateway and the mail gateway each take a room's `displayed` as the user's
    # read on their network (Telegram's read history, m.read, an MDN) and
    # mark their rooms' messages markable for it. A room's private chat is
    # a 1:1 chat here (its own markers, mark_displayed below).
    #
    # Only to a private
    # room by default, as Conversations does: one whose disco#info lists
    # muc_membersonly and muc_nonanonymous, so who reads is told only to
    # members who can see each other; the installation setting
    # `room_markers_public` "1" sends them to every room (RoomMarkersAllowed).
    # A room whose disco#info is not known yet holds the read (RoomHeld)
    # until it answers (OnMucRoomInfo), and the newest markable message
    # then read is marked, if any is newer than the last marked.
    typevariable RoomMarkLookback 50
    method RoomDisplayed {chatJid ts} {
        if {![$self MarkersEnabled]} return
        regsub {\?join$} $chatJid {} roomJid
        if {[catch {jid norm $roomJid} roomJid]} return
        set allowed [$self RoomMarkersAllowed $roomJid]
        # Only as an occupant: a room followed over
        # MUC/Sub alone, or one whose join is lost (a ghost), would take a
        # non-occupant's groupchat (ejabberd broadcasts a subscriber's) or
        # bounce it (Prosody). The read is held, as for a room not known
        # yet, until we are in (OnMucJoined).
        if {$allowed eq "" || ($allowed
                && ([catch {$client muc is_joined -jid $roomJid} in] || !$in))} {
            if {[dict exists $RoomHeld $roomJid]} {
                set ts [expr {max($ts, [lindex [dict get $RoomHeld $roomJid] 1])}]
            }
            dict set RoomHeld $roomJid [list $chatJid $ts]
            return
        }
        dict unset RoomHeld $roomJid
        if {!$allowed} return
        set readTs [dict get [$messagestore ownRead $chatJid] read_ts]
        if {[string is entier -strict $readTs] && $readTs > $ts} { set ts $readTs }
        set found ""
        foreach c [$messagestore inboundMarkIds $chatJid $ts $RoomMarkLookback] {
            lassign $c serverId at xml
            if {[RowMarkable [dict create raw_xml $xml]]} {
                set found $c
                break
            }
        }
        if {$found eq ""} return
        lassign $found serverId at
        if {[dict exists $RoomMarked $chatJid]} {
            lassign [dict get $RoomMarked $chatJid] lastId lastAt
            if {$lastId eq $serverId || $at <= $lastAt} return
        }
        dict set RoomMarked $chatJid [list $serverId $at]
        set rid [new_wire_id]
        $client write [j message -to $roomJid -type groupchat -id $rid {
            j displayed -ns urn:xmpp:chat-markers:0 -id $serverId
            j store -ns urn:xmpp:hints
            j origin-id -ns urn:xmpp:sid:0 -id $rid
        }]
    }

    # Whether a room gets our read markers (RoomDisplayed): 1, 0, or ""
    # while its disco#info is not known (the read is then held):
    # - `room_markers_public` "1" (an installation setting, unset is "0"):
    #   every room, whatever it is;
    # - a room at a gateway the account is registered with (file
    #   AtGateway: tackygram, deltagram, the Matrix gateway) is the user's
    #   own group on the other network and counts as private, unless the
    #   room's disco#info this session says it is public (muc_public, as
    #   the Matrix gateway says of a room anyone may join) or
    #   semi-anonymous; tackygram's rooms say muc_open (joined by the
    #   gateway's members alone) and get them. Held until that answer;
    # - any other room: private, its disco#info (this connection's, else
    #   what it said before, muc PrivacyOf) listing muc_membersonly and
    #   muc_nonanonymous; held while it has never said.
    method RoomMarkersAllowed {roomJid} {
        if {[tacky_setting_get $client room_markers_public 0] eq "1"} { return 1 }
        if {![catch {$client file AtGateway $roomJid} gw] && $gw} {
            if {![dict exists $RoomFeatures $roomJid]} { return "" }
            set f [dict get $RoomFeatures $roomJid]
            return [expr {"muc_public" ni $f && "muc_semianonymous" ni $f}]
        }
        if {[catch {$client muc PrivacyOf $roomJid} p] || ![dict get $p known]} {
            return ""
        }
        expr {[dict get $p members_only] && [dict get $p non_anonymous]}
    }

    # The room's disco#info answered, or the room took us: a read held for
    # it (RoomDisplayed) is marked now if the room gets markers and we are
    # in it, at the read point it has reached by then.
    method ReleaseRoomMarker {roomJid} {
        if {![dict exists $RoomHeld $roomJid]} return
        lassign [dict get $RoomHeld $roomJid] chatJid ts
        $self RoomDisplayed $chatJid $ts
    }

    # XEP-0490's read point for a chat read up to $ts: the stanza-id of the
    # newest message at or before it that is not ours (XEP-0490 1.1.0:
    # outgoing messages SHOULD NOT mark the chat as displayed), keyed by
    # the id the server gave it -- a message with none (not archived) has
    # nothing a sibling could resolve. Reading up to our own reply reads
    # the peer's message above it; nothing is published when no message
    # of the other side has an id.
    #
    # Never behind the read point we hold (XEP-0490's client rules: the
    # displayed state only moves forward): a mark_displayed naming an older message
    # still sends its marker, but the item stays where our devices have
    # read to, or a device fetching the node at sign-in would take the
    # older point. And an item already published (or on its way) for the
    # same stanza-id is not published again.
    method PublishDisplayedAt {chatJid ts} {
        set readTs [dict get [$messagestore ownRead $chatJid] read_ts]
        if {[string is entier -strict $readTs] && $readTs > $ts} { set ts $readTs }
        set own ""
        if {![IsMucChatJid $chatJid]} { set own [jid bare [$client cget -jid]] }
        set serverId [$messagestore newestInboundServerId $chatJid $ts $own]
        if {$serverId eq ""} return
        if {[dict exists $MdsPublished $chatJid]
                && [dict get $MdsPublished $chatJid] eq $serverId} return
        $self PublishDisplayed $chatJid $serverId
    }

    # XEP-0490 §4.2: one item per chat, id the chat's JID, holding the
    # stanza-id of the newest message displayed there. Persistent, one item
    # per chat, private, and never pushed as last-published (a sibling that
    # comes online would otherwise be told every chat's read point at once
    # through presence rather than through the fetch OnReady makes). A
    # room's item is the room's bare JID and its stanza-id the room's own
    # (by the room); a 1:1 chat's is by our account's archive.
    #
    # Those options ride as XEP-0060 publish-options, which only a service
    # advertising pubsub#publish-options enforces: one known not to (our
    # account's disco, OwnFeatures) gets nothing, since its default node
    # would show every contact what we read. The publish is pubsub
    # publishPrivate's (XEP-0223): a node already configured otherwise
    # (precondition-not-met) is configured to the options and the item
    # published again, never without options before the server took them;
    # a refusal is only logged, as the next displayed message publishes
    # again.
    typevariable MdsOptions {
        pubsub#persist_items true
        pubsub#max_items max
        pubsub#send_last_published_item never
        pubsub#access_model whitelist
    }
    method PublishDisplayed {chatJid serverId} {
        $self NeedOwnFeatures
        if {[llength $OwnFeatures] && "http://jabber.org/protocol/pubsub#publish-options" ni $OwnFeatures} {
            jlog debug "XEP-0490: not publishing $chatJid's read point: our PEP service has no publish-options"
            return
        }
        set item $chatJid
        if {[IsRoomChatJid $chatJid]} {
            regsub {\?join$} $chatJid {} item
            set by $item
        } else {
            set by [jid bare [$client cget -jid]]
        }
        dict set MdsPublished $chatJid $serverId
        $client pubsub publishPrivate urn:xmpp:mds:displayed:0 [j item -id $item {
            j displayed -ns urn:xmpp:mds:displayed:0 {
                j stanza-id -ns urn:xmpp:sid:0 -by $by -id $serverId
            }
        }] $MdsOptions [mymethod OnMdsPublished $chatJid $serverId]
    }

    # A refusal forgets the item, so the next read publishes it again.
    method OnMdsPublished {chatJid serverId stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        if {[dict exists $MdsPublished $chatJid]
                && [dict get $MdsPublished $chatJid] eq $serverId} {
            dict unset MdsPublished $chatJid
        }
        jlog debug "XEP-0490: publishing $chatJid's read point refused: [dict get [stanza_error $stanza] condition]"
    }

    # Our account's own disco#info (its bare JID, where the PEP service and
    # the account archive advertise): what PublishDisplayed and SidTrust
    # check. Asked once a session, the first time either needs it; {} until
    # the answer. A result with no <query/> in it answers nothing and leaves
    # the features unknown.
    method NeedOwnFeatures {} {
        if {$OwnFeaturesKnown || $OwnFeaturesAsked} return
        if {[catch {$client cget -jid} me] || $me eq ""} return
        set OwnFeaturesAsked 1
        ::tacky::disco::ask $client [jid bare $me] [mymethod OnOwnFeatures]
    }

    method OnOwnFeatures {stanza} {
        set feats [DiscoFeatures $stanza]
        if {$feats eq "unknown"} return
        set OwnFeatures $feats
        set OwnFeaturesKnown 1
        set serverFeats {}
        catch {set serverFeats [$client caps server_features]}
        set was $AccountArchive
        if {"urn:xmpp:mam:2" in $feats || "urn:xmpp:mam:2" in $serverFeats} {
            set AccountArchive 1
            # Known to have none until now, so this stream's catch-up
            # asked nothing: it walks now.
            if {$was eq "0" && $Live && ![dict exists $CatchupInFlight ""]} {
                $self DoCatchup
            }
        } elseif {[llength $serverFeats] && $AccountArchive ne "1"} {
            # Listed by neither our account nor our server (both answered),
            # and no page answered yet: none (a page that answers later
            # says otherwise).
            set AccountArchive 0
        }
        $self SettleProvisionalSids ""
    }

    # Whether a MAM error says the archive is not there at all: a service
    # the server does not have (RFC 6120 §8.3.3.19 service-unavailable, as
    # a server answers a namespace it does not serve, or
    # feature-not-implemented), rather than one that failed this once: an
    # error of type `wait` says to try again later, and is not this.
    proc NoArchiveError {mamResult} {
        expr {[dict getdef $mamResult error_condition ""]
                in {service-unavailable feature-not-implemented}
            && [dict getdef $mamResult error_type ""] ne "wait"}
    }

    # Settle the account run on a server with no archive (AccountArchive
    # 0): what came in live is all there is, so the run places no hole
    # (SettleCatchup) and says so (<CatchupDone> -reason no-archive).
    method SettleNoArchive {acc} {
        if {$AccountArchive ne "0"} {
            jlog warn "catch-up: the account has no archive (XEP-0313); no catch-up"
        }
        set AccountArchive 0
        dict set acc noArchive 1
        $self FirstWalkCursor clear
        $self SettleCatchup $acc 0 no-archive
    }

    # The holes of the 1:1 chats, gone: on an account with no archive
    # they mark nothing that can be fetched, and the chat's view stopped
    # at each (messagestore get latest). Once per client, at the first
    # run that finds the archive missing.
    method DropArchiveHoles {} {
        if {$ArchiveHolesDropped} return
        set ArchiveHolesDropped 1
        foreach {jid _} [$messagestore newestArchived] {
            if {[string match {*\?join} $jid]} continue
            $messagestore hole removeBetween $jid 0 9223372036854775807
        }
    }

    # A joined room's disco#info: whether its stanza-ids are its own.
    # A room's disco#info, as muc fetched and told it (muc <RoomInfo>, one
    # query per room for both modules): its features say whether its
    # stanza-ids are its own.
    method OnMucRoomInfo {args} {
        set info [dict get $args -info]
        if {![dict getdef $info fetched 0]} return
        if {[catch {jid norm [jid bare [dict get $args -jid]]} room]} return
        dict set RoomFeatures $room [dict get $info features]
        $self SettleProvisionalSids $room
        $self ReleaseRoomMarker $room
        $self SettleProvisionalOwn
    }

    # XEP-0359 §3.1: a <stanza-id by=X/> is X's word only when X says it
    # stamps them: urn:xmpp:sid:0 in its disco#info, or urn:xmpp:mam:2,
    # whose archive stamps every message it keeps (XEP-0313 §5.1.2). $owner
    # is "" for our account (its bare JID's features, or our server's) or a
    # room's bare JID. 1 or 0, or "" while the answer is not in.
    method SidTrust {owner} {
        if {$owner eq ""} {
            # Our server's domain can only vouch; the account's own answer
            # (where the archive advertises) is the one that can say no.
            set f $OwnFeatures
            catch {lappend f {*}[$client caps server_features]}
            if {"urn:xmpp:sid:0" in $f || "urn:xmpp:mam:2" in $f} { return 1 }
            if {!$OwnFeaturesKnown} {
                $self NeedOwnFeatures
                return ""
            }
            return 0
        } elseif {[dict exists $RoomFeatures $owner]} {
            set f [dict get $RoomFeatures $owner]
        } else {
            return ""
        }
        expr {"urn:xmpp:sid:0" in $f || "urn:xmpp:mam:2" in $f}
    }

    # The answer is in: ids taken on trust from an archive that turns out not
    # to stamp them are anyone's, and leave the rows they were put on.
    method SettleProvisionalSids {owner} {
        if {![dict exists $ProvisionalSids $owner]} return
        set held [dict get $ProvisionalSids $owner]
        dict unset ProvisionalSids $owner
        if {[$self SidTrust $owner] ne "0"} return
        foreach {chatJid id} $held {
            $messagestore demote $chatJid $id
        }
    }

    # A PEP event on the node: another device of ours displayed something.
    method OnMdsEvent {stanza} {
        $self ApplyMdsItems [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event items item]
    }

    # The answer to OnReady's fetch of the whole node, the fetch's number
    # $ask: once it is applied (or found to say nothing), the catch-up
    # alerts notify held for it go (message:<ReadPointsIn>). An answer to
    # an older stream's fetch releases nothing.
    method OnMdsItems {ask stanza} {
        try {
            $self ApplyMdsAnswer $stanza
        } finally {
            if {$ask == $MdsAsking} {
                set MdsAsking 0
                $client bus publish message:<ReadPointsIn>
            }
        }
    }

    # Whether this stream's fetch of the node is still out (notify.tcl).
    method ReadPointsPending {} { expr {$MdsAsking != 0} }

    method ApplyMdsAnswer {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            # No node yet (none of our devices ever published one), no PEP
            # to hold one, or a node the server will not show us (forbidden,
            # a fault of its own): the node names no chat we can know of.
            # A timeout (the iq module's remote-server-timeout) says nothing.
            if {[xsearch $stanza error remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas] eq ""} {
                set MdsAnswered 1
                $self SeedReadPoints
            }
            return
        }
        $self ApplyMdsItems [xsearch $stanza pubsub -ns http://jabber.org/protocol/pubsub items item]
        set MdsKnown 1
        set MdsAnswered 1
        $self SeedReadPoints
    }

    # XEP-0490 §5.1 has a message of ours move no read point; but a chat
    # the node holds no item for, and that has no read point here either,
    # would then show its whole history unread (a fresh device,
    # a chat only clients without XEP-0490 read). Once the node's answer
    # is in, each such chat a catch-up page brought a message of ours in
    # (SeedOwn) is read up to that message, as through 1.2.25. A chat with
    # an item, resolved or still waiting for its row, or with a read point
    # since, is left to them.
    method SeedReadPoints {} {
        if {!$MdsAnswered} return
        dict for {chatJid ts} $SeedOwn {
            if {[dict exists $MdsPublished $chatJid] || [dict exists $MdsPending $chatJid]} continue
            regsub {\?join$} $chatJid {} item
            if {![catch {jid norm $item} item] && [dict exists $MdsSeen $item]} continue
            if {[dict get [$messagestore ownRead $chatJid] read_ts] != 0} continue
            $self AdvanceOwnRead $chatJid $ts
        }
        set SeedOwn {}
    }

    # What this client knows of the node, for the account's call-tier
    # client built after it (tacky_type DemoteClients): {1 POINTS} once the
    # node was read on this stream, POINTS each chat's stanza-id keyed as
    # callinbox read_points keys an item (a room by its bare JID, a room's
    # private chat by the occupant's full JID); {0 {}} before. The call
    # tier compares the node with it, so a chat read on another device
    # while this client heard nothing of it (its stream down, the read's
    # event never delivered) is told as read once the call tier fetches
    # the node: the host's notice from before the lock goes.
    method readPointsKnown {} {
        if {!$MdsKnown} { return [list 0 {}] }
        set points $MdsSeen
        dict for {chatJid sid} $MdsPublished {
            regsub {\?join$} $chatJid {} item
            if {[catch {jid norm $item} item]} continue
            dict set points $item $sid
        }
        list 1 $points
    }

    # Each item names a chat and a stanza-id; the message it resolves to
    # moves our read point forward (never back -- AdvanceOwnRead is forward
    # only), and a stanza-id we do not hold is one we have not received.
    # The stanza-id's `by` says whose id it is (XEP-0490 §4.2): the room's
    # own for a room, whose rows are filed under room?join; our account's
    # for a 1:1 chat (the item the contact's bare JID) and for a room's
    # private chat (the item the occupant's full JID, as Gajim and Dino
    # publish it); an id by anyone else resolves nothing. An item with no
    # `by` at all (slixmpp's xep_0490 writes none) is a room's when we hold
    # that room's chat, else our account's. Only a message's stanza-id
    # names it (MdsTs), and a secret chat takes no read point from PEP.
    method ApplyMdsItems {items} {
        set myBare [jid norm [jid bare [$client cget -jid]]]
        foreach it $items {
            set itemId [xsearch $it -get @id]
            set sidNode [lindex [xsearch $it displayed -ns urn:xmpp:mds:displayed:0 \
                stanza-id -ns urn:xmpp:sid:0] 0]
            if {$sidNode eq ""} continue
            set sid [xsearch $sidNode -get @id]
            set by [xsearch $sidNode -get @by]
            if {$itemId eq "" || $sid eq ""} continue
            if {[catch {jid norm $itemId} itemId]} continue
            dict set MdsSeen $itemId $sid
            set bare [jid bare $itemId]
            set full [expr {[jid resource $itemId] ne ""}]
            if {$by eq ""} {
                set by [if {!$full && [$messagestore hasChat $bare?join]} {string cat $bare} else {string cat $myBare}]
            }
            if {[catch {jid norm $by} by]} continue
            if {$by eq $bare && $by ne $myBare && !$full} {
                set chatJid $bare?join
            } elseif {$by eq $myBare} {
                set chatJid [if {$full} {string cat $itemId} else {string cat $bare}]
                if {$full && [$self PrivateChat $chatJid] ne ""} continue
            } else {
                continue
            }
            # What the node holds for the chat now, resolved or not: a later
            # publish of ours compares with it (PublishDisplayedAt), so a
            # point another client set is not left standing for the same
            # point we published before.
            dict set MdsPublished $chatJid $sid
            set ts [$self MdsTs $chatJid $sid]
            if {$ts ne ""} {
                # A pending item of another id stays: it may be the newer
                # one, landing later, and AdvanceOwnRead moves forward only
                # one, landing later, and AdvanceOwnRead moves forward only.
                if {[dict getdef $MdsPending $chatJid ""] eq $sid} { dict unset MdsPending $chatJid }
                $self AdvanceOwnRead $chatJid $ts
            } else {
                dict set MdsPending $chatJid $sid
            }
        }
    }

    # The row an XEP-0490 stanza-id names in $chatJid, by its server_id
    # alone: an origin-id is its sender's to choose (in a room, any
    # occupant's), so it could name another message than the one a
    # sibling read.
    method MdsTs {chatJid sid} {
        $messagestore serverIdTs $chatJid $sid
    }

    # The kept items once more, after rows have landed -- every chat's after
    # a catch-up page, one chat's after a live message stored there: each
    # that resolves now moves the read point and is forgotten; one that
    # still does not waits for the next.
    # A statement per 50 of them (messagestore serverIdTsMany, MdsTs's
    # lookup), not a query per kept item after every page.
    method ResolvePendingMds {{only ""}} {
        if {$only ne ""} {
            if {![dict exists $MdsPending $only]} return
            set pending [dict create $only [dict get $MdsPending $only]]
        } else {
            set pending $MdsPending
        }
        foreach {chatJid sid} $pending ts [$messagestore serverIdTsMany $pending] {
            if {$ts eq ""} continue
            dict unset MdsPending $chatJid
            $self AdvanceOwnRead $chatJid $ts
        }
    }

    # clear_history ?-chat $chatJid?
    # Clear one chat's history from view -- or, with no -chat, every chat's
    # of the account: the messages and call logs move to the store's
    # message_archive (messagestore clearChat), the holes and the read
    # watermark go. With `preserve_history` on (the default since 1.1.3)
    # nothing is deleted: a message's revisions and reactions stay with the
    # archived row; off, the rows are deleted with them. Local only: nothing is
    # retracted and the archive on the server is not asked to forget
    # anything, so the next catch-up refills what the server still has.
    # Answers the number of rows that left the chat; emits message <Cleared>
    # -jid $chat (-jid "" for everything) and chatlist <Changed>, since
    # every preview and tally moved.
    tackymethod clear_history {args} {
        array set opts {-chat ""}
        array set opts $args
        set chatJid $opts(-chat)
        if {$chatJid ne ""} { set chatJid [jid norm $chatJid] }
        set n [$messagestore clearChat $chatJid]
        $gwhistory forget $chatJid
        $client emit message <Cleared> -jid $chatJid
        $client emit chatlist <Changed>
        return $n
    }

    # delete -chat $chatJid -ids $ids
    # Delete messages of one chat from this device's history: the rows
    # whose ids (Message.id) are $ids, any number of them, each
    # with the captions folded into it (messagestore deleteRows). With
    # `preserve_history` on (the default) they move to the store's archive,
    # their revisions, reactions and downloaded files kept; off, they are
    # deleted with them, their files uncached. Unlike clear_history's rows
    # they do not come back: the ids they went by are kept, and a copy the
    # archive, a carbon or a room's reflection brings again is dropped.
    # Local only, nothing is retracted. An id no row of the chat has (since
    # 1.3.2) is a row gone already, deleted, folded or expired since the
    # host drew it: skipped, the others deleted, no error, as a delete
    # said twice deletes once. Answers the count of rows that went;
    # emits message <Deleted> -jid $chat -ids {...} once, which the chat
    # list hears to re-emit the chat's row (its preview and tallies).
    tackymethod delete {args} {
        array set opts {-chat "" -ids {}}
        array set opts $args
        set chatJid $opts(-chat)
        if {$chatJid eq ""} { error "delete: -chat is required" }
        set chatJid [jid norm $chatJid]
        set ids {}
        set seen {}
        foreach id $opts(-ids) {
            if {[dict exists $seen $id]} continue
            dict set seen $id 1
            lappend ids $id
        }
        if {![llength $ids]} { error "delete: -ids names no message" }
        set sending {}
        set known {}
        foreach id $ids {
            set ts [$messagestore stampOf $chatJid $id]
            set row [expr {$ts eq "" ? "" : [$self MessageRowAt $chatJid $ts]}]
            if {$row eq ""} continue
            lappend known $id
            if {[dict get $row own_id] ne ""
                    && [dict get $row server_status] in {uploading pending}} {
                lappend sending [list $ts [dict get $row own_id]]
            }
        }
        if {![llength $known]} { return 0 }
        set out [$messagestore deleteRows $chatJid $known]
        $self UncacheUrls [dict get $out urls]
        set gone [dict get $out ids]
        # A send of ours still on its way stops here: its upload or direct
        # transfer (the file module's transfer under the row's stamp) is
        # cancelled, and it holds no later send of the chat any more (Held).
        # What finishes anyway finds no row and sends nothing (OnUploaded,
        # SendAnnouncement, RetrySend), so a message deleted before it left
        # never leaves.
        foreach s $sending {
            lassign $s ts oid
            dict unset Held $oid
            catch {$client file cancel -id $ts}
        }
        if {[llength $sending]} { $self FlushHeld $chatJid }
        if {[llength $gone]} {
            $client emit message <Deleted> -jid $chatJid -ids $gone
        }
        return [llength $gone]
    }

    # delete_files -chat $chatJid -id $id -files $places
    # Delete some files of one message from this device (since
    # 1.3.0-rc1): the attachments at the 0-based places $places of
    # Message.content.attachments leave the row, which keeps the rest and
    # everything else it had (messagestore dropFiles), and their
    # downloaded copies (plaintext or ciphertext at rest) are dropped as
    # `file uncache` drops them, unless another row still shows one. The
    # row comes again as message <Edited>; it leaves media lists, search
    # and previews with the files. Local only: nothing goes on the wire,
    # nothing is retracted, the server's archive and the other side keep
    # every file. Every file chosen is the row deleted, as `delete` deletes
    # it. Our own message still on its way (uploading, pending) is
    # refused: its files are the send's. Answers the count of files that
    # went: 0 for an id no row of the chat has (since 1.3.2), a row gone
    # already, as `delete` takes it.
    tackymethod delete_files {args} {
        array set opts {-chat "" -id "" -files {}}
        array set opts $args
        if {$opts(-chat) eq ""} { error "delete_files: -chat is required" }
        set chatJid [jid norm $opts(-chat)]
        set ts [$messagestore stampOf $chatJid $opts(-id)]
        set row [expr {$ts eq "" ? "" : [$self MessageRowAt $chatJid $ts]}]
        if {$row eq ""} { return 0 }
        set chosen [ChosenAttachments $row $opts(-files) delete_files]
        set atts [dict get $row attachments]
        if {[llength $chosen] == [llength $atts]} {
            $self delete -chat $chatJid -ids [list $opts(-id)]
            return [llength $chosen]
        }
        if {[dict get $row own_id] ne ""
                && [dict get $row server_status] in {uploading pending}} {
            error "delete_files: the message is still being sent"
        }
        set picked {}
        foreach i $opts(-files) { dict set picked [expr {$i + 0}] 1 }
        set keep {}
        set n 0
        foreach att $atts {
            if {![dict exists $picked $n]} { lappend keep $att }
            incr n
        }
        set urls [$messagestore dropFiles $chatJid $ts $keep]
        $self UncacheUrls $urls
        $self EmitMessagePatch $chatJid $ts
        return [llength $chosen]
    }

    # mark_own_read -chat $chatJid -id $id
    # Record that we have read this chat up to $ts. Local state only (the
    # wire marker is mark_displayed's job), and applies to MUC as well.
    # Forward-only, so it is safe to call on every focus and scroll. Each
    # call is the user reading the chat here, moved or not: message:<ReadHere>
    # (bus only) takes away a chatlist mark_unread.
    tackymethod mark_own_read {args} {
        set args [$self RowArgs $args]
        array set opts $args
        set before [dict get [$messagestore ownRead $opts(-chat)] read_ts]
        if {[$self AdvanceOwnRead $opts(-chat) $opts(-timestamp)]
                && ![dict exists $LocalReadFrom $opts(-chat)]} {
            dict set LocalReadFrom $opts(-chat) $before
        }
        $client bus publish message:<ReadHere> -jid $opts(-chat)
    }

    # own_read -chat $chatJid ?-count 0|1?
    # Our read watermark for one chat and what is still unread past it.
    tackymethod own_read {args} {
        array set opts {-count 1}
        array set opts $args
        set out [dict create timestamp [dict get [$messagestore ownRead $opts(-chat)] read_ts]]
        # -count 0 (since 1.3.0-rc4): the watermark alone, for a host
        # that reads only it; the count reads the chat's unread rows
        # (messagestore unreadTally).
        if {![string is false -strict $opts(-count)]} {
            dict set out unread [$messagestore unreadCount $opts(-chat)]
        }
        return $out
    }

    # readers -chat $chatJid ?-id $id?
    # Since 1.1.14, who read a room (chat_reader, from the occupants'
    # XEP-0333 displayed markers): every reader, or with -id those
    # who read the message there. Newest read first. Since 1.2.22 a 1:1
    # chat answers its peer once a marker of theirs covers the message
    # (PeerRead), with read_at when it came (0 for a read kept before);
    # a room's private chat answers none.
    tackymethod readers {args} {
        set args [$self RowArgs $args 0]
        array set opts {-timestamp 0}
        array set opts $args
        set chat $opts(-chat)
        if {[IsRoomChatJid $chat]} {
            set out [$messagestore readers $chat $opts(-timestamp)]
            if {$opts(-timestamp) == 0} { return $out }
            # A message's readers leave out its author: their marker on a
            # later line covers their own. By occupant id where
            # the row has one, else by nick for a reader the room named by
            # nick or real JID.
            set row [$messagestore rowAt $chat $opts(-timestamp)]
            if {$row eq ""} { return $out }
            set occ [dict get $row occupant_id]
            # A room's row keeps the nick in from_jid (room/nick).
            set nick [dict get $row from_resource]
            if {$nick eq "" && [catch {jid resource [dict get $row from_jid]} nick]} {
                set nick ""
            }
            return [lmap r $out {
                set key [dict get $r reader]
                if {$occ ne "" ? $key eq "occ:$occ"
                        : $nick ne "" && ![string match occ:* $key]
                          && [dict get $r nick] eq $nick} continue
                set r
            }]
        }
        # A 1:1 chat's one reader, its peer (PeerRead); a
        # room's private chat has none.
        if {[catch {jid resource $chat} res] || $res ne ""} { return {} }
        if {![$messagestore hasReader $chat]} {
            # Read before its reader was kept: the rows say how far, not when.
            set ts [$messagestore newestReadOwnTs $chat $opts(-timestamp)]
            if {$ts eq ""} { return {} }
            return [list [$self PeerReaderRow $chat [dict create reader jid:$chat \
                nick "" real_jid $chat timestamp $ts read_at 0]]]
        }
        lmap r [$messagestore readers $chat $opts(-timestamp)] { $self PeerReaderRow $chat $r }
    }

    # react -chat $chatJid -id $id -emoji $emoji
    # Toggle one emoji in our XEP-0444 reaction set for a message. The set
    # is recomputed and sent whole (the protocol sends the complete set, not
    # a delta); toggling off the last emoji sends an empty <reactions/>.
    tackymethod react {args} {
        set args [$self RowArgs $args]
        array set opts $args
        $self RefuseSecret $opts(-chat) "a reaction"
        if {![reaction_is_one_emoji $opts(-emoji)]} {
            error "react: \"$opts(-emoji)\" is not one emoji"
        }
        set targetTs $opts(-timestamp)
        set targetId [$self ReferenceId $opts(-chat) $targetTs]
        if {$targetId eq ""} return
        set ownId [$self OwnReactionSenderId $opts(-chat)]
        set current [$messagestore ownReactions $opts(-chat) $targetId $ownId]
        set idx [lsearch -exact $current $opts(-emoji)]
        if {$idx >= 0} {
            set current [lreplace $current $idx $idx]
        } else {
            lappend current $opts(-emoji)
        }
        $self SetReactions $opts(-chat) $targetTs $current
    }

    # Where the buttons $quick (QuickFromArgs) of a send or an edit to
    # $chatJid go: answers them to write, or "" for none. A room's chat is
    # refused (no reader of ours keeps a room's buttons, and select_action
    # presses none there), and so is a secret chat, whose OTR or MTProto
    # message carries the text alone; an encrypted Matrix chat gets the
    # buttons' fallback lines in the body $optsVar(-body), Matrix having
    # no buttons of XMPP's, and answers "".
    method QuickRoute {who chatJid quick optsVar} {
        if {$quick eq ""} { return "" }
        if {[IsRoomChatJid $chatJid]} {
            error "$who: no quick responses in a room"
        }
        switch -- [$self PrivateChat $chatJid] {
            otr {
                return -code error -errorcode {OTR REFUSED secret} \
                    "$who: quick responses are not available in a secret chat: OTR carries text only"
            }
            mtproto {
                return -code error -errorcode {MTPROTO REFUSED quick} \
                    "$who: quick responses are not available in a Telegram secret chat"
            }
            "" {}
            default { error "$who: quick responses are not available in a secret chat" }
        }
        if {[$self MatrixRoutes $chatJid]} {
            upvar 1 $optsVar o
            set o(-body) [lindex [QuickWire $o(-body) $quick] 0]
            jlog inform "$who $chatJid: quick responses go as their fallback lines alone"
            return ""
        }
        return $quick
    }

    # A peer pressed an action of a message of ours (XEP-0439 §5: a
    # message with <action-selected id/> and no body, $node), in the 1:1
    # chat $chatJid the stanza came from (a contact's, a room occupant's
    # private one): told as <ActionSelected> naming the newest message of
    # ours there that offers the id (ownActionRow), since the element
    # names no message. Only the chat's peer can: the chat is the sender's,
    # so a stranger naming an id of a message we sent someone else finds
    # none. One press per message is kept in memory (ActionPicks) and the
    # same again is not told twice; nothing is stored.
    method ActionSelected {chatJid stanza node} {
        set id [xsearch $node -get @id]
        if {![QuickWord $id]} return
        set ts [$messagestore ownActionRow $chatJid $id]
        if {$ts eq ""} {
            jlog debug "action-selected from $chatJid names no message of ours"
            return
        }
        set msgId [$messagestore idAt $chatJid $ts]
        set key [list $chatJid $msgId]
        if {[dict exists $ActionPicks $key] && [dict get $ActionPicks $key] eq $id} return
        dict unset ActionPicks $key
        dict set ActionPicks $key $id
        while {[dict size $ActionPicks] > $ActionPicksMax} {
            DropOldestKey ActionPicks
        }
        set from [xsearch $stanza -get @from]
        $client emit message <ActionSelected> -chat $chatJid -id $id \
            -message_id $msgId -from $from
    }

    # select_action -chat $chatJid -message_id $id -id $actionId: press one
    # of the XEP-0439 actions the message at $ts offers (Message.actions):
    # a chat message to the chat's JID with <action-selected id/> and no
    # <body> (XEP-0439 §2), written as it is (never encrypted: the bot
    # behind a gateway reads no OMEMO) and kept nowhere, since it is no
    # message of the chat; the sender answers with a message of its own or
    # by correcting the one with the buttons. Any message's actions may be
    # pressed, not only the newest one's. An action the row does not offer,
    # a row of ours, a tombstone and a room's chat are refused, and so is a
    # row that came encrypted (OMEMO, OTR, a Telegram secret chat): the
    # sender protected the action's id, which may say what it does
    # ("approve-transfer-42"), and a bodiless <action-selected/> cannot go
    # sealed (OMEMO 0.3, XEP-0384, encrypts the <body> alone; XEP-0439
    # leaves encryption to the message and a bot reads no OMEMO 2
    # envelope), so it would go to both servers in the clear. The host
    # answers such buttons with an ordinary, encrypted message instead.
    tackymethod select_action {args} {
        set args [$self RowArgs $args 1 -message_id]
        array set opts $args
        set chatJid $opts(-chat)
        if {[IsRoomChatJid $chatJid]} {
            error "select_action: no quick responses in a room"
        }
        set row [$messagestore rowAt $chatJid $opts(-timestamp)]
        if {$row eq "" || [dict get $row kind] ne "message" || [dict get $row retracted]
                || [dict get $row own_id] ne ""} {
            error "select_action: no such message"
        }
        if {[dict getdef $row encryption ""] ne ""} {
            error "select_action: the message came encrypted; its action would go in the clear"
        }
        set quick [dict get $row quick]
        if {[catch {dict size $quick}]} { set quick {} }
        set found 0
        foreach a [dict getdef $quick actions {}] {
            if {[dict getdef $a id ""] eq $opts(-id)} { set found 1; break }
        }
        if {!$found} { error "select_action: the message offers no action \"$opts(-id)\"" }
        $client write [j message -to $chatJid -type chat -id [new_wire_id] {
            j action-selected -ns urn:xmpp:tmp:quick-response -id $opts(-id)
        }]
        return
    }

    # clear_reactions -chat $chatJid -id $id — drop all our reactions.
    tackymethod clear_reactions {args} {
        set args [$self RowArgs $args]
        array set opts $args
        $self RefuseSecret $opts(-chat) "a reaction"
        $self SetReactions $opts(-chat) $opts(-timestamp) {}
    }

    # edit -chat $chatJid -id $id -body $newText
    # XEP-0308 correction of our own message: send a fresh message carrying
    # <replace id=original> + the new body, then optimistically swap the
    # stored body and <Edited>. The MUC echo / 1:1 carbon re-applies
    # idempotently. Build first so an OMEMO failure aborts before we mutate.
    #
    # A correction that cannot go is an error, never a quiet nothing (as
    # retract's): no message there, another's, none of
    # its ids to name it by, or no encryption for it. One that goes and
    # comes back refused (a bounce naming its id) puts the row back as it
    # was before it (RevertEdit).
    tackymethod edit {args} {
        set args [$self RowArgs $args]
        # XEP-0439: -responses and -actions given replace the
        # message's (an empty list takes them away); one not given keeps
        # what the message offers, sent again with the correction, which
        # is the whole message again (a reader takes away what a correction
        # does not carry).
        set qArgs [dict create]
        foreach k {-responses -actions} {
            if {[dict exists $args $k]} {
                dict set qArgs $k [dict get $args $k]
                dict unset args $k
            }
        }
        array set opts $args
        set chatJid $opts(-chat)
        set private [$self PrivateChat $chatJid]
        if {$private eq "mtproto"} { $client mtproto RefuseWrite edit }
        if {[dict size $qArgs]} {
            set asked [QuickFromArgs edit [dict getdef $qArgs -responses {}] \
                [dict getdef $qArgs -actions {}]]
            if {$private ne "" || [$self MatrixRoutes $chatJid]} {
                $self QuickRoute edit $chatJid $asked opts
                dict set args -body $opts(-body)
            }
        }
        if {$private ne ""} { return [$client $private Edit {*}$args] }
        if {[$self MatrixRoutes $chatJid]} { return [$client matrix Edit {*}$args] }
        set row [$self MessageRowAt $chatJid $opts(-timestamp)]
        if {$row eq ""} {
            return -code error -errorcode {TACKY_MESSAGE EDIT NO_MESSAGE} \
                "No such message to edit"
        }
        if {[dict get $row own_id] eq ""} {
            return -code error -errorcode {TACKY_MESSAGE EDIT NOT_OURS} \
                "Not our message: only its author edits it"
        }
        set rawRow [$messagestore rowAt $chatJid $opts(-timestamp)]
        set heldQuick [RowQuick $rawRow]
        set quick $heldQuick
        if {[dict size $qArgs]} {
            set rs [if {[dict exists $qArgs -responses]} {dict get $qArgs -responses} else {
                lmap r [dict getdef $heldQuick responses {}] { dict get $r value }
            }]
            set as [if {[dict exists $qArgs -actions]} {dict get $qArgs -actions} else {
                dict getdef $heldQuick actions {}
            }]
            set quick [$self QuickRoute edit $chatJid [QuickFromArgs edit $rs $as] opts]
        }
        set targetId [$self CorrectionAnchorId $chatJid $opts(-timestamp)]
        if {$targetId eq ""} {
            return -code error -errorcode {TACKY_MESSAGE EDIT NO_ID} \
                "The message has no id to edit it by"
        }
        set newBody [XmlText $opts(-body)]
        set oid [new_wire_id]
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        set encMode [$self OutgoingEncMode $chatJid $msgType]
        # A correction is the whole message again (XEP-0308): its thread
        # and the reply it is go with it.
        lassign [RowThread $rawRow] thread threadParent
        set replyId [dict getdef $rawRow reply_id ""]
        set replyTo [dict getdef $rawRow reply_to ""]
        # A poll's close (polls close, internal -content): its element and
        # fallback go with the words, its columns on the row, the push hint
        # beside the encryption, and no revision is kept.
        set contentOpt [if {[info exists opts(-content)]} {string cat $opts(-content)}]
        set cExtra [dict getdef $contentOpt nodes {}]
        set cMore [expr {[dict exists $contentOpt outside]
            ? [dict create outside [dict get $contentOpt outside]] : {}}]
        # The buttons, as a send writes them (QuickWire); the row's set
        # follows the correction. One changing the buttons alone keeps no
        # revision and leaves the row unedited, as a reader of it does
        # (QuickOnlyEdit).
        lassign [QuickWire $newBody $quick] wireBody qNodes
        lappend cExtra {*}$qNodes
        set quickOnly [expr {$quick ne $heldQuick && $contentOpt eq ""
            && $newBody eq [dict getdef $rawRow body ""]}]
        if {$quick ne "" || $heldQuick ne ""} {
            dict set contentOpt columns quick $quick
        }
        try {
            set stanza [$self BuildMessageStanza wire $chatJid $wireBody \
                $oid $msgType $toJid $encMode $replyId $replyTo 0 $targetId "" {} $cExtra $thread $threadParent $cMore]
        } trap TACKY_OMEMO_NOT_READY {emsg} {
            jlog debug "edit $chatJid: OMEMO not ready ($emsg), aborting edit"
            return -code error -errorcode {TACKY_MESSAGE EDIT ENCRYPTION} \
                "The correction could not be encrypted: $emsg"
        } trap TACKY_OMEMO_TERMINAL {emsg} {
            jlog debug "edit $chatJid: OMEMO terminal ($emsg), aborting edit"
            return -code error -errorcode {TACKY_MESSAGE EDIT ENCRYPTION} \
                "The correction could not be encrypted: $emsg"
        }
        $client write $stanza
        set readable [::tacky::core::xml::write [$self BuildMessageStanza readable $chatJid \
            $wireBody $oid $msgType $toJid $encMode $replyId $replyTo 0 $targetId "" {} $cExtra $thread $threadParent $cMore]]
        # The row as it is before the correction, for a bounce to put back
        # (RevertEdit).
        set before [$messagestore editStateAt $chatJid $opts(-timestamp)]
        set editTs [tacky::clock microseconds]
        # No sender_fp on our own rows: we never decrypt our own sends, and
        # is_own already authorizes correcting them from any of our devices.
        if {$quickOnly} {
            set targetTs [$messagestore applyQuickAt $chatJid $opts(-timestamp) \
                $quick $editTs local]
        } else {
            set targetTs [$messagestore applyEditAt $chatJid $opts(-timestamp) \
                $newBody $readable $editTs \
                [dict create encryption $encMode \
                    sender_fp "" omemo_profiles [StanzaProfiles $stanza] \
                    columns [dict getdef $contentOpt columns {}] \
                    norevision [expr {[info exists opts(-content)] && $opts(-content) ne ""}]] local]
        }
        # The correction's id names the message it corrected from now on.
        $messagestore addAlias $chatJid $oid $targetId
        if {$targetTs ne ""} {
            dict set EditSends $oid [dict create chat $chatJid target_ts $targetTs \
                edit_ts $editTs before $before at [tacky::clock microseconds]]
            if {[dict size $EditSends] > $EditSendsMax} {
                DropOldestKey EditSends
            }
            $self EmitMessagePatch $chatJid $targetTs
        }
    }

    # A bounce of our correction $id (an error naming the correction's id,
    # from the chat it went to: the peer's server, a gateway that cannot
    # apply it, a room that refuses it): the row goes back to what it said
    # before it, told as <Edited>, and the refusal as <EditRefused> with
    # its condition and words. Not when a newer correction of ours has
    # replaced it since (the row's edit is no longer this one), nor past
    # BounceWindowUs. What the correction said stays in the row's
    # revisions with what was put back after it (preserve_history: nothing
    # is deleted), and its id stays an alias of the row, so its copy in our
    # own archive is not applied again. Our other devices had it as a
    # carbon (or from the archive) and keep it: nothing undoes that, and
    # nothing more is sent. 1 when $id was such a send (handled), else 0.
    method RevertEdit {chatJid id condition text} {
        if {![dict exists $EditSends $id]} { return 0 }
        set e [dict get $EditSends $id]
        if {[string tolower [dict get $e chat]] ne [string tolower $chatJid]} { return 0 }
        dict unset EditSends $id
        if {[dict get $e at] < [tacky::clock microseconds] - $BounceWindowUs} { return 1 }
        set ts [$messagestore revertEditAt $chatJid [dict get $e target_ts] \
            [dict get $e edit_ts] [dict get $e before] [tacky::clock microseconds]]
        if {$ts eq ""} { return 1 }
        jlog inform "correction $id in $chatJid refused ($condition): the message back to what it said"
        $self EmitMessagePatch $chatJid $ts
        $client emit message <EditRefused> -jid $chatJid -timestamp $ts \
            -condition $condition -error [if {$text ne ""} {string cat $text} else {string cat $condition}]
        return 1
    }

    # retract -chat $chatJid -id $id
    # XEP-0424 self-retraction of our own message, in a 1:1, a PM or a room
    # (a room's retraction of someone else's message is moderation - see
    # `moderate`). Sends a <retract> with a 0428 fallback body + 0334 store
    # hint, then tombstones locally.
    # forward -chat $chatJid -id $id -to $targetChat
    # (The row's header also keeps where the original is here, `src_chat`
    # and `src_ts`, for a view to go back to it; neither goes on the wire.)
    # Send the message at $ts in $chatJid to $targetChat as an XEP-0297
    # forward: the original inside <forwarded/> with a <delay/> saying when it
    # was written, a "Forwarded from" stand-in body (XEP-0428) for a reader
    # without XEP-0297, and the original's share, when it has one, exactly as
    # send_file would send it -- the OOB <x/>, SIMS and XEP-0447 beside the
    # body, the upload url reused, since an HTTP upload url is good for anyone
    # who holds it. Stored in the target chat with the forward header and the
    # attachments, so every view shows it the same way.
    #
    # Goes through BuildMessageStanza like every other send, so the target
    # chat's encryption decides the wire and the receipts and markers are
    # asked for. Into an OMEMO chat the <forwarded/> rides inside the
    # envelope with the body and the share: nothing of the original -- not
    # its text, not its author, not its picture -- is on the wire in the
    # clear, and a reader without OMEMO sees the generic warning body.
    #
    # Encrypted media going into a chat that is not encrypted is the one case
    # the url cannot be reused: an aesgcm:// url carries the media key in its
    # fragment, and a cleartext OOB would hand that key to the server. The
    # file is uploaded again in the clear instead (OnForwardUploaded), the
    # way a fresh send_file of it would be: our own file where we still have
    # it, else a plaintext copy of the download, fetched first when it is not
    # on this device yet (OnForwardFetched). The original's body, which for
    # such a share is the aesgcm:// url itself, goes neither on the wire nor
    # on the row (ForwardPlainBody). A host asks its user before it forwards
    # so: the file goes out readable by the server.
    tackymethod forward {args} {
        set args [$self RowArgs $args]
        array set opts $args
        # Into an encrypted Matrix chat the forward is
        # Matrix's (matrix.tcl Forward), from any chat but a private one;
        # out of one into another chat it stays refused (its file's key
        # rides in its mxc url).
        set intoMatrix [$self MatrixRoutes $opts(-to)]
        if {$intoMatrix} {
            set private [$self PrivateChat $opts(-chat)]
            if {$private ne ""} { $client $private RefuseWrite forwarding }
        } else {
            $self RefuseSecret $opts(-chat) "forwarding"
            $self RefuseSecret $opts(-to) "forwarding"
        }
        set row [$messagestore rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq ""} { error "no such message" }
        set target   $opts(-to)
        set origBody [dict get $row body]
        set origFrom [dict get $row from_jid]
        # The original's ids go on the inner message (content-spec.md §6.2):
        # its own id, and in a room the room's
        # stanza-id, so a gateway can forward it natively.
        set origId [dict get $row origin_id]
        if {$origId eq ""} { set origId [dict get $row own_id] }
        if {$origId eq ""} { set origId [dict get $row server_id] }
        set origSid ""
        set origBy ""
        if {[IsRoomChatJid $opts(-chat)] && [dict get $row server_id] ne ""} {
            set origSid [dict get $row server_id]
            regsub {\?join$} $opts(-chat) {} origBy
        }
        set header [dict create \
            name [$self ForwardName $opts(-chat) $origFrom] \
            from [NormalizeAuthorJid $opts(-chat) $origFrom] \
            date [expr {[dict get $row timestamp] / 1000000}] peer "" id "" \
            orig_id $origId orig_sid $origSid orig_by $origBy \
            src_chat $opts(-chat) src_ts [dict get $row timestamp]]
        # A forward of a forward names the original's author, date and ids,
        # not whoever forwarded it last (ForwardOfForward).
        set header [$self ForwardOfForward $row $header]
        # A file's caption is the row's words when one is attached to it
        # (XEP-0367, folded by FoldCaption; or ours still waiting to go),
        # as the view shows it (messagestore RowToDict): the row's own body
        # is then the share's url or nothing.
        set caption [$messagestore captionText $opts(-chat) $row]
        if {$caption ne ""} { set origBody $caption }
        # An album, one row holding several files: one forward per file, in
        # their order,
        # the caption with the last, as send_album sends one file by one.
        # The original's ids go with the first only, so a gateway forwarding
        # natively forwards the original once.
        # -files: only the files at those 0-based
        # places of the row's attachments (Message.content.attachments) go,
        # in the row's order, each once; an empty list, a place out of
        # range or a file with nothing to share yet (no url) is an error
        # before anything is sent.
        # The caption still goes with the last; with none, the row's body
        # loses every file's url, so a file left behind is not named by
        # the words of one that goes.
        if {[info exists opts(-files)]} {
            set shares [ForwardShares [dict replace $row attachments \
                [ChosenAttachments $row $opts(-files) forward]]]
            if {$caption eq ""} {
                set origBody [WithoutAttachmentUrls $origBody [dict get $row attachments]]
            }
        } else {
            set shares [ForwardShares $row]
        }
        if {[llength $shares] < 2} {
            return [$self ForwardOne $target $header $origBody \
                [lindex $shares 0] $intoMatrix]
        }
        set n [llength $shares]
        set i 0
        set ts ""
        foreach share $shares {
            incr i
            set ts [$self ForwardOne $target $header \
                [if {$i == $n} {string cat $origBody}] $share $intoMatrix]
            dict set header orig_id ""
            dict set header orig_sid ""
            dict set header orig_by ""
        }
        return $ts
    }

    # One forward of `forward`: $origBody with $share (a ForwardShares
    # element, or {} for none) under $header, into $target. Answers the
    # forwarded row's stamp.
    method ForwardOne {target header origBody share intoMatrix} {
        if {$intoMatrix} {
            return [$client matrix Forward $target $header $origBody $share]
        }
        set sentAt [tacky::clock microseconds]
        set oid [new_wire_id]
        lassign [$self DeriveAddressing $target] msgType toJid fromJid fromRes
        set encMode [$self OutgoingEncMode $target $msgType]

        # Nothing that holds a media key goes out where the wire is not
        # encrypted: the original's body is the aesgcm:// url itself for a
        # XEP-0454 share (and may name one among its words), and a forward
        # carries that body inside <forwarded/> and keeps it on the row. In
        # the clear what is left of it is the caption, the url gone; a share
        # with no words has none, and its fresh url stands in (ForwardNodes).
        if {$encMode ne "omemo"} {
            set origBody [ForwardPlainBody $origBody \
                [if {[dict size $share] > 0} {dict get $share url}]]
        }

        if {[dict size $share] > 0 && $encMode ne "omemo" \
                && [is_media_key_url [dict get $share url]]} {
            # The bytes go up again in the clear, from our own file where
            # the share is ours, else from the download -- which is
            # ciphertext at rest (MEDIA.md §0.2), so a plaintext scratch
            # copy is made of it (OnForwardFetched). One not downloaded yet
            # is fetched and opened first, as a tap on it would. The key
            # never travels in clear.
            set path [dict get $share path]
            if {$path ne "" && ![file isfile $path]} { set path "" }
            # The same optimistic row send_file leaves while its bytes go up:
            # `uploading`, the url empty, the local path for the view to draw.
            set att [dict replace $share url ""]
            set msg [dict create timestamp $sentAt chat_jid $target \
                from_jid $fromJid from_resource $fromRes \
                body $origBody server_id "" own_id $oid origin_id $oid raw_xml "" \
                encryption "" attachments [ShareAttachments $att ""] \
                server_status uploading forward $header]
            $self FlushHeld $target
            set inserted [dict get [$messagestore store [list $msg]] inserted]
            set ts [lindex $inserted 0]
            $self HandleInsertion $target $inserted 1
            # Later sends to the chat wait for it (Held), as it would for
            # an earlier one held: it goes when its file is up.
            $self Hold $target $oid $ts
            set done [mymethod OnForwardUploaded $target $oid $ts $att $header $origBody]
            if {$path ne ""} {
                $client file upload -id $ts -path $path -name [dict getdef $att name ""] \
                    -encrypt [$self UploadEncrypt "" $target] \
                    -hide [$self UploadHideNow $target] \
                    -peer [$self UploadPeer $target ""] \
                    -command $done \
                    -onerror [mymethod OnForwardUploadError $target $oid $ts ""]
                return $ts
            }
            set url [dict get $share url]
            set downloaded [expr {![catch {$client file describe -url $url} d]
                && [dict getdef $d downloaded 0]}]
            if {$downloaded} {
                $self OnForwardFetched $target $oid $ts $att $header $origBody $url ""
            } else {
                $client file download -url $url \
                    -command [mymethod OnForwardFetched $target $oid $ts $att $header $origBody $url] \
                    -onerror [mymethod OnForwardCopyFailed $target $oid $ts]
            }
            return $ts
        }

        lassign [$self ForwardWire $header $origBody $share $encMode] wireBody extra
        set oobUrl [if {[dict size $share] > 0 && $encMode eq ""} {dict get $share url}]
        set more {}
        set stanza ""
        set leftOut {}
        set status pending
        set failReason ""
        # Behind an earlier send to the chat still held off the wire (Held),
        # it waits for it: forwards of several leave in their order, and a
        # comment after them after them.
        $self FlushHeld $target
        set behind [$self HeldBefore $target $sentAt $oid]
        try {
            if {!$behind} {
                set stanza [$self BuildMessageStanza wire $target $wireBody $oid \
                    $msgType $toJid $encMode "" "" 0 "" $oobUrl $share $extra "" "" $more]
                set leftOut $BuiltLeftOut
            }
        } trap TACKY_OMEMO_NOT_READY {emsg} {
            # Parked like a send: RetrySend rebuilds the wrapper from the row.
            jlog debug "forward $target: OMEMO not ready ($emsg), parking pending oid=$oid"
        } trap TACKY_OMEMO_TERMINAL {emsg} {
            jlog debug "forward $target: OMEMO terminal ($emsg), marking failed oid=$oid"
            set status failed
            set failReason encrypt
        }
        set msg [dict create timestamp $sentAt chat_jid $target \
            from_jid $fromJid from_resource $fromRes \
            body $origBody server_id "" own_id $oid origin_id $oid \
            raw_xml [expr {$stanza eq "" ? "" \
                : [::tacky::core::xml::write [$self BuildMessageStanza readable $target \
                    $wireBody $oid $msgType $toJid $encMode "" "" 0 "" $oobUrl \
                    $share $extra "" "" $more]]}] \
            server_status $status \
            encryption $encMode fail_reason $failReason \
            omemo_profiles [StanzaProfiles $stanza] omemo_left_out $leftOut \
            forward $header]
        if {[dict size $share] > 0} {
            dict set msg attachments [list $share]
        }
        set inserted [dict get [$messagestore store [list $msg]] inserted]
        $self HandleInsertion $target $inserted 1
        if {$stanza eq "" && $status eq "pending"} {
            $self Hold $target $oid [lindex $inserted 0]
        }
        if {$stanza ne ""} {
            $self MarkWired $oid
            $self WriteOrFail $target $oid $stanza
        }
        # The forwarded row's stamp, as send answers its own.
        return [lindex $inserted 0]
    }

    # The share of a forward into the clear is on disk (it was, or its
    # download just ended): a plaintext copy of it goes up, named as the
    # share is -- the cache keeps it under its hash, and the url the
    # reader sees ends in the name. The copy goes once the upload ends.
    method OnForwardFetched {target oid ts att header origBody url args} {
        if {[catch {$client file plain_copy -url $url} plain] || ![file isfile $plain]} {
            set why [if {[info exists plain] && $plain ne ""} {string cat $plain} else {string cat "file is not on disk"}]
            $self OnForwardCopyFailed $target $oid $ts $why
            return
        }
        set name [file tail [dict getdef $att name ""]]
        if {$name eq "" || $name in {. ..}} { set name [file tail $plain] }
        set dir [file join [file dirname $plain] forward-$oid]
        set copy [file join $dir $name]
        if {[catch {
            file mkdir $dir
            file copy -force -- $plain $copy
        } err]} {
            catch {file delete -force -- $dir}
            $self OnForwardCopyFailed $target $oid $ts $err
            return
        }
        $client file upload -id $ts -path $copy -encrypt [$self UploadEncrypt "" $target] \
            -hide [$self UploadHideNow $target] \
            -peer [$self UploadPeer $target ""] \
            -command [mymethod OnForwardCopyUploaded $dir $target $oid $ts $att $header $origBody] \
            -onerror [mymethod OnForwardUploadError $target $oid $ts $dir]
    }

    method OnForwardCopyUploaded {dir target oid ts att header origBody url} {
        catch {file delete -force -- $dir}
        $self OnForwardUploaded $target $oid $ts $att $header $origBody $url
    }

    # The share could not be had in the clear (the download failed, the
    # file module has no copy): the row fails rather than stay `uploading`.
    method OnForwardCopyFailed {target oid ts err} {
        jlog warn "forward to $target: no plaintext copy of the share: $err"
        $self FailUpload $target $oid $ts "no plain copy of the file to send: $err"
    }

    method OnForwardUploadError {target oid ts dir err} {
        if {$dir ne ""} { catch {file delete -force -- $dir} }
        $self FailUpload $target $oid $ts $err
    }

    # The second half of a forward whose media had to go up again (see
    # forward): the fresh cleartext url takes the aesgcm:// one's place in the
    # share, and the stanza is the one the forward would have sent at once had
    # the url been reusable. Mirrors OnUploaded's plaintext branch.
    method OnForwardUploaded {target oid ts att header origBody url} {
        if {$url eq ""} {
            $self FailUpload $target $oid $ts
            return
        }
        set share [dict replace $att url $url]
        lassign [$self DeriveAddressing $target] msgType toJid
        lassign [$self ForwardWire $header $origBody $share ""] wireBody extra
        set stanza [$self BuildMessageStanza wire $target $wireBody $oid \
            $msgType $toJid "" "" "" 0 "" $url $share $extra]
        # The row keeps the forward's own words, as a forward whose url is
        # reused stores them; the url alone stands in only when it has none.
        $messagestore markUploaded $target $oid \
            [if {$origBody ne ""} {string cat $origBody} else {string cat $url}] \
            [::tacky::core::xml::write [$self BuildMessageStanza readable $target \
                $wireBody $oid $msgType $toJid "" "" "" 0 "" $url $share $extra]] \
            [ShareAttachments $att $url] ""
        # The row again, now with the fresh url on its share: the view drew
        # it from <New> with none, and opens a picture by its url, which a
        # status alone does not carry.
        $self EmitMessagePatch $target $ts
        $client emit message <Status> -jid $target \
            -timestamp $ts -server_status pending
        # Behind an earlier send still held, it stays held (pending now,
        # rebuilt by RetrySend from the row) and goes after it.
        if {[$self HeldBefore $target $ts $oid]} {
            $self Hold $target $oid $ts
            $self FlushHeld $target
            return
        }
        $self MarkWired $oid
        $self WriteOrFail $target $oid $stanza
        $self FlushHeld $target
    }

    # What a forward puts on the wire beyond what BuildMessageStanza adds for
    # any send: the body and the content nodes, as {body nodes}. The body is
    # the share's url when there is one -- as send_file sends it, so a reader
    # of none of SIMS, XEP-0447 or XEP-0297 still gets a link -- and otherwise
    # the "Forwarded from" line followed by the original's words, the line
    # alone marked as stand-in (XEP-0428 with a range).
    # RetrySend rebuilds both from the stored row, which is why they are read
    # off the header rather than the original row.
    #
    # A share that was uploaded in the clear, going into an OMEMO chat, is
    # described here as well: its url carries no key, so EncryptedShareNodes
    # has nothing to put inside the envelope for it, and BuildMessageStanza
    # puts no OOB and no SIMS beside a ciphertext. It is still the message's
    # content, so it goes inside with the wrapper as XEP-0447 with the url as
    # its source, and the reader gets the name, the size and the thumbnail
    # the way it would from a share sent in the clear.
    method ForwardWire {header origBody share encMode} {
        set fbEnd 0
        if {[dict size $share] > 0} {
            set body [dict get $share url]
        } else {
            # Dino's form (anotherim-desktop d571538): a stand-in line, a
            # blank line, then the original's words, with XEP-0428 naming
            # only the stand-in line. A reader of XEP-0297 drops the line and
            # draws its own header over the words; one without it reads the
            # whole. A whole-body fallback here left such a Dino reader with
            # nothing to show, since it takes the words from the outer body.
            set who [dict get $header name]
            if {$who eq ""} { set who [dict get $header from] }
            set prefix "\u21aa Forwarded from $who\n\n"
            set body $prefix$origBody
            set fbEnd [string length $prefix]
        }
        set nodes [$self ForwardNodes $header $origBody $share $fbEnd]
        if {$encMode eq "omemo" && [dict size $share] > 0 \
                && ![is_media_key_url [dict get $share url]]} {
            set described [list [$self SfsNode $share]]
            lassign [$self ThumbParts $share] cid tMime tData
            if {$cid ne ""} {
                lappend described [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
            }
            set nodes [list {*}$described {*}$nodes]
        }
        return [list $body $nodes]
    }

    # The XEP-0297 wrapper: the original as a <message/> under <forwarded/>,
    # a <delay/> with the time it was written, and the XEP-0428 marker saying
    # what of the body beside it stands in for the wrapper: its first
    # $fbEnd characters, or all of it when $fbEnd is 0 (a share's url). The
    # inner message is in jabber:client, said on it (XEP-0297 §3.2): with
    # no xmlns of its own it would be in urn:xmpp:forward:0, which a reader
    # that goes by namespace takes for no message at all. It carries
    # the original text -- or, for a share with no caption, its url -- and
    # its author as `from`; a room participant's `room/nick`, so the reader
    # sees who spoke rather than which room. The share itself sits on the
    # outer message, where ExtractAttachments reads it on the way back in.
    method ForwardNodes {header origBody share {fbEnd 0}} {
        set from [dict get $header from]
        set stamp [clock format [dict get $header date] \
            -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set innerBody $origBody
        if {$innerBody eq "" && [dict size $share] > 0} {
            set innerBody [dict get $share url]
        }
        set innerType [expr {[string match */* $from] ? "groupchat" : "chat"}]
        set innerAttrs [list -type $innerType]
        if {$from ne ""} { set innerAttrs [list -from $from {*}$innerAttrs] }
        if {[dict getdef $header orig_id ""] ne ""} { lappend innerAttrs -id [dict get $header orig_id] }
        set origSid [dict getdef $header orig_sid ""]
        set origBy [dict getdef $header orig_by ""]
        set nameOnly [if {$from eq ""} {string cat [dict getdef $header name ""]} else {string cat ""}]
        return [list \
            [j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp $stamp
                j message -ns jabber:client {*}$innerAttrs {
                    if {$innerBody ne ""} { j body -body $innerBody }
                    if {$origSid ne ""} { j stanza-id -ns urn:xmpp:sid:0 -by $origBy -id $origSid }
                    if {$nameOnly ne ""} { j nick -ns http://jabber.org/protocol/nick -body $nameOnly }
                }
            }] \
            [expr {$fbEnd > 0
                ? [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0 {
                      j body -start 0 -end $fbEnd
                  }]
                : [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0]}]]
    }

    # The header of a forward received (ParseMessage), the same dict forward
    # stores for one sent: {name from date peer id}. `date` is the
    # <forwarded/>'s XEP-0203 stamp in seconds, read as every stamp is
    # (ParseTimestamp: fractional seconds and an offset are XEP-0082 too),
    # 0 when there is none. The author is the inner message's `from`: a room
    # participant's room/nick for a groupchat original, whose `name` is the
    # nick, else the bare JID, named only by the forwarder's own <nick/>:
    # never by our roster's name for it, which would dress the forwarder's
    # unverified claim (XEP-0297 §6) as our contact's word. `peer` is the
    # chat the original went to, when the inner message says (its `to`),
    # and `id` stays "": a forward names no message of ours. All of it is
    # the forwarder's word, and a view shows it as such.
    method ForwardHeader {fwd inner} {
        set us [ParseTimestamp [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]]
        set date [expr {$us eq "" ? 0 : $us / 1000000}]
        set innerFrom [xsearch $inner -get @from]
        set name ""
        # An author known by a name alone (a gateway network's
        # hidden author, a channel's signature) is a XEP-0172 <nick/> on an inner
        # message with no from; a nick beside a from names it too.
        set nick [string range [string trim [xsearch $inner nick -ns http://jabber.org/protocol/nick -get body]] 0 255]
        if {$innerFrom eq "" || ![jid valid $innerFrom]} {
            set from ""
            set name $nick
        } elseif {[xsearch $inner -get @type] eq "groupchat" && [jid resource $innerFrom] ne ""} {
            set from $innerFrom
            set name [jid resource $innerFrom]
        } else {
            set from [jid bare $innerFrom]
        }
        if {$name eq "" && $nick ne ""} { set name $nick }
        set peer [xsearch $inner -get @to]
        set peer [if {$peer ne "" && [jid valid $peer]} {jid bare $peer}]
        # The original's id as the forwarder gave it (the inner message's),
        # its word, for a gateway that forwards natively.
        set origId [string range [xsearch $inner -get @id] 0 255]
        dict create name $name from $from date $date peer $peer id "" orig_id $origId
    }

    # The header a forward of $row goes out with when $row is itself a
    # forward: the one it came with, so the original's author, its date, the
    # chat it went to and its ids travel on, as they do between Telegram
    # chats, and one <forwarded/> carries them -- a reader shows one level.
    # Its `src_chat` and `src_ts` are where the original is here when the
    # earlier forward was ours, else the forward's row itself. A row with no
    # header keeps $header, the one naming the row's own sender.
    method ForwardOfForward {row header} {
        set fw [dict getdef $row forward ""]
        if {$fw eq "" || [catch {dict size $fw}]} { return $header }
        set from [dict getdef $fw from ""]
        set name [dict getdef $fw name ""]
        if {$from eq "" && $name eq ""} { return $header }
        if {$name eq "" && $from ne "" && ![string match */* $from]} {
            catch {set name [$client roster nameOf $from]}
        }
        set date [dict getdef $fw date 0]
        if {![string is entier -strict $date] || $date <= 0} { set date [dict get $header date] }
        set srcChat [dict getdef $fw src_chat ""]
        set srcTs [dict getdef $fw src_ts 0]
        if {$srcChat eq ""} {
            set srcChat [dict get $header src_chat]
            set srcTs [dict get $header src_ts]
        }
        dict create name $name from $from date $date \
            peer [dict getdef $fw peer ""] id "" \
            orig_id [dict getdef $fw orig_id ""] orig_sid [dict getdef $fw orig_sid ""] \
            orig_by [dict getdef $fw orig_by ""] \
            src_chat $srcChat src_ts $srcTs
    }

    # The name a forward header shows for the original's author: a room
    # participant's nick, a contact's roster name, "" when neither is known
    # (a view then shows the address). Our own 1:1 rows have no roster entry
    # and stay "", which is the address a peer knows us by anyway.
    method ForwardName {chatJid fromJid} {
        if {[IsMucChatJid $chatJid]} { return [jid resource $fromJid] }
        return [$client roster nameOf [jid bare $fromJid]]
    }

    tackymethod retract {args} {
        set args [$self RowArgs $args]
        array set opts $args
        set chatJid $opts(-chat)
        set private [$self PrivateChat $chatJid]
        if {$private ne ""} { return [$client $private Retract {*}$args] }
        # A Matrix chat's message is redacted through its gateway, and the
        # row here retracted with its history kept (matrix.tcl).
        if {[$self MatrixChat $chatJid]} { return [$client matrix Retract {*}$args] }
        # In a room the retraction names our message by the stanza-id the
        # room gave it, as a reaction or a reply does (XEP-0424 for a
        # groupchat; the origin-id until the room's echo brings one, which
        # ReferenceId does not fall back to), and the room's other members
        # check it against our occupant-id. A PM (room/nick) is retracted as
        # a 1:1 message is, by its origin-id.
        #
        # Nothing to send is an error, never a quiet nothing (anotherim-js
        # #99: a delete that sent nothing and said nothing): no message
        # there, another's (moderation's in a room), or one with no id to
        # name it by.
        set row [$self MessageRowAt $chatJid $opts(-timestamp)]
        if {$row eq ""} {
            return -code error -errorcode {TACKY_MESSAGE RETRACT NO_MESSAGE} \
                "No such message to retract"
        }
        if {[dict get $row own_id] eq ""} {
            return -code error -errorcode {TACKY_MESSAGE RETRACT NOT_OURS} \
                [expr {[IsRoomChatJid $chatJid]
                    ? "Not our message: another's is deleted by moderation"
                    : "Not our message: only its author retracts it"}]
        }
        if {[IsRoomChatJid $chatJid]} {
            set targetId [$self ReferenceId $chatJid $opts(-timestamp)]
            if {$targetId eq ""} {
                set targetId [$self CorrectionAnchorId $chatJid $opts(-timestamp)]
            }
        } else {
            set targetId [$self CorrectionAnchorId $chatJid $opts(-timestamp)]
        }
        if {$targetId eq ""} {
            return -code error -errorcode {TACKY_MESSAGE RETRACT NO_ID} \
                "The message has no id to retract it by"
        }
        $self SendRetraction $chatJid $targetId
        # An album or a captioned file of ours (XEP-0367): its caption's
        # message and each of its source
        # messages are retracted too, so a client that showed them as a
        # text and N url messages drops them as well -- N+2 retractions.
        set row [$self MessageRowAt $chatJid $opts(-timestamp)]
        if {$row ne "" && [dict get $row own_id] ne ""} {
            foreach cap [$messagestore captionsOf $chatJid $opts(-timestamp)] {
                if {[dict get $cap retracted] || [dict get $cap own_id] eq ""} continue
                if {[IsRoomChatJid $chatJid] && [dict get $cap server_id] ne ""} {
                    set capId [dict get $cap server_id]
                } else {
                    set capId [dict get $cap origin_id]
                    if {$capId eq ""} { set capId [dict get $cap own_id] }
                }
                $self SendRetraction $chatJid $capId
            }
            foreach src [dict getdef [dict get $row attach] src_ids {}] {
                $self SendRetraction $chatJid $src
            }
        }
        set targetTs [$self Retract $chatJid $opts(-timestamp)]
        if {$targetTs ne ""} { $self EmitRetracted $chatJid $targetTs }
    }

    # A XEP-0424 retraction of our message $targetId, with its XEP-0428
    # fallback body and the <store/> hint.
    #
    # In a chat on OMEMO 2 the retraction is content (XEP-0420 section 9):
    # the <retract/>, its fallback body and <fallback/> ride inside a :2
    # envelope with no body beside it, where our reader takes them as it
    # takes a clear one. Beside the ciphertext stand the server's
    # elements and a bare <retract/>, the server's copy: ejabberd's archive
    # deletes the original it names (mod_mam, by origin-id, in both
    # archives), which an encrypted one would leave there; a reader of the
    # envelope takes nothing from beside it (omemo.tcl outsideOk). The
    # server learns which message went, as it does by the deletion anyway.
    # Where a device of the peer side is on 0.3 alone (no envelope to read;
    # encrypt_bodiless gives nothing) it goes as a correction does there
    # (issue 75): the fallback body sealed by encrypt_message, under 0.3
    # (and :2 beside it, holding the <retract/> and <fallback/> too, for a
    # double envelope), with the <retract/> and its <fallback/> beside the
    # ciphertext, the one place a 0.3 reader looks for them, and XEP-0384's
    # fallback body in the clear (`legacy`). Conversations and its forks
    # (Monocles) check a retraction as they check a correction, the same
    # sender and the same encryption as the message it names, and kept the
    # line when it came in the clear, as it did before; one that cannot be
    # sealed so still goes in the clear. A device of our own
    # account on 0.3 alone does not count: it is left out of the envelope
    # and applies the bare <retract/> beside it, which reaches it by
    # carbon -- with retract_hint on only, since at "0" no such copy goes,
    # and such a chat has the 0.3 form above then. While the keys
    # are not there yet it is held, as a message is, and sent once they
    # come (FlushHeldRetractions, on the omemo events a parked send waits
    # for); one that still cannot be sealed after RetractionHoldMs, or that
    # can never be (TERMINAL), goes as the bare <retract/> alone: the
    # server's archive still drops the original and a XEP-0424 reader
    # still applies it, and no fallback text stands in the clear. Held in
    # memory: a restart forgets it,
    # the row here already reads as retracted.
    method SendRetraction {chatJid targetId} {
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        if {[$self OutgoingEncMode $chatJid $msgType] ne "omemo"} {
            $self WriteRetraction $chatJid $targetId clear
            return
        }
        $self TrySealRetraction $chatJid $targetId \
            [expr {[tacky::clock milliseconds] + $RetractionHoldMs}]
    }

    # One go at sealing a retraction: written sealed, in the clear for a
    # 0.3 device, bare on TERMINAL or past $deadline, else held.
    method TrySealRetraction {chatJid targetId deadline} {
        if {[catch {$client omemo encrypt_bodiless $chatJid \
                [RetractionContent $targetId] [$self RetractHint]} enc opts]} {
            set code [lindex [dict getdef $opts -errorcode {}] 0]
            if {$code eq "TACKY_OMEMO_NOT_READY" && [tacky::clock milliseconds] < $deadline} {
                jlog debug "message: retraction of $targetId in $chatJid held for keys: $enc"
                lappend HeldRetractions [list $chatJid $targetId $deadline]
                $self ArmRetractionTimer
                return
            }
            jlog debug "message: retraction of $targetId in $chatJid not sealed ($enc): the bare <retract/> alone"
            $self WriteRetraction $chatJid $targetId bare
            return
        }
        if {$enc eq ""} {
            set content [lmap n [RetractionContent $targetId] {
                if {[dict get $n tag] eq "body"} continue
                set n
            }]
            if {[catch {$client omemo encrypt_message $chatJid \
                    "This message was retracted." $content} encs]} {
                jlog debug "message: retraction of $targetId in $chatJid not sealed for 0.3 ($encs): in the clear"
                $self WriteRetraction $chatJid $targetId clear
            } else {
                $self WriteRetraction $chatJid $targetId legacy $encs
            }
        } else {
            $self WriteRetraction $chatJid $targetId sealed $enc
        }
    }

    # The content of a retraction: the <retract/>, its fallback body and
    # the <fallback/> marking it.
    proc RetractionContent {targetId} {
        list [j retract -ns urn:xmpp:message-retract:1 -id $targetId] \
            [j body -ns jabber:client -body "This message was retracted."] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]
    }

    # Write a retraction of $targetId: `clear` (all of it in the clear),
    # `sealed` ($enc, the :2 element, with the bare copy beside it),
    # `legacy` ($enc, encrypt_message's elements, the fallback body sealed
    # under 0.3, with the <retract/> and its <fallback/> beside them for a
    # 0.3 reader whatever retract_hint says, and XEP-0384's fallback body)
    # or `bare` (the <retract/> alone, nothing of the fallback).
    #
    # The account setting `retract_hint` (since 1.2.4; unset or anything
    # but "0" is on) says whether the bare <retract/> stands beside a
    # sealed retraction for the server's archive. At "0" nothing of the
    # retraction is outside the envelope, and the archive keeps the
    # original's ciphertext; a retraction that cannot be sealed is then not
    # sent at all (logged), rather than going as the bare copy.
    method WriteRetraction {chatJid targetId form {enc ""}} {
        set hint [$self RetractHint]
        if {$form eq "bare" && !$hint} {
            jlog inform "message: retraction of $targetId in $chatJid not sent: it could not be sealed, and retract_hint is off"
            return
        }
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        set rid [new_wire_id]
        set emeProfile v2
        if {$form eq "legacy" && "v2" ni [lmap n $enc {::xmpp::client::omemo::profileOf $n}]} {
            set emeProfile legacy
        }
        $client write [j message -to $toJid -type $msgType -id $rid {
            j origin-id -ns urn:xmpp:sid:0 -id $rid
            if {$form eq "sealed"} { j #as-is $enc }
            if {$form eq "legacy"} { foreach n $enc { j #as-is $n } }
            if {$form ne "sealed" || $hint} {
                j retract -ns urn:xmpp:message-retract:1 -id $targetId
            }
            if {$form eq "clear"} {
                j body -body "This message was retracted."
            } elseif {$form eq "legacy"} {
                j body -body $::xmpp::client::omemo::FALLBACK_BODY
            }
            if {$form in {clear legacy}} {
                j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
            }
            if {$form in {sealed legacy}} {
                j encryption -ns urn:xmpp:eme:0 \
                    -namespace [::xmpp::client::omemo::ns $emeProfile]
            }
            j store -ns urn:xmpp:hints
        }]
    }

    # The account setting retract_hint (WriteRetraction): 1 unless "0".
    method RetractHint {} {
        if {[catch {$client setting get -key retract_hint} v]} { return 1 }
        return [expr {$v ne "0"}]
    }

    # How a bodyless peer signal ($content: receipts,
    # chat markers, reactions) to $chatJid goes: {sealed ENC} (ENC the :2
    # element), {clear}, or {wait disco|keys} while that cannot be
    # told yet. Sealed only in a 1:1 chat on OMEMO 2 (encrypt_bodiless: no
    # device on 0.3 alone, keys ready) and only when our server and the
    # peer's both name SEALED_SIGNALS_FEATURE in their disco#info: a push
    # service that does not counts any OMEMO payload as a message
    # (a push and an unread count per receipt), and the feature is its
    # word that it does not. A
    # room, a room's private message, a server not naming it, a device on
    # 0.3 alone, a seal that can never be: the clear form. In a chat known
    # to be on OMEMO 2 (a device of the peer's on record with an OMEMO 2
    # key, omemo onV2) a domain not answered yet on this stream (asked now)
    # waits for its answer, and keys not ready (the peer's device lists
    # fetched again after every sign-in) wait for them: the first receipt
    # after a sign-in would go in the clear. Any other chat goes on clear
    # while either is so.
    method SealedSignal {chatJid content} {
        if {[IsMucChatJid $chatJid]} { return clear }
        if {[$self OutgoingEncMode $chatJid chat] ne "omemo"} { return clear }
        set ours [$self SealedSignalsState [jid domain [$client cget -jid]]]
        set theirs [$self SealedSignalsState [jid domain $chatJid]]
        if {$ours eq "0" || $theirs eq "0"} { return clear }
        if {[catch {$client omemo onV2 [jid bare $chatJid]} v2]} { set v2 0 }
        if {$ours eq "" || $theirs eq ""} { return [expr {$v2 ? {wait disco} : "clear"}] }
        if {[catch {$client omemo encrypt_bodiless [jid bare $chatJid] $content} enc opts]} {
            if {$v2 && [lindex [dict getdef $opts -errorcode {}] 0] eq "TACKY_OMEMO_NOT_READY"} {
                return {wait keys}
            }
            jlog debug "message: a signal to $chatJid in the clear: $enc"
            return clear
        }
        if {$enc eq ""} { return clear }
        return [list sealed $enc]
    }

    # A signal to $chatJid written by `$self {*}$write ENC` (ENC the :2
    # element, "" for the clear form) as SealedSignal says, or held until it
    # can say (FlushHeldSignals, on the omemo events a parked send waits
    # for and a server's answer). One still waiting at $deadline
    # (SignalHoldMs on) goes in the clear when the servers never answered,
    # and is dropped when the keys never came: the chat is on OMEMO 2 and
    # both servers take sealed signals, so the clear form would tell the
    # server what the envelope hides. A receipt or a marker lost so is a
    # tick the peer misses, a reaction the user can send again. Held in
    # memory, at most MaxHeldSignals (the oldest goes as its deadline
    # would have it).
    method SendSignal {chatJid content write {deadline ""}} {
        if {$deadline eq ""} { set deadline [expr {[tacky::clock milliseconds] + $SignalHoldMs}] }
        set v [$self SealedSignal $chatJid $content]
        switch -- [lindex $v 0] {
            sealed { $self {*}$write [lindex $v 1]; return }
            clear  { $self {*}$write ""; return }
        }
        set why [lindex $v 1]
        if {[tacky::clock milliseconds] >= $deadline} {
            $self GiveUpSignal $chatJid $write $why
            return
        }
        lappend HeldSignals [list $chatJid $content $write $deadline $why]
        if {[llength $HeldSignals] > $MaxHeldSignals} {
            lassign [lindex $HeldSignals 0] c - w - y
            set HeldSignals [lreplace $HeldSignals[set HeldSignals {}] 0 0]
            $self GiveUpSignal $c $w $y
        }
        jlog debug "message: a signal to $chatJid held for the [expr {$why eq "keys" ? "keys" : "servers' answers"}]"
        # A flush arms the timer once when it is through (FlushHeldSignals).
        if {!$SignalFlushing} { $self ArmSignalTimer }
    }

    method GiveUpSignal {chatJid write why} {
        if {$why eq "disco"} {
            jlog debug "message: a signal to $chatJid in the clear: the servers did not say whether they take sealed ones"
            $self {*}$write ""
            return
        }
        # A warning, so a host at its default level sees why the peer got no
        # tick: no event says it, the hold is the library's.
        set what [expr {[lindex $write 0] eq "WriteReactions" ? "reaction" : "receipt or marker"}]
        jlog warn "message: a $what to $chatJid not sent: the chat's OMEMO keys did not come within ${SignalHoldMs}ms, and it is never sent in the clear"
    }

    # Try the held signals again: each written, still held, or given up on
    # as SendSignal says. With $only (a bare JID, normalised) only the
    # signals to that JID's chat: an omemo event about one peer's keys or
    # one chat's switch says nothing new of another's, and trying them all
    # was an encrypt_bodiless per held signal per event. The rest keep
    # their places, and a signal held again keeps its own, so the oldest
    # still goes first at the bound (MaxHeldSignals) and a chat's signals
    # leave in their order.
    method FlushHeldSignals {{only ""}} {
        set held $HeldSignals
        set HeldSignals {}
        incr SignalFlushing
        try {
            foreach h $held {
                lassign $h chatJid content write deadline
                if {$only ne "" && [SignalPeer $chatJid] ne $only} {
                    lappend HeldSignals $h
                    continue
                }
                $self SendSignal $chatJid $content $write $deadline
            }
        } finally {
            incr SignalFlushing -1
            # In the finally: a send that throws mid-flush leaves the
            # signals kept above held, and they need the timer as much.
            $self ArmSignalTimer
        }
    }

    # The held signals of the chat of $jid (omemo's -jid, any form) tried
    # again; every one when $jid is our own account (our own devices' keys
    # go into every envelope) or not a JID.
    method FlushSignalsOf {jid} {
        if {![llength $HeldSignals]} return
        set peer [SignalPeer $jid]
        if {$peer eq "" || $peer eq [SignalPeer [$client cget -jid]]} {
            $self FlushHeldSignals
        } else {
            $self FlushHeldSignals $peer
        }
    }

    # The hold's timer: due at the earliest deadline, while any is held.
    method ArmSignalTimer {} {
        if {$SignalTimer ne ""} { tacky::clock after cancel $SignalTimer }
        set SignalTimer ""
        if {![llength $HeldSignals]} return
        set due [tcl::mathfunc::min {*}[lmap h $HeldSignals { lindex $h 3 }]]
        set wait [expr {max(0, $due - [tacky::clock milliseconds])}]
        set SignalTimer [tacky::clock after $wait [mymethod SignalTimerFired]]
    }
    method SignalTimerFired {} {
        set SignalTimer ""
        $self FlushHeldSignals
    }

    # Whether $domain named SEALED_SIGNALS_FEATURE on this stream; asks it
    # (disco ask, shared with the other modules) the first time.
    method SealedSignalsAt {domain} {
        expr {[$self SealedSignalsState $domain] eq "1"}
    }

    # The same, "" while it is asked.
    method SealedSignalsState {domain} {
        set domain [jid norm $domain]
        if {$domain eq ""} { return 0 }
        if {![dict exists $SealedSignalsSeen $domain]} {
            while {[dict size $SealedSignalsSeen] >= $MaxSealedSignalsSeen} {
                DropOldestKey SealedSignalsSeen
            }
            dict set SealedSignalsSeen $domain ""
            if {[catch {$client disco ask $domain \
                    -command [mymethod OnSealedSignalsInfo $domain]} err]} {
                jlog debug "message: disco#info of $domain for sealed signals not asked: $err"
                dict unset SealedSignalsSeen $domain
                return 0
            }
        }
        return [dict getdef $SealedSignalsSeen $domain ""]
    }
    method OnSealedSignalsInfo {domain stanza} {
        set ok 0
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach f [xsearch $stanza query feature] {
                if {[xsearch $f -get @var] eq $SEALED_SIGNALS_FEATURE} { set ok 1 }
            }
        }
        dict set SealedSignalsSeen $domain $ok
        if {[llength $HeldSignals]} { $self FlushHeldSignals }
    }

    # Try the held retractions again (omemo's <SessionReady>,
    # <DevicelistResolved>, <SelfReady>, and the hold's timer): each is
    # sealed, still held, or given up on as TrySealRetraction says. One
    # whose chat had OMEMO switched off since goes in the clear.
    method FlushHeldRetractions {args} {
        set held $HeldRetractions
        set HeldRetractions {}
        foreach h $held {
            lassign $h chatJid targetId deadline
            lassign [$self DeriveAddressing $chatJid] msgType
            if {[$self OutgoingEncMode $chatJid $msgType] ne "omemo"} {
                $self WriteRetraction $chatJid $targetId clear
                continue
            }
            $self TrySealRetraction $chatJid $targetId $deadline
        }
        $self ArmRetractionTimer
    }

    # The hold's timer: due at the earliest deadline, while any is held.
    method ArmRetractionTimer {} {
        if {$RetractionTimer ne ""} { tacky::clock after cancel $RetractionTimer }
        set RetractionTimer ""
        if {![llength $HeldRetractions]} return
        set due [tcl::mathfunc::min {*}[lmap h $HeldRetractions { lindex $h 2 }]]
        set wait [expr {max(0, $due - [tacky::clock milliseconds])}]
        set RetractionTimer [tacky::clock after $wait [mymethod RetractionTimerFired]]
    }
    method RetractionTimerFired {} {
        set RetractionTimer ""
        $self FlushHeldRetractions
    }

    # Retract the row at $targetTs (messagestore applyRetractAt): it reads
    # as retracted. With `preserve_history` on (the default) what it said --
    # its text and its files -- is kept as its revisions, and the files we
    # hold of it stay: the downloaded copy, its key and thumbnail are what
    # `message revisions` still shows. Off, nothing is kept and what of its
    # files we hold goes (file uncache): the downloaded copy, its OMEMO key
    # row, its thumbnail and hash records, so a retracted picture is not
    # still on disk and readable with its key. Only hash-derived paths under
    # our own roots go; a file of ours we sent from stays where it is.
    # A room's moderation (XEP-0425) passes who moderated it and why, kept
    # on the tombstone, never on an attached caption's row.
    # Answers the row's timestamp, or "" when nothing was stored under it.
    method Retract {chatJid targetTs {ts ""} {moderatedBy ""} {reason ""}} {
        # A media row's attached caption goes with it (XEP-0367): retracted
        # here, its own row, whoever retracted the album.
        foreach cap [$messagestore captionsOf $chatJid $targetTs] {
            if {![dict get $cap retracted]} {
                $messagestore applyRetractAt $chatJid [dict get $cap timestamp] $ts
            }
        }
        if {[$messagestore preserving]} {
            return [$messagestore applyRetractAt $chatJid $targetTs $ts $moderatedBy $reason]
        }
        set row [$messagestore rowAt $chatJid $targetTs]
        set targetTs [$messagestore applyRetractAt $chatJid $targetTs $ts $moderatedBy $reason]
        if {$targetTs eq "" || $row eq ""} { return $targetTs }
        set urls {}
        foreach att [dict getdef $row attachments {}] {
            set url [dict getdef $att url ""]
            if {$url ne ""} { lappend urls $url }
        }
        $self UncacheUrls [lsort -unique $urls]
        return $targetTs
    }

    # Drop the downloaded copies of $urls (file uncache), each on its own.
    # A downloaded file is the installation's, one per url: one another
    # account still holds (its key row for it, a live row of its own) is
    # left.
    method UncacheUrls {urls} {
        foreach url $urls {
            if {![catch {$client file HeldElsewhere $url} held] && $held} {
                jlog debug "message: [log_url $url] is another account's too, kept"
                continue
            }
            if {[catch {$client file uncache -url $url} err]} {
                jlog warn "message: a retracted row's file was not dropped: $err"
            }
        }
    }

    # `preserve_history` turned off (client.tcl SettingChanged), or found
    # off as this client starts (the constructor's sweep): every revision
    # and archived row of the account goes, with the files only they still
    # named (messagestore purgeKept). Answers the count of files dropped.
    method PurgeKept {} {
        set urls [$messagestore purgeKept]
        $self UncacheUrls $urls
        llength $urls
    }

    # The constructor's sweep, once every module (file among them) is in.
    method SweepKept {} {
        set SweepTimer ""
        if {![$messagestore preserving]} { $self PurgeKept }
    }

    # moderate -chat $chatJid -id $id ?-reason $text?
    #          ?-command $cb? ?-onerror $cb?
    # XEP-0425 moderated retraction: a moderator asks the room (IQ set) to
    # retract a message. We do NOT tombstone here - the room's broadcast
    # drives it through the receive path, so a rejected request leaves the
    # message intact. Role is enforced by the service (and gated in the GUI).
    # Not a tackymethod: the caller is answered once, by the room's IQ
    # result (-command "") or its error (-onerror); a refusal before the
    # request is sent is thrown, and tacky_call answers it as the error.
    method moderate {args} {
        set args [$self RowArgs $args]
        array set opts {-reason "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client message moderate $opts(-command) $opts(-onerror)]
        set chatJid $opts(-chat)
        if {[$self MessageRowAt $chatJid $opts(-timestamp)] eq ""} {
            error "That message is not in this chat"
        }
        # The room moderates by its own stanza-id, which our send has only
        # once the room's echo brings it.
        set targetId [$self ReferenceId $chatJid $opts(-timestamp)]
        if {$targetId eq ""} { error "That message has not reached the room yet" }
        regsub {\?join$} $chatJid {} roomJid
        set roomJid [jid bare $roomJid]
        set reason $opts(-reason)
        # The room says what it does (muc.tcl's disco#info on join): the
        # current protocol, the legacy :0 one, or neither. Until it has
        # said, the current one is asked and the room answers for itself.
        if {[$client muc MayHave $roomJid urn:xmpp:message-moderate:1]} {
            set payload [j moderate -ns urn:xmpp:message-moderate:1 -id $targetId {
                j retract -ns urn:xmpp:message-retract:1
                if {$reason ne ""} { j reason -body $reason }
            }]
        } elseif {[$client muc MayHave $roomJid urn:xmpp:message-moderate:0]} {
            set payload [j apply-to -ns urn:xmpp:fasten:0 -id $targetId {
                j moderate -ns urn:xmpp:message-moderate:0 {
                    j retract -ns urn:xmpp:message-retract:0
                    if {$reason ne ""} { j reason -body $reason }
                }
            }]
        } else {
            error "The room does not support moderation"
        }
        $client iq request -type set -to $roomJid \
            -command [mymethod OnModerateResult $opts(-command) $opts(-onerror)] \
            -payload $payload
        return
    }

    # The room broadcasts the retraction and the receive path tombstones;
    # the result only answers the caller.
    method OnModerateResult {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            if {$command ne ""} { {*}$command "" }
            return
        }
        set condition [dict get [stanza_error $stanza] condition]
        jlog debug "moderate rejected: $condition"
        if {$onerror ne ""} {
            {*}$onerror [$self ModerateErrorText $condition]
        }
    }

    method ArchiveErrorText {condition} {
        switch -- $condition {
            remote-server-timeout   { return "The message archive did not respond" }
            service-unavailable     -
            feature-not-implemented { return "This server keeps no message archive" }
            forbidden               { return "You do not have access to that archive" }
            default                 { return "Couldn't reach the message archive" }
        }
    }

    method ModerateErrorText {condition} {
        switch -- $condition {
            forbidden      { return "You do not have permission to delete messages in this room" }
            not-allowed    { return "This room does not allow deleting messages" }
            not-acceptable { return "The room rejected that deletion" }
            item-not-found { return "That message is no longer in the room's archive" }
            default        { return "The message could not be deleted" }
        }
    }

    # Persist our full reaction set for a message (optimistic, is_own=1),
    # patch the local view, and put the set on the wire. In a MUC the room
    # reflects it back, re-applying idempotently to the same own-keyed row.
    method SetReactions {chatJid targetTs emojis} {
        set targetId [$self ReferenceId $chatJid $targetTs]
        if {$targetId eq ""} return
        set ownId [$self OwnReactionSenderId $chatJid]
        set ownLabel [$self OwnReactionLabel $chatJid]
        # An encrypted Matrix chat says each emoji added or taken back as a
        # Megolm event of its own (matrix.tcl React), after the set is ours
        # here.
        set matrix [$self MatrixRoutes $chatJid]
        set old [$messagestore ownReactions $chatJid $targetId $ownId]
        $messagestore applyReaction $chatJid $targetId $ownId $ownLabel 1 \
            $emojis [tacky::clock microseconds] local
        $self EmitReactionPatch $chatJid $targetTs
        if {$matrix} {
            $client matrix React $chatJid $targetTs $old $emojis
            return
        }
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        set rid [$self SendReactions $toJid $msgType $targetId $emojis]
        dict set ReactionSends $rid [dict create chat $chatJid target $targetId \
            target_ts $targetTs sender $ownId label $ownLabel old $old sent $emojis \
            at [tacky::clock microseconds]]
        if {[dict size $ReactionSends] > $ReactionSendsMax} {
            DropOldestKey ReactionSends
        }
    }

    # A bounce of our reaction send $id (XEP-0444 3.3: the receiver may
    # refuse it with an error naming the stanza, and the sender MUST revert
    # the reactions to their previous state): our set on the target goes
    # back to what it was
    # before the send, unless a newer reaction of ours has replaced it
    # since. 1 when $id was such a send (handled), else 0.
    method RevertReaction {chatJid id} {
        if {![dict exists $ReactionSends $id]} { return 0 }
        set r [dict get $ReactionSends $id]
        # Only the chat it went to answers for it: in a room an occupant
        # (room/nick) saw the id too and neither reverts nor spends it.
        if {[string tolower [dict get $r chat]] ne [string tolower $chatJid]} { return 0 }
        dict unset ReactionSends $id
        if {[dict get $r at] < [tacky::clock microseconds] - $BounceWindowUs} { return 1 }
        set target [dict get $r target]
        if {[$messagestore ownReactions $chatJid $target [dict get $r sender]] ne [dict get $r sent]} {
            return 1
        }
        jlog inform "reaction $id to $target in $chatJid refused: our reactions back to what they were"
        $messagestore applyReaction $chatJid $target [dict get $r sender] [dict get $r label] 1 \
            [dict get $r old] [tacky::clock microseconds] local
        $self EmitReactionPatch $chatJid [dict get $r target_ts]
        return 1
    }

    # Wire id an XEP-0308 correction / XEP-0424 retraction must reference:
    # the target's origin-id (its @id when no origin-id was stored), NEVER the
    # MUC stanza-id. Peers (Conversations, Dino) correlate a <replace>/<retract>
    # against the reflected origin-id/id, so a stanza-id here makes every edit
    # render as a fresh message on their side. Contrast ReferenceId, whose
    # MUC-uses-the-stanza-id rule is right for replies (0461), reactions (0444),
    # and moderation (0425). "" if the target is not stored, or is not ours:
    # only the author corrects or retracts a message (XEP-0308 §5, XEP-0424
    # §4), and applying either locally to a peer's row would rewrite what
    # they said on this device alone.
    method CorrectionAnchorId {chatJid targetTs} {
        set row [$self MessageRowAt $chatJid $targetTs]
        if {$row eq ""} { return "" }
        if {[dict get $row own_id] eq ""} { return "" }
        if {[dict get $row origin_id] ne ""} { return [dict get $row origin_id] }
        return [dict get $row own_id]
    }

    # The message a method names, by `-id` (Message.id, its own for its
    # life): the args with `-timestamp` the row's stamp and the id's option
    # gone, for the method's body and whatever it hands them on to (otr,
    # mtproto, matrix). $idOpt and $tsOpt are the pair's options where they
    # are not `-id` and `-timestamp` (a reply's target, a method whose `-id`
    # names something else); $chatOpt the chat's. An id no row of the chat
    # has is an error; with none, an error unless the message is optional
    # ($required 0). A caller's own `-timestamp`, the older way to name the
    # row, is refused, and so is a reply's `-reply_to_ts` (removed in 1.3.0):
    # a reply's target is its -reply_to_id, whose row's stamp the body then
    # reads as the internal -reply_ts.
    method RowArgs {argv {required 1} {idOpt -id} {tsOpt -timestamp} {chatOpt -chat}} {
        if {$tsOpt eq "-timestamp" && [dict exists $argv -timestamp]} {
            error "-timestamp was removed in 1.3.0: name the message by $idOpt"
        }
        if {[dict exists $argv -reply_to_ts]} {
            error "-reply_to_ts was removed in 1.3.0: name the message answered by -reply_to_id"
        }
        set id [dict getdef $argv $idOpt ""]
        set ts [dict getdef $argv $tsOpt ""]
        dict unset argv $idOpt
        if {$id eq ""} {
            if {$ts eq "" && $required} { error "no message named: $idOpt is required" }
            return $argv
        }
        set chat [dict getdef $argv $chatOpt ""]
        set at [$messagestore stampOf $chat $id]
        if {$at eq ""} { error "no message $id in $chat" }
        if {$ts ne "" && (![string is entier -strict $ts] || $ts != $at)} {
            error "$idOpt $id and $tsOpt $ts name two different messages"
        }
        dict set argv $tsOpt $at
        return $argv
    }

    # A send's args as a secret chat or the Matrix module takes them: the
    # reply's stamp (-reply_ts here) under their -reply_to_ts.
    proc ReplyTsOut {argv} {
        if {[dict exists $argv -reply_ts]} {
            dict set argv -reply_to_ts [dict get $argv -reply_ts]
            dict unset argv -reply_ts
        }
        return $argv
    }

    # The stored message (not a hole) at a stamp, or "".
    method MessageRowAt {chatJid ts} {
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row kind] ne "message"} { return "" }
        return $row
    }

    # Wire id that references a stored message: MUC stanza-id, else 1:1
    # origin/own (reply::pick_id). "" if unresolved, and in a room for our
    # own send before its echo, so a reaction to it is not sent (react,
    # SetReactions) and moderation fails. A reply (BuildReplyTarget) falls
    # back to the origin-id for a room's message that has no stanza-id once
    # it is filed, or in a room that vouches for none. Shared by reactions,
    # replies, and moderation; corrections/retractions use CorrectionAnchorId.
    method ReferenceId {chatJid targetTs} {
        set row [$self MessageRowAt $chatJid $targetTs]
        if {$row eq ""} { return "" }
        return [reply::pick_id [IsRoomChatJid $chatJid] \
            [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id]]
    }

    # Our stable reactor key for a chat: own occupant-id in a MUC (nick
    # fallback when the room has no XEP-0421), bare jid in 1:1. Must agree
    # with resolveSender's own sender_id so the optimistic local row and the
    # reflected echo land on the same key.
    method OwnReactionSenderId {chatJid} {
        if {[IsMucChatJid $chatJid]} {
            regsub {\?join$} $chatJid {} roomJid
            set roomJid [jid bare $roomJid]
            set myOcc [$self MyOccupantIdFor $roomJid]
            if {$myOcc ne ""} { return $myOcc }
            return [$self MyNickFor $roomJid]
        }
        return [jid bare [$client cget -jid]]
    }

    # Display label for our own reaction row: our nick in a MUC, bare jid in
    # 1:1. Separate from the sender key, which is the opaque occupant-id.
    method OwnReactionLabel {chatJid} {
        if {[IsMucChatJid $chatJid]} {
            regsub {\?join$} $chatJid {} roomJid
            return [$self MyNickFor [jid bare $roomJid]]
        }
        return [jid bare [$client cget -jid]]
    }

    # Our nick and our stable id in a groupchat: the XEP-0045 room we are
    # in by presence. "" when it does not know.
    method MyNickFor {roomJid} {
        return [$client muc my_nick -jid $roomJid]
    }

    # A MUX channel's is its room's, one for all its channels (the MUX
    # design §3.2): what the room's native join said, where the channel's
    # own self-presence has not said it yet and the channel vouches for ids.
    method MyOccupantIdFor {roomJid} {
        set mine [$client muc my_occupant_id -jid $roomJid]
        if {$mine eq "" && [$client has mux]
                && ![catch {$client muc TrustsOccupantId $roomJid} t] && $t
                && ![catch {$client mux OwnOccupantId $roomJid} o]} {
            set mine $o
        }
        return $mine
    }

    # The stanza's XEP-0421 occupant-id, or "" unless it comes from a room
    # that vouches for it (muc.tcl TrustsOccupantId): elsewhere it is the
    # sender's own word.
    method OccupantIdOf {msgNode} {
        set occ [stanza_occupant_id $msgNode]
        if {$occ eq ""} { return "" }
        set from [xsearch $msgNode -get @from]
        if {![jid valid $from]} { return "" }
        if {[catch {$client muc TrustsOccupantId [jid bare $from]} ok] || !$ok} {
            return ""
        }
        return $occ
    }

    # Send our current reaction set for $targetId. An empty set sends an
    # empty <reactions/> (retract all). <store/> asks the server to archive
    # it so the set reconstructs from MAM.
    # Sealed in a :2 envelope in a 1:1 chat where SealedSignal says so
    # (held while it cannot say yet, SendSignal), the origin-id, the
    # XEP-0380 marker and <store/> beside it.
    method SendReactions {toJid msgType targetId emojis} {
        set rid [new_wire_id]
        set node [j reactions -ns urn:xmpp:reactions:0 -id $targetId {
            foreach e $emojis { j reaction -body $e }
        }]
        set write [list WriteReactions $toJid $msgType $node $rid]
        if {$msgType eq "chat"} {
            $self SendSignal $toJid [list $node] $write
        } else {
            $self {*}$write ""
        }
        return $rid
    }

    # The reactions stanza SendReactions built, sealed in $enc or, "", clear.
    method WriteReactions {toJid msgType node rid enc} {
        $client write [j message -to $toJid -type $msgType -id $rid {
            j origin-id -ns urn:xmpp:sid:0 -id $rid
            if {$enc ne ""} {
                j #as-is $enc
                j encryption -ns urn:xmpp:eme:0 -namespace [::xmpp::client::omemo::ns v2]
            } else {
                j #as-is $node
            }
            j store -ns urn:xmpp:hints
        }]
        return $rid
    }

    # history -chat $chatJid ?-before $ts? ?-after $ts? ?-limit 50?
    #         ?-tag $tag? -command $cb
    # Always async — calls -command with result list.
    # -tag: if given, the callback can be cancelled via `cancel -tag $tag`.
    #
    # Local-first: tries the local store before the server. messagestore
    # get methods truncate at holes and signal `bounded=1` when a
    # hole forced truncation and the limit wasn't satisfied; the
    # MAM fill kicks in to fetch what's on the far side of the gap. A
    # chat's newest page while a catch-up covers the chat spans the holes
    # instead (`get newest`): the run fills them.

    # Shared local-store query: dispatches to get before/after/latest.
    # Returns dict {messages bounded} (forwarded from messagestore.get).
    # `scope` is the XEP-0201 scope as a list: {} for every row, {""} for
    # the chat's timeline, {$id} for one thread (THREADS.md §3).
    method GetLocal {chatJid before after limit {scope {}}} {
        set opt [expr {[llength $scope] ? [list -thread [lindex $scope 0]] : {}}]
        if {$before ne ""} {
            return [$messagestore get before $chatJid $before $limit {*}$opt]
        } elseif {$after ne ""} {
            return [$messagestore get after $chatJid $after $limit {*}$opt]
        } else {
            return [$messagestore get latest $chatJid $limit {*}$opt]
        }
    }

    # A chat's page asked with no chat: refused, {TACKY MESSAGE ARGS}.
    proc NeedChat {verb chatJid} {
        if {$chatJid eq ""} {
            return -code error -errorcode {TACKY MESSAGE ARGS} "message $verb: -chat is required"
        }
    }

    # The scope list GetLocal takes, from a caller's option dict: no -thread
    # means every row, which is what a host that knows nothing of threads
    # asked for and what it drew before.
    proc ThreadScope {opts} {
        if {[dict exists $opts -thread]} {list [dict get $opts -thread]}
    }

    # history -chat $jid ?-before $ts | -after $ts? ?-limit 50? ?-thread $t?
    #         ?-tag $tag? -command $cb ?-onerror $cb?
    # -thread "" pages the chat's timeline without its threads' messages,
    # -thread $id one thread; without it every row of the chat comes back
    # in one timeline, threads inline.
    method history {args} {
        set defaults [dict create -before "" -after "" -limit 50 \
            -command "" -onerror "" -tag ""]
        set opts [dict merge $defaults $args]

        set chatJid [dict get $opts -chat]
        set limit   [dict get $opts -limit]
        set callback [dict get $opts -command]
        set onerror [dict get $opts -onerror]
        set before [dict get $opts -before]
        set after [dict get $opts -after]
        set tag [dict get $opts -tag]
        set scope [ThreadScope $opts]

        # A page of no chat: the archive asked with no `with` answers the
        # account's whole archive, and every result of it was filed under
        # the empty chat JID -- rows, runs of unreadable ones and a hole no
        # chat shows, and that each catch-up bracketed again
        # (PlaceReconnectHoles). Refused, as `fetch` and a remote `search`
        # are.
        NeedChat history $chatJid

        if {$tag ne ""} { $self TagStart $tag callback onerror }

        # An OTR secret chat shows OTR's rows alone: any other a 0.8.1
        # store filed under its full JID leaves the page for the archive
        # table first (messagestore archiveForeign), never deleted.
        if {[$client privateChat $chatJid] eq "otr"
                && [$messagestore archiveForeign $chatJid]} {
            catch {$client chatlist EmitEntry $chatJid}
        }
        set local [$self GetLocal $chatJid $before $after $limit $scope]
        set localMessages [dict get $local messages]
        set bounded [dict get $local bounded]
        set hasCursor [expr {$before ne "" || $after ne ""}]
        # A private chat (an OTR secret chat under the peer's full JID, an
        # MTProto one) is off the record: no archive holds it, so its page is
        # what this device stored and nothing else. Asking the archive with
        # the full JID would bring that device's every ordinary (OMEMO)
        # message into the secret chat as rows it could not decrypt.
        if {[$client privateChat $chatJid] ne ""} {
            {*}$callback $localMessages
            return
        }
        # A chat opened while a catch-up covers it draws every stored row
        # at once, the holes the run placed among them notwithstanding:
        # the run's newest page (the peek) brackets each chat's rows on it
        # with a hole below, which `get latest` would end the page at --
        # the one newest row on screen, the chat's known history gone
        # until the walk swept the hole. The run
        # reads the archive behind the hole in order and the host reads
        # the page again at its <CatchupDone>. With no run covering the
        # chat the page ends at the hole: nothing else would
        # fill it, and the page back does, from the archive.
        if {!$hasCursor && $bounded && [llength $localMessages] < $limit
                && ([$self Syncing $chatJid] || [$self RoomSyncing $chatJid])} {
            set opt [expr {[llength $scope] ? [list -thread [lindex $scope 0]] : {}}]
            set local [$messagestore get newest $chatJid $limit {*}$opt]
            set localMessages [dict get $local messages]
        }
        # A chat opened: what its contact's archive holds past our newest
        # row fills in (gwhistory.tcl).
        if {!$hasCursor && [GatewayScope $scope]} { $gwhistory opened $chatJid }

        # Return local immediately when it satisfies the request. Trigger
        # MAM only when there's a cursor to anchor the fill - initial
        # loads with some local data show what they have; the user
        # scrolls into the hole later to trigger fill. Empty local is the
        # exception: a cursorless load with nothing stored falls through
        # to a cursorless MAM fetch (first open of a chat pulls its
        # newest archive page).
        if {[llength $localMessages] >= $limit
            || ([llength $localMessages] > 0
                && (!$bounded || !$hasCursor))} {
            {*}$callback $localMessages
            # A hole above the chat's newest message is no older page to
            # scroll into: once the catch-up that left it is over, opening
            # the chat asks the archive for what follows, which the chat's
            # <Tail> then brings to the view. While a catch-up covering the
            # chat runs it is that run's to read, in order; and one such
            # query per chat at a time.
            if {!$hasCursor && [GatewayScope $scope]
                    && ![$self Syncing $chatJid]
                    && ![dict exists $TopFetching $chatJid]} {
                set top [$messagestore hole above $chatJid]
                if {$top ne ""} {
                    dict set TopFetching $chatJid 1
                    set done [mymethod TopFetched $chatJid]
                    $self QueryServer $chatJid "" $top $limit $done $done "" 1 0 $scope
                }
            }
            return
        }

        # For -after queries with no hole ahead, skip MAM when
        # cursor is at or past the latest stored message — there's
        # nothing newer in the archive.
        if {$after ne "" && !$bounded} {
            set latestTs [$self max_timestamp -chat $chatJid]
            if {$latestTs eq "" || $after >= $latestTs} {
                {*}$callback $localMessages
                return
            }
        }

        # Below what our own archive holds for a chat whose contact keeps
        # an archive of its own: the page is the contact's (gwhistory.tcl).
        if {$before ne "" && ![llength $localMessages] && !$bounded
                && [GatewayScope $scope] && [$gwhistory beyondFloor $chatJid $before]} {
            $gwhistory back $chatJid $before $limit $scope [mymethod TagLive $tag] $callback
            return
        }

        # No network (NoSession): the archive's page would wait for a
        # session (iq -offline-timeout) that is not coming, so the store's
        # rows answer now, as when the archive fails (OnFetch): a short
        # page, or the error when there is none, never an empty page,
        # which reads as the start of the chat. The host asks again once
        # the account is connected.
        if {[$self NoSession]} {
            if {$onerror ne "" && ![llength $localMessages]} {
                {*}$onerror $NotConnected
                return
            }
            {*}$callback $localMessages
            return
        }

        $self QueryServer $chatJid $before $after $limit $callback $onerror \
            $tag $bounded 0 $scope
    }

    # Whether the account has no session and dials none until the network
    # is back: the host said there is none (conn state `offline`, `conn
    # set_online 0`). A request to the server then waits for a session
    # (iq -offline-timeout); one the store can answer need not. An account
    # switched off has its requests refused at once already (`account
    # disable`), and `disconnected` is also the state before a first dial.
    method NoSession {} {
        if {[catch {$client conn state} state]} { return 0 }
        expr {$state eq "offline"}
    }

    # The answer to a top-hole fetch (`history`): the next open may ask
    # again.
    method TopFetched {chatJid args} {
        dict unset TopFetching $chatJid
    }

    # Whether a `history` scope takes the contact's archive: every row, or
    # the timeline; a thread's page is our archive's alone.
    proc GatewayScope {scope} {
        expr {![llength $scope] || [lindex $scope 0] eq ""}
    }

    # Whether a call under $tag still waits for its answer.
    method TagLive {tag} {
        expr {$tag eq "" || [info exists ActiveTags($tag)]}
    }

    # Fire one MAM page anchored on the nearest citizen in the queried
    # direction (oldest at-or-after $before, newest at-or-before $after), or
    # cursorless when none exists. `attempt` bounds the OnFetch retry loop.
    #
    # A citizen missing a `server_id` (no <stanza-id> ever seen for it --
    # e.g. a gateway-bridged chat whose live delivery isn't archive-stamped)
    # can't anchor an RSM cursor at all; falling through to a fully
    # cursorless query would silently answer with the archive's newest page
    # instead of paging backward, which reads as "this chat has no more
    # history" forever after. -start/-end (XEP-0082 time bounds, no
    # stanza-id required) page by time instead: -end plus RSM's `-before {}`
    # ("last page of the result set") asks for the newest $limit messages
    # at-or-before that time, symmetric to -start for the "newer" direction.
    method QueryServer {chatJid before after limit callback onerror tag \
                        wasBounded attempt {scope {}}} {
        set direction [expr {$after ne "" ? "newer" : "older"}]
        set mamArgs [list -max $limit]
        set cursorId ""
        if {$before ne ""} {
            set cursorId [$messagestore cursorServerId $chatJid before $before]
            if {$cursorId ne ""} {
                lappend mamArgs -before $cursorId
            } else {
                lappend mamArgs -end [FormatTimestampISO [$self ToServerClock $before]] -before ""
            }
        } elseif {$after ne ""} {
            set cursorId [$messagestore cursorServerId $chatJid after $after]
            if {$cursorId ne ""} {
                lappend mamArgs -after $cursorId
            } else {
                lappend mamArgs -start [FormatTimestampISO [$self ToServerClock $after]]
            }
        } else {
            # RSM with no <before/> is the archive's first page, its oldest:
            # an empty one asks for the newest, which is what a chat opened
            # with nothing stored shows, and paging back goes on from there.
            # A thread-scoped open counts only its own scope's rows: the
            # chat's oldest row may be another thread's, or the timeline's.
            set scopeOpt [expr {[llength $scope] ? [list -thread [lindex $scope 0]] : {}}]
            set cursorId [$messagestore cursorServerId $chatJid first "" {*}$scopeOpt]
            lappend mamArgs -before $cursorId
        }

        lappend mamArgs -command [mymethod OnFetch $chatJid $before $after \
            $limit $callback $onerror $tag $direction $wasBounded $cursorId \
            $attempt $scope 1]

        $client mam queryChat $chatJid {*}$mamArgs
    }

    # A page paged back into ($before: the stamp its cursor is at or above,
    # "" for the chat's oldest citizen) is older than every row stored at or
    # above that. A row of it whose stamp a stored citizen has already -- an
    # archive stamping milliseconds (Openfire's), a burst across the page's
    # newer edge -- goes under that row (messagestore `store`,
    # before_stored) when the citizen is newer: one later in this page
    # (stored before, by the peek, and here again), or one not of this page
    # at or above $before; bumped above it as ever when it is older (earlier
    # in this page, or below $before: the walk's, stored from the gap's
    # other end). Bumped above a newer one, the burst read out of its order.
    method MarkOlderThanStored {chatJid mamResult toStore before} {
        set order [dict create]
        set i 0
        foreach resultNode [dict get $mamResult messages] {
            set id [xsearch $resultNode -get @id]
            if {$id ne "" && ![dict exists $order $id]} { dict set order $id $i }
            incr i
        }
        lmap m $toStore {
            set at [$messagestore rowAt $chatJid [dict get $m timestamp]]
            set atSid [if {$at ne ""} {dict getdef $at server_id ""}]
            if {$atSid ne ""} {
                set mSid [dict getdef $m server_id ""]
                if {[dict exists $order $atSid]} {
                    set newer [expr {[dict exists $order $mSid]
                        && [dict get $order $atSid] > [dict get $order $mSid]}]
                } else {
                    set newer [expr {$before eq "" || [dict get $at timestamp] >= $before}]
                }
                if {$newer} { dict set m before_stored 1 }
            }
            set m
        }
    }

    method OnFetch {chatJid before after limit callback onerror tag direction \
                    wasBounded cursorId attempt scope page mamResult} {
        if {[dict exists $mamResult error]} {
            if {$tag ne "" && ![info exists ActiveTags($tag)]} return
            # item-not-found means the cursor id was never archived (a poisoned
            # live stanza-id, or a wrong `by`): demote the row and retry from
            # the next citizen. Other errors just fall back to local.
            set cond [dict getdef $mamResult error_condition ""]
            if {$cond eq "item-not-found" && $cursorId ne ""
                && $attempt < $MaxCursorRetries} {
                $messagestore demote $chatJid $cursorId
                $self QueryServer $chatJid $before $after $limit $callback \
                    $onerror $tag $wasBounded [expr {$attempt + 1}] $scope
                return
            }
            # No archive at all (NoArchiveError): the store is all there
            # is, so the hole that sent the read here marks nothing to
            # fetch. It goes, and the rows stored beyond it are the page:
            # left, the chat's view stopped at it for good (RVL-TCL M2).
            # With nothing beyond, the error says there is no archive.
            if {[NoArchiveError $mamResult]} {
                $self ClearBoundingHole $chatJid $direction $before $after $wasBounded
            }
            set local [$self GetLocal $chatJid $before $after $limit $scope]
            # A short page is an ordinary answer; an empty one reads as "the
            # archive ends here", and callers stop paging for good on it.
            if {$onerror ne "" && [llength [dict get $local messages]] == 0} {
                {*}$onerror [$self ArchiveErrorText $cond]
                return
            }
            {*}$callback [dict get $local messages]
            return
        }

        # Only `new` messages are stored; `parsed` keeps every verdict
        # (each carries a timestamp) so the hole ops below still span the
        # true archive range.
        lassign [$self IngestMamBatch $chatJid $mamResult] parsed toStore
        if {$direction eq "older" && [llength $toStore]} {
            set toStore [$self MarkOlderThanStored $chatJid $mamResult $toStore $before]
        }
        # Store the new batch (even if cancelled - data is useful). A page
        # can hold the chat's newest row (the first open's, or a newer page
        # read up to the end), so the tail moves with it like every other
        # insert's.
        if {[llength $toStore] > 0} {
            set stored [$messagestore store $toStore]
            if {[llength [dict get $stored inserted]]} { $self EmitTail $chatJid }
        }
        # The page's span as its rows are stored: a row the store already
        # held keeps the stamp it got then (ours, for a live one), which
        # the archive's own stamp - another clock - may sit far from.
        set parsed [$self StoredSpan $chatJid $parsed]
        $self SweepFetchedRange $chatJid $parsed $direction $before $after

        set cancelled [expr {$tag ne "" && ![info exists ActiveTags($tag)]}]
        set local [$self GetLocal $chatJid $before $after $limit $scope]
        set complete [dict get $mamResult complete]
        set pageSize [llength [dict get $mamResult messages]]

        # A page can be entirely empty-body stanzas (receipts, chatstates).
        # Responding with nothing displayable would strand the GUI: its
        # scroll-back cursor only advances on displayed messages, so it
        # would re-issue the same query forever. Page on by this page's far
        # edge only while the local read still has nothing; short pages are
        # returned immediately and the GUI's thirst loop drives further
        # fetching. The pageSize>0 guard stops a complete=false empty
        # response from spinning, and MaxFillPages stops a long stretch of
        # archived receipts or reactions from walking the whole archive
        # while one caller waits on it - the thirst loop asks again.
        if {!$cancelled
            && [llength [dict get $local messages]] == 0
            && !$complete && $pageSize > 0 && $page < $MaxFillPages} {
            set nextCursor [if {$direction eq "older"} {
                dict get $mamResult first
            } else {
                dict get $mamResult last
            }]
            if {$nextCursor ne ""} {
                set rsmFlag [expr {$direction eq "older" ? "-before" : "-after"}]
                $client mam queryChat $chatJid -max $limit $rsmFlag $nextCursor \
                    -command [mymethod OnFetch $chatJid $before $after $limit \
                        $callback $onerror $tag $direction $wasBounded "" \
                        $attempt $scope [expr {$page + 1}]]
                return
            }
        }

        # Terminal page (enough collected, archive exhausted, no cursor to
        # advance, or cancelled): finalise the queried-direction boundary.
        if {$complete} {
            $self ClearBoundingHole $chatJid $direction $before $after \
                $wasBounded
            # Rows the archive no longer holds (wiped or expired, XEP-0313
            # keeps no promise) may sit behind the hole just cleared, which
            # bounded the read above: read again, or the caller is answered
            # an empty page and stops paging with them still unseen.
            if {$wasBounded} {
                set local [$self GetLocal $chatJid $before $after $limit $scope]
            }
            # Our archive has nothing older for the chat. When its contact
            # keeps an archive and nothing stored is left to show, the page
            # comes from there (gwhistory.tcl).
            if {$direction eq "older" && !$cancelled && [GatewayScope $scope]
                    && [$gwhistory ownFloor $chatJid $before]
                    && ![llength [dict get $local messages]]} {
                $gwhistory back $chatJid $before $limit $scope [mymethod TagLive $tag] $callback
                return
            }
        } else {
            $self PlaceFarEdgeHole $chatJid $parsed $direction
            # The page answered stops at that hole: read before it was
            # placed, it ran on past the archive still to fetch, and the
            # caller, paging on from its far end, never came back for it.
            set local [$self GetLocal $chatJid $before $after $limit $scope]
        }

        if {$cancelled} return
        {*}$callback [dict get $local messages]
    }

    # Cursor timestamp on the queried side (older->before, newer->after);
    # empty on an initial open, where there's no anchor.
    proc fetch_cursor_ts {direction before after} {
        expr {$direction eq "older" ? $before : $after}
    }

    # Sweep holes between the cursor and the batch's far edge. RSM
    # guarantees that range is contiguous, so any hole there was a false
    # positive (paginated past, or stale). No-op without a cursor or batch.
    method SweepFetchedRange {chatJid messages direction before after} {
        set cursorTs [fetch_cursor_ts $direction $before $after]
        if {[llength $messages] == 0 || $cursorTs eq ""} return
        set tsList [lmap m $messages {dict get $m timestamp}]
        if {$direction eq "older"} {
            $messagestore hole removeBetween $chatJid \
                [tcl::mathfunc::min {*}$tsList] $cursorTs
        } else {
            $messagestore hole removeBetween $chatJid \
                $cursorTs [tcl::mathfunc::max {*}$tsList]
        }
    }

    # Mark "archive continues beyond here, not yet fetched" at the batch's far
    # edge. Only once the fill loop stops short (complete=false): on an
    # intermediate page it would truncate the next page on the cursorless path.
    method PlaceFarEdgeHole {chatJid messages direction} {
        if {[llength $messages] == 0} return
        set tsList [lmap m $messages {dict get $m timestamp}]
        if {$direction eq "older"} {
            $messagestore hole add $chatJid older [tcl::mathfunc::min {*}$tsList]
        } else {
            $messagestore hole add $chatJid newer [tcl::mathfunc::max {*}$tsList]
        }
    }

    # A page's verdicts ($parsed, IngestMamBatch's) as {timestamp T} of the
    # rows they are stored as, after the page is stored: a duplicate's row
    # the one already there, a new one's the row it got, a confirmation's
    # the stamp it was moved to. Verdicts that are no row are left out.
    method StoredSpan {chatJid parsed} {
        set out {}
        foreach r $parsed {
            set ts ""
            switch -- [dict get $r verdict] {
                duplicate { set ts [dict getdef $r stored_ts ""] }
                confirmed { set ts [dict getdef [dict getdef $r reconciled {}] newtimestamp ""] }
                new {
                    set sid [dict getdef [dict get $r msg] server_id ""]
                    if {$sid ne ""} { set ts [$messagestore serverIdTs $chatJid $sid] }
                }
            }
            if {$ts ne ""} { lappend out [dict create timestamp $ts] }
        }
        return $out
    }

    # Cursorless sibling of SweepFetchedRange: an anchorless page still spans
    # a server-contiguous range, so holes inside it were false positives.
    method SweepFetchedSpan {chatJid messages} {
        if {[llength $messages] == 0} return
        set tsList [lmap m $messages {dict get $m timestamp}]
        $messagestore hole removeBetween $chatJid \
            [tcl::mathfunc::min {*}$tsList] [tcl::mathfunc::max {*}$tsList]
    }

    # Remove the bounding hole proven false by complete=true: the server
    # confirms nothing exists past the cursor in this direction. Applies even
    # for an empty terminal page.
    method ClearBoundingHole {chatJid direction before after wasBounded} {
        set cursorTs [fetch_cursor_ts $direction $before $after]
        if {$wasBounded && $cursorTs ne ""} {
            $messagestore hole remove $chatJid $direction $cursorTs
        }
    }

    # Every call in flight under the tag answers now, once, with the error
    # `cancelled` (the host's token is owed a reply, as `http cancel`'s
    # is); what the archive brings for it later is stored but answers
    # nothing more, even when a new call has taken the tag meanwhile.
    method cancel {args} {
        set tag [dict get $args -tag]
        if {![info exists ActiveTags($tag)]} return
        set ids $ActiveTags($tag)
        unset ActiveTags($tag)
        foreach id $ids {
            if {![info exists TagCalls($id)]} continue
            set err [lindex $TagCalls($id) 1]
            unset TagCalls($id)
            if {$err ne "" && [catch {{*}$err cancelled} msg]} {
                jlog warn "message cancel: the -onerror of a call under $tag: $msg"
            }
        }
    }

    # A tagged history, goto or search call starting: it gets an id, listed
    # under its tag (so `cancel` can answer it) with its -onerror, and its
    # -command and -onerror (the caller's variables $cbVar and $errVar,
    # wrapped in place) answer through TagDone, which lets the id go -- so a
    # host that names each call afresh does not grow ActiveTags -- and
    # drops an answer for a call `cancel` already answered.
    method TagStart {tag cbVar errVar} {
        upvar 1 $cbVar cb $errVar err
        set id [incr TagSeq]
        lappend ActiveTags($tag) $id
        set TagCalls($id) [list $tag $err]
        if {$cb ne ""} { set cb [mymethod TagDone $id $cb] }
        if {$err ne ""} { set err [mymethod TagDone $id $err] }
    }

    method TagDone {id cmd args} {
        if {![info exists TagCalls($id)]} return
        set tag [lindex $TagCalls($id) 0]
        unset TagCalls($id)
        if {[info exists ActiveTags($tag)]} {
            set left [lsearch -all -inline -not -exact $ActiveTags($tag) $id]
            if {[llength $left]} { set ActiveTags($tag) $left } else { unset ActiveTags($tag) }
        }
        {*}$cmd {*}$args
    }

    # goto -chat $jid -date $ts -source local|remote -limit 50
    #      ?-tag $tag? -command $cb
    # Jump to a point in time. Returns {messages $list anchor $ts}.
    #   local:  get around from local store
    #   remote: MAM fetch from -start $date, store, then get around
    method goto {args} {
        set defaults [dict create -source local -limit 50 -tag "" -onerror ""]
        set opts [dict merge $defaults $args]

        set chatJid  [dict get $opts -chat]
        set date     [dict get $opts -date]
        set source   [dict get $opts -source]
        set limit    [dict get $opts -limit]
        set tag      [dict get $opts -tag]
        set callback [dict get $opts -command]
        set onerror  [dict get $opts -onerror]

        # A remote goto with no chat would file the account's archive under
        # the empty chat JID, as `history` would (NeedChat).
        NeedChat goto $chatJid

        if {$tag ne ""} { $self TagStart $tag callback onerror }

        # The XEP-0201 scope, as `history` takes it.
        set scopeOpt [expr {[dict exists $opts -thread] \
            ? [list -thread [dict get $opts -thread]] : {}}]

        if {$source eq "local"} {
            set result [$messagestore get around $chatJid $date $limit {*}$scopeOpt]
            {*}$callback $result
            return
        }

        # remote: fetch from server first, then get around
        $client mam queryChat $chatJid \
            -start [FormatTimestampISO [$self ToServerClock $date]] -max $limit \
            -command [mymethod OnGoto $chatJid $date $limit $callback $onerror \
                $tag $scopeOpt]
    }

    method OnGoto {chatJid date limit callback onerror tag scopeOpt mamResult} {
        if {[dict exists $mamResult error]} {
            # Fall back to local
            if {$tag ne "" && ![info exists ActiveTags($tag)]} return
            set result [$messagestore get around $chatJid $date $limit {*}$scopeOpt]
            # Nothing local to land on either, so the jump did not happen.
            if {$onerror ne "" && [llength [dict get $result messages]] == 0} {
                set cond [dict getdef $mamResult error_condition ""]
                {*}$onerror [$self ArchiveErrorText $cond]
                return
            }
            {*}$callback $result
            return
        }

        lassign [$self IngestMamBatch $chatJid $mamResult] parsed toStore
        if {[llength $toStore] > 0} {
            $messagestore store $toStore
        }
        set parsed [$self StoredSpan $chatJid $parsed]
        # The page is an island: contiguous within itself, unfetched on both
        # edges - `-start $date` covers nothing older, a short page leaves
        # archive above.
        $self SweepFetchedSpan $chatJid $parsed
        $self PlaceFarEdgeHole $chatJid $parsed older
        if {![dict get $mamResult complete]} {
            $self PlaceFarEdgeHole $chatJid $parsed newer
        }

        if {$tag ne "" && ![info exists ActiveTags($tag)]} return

        set result [$messagestore get around $chatJid $date $limit {*}$scopeOpt]
        {*}$callback $result
    }

    # Messages one archive query fetched by id (polls.tcl FetchPoll, the
    # XEP-0313 `ids` field), stored as a page's are, an island with
    # holes on both sides; a result carrying none of $ids (an archive that
    # ignored the field and answered with its newest) is not stored.
    method StoreFetched {chatJid results ids} {
        set keep {}
        foreach r $results {
            set fwd [lindex [xsearch $r forwarded -ns urn:xmpp:forward:0 message] 0]
            set have [list [xsearch $r -get @id]]
            if {$fwd ne ""} {
                lappend have [xsearch $fwd -get @id] \
                    [xsearch $fwd origin-id -ns urn:xmpp:sid:0 -get @id]
            }
            foreach id $ids {
                if {$id ne "" && $id in $have} { lappend keep $r; break }
            }
        }
        if {![llength $keep]} return
        lassign [$self IngestMamBatch $chatJid [dict create messages $keep]] parsed toStore
        if {[llength $toStore]} { $messagestore store $toStore }
        set parsed [$self StoredSpan $chatJid $parsed]
        $self PlaceFarEdgeHole $chatJid $parsed older
        $self PlaceFarEdgeHole $chatJid $parsed newer
    }

    # fetch -acc A -jid CHAT -id ID -command CB  -> 1 | 0
    # A message looked up in the chat's archive by its id and stored as a
    # fetched island (StoreFetched): XEP-0313's `ids` field, or, where the
    # archive takes none (no urn:xmpp:mam:2#extended: ejabberd through
    # 26.09), paged to it -- the message after it, then the one before
    # that, keeping only a result under the id (FetchAround). What a host
    # resolving a pinned message asks (the pins are the host's since
    # 1.3.0). A room we are neither in nor have bookmarked, and a secret
    # chat, are not asked: the service would learn our JID and the id.
    # Answers 1 once a message under the id was stored, 0 otherwise.
    method fetch {args} {
        set chat [dict getdef $args -jid ""]
        set id [dict getdef $args -id ""]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client message fetch $command [dict getdef $args -onerror ""]]
        if {$chat eq "" || $id eq ""} {
            return -code error -errorcode {TACKY MESSAGE ARGS} "message fetch: -jid and -id are required"
        }
        if {[$client privateChat $chat] ne ""} {
            return -code error -errorcode {TACKY MESSAGE SECRET} "message fetch: a secret chat's archive is never asked"
        }
        if {[string match {*\?join} $chat]} {
            regsub {\?join$} $chat {} room
            set room [jid norm $room]
            if {!(![catch {$client muc IsKnown $room} in] && $in)
                    && !(![catch {$client bookmarks Row $room} bm] && $bm ne "")} {
                return -code error -errorcode {TACKY MESSAGE NOT_OURS} \
                    "message fetch: a room we are neither in nor have bookmarked is not asked"
            }
        }
        $client mam queryChat $chat -ids [list $id] -max 1 \
            -command [mymethod OnFetchById $chat $id $command]
        return
    }

    method FetchAnswer {chat id command} {
        if {$command eq ""} return
        set ts ""
        catch {set ts [$messagestore refTargetTs $chat $id]}
        {*}$command [expr {$ts ne "" && $ts != 0 ? 1 : 0}]
    }

    method OnFetchById {chat id command result} {
        if {[dict exists $result error]} {
            if {[dict getdef $result error_condition {}] eq "feature-not-implemented"} {
                if {[catch {$client mam queryChat $chat -after $id -max 1 \
                        -command [mymethod OnFetchAfter $chat $id $command]}]} {
                    $self FetchAnswer $chat $id $command
                }
                return
            }
            $self FetchAnswer $chat $id $command
            return
        }
        $self StoreFetched $chat [dict get $result messages] [list $id]
        $self FetchAnswer $chat $id $command
    }

    method OnFetchAfter {chat id command result} {
        if {[dict exists $result error]} { $self FetchAnswer $chat $id $command; return }
        set next [lindex [dict get $result messages] 0]
        set before [if {$next ne ""} {xsearch $next -get @id}]
        if {$next ne "" && ($before eq "" || $before eq $id)} { $self FetchAnswer $chat $id $command; return }
        if {[catch {$client mam queryChat $chat -before $before -max 1 \
                -command [mymethod OnFetchPage $chat $id $command]}]} {
            $self FetchAnswer $chat $id $command
        }
    }

    method OnFetchPage {chat id command result} {
        if {![dict exists $result error]} {
            set keep [lmap r [dict get $result messages] {
                if {[xsearch $r -get @id] ne $id} continue
                set r
            }]
            if {[llength $keep]} { $self StoreFetched $chat $keep [list $id] }
        }
        $self FetchAnswer $chat $id $command
    }

    # goto_reply -chat $jid -reply_id $rid ?-reply_to $jid? ?-limit 50?
    #           ?-tag $tag? -command $cb
    # Resolve an XEP-0461 reply target in the local store and jump to it
    # via `goto`. An uncached target yields an empty result; remote fetch
    # by stanza-id is not implemented.
    method goto_reply {args} {
        set defaults [dict create -limit 50 -tag "" -reply_to ""]
        set opts [dict merge $defaults $args]

        set chatJid  [dict get $opts -chat]
        set replyId  [dict get $opts -reply_id]
        set replyTo  [dict get $opts -reply_to]
        set limit    [dict get $opts -limit]
        set tag      [dict get $opts -tag]
        set callback [dict get $opts -command]

        set ts [$messagestore resolveReply $chatJid $replyId $replyTo]
        if {$ts eq ""} {
            {*}$callback [dict create messages {} anchor ""]
            return
        }
        set scopeOpt [expr {[dict exists $opts -thread] \
            ? [list -thread [dict get $opts -thread]] : {}}]
        $self goto -chat $chatJid -date $ts -source local \
            -limit $limit -tag $tag -command $callback {*}$scopeOpt
    }

    # threads -chat $chatJid
    # The chat's XEP-0201 threads, newest activity first: a list of dicts
    # {thread parent count first_ts last_ts root_ts ?root?}. `root` is the
    # message dict of the message the thread was opened from -- the one
    # whose id the thread id is (THREADS.md §2) -- when it is stored here;
    # a thread another client started under an id of its own, or whose root
    # is not in the cache, has root_ts 0 and no root.
    # media -chat $chatJid ?-kind K? ?-limit N? ?-before TS?
    # The media browser's page (MEDIA.md §4): the chat's rows carrying media
    # (-chat "" spans the account), newest first, -limit at a time, paged
    # back by -before (a stamp, exclusive). -kind "" for any, `media` for
    # image or video, else one of image video audio file webxdc link. Each
    # attachment is enriched with what the file module knows without a
    # transfer -- hash, downloaded, localpath, encrypted, verified -- so a grid draws
    # what is on disk and fetches only what is not; the body's links ride as
    # `links` on a row that has any, for a Links tab.
    tackymethod media {args} {
        array set opts {-chat "" -kind "" -limit 60 -before ""}
        array set opts $args
        set rows [$messagestore mediaRows $opts(-chat) $opts(-kind) \
            $opts(-limit) $opts(-before)]
        lmap row $rows {
            if {[dict exists $row content attachments]} {
                dict set row content attachments [lmap att [dict get $row content attachments] {
                    $self DescribeAttachment $att
                }]
            }
            set links [body_links [if {[dict exists $row content caption]} {
                dict get $row content caption
            } else {
                dict getdef $row content body ""
            }]]
            if {[llength $links]} { dict set row links $links }
            set row
        }
    }

    # media_counts -chat $chatJid: kind -> count for the tab labels, every
    # kind present, plus `media` (image or video).
    tackymethod media_counts {args} {
        array set opts {-chat ""}
        array set opts $args
        return [$messagestore mediaCounts $opts(-chat)]
    }

    # One attachment dict with the file module's on-disk facts folded in
    # (`file describe`, MEDIA.md §2). A file module without `describe`, or
    # one that fails, leaves the facts empty: the grid then fetches.
    method DescribeAttachment {att} {
        set facts {hash "" downloaded 0 localpath "" encrypted 0 verified 0}
        set url  [dict getdef $att url ""]
        set path [dict getdef $att path ""]
        if {$url ne "" || $path ne ""} {
            set q {}
            if {$url ne ""} { lappend q -url $url }
            if {$path ne ""} { lappend q -path $path }
            if {![catch {$client file describe {*}$q} d] && ![catch {dict size $d}]} {
                dict for {k v} $d {
                    if {[dict exists $facts $k]} { dict set facts $k $v }
                }
            }
        }
        return [dict merge $att $facts]
    }

    tackymethod threads {args} {
        array set opts $args
        set chatJid $opts(-chat)
        lmap t [$messagestore threads $chatJid] {
            set rootTs [dict get $t root_ts]
            if {$rootTs ne ""} {
                set root [lindex [$messagestore get ids $chatJid [list $rootTs]] 0]
                if {$root ne ""} { dict set t root $root }
            } else {
                dict set t root_ts 0
            }
            set t
        }
    }

    # thread_id -chat $chatJid -id $id
    # The thread a client opens from the message at $ts: {thread T parent P}.
    # T is the id a XEP-0461 reply to that message would name (reply::pick_id:
    # the stanza-id in a room, the origin-id in a 1:1), so the thread is
    # anchored to its root by the id every client already resolves, and the
    # root needs no marking after the fact. P is the thread the message is
    # itself in, "" on the timeline, so a thread opened inside a thread says
    # where it branched from. T is "" for a message with no id (a send not
    # yet confirmed), which cannot anchor a thread yet.
    tackymethod thread_id {args} {
        set args [$self RowArgs $args]
        array set opts $args
        set row [$self MessageRowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq ""} { return [dict create thread "" parent ""] }
        set id [reply::pick_id [IsRoomChatJid $opts(-chat)] \
            [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id]]
        dict create thread $id parent [dict getdef $row thread ""]
    }

    # search ?-chat $jid? -query "text" ?-source local|remote|both? ?-before $cursor?
    #        ?-limit 20? ?-field $var? ?-tag $tag? -command $cb
    #
    # Omitting -chat searches every chat in the account. That is local-only -
    # MAM queries one archive - so it rejects a remote source rather than
    # quietly downgrading, and its cursor is the {timestamp chat_jid} pair the
    # store pages by.
    #
    # Full text search. -source local (the default) is a LIKE match over
    # already-stored bodies, with -before as an exclusive timestamp cursor. It
    # is the only source that sees OMEMO bodies, which reach the store
    # decrypted but sit on the server as ciphertext.
    # -source remote queries MAM; new hits are stored to the local cache and
    # wrapped with holes on each side - a hit is an isolated island whose
    # surroundings we know nothing about, so future pagination across it must
    # fall through to MAM. `hole add` is a no-op when the target gap is already
    # holeed, so repeated searches don't accumulate. A hit already cached is
    # returned from the store as it stands: its position is known, so it
    # neither stores nor holes. An archive advertising no fulltext field
    # answers `unsupported` rather than running the query without the term.
    # -source both runs the remote leg for its cache-filling effect and then
    # answers from the store, so one matching rule covers the whole result. It
    # falls back to the store alone when the archive can't run the search, and
    # pages locally: a -before cursor means the caller is walking a result set
    # already fetched, so it skips the remote leg.
    # -before with -before_chat_jid pages the store, -before_id the archive.
    # While the host says there is no network (NoSession) `both` is
    # `local` and `remote` fails at once with "the account is not
    # connected", rather than waiting for a session.
    # Callback receives dict: messages, complete, last, last_chat_jid, last_id
    method search {args} {
        array set opts {-limit 20 -tag "" -field "" -source local -chat "" \
            -before "" -before_chat_jid "" -before_id ""}
        array set opts $args

        set chatJid $opts(-chat)
        set source $opts(-source)
        if {$chatJid eq "" && $source ne "local"} {
            error "search: -source \"$source\" needs a -chat"
        }
        set callback $opts(-command)
        set tag $opts(-tag)
        set query $opts(-query)
        set limit $opts(-limit)
        set before $opts(-before)
        set beforeChat $opts(-before_chat_jid)
        set beforeId $opts(-before_id)

        $self CheckCursor $source $chatJid $before $beforeChat $beforeId

        # A remote search the archive refuses or cannot run fails through
        # -onerror, as `cancel` answers it; -source both falls back to the
        # store instead.
        set onerror [tacky_onerror $client message search $callback \
            [if {[info exists opts(-onerror)]} {string cat $opts(-onerror)}]]
        if {$tag ne ""} { $self TagStart $tag callback onerror }

        # With no network (NoSession) the archive's half would wait for a
        # session that is not coming: `both` is the store's search at once, and
        # `remote` fails at once.
        if {[$self NoSession]} {
            if {$source eq "both"} { set source local }
            if {$source eq "remote"} {
                if {$onerror ne ""} { {*}$onerror $NotConnected }
                return
            }
        }

        switch -exact -- $source {
            local {
                $self LocalSearch $chatJid $query $limit \
                    $before $beforeChat $callback
            }
            both {
                if {$before ne ""} {
                    $self LocalSearch $chatJid $query $limit \
                        $before $beforeChat $callback
                    return
                }
                $self MamSearch $chatJid $query $limit "" $opts(-field) \
                    [mymethod OnSearchBoth $chatJid $query $limit $tag $callback]
            }
            remote {
                $self MamSearch $chatJid $query $limit $beforeId $opts(-field) \
                    [mymethod OnSearch $chatJid $query $callback $onerror $tag]
            }
            default {
                error "search: unknown -source \"$source\""
            }
        }
    }

    # Reading a store cursor as an archive one pages nothing rather than
    # failing: SQLite ranks INTEGER below TEXT, so `timestamp < $rsmId`
    # matches every row.
    method CheckCursor {source chatJid before beforeChat beforeId} {
        if {$source eq "remote"} {
            if {$before ne "" || $beforeChat ne ""} {
                error "search: -source \"remote\" pages with -before_id"
            }
            return
        }
        if {$beforeId ne ""} {
            error "search: -before_id needs -source \"remote\""
        }
        if {$before ne "" && ![string is entier -strict $before]} {
            error "search: -before is a timestamp, got \"$before\""
        }
        if {$chatJid ne ""} {
            if {$beforeChat ne ""} {
                error "search: -before_chat_jid belongs to a search with no -chat"
            }
            return
        }
        if {($before eq "") != ($beforeChat eq "")} {
            error "search: an account-wide cursor is -before and\
                   -before_chat_jid together"
        }
    }

    method LocalSearch {chatJid query limit before beforeChat callback} {
        set cursor $before
        if {$chatJid eq "" && $before ne ""} {
            set cursor [list $before $beforeChat]
        }
        set rows [$messagestore search $chatJid $query -limit $limit -before $cursor]
        set complete [expr {[llength $rows] < $limit}]
        set last ""
        set lastChat ""
        if {[llength $rows]} {
            set tail [lindex $rows end]
            set last [dict get $tail timestamp]
            if {$chatJid eq ""} {
                set lastChat [dict get $tail chat_jid]
            }
        }
        {*}$callback [dict create messages [$self AnnotateMatches $rows $query] \
            complete $complete last $last last_chat_jid $lastChat last_id ""]
    }

    # Say where each hit matched, so the caller highlights it instead of
    # running a second match of its own. Offsets index the string the row
    # shows (the body as sent, or a media caption), so a match on text that
    # isn't drawn - an attachment URL, a stem the archive matched remotely -
    # reports no range at all rather than a wrong one.
    method AnnotateMatches {rows query} {
        lmap row $rows {
            if {[dict exists $row content]} {
                set content [dict get $row content]
                set shown [expr {[dict get $content type] eq "media"
                    ? "caption" : "body"}]
                dict set content matches \
                    [search_match_ranges [dict get $content $shown] $query]
                dict set row content $content
            }
            set row
        }
    }

    method MamSearch {chatJid query limit before field callback} {
        # An empty -before is RSM's "newest page" marker, not an absent cursor.
        set mamArgs [list -fulltext $query -max $limit -before $before]
        if {$field ne ""} {
            lappend mamArgs -field-var $field
        }
        lappend mamArgs -command $callback
        $client mam queryChat $chatJid {*}$mamArgs
    }

    # The remote page is ingested for what it adds to the store, never
    # reported: the answer is read back locally so one rule matched it all.
    method OnSearchBoth {chatJid query limit tag callback mamResult} {
        if {$tag ne "" && ![info exists ActiveTags($tag)]} return
        if {![dict exists $mamResult error]} {
            $self SearchIngest $chatJid $mamResult
        }
        $self LocalSearch $chatJid $query $limit "" "" $callback
    }

    method OnSearch {chatJid query callback onerror tag mamResult} {
        # A search the caller cancelled was answered by the cancel: nothing more, an error included.
        if {$tag ne "" && ![info exists ActiveTags($tag)]} return
        if {[dict exists $mamResult error]} {
            set cond [dict getdef $mamResult error_condition ""]
            if {$onerror ne ""} {
                {*}$onerror [if {$cond eq "fulltext-unsupported"} {
                    string cat "This server cannot search its archive"
                } else {
                    $self ArchiveErrorText $cond
                }]
            }
            return
        }

        set messages [$self SearchIngest $chatJid $mamResult]

        {*}$callback [dict create \
            messages [$self AnnotateMatches $messages $query] \
            complete [dict get $mamResult complete] \
            last "" last_chat_jid "" last_id [dict get $mamResult last]]
    }

    method SearchIngest {chatJid mamResult} {
        set messages {}
        foreach resultNode [dict get $mamResult messages] {
            set r [$self ParseResultNode $resultNode $chatJid]
            set verdict [dict get $r verdict]
            if {[$self ApplyPatchVerdict $chatJid $r]} continue
            if {$verdict eq "confirmed"} {
                set rec [dict get $r reconciled]
                $self HandleConfirmation $chatJid [list $rec]
                lappend messages {*}[$messagestore get ids $chatJid \
                    [list [dict get $rec newtimestamp]]]
                continue
            }
            if {$verdict eq "duplicate"} {
                lappend messages {*}[$messagestore get ids $chatJid \
                    [list [dict get $r stored_ts]]]
                continue
            }
            if {$verdict ne "new"} continue
            set result [$messagestore store [list [dict get $r msg]]]
            set ins [dict get $result inserted]
            if {[llength $ins] > 0} {
                set storedTs [lindex $ins 0]
                $messagestore hole add $chatJid older $storedTs
                $messagestore hole add $chatJid newer $storedTs
                lappend messages [lindex [$messagestore get ids $chatJid $ins] 0]
            }
        }
        return $messages
    }

    # Walk a single-chat MAM batch through Classify, firing patch events for each
    # envelope-confirmed send. Returns {parsed toStore}: `parsed` is every
    # verdict (so callers can reason about the true archive span when
    # placing/sweeping holes) and `toStore` the new message dicts to
    # persist in one store call.
    method IngestMamBatch {chatJid mamResult {gateway 0}} {
        set parsed {}
        set toStore {}
        set PageEdits {}
        set HistoryBack 1
        try {
            foreach resultNode [dict get $mamResult messages] {
                set r [$self ParseResultNode $resultNode $chatJid 0 $gateway]
                lappend parsed $r
                if {[$self ApplyPatchVerdict $chatJid $r]} continue
                switch [dict get $r verdict] {
                    confirmed {
                        $self HandleConfirmation $chatJid \
                            [list [dict get $r reconciled]]
                    }
                    new { lappend toStore [dict get $r msg] }
                    unreadable {
                        if {![dict get $r seen]} { $self AbsorbRun $chatJid $r }
                    }
                    opened { $self ApplyOpened $chatJid $r }
                }
            }
        } finally {
            set HistoryBack 0
        }
        $self FlushRuns
        return [list $parsed $toStore]
    }

    # Whether an archived message is read in its turn (`walk`: the walk's
    # pages, every page of a settled archive) or ahead of the messages
    # before it (`peek`): the account run's peek page or a room's at its
    # join (PeekLive), or a page paged back into while the run is in
    # flight (HistoryBack), which the walk reaches in order later. omemo.tcl reads what it may open now
    # from it (decryptForwarded's mode `peek`); what it may not stays a
    # sealed row (Open) until the walk's copy opens it (ApplyOpened).
    # Whether a correction with the same server stamp as the one the row at
    # $rowTs holds is the newer of the two: the archive's stamps are whole
    # seconds on many servers (Prosody's), and two edits in one second --
    # a bot streaming its answer as corrections, a quick double fix -- tie.
    # It is when it comes after the other in the archive's order: on the
    # same page (oldest first), or anywhere in a forward walk; not across
    # the pages of a walk back (the first walk, paging back), which come
    # newest first. Else the last of such edits would be lost to every
    # catch-up (the MAM fuzzer's r_corrections_before_original).
    method EditTieWins {chatJid rowTs} {
        if {[dict exists $PageEdits $chatJid,$rowTs]} { return 1 }
        expr {!$FirstWalkLive && !$HistoryBack}
    }

    method DecryptPhase {} {
        expr {$PeekLive || ($HistoryBack && [$self CatchupRun ""] ne "") ? "peek" : "walk"}
    }

    # A row the peek stored sealed (unreadable `sealed`), opened by a later
    # copy of its stanza: the walk's, in order; a page paged back into; the
    # settle's own reading (SettleSealed). $verdict is Classify's `opened`,
    # {timestamp T stored_ts S inner V}, V what the opened stanza
    # classified to. A message replaces the row's content in place (the
    # row keeps its stamp, ids and place; the host hears <Edited>); what
    # is no row -- a patch (applied to its message), one this device cannot
    # read (counted in its day's run as any archived one), nothing to show
    # -- takes the placeholder off the chat (<Removed>). A row still sealed
    # (a later peek that could not open it either) is left as it is.
    # Answers 1 when the row now reads as a message, else 0: the caller
    # counts it as an arrival then (a placeholder is counted nowhere --
    # not in the unread tally, the chat list's row or an alert -- and the
    # host hears of the change only through the chat's <CatchupDone>).
    method ApplyOpened {chatJid verdict} {
        set ts [dict get $verdict stored_ts]
        set inner [dict get $verdict inner]
        set hide 1
        set opened 0
        switch [dict get $inner verdict] {
            new {
                if {[dict getdef $inner sealed 0]} { return 0 }
                set msg [dict get $inner msg]
                if {[$messagestore sealedOpened $chatJid $ts $msg] ne ""} {
                    $self EmitMessagePatch $chatJid $ts
                    set opened 1
                }
                set hide 0
            }
            unreadable {
                if {![dict get $inner seen]} { $self AbsorbRun $chatJid $inner }
            }
            drop - duplicate - confirmed {}
            default { $self ApplyPatchVerdict $chatJid $inner 1 }
        }
        if {$hide && [$messagestore sealedHide $chatJid $ts] ne ""} {
            $client emit message <Removed> -jid $chatJid -timestamp $ts
        }
        return $opened
    }

    # A run settled ($complete 1: the archive read through to now): the
    # account's, every chat's rows, or a room's own ($chatJid), its rows.
    # Rows still sealed were not met by the walk (a chat with no citizen
    # below the anchor, a page the server never gave): read now in their
    # order, each as the walk would (its own ids find its row, a sealed
    # duplicate: Classify), and what still does not open is what this
    # device cannot read, classified as any archived row is, the session
    # repair it asks for held to the run's end as a page's is. A run that
    # stopped short leaves them sealed: the next connect's walk passes
    # them in order. The account's settle leaves a room's rows to the
    # room's own walk while that is in line or running (RoomSyncing):
    # the walk reaches them in order, this reading would not. Answers
    # chat -> the rows that now read as messages, for the settle's
    # <CatchupDone> to count.
    method SettleSealed {complete {chatJid ""}} {
        set opened [dict create]
        if {!$complete} { return $opened }
        foreach row [$messagestore sealedRows $chatJid] {
            set chatJid [dict get $row chat_jid]
            if {[string match {*\?join} $chatJid] && [$self RoomSyncing $chatJid]} continue
            # The stanza as it came (RowStanzaId reads raw_xml the same way).
            if {[catch {::tacky::core::xml::parse \
                    "<w xmlns='jabber:client'>[dict get $row raw_xml]</w>"} wrap]} continue
            set node [lindex [dict get $wrap children] 0]
            if {$node eq ""} continue
            set ids [list [dict get $row server_id] [dict get $row own_id] [dict get $row origin_id]]
            set r [$self Classify $chatJid $node [dict get $row timestamp] $ids]
            if {[dict get $r verdict] eq "opened" && [$self ApplyOpened $chatJid $r]} {
                dict incr opened $chatJid
            }
        }
        $self FlushRuns
        return $opened
    }

    # MAM preamble: pull the envelope (archive id, server stamp, ids) off one
    # <result>/<forwarded> wrapper, then hand to the shared Classify core.
    # $roomCopy 1: a subscribed room's message in our own archive (MUC/Sub,
    # CatchupPage), keyed by the room's stanza-id in it, as the room's
    # archive and its live copy are -- our archive's id is no cursor into
    # the room's -- and ours as SubscribedOwnId tells.
    #
    # $gateway 1: a page of the contact's own archive (gwhistory.tcl): its
    # result id is that archive's, no stanza-id of ours, so the message is
    # keyed by its own ids alone and never by the id.
    method ParseResultNode {resultNode chatJid {roomCopy 0} {gateway 0}} {
        set serverId [if {!$gateway} {xsearch $resultNode -get @id}]
        set fwdNode [lindex [xsearch $resultNode forwarded -ns urn:xmpp:forward:0] 0]
        # The archive's stamp, on the server's clock, becomes the row's
        # time on ours (LiveStamp's header, "One clock").
        set ts [$self FromServerClock [ParseTimestamp \
            [xsearch $fwdNode delay -ns urn:xmpp:delay -get @stamp]]]
        if {$ts eq ""} {
            set ts [tacky::clock microseconds]
            set tsClock local
        } else {
            set tsClock server
            $messagestore noteArchiveTs $chatJid $ts
        }
        set msgNode [$client ingressAddresses \
            [lindex [xsearch $fwdNode message] 0]]
        if {$msgNode eq ""} {
            jlog warn "MAM: skipping result with unroutable address" \
                -stanza $resultNode
            return [dict create verdict drop timestamp $ts]
        }
        # megolm/0's to-device message in the account's archive (matrix.tcl
        # TakesArchived, as the catch-up's page loop has it): taken, no row.
        if {!$roomCopy && !$gateway && ![IsRoomChatJid $chatJid] && [$client has matrix]
                && ![catch {$client matrix TakesArchived $msgNode} took] && $took} {
            return [dict create verdict drop timestamp $ts]
        }
        # A room's own archive speaks for that room alone: a result whose
        # message is not from the room or one of its occupants (a chat
        # message "from" a contact, a groupchat from another room) is the
        # room service putting words in someone else's mouth, and is
        # never filed, nor opened under that someone's OMEMO identity
        # (decryptForwarded's 1:1 branch) or another room's occupant-ids.
        if {!$roomCopy && [IsRoomChatJid $chatJid]} {
            set room [jid norm [regsub {\?join$} $chatJid {}]]
            set from [xsearch $msgNode -get @from]
            if {![jid valid $from] || [jid norm [jid bare $from]] ne $room} {
                jlog warn "MAM: $room's archive holds a message from '$from'; dropped"
                return [dict create verdict drop timestamp $ts]
            }
        }
        # A room's relayed invite in a 1:1 page asked of the room's bare JID
        # (a host that opened the room as a contact): it belongs in room?join,
        # where the account catch-up
        # and the live path file it (InviteChat), never in a 1:1 chat with
        # the room.
        if {!$roomCopy && !$gateway && ![IsMucChatJid $chatJid]
                && [$self InviteChat $msgNode] ne ""} {
            jlog debug "MAM: $chatJid's page holds the room's relayed invite; not filed as a 1:1 message"
            return [dict create verdict drop timestamp $ts]
        }
        # A room's traffic in a 1:1 page asked of the room's bare JID (a
        # host that opened the room as a contact's chat): a groupchat, or the
        # MUC/Sub event our archive keeps round one, is the room's, never a
        # 1:1 message with the room. The account catch-up and
        # the room's own walk file it under room?join.
        if {!$roomCopy && ![IsMucChatJid $chatJid]
                && ([xsearch $msgNode -get @type] eq "groupchat"
                    || [xsearch $msgNode event -ns http://jabber.org/protocol/pubsub#event \
                            items -get @node] in {urn:xmpp:mucsub:nodes:messages urn:xmpp:mucsub:nodes:subject})} {
            jlog debug "MAM: $chatJid's page holds a room's message; not filed as a 1:1 message"
            return [dict create verdict drop timestamp $ts]
        }
        # A contact's own archive (gwhistory) speaks for this chat alone: a
        # message between the contact and us, either way, and nothing else
        # (a result "from" a third JID, or to someone else, is never filed here).
        if {$gateway} {
            set me [jid norm [jid bare [$client cget -jid]]]
            set peer [jid norm [jid bare $chatJid]]
            set from [xsearch $msgNode -get @from]
            set to [xsearch $msgNode -get @to]
            set fromBare [if {[jid valid $from]} {jid norm [jid bare $from]}]
            set toBare [if {$to ne "" && [jid valid $to]} {jid norm [jid bare $to]}]
            set ok [expr {($fromBare eq $peer && $toBare in [list $me ""])
                || ($fromBare eq $me && $toBare in [list $peer ""])}]
            if {!$ok} {
                jlog warn "MAM: $peer's archive holds a message from '$from' to '$to'; dropped"
                return [dict create verdict drop timestamp $ts]
            }
        }
        # A 1:1 page of our own archive (asked `with` the chat's bare JID)
        # speaks for that chat alone, as a room's archive and a contact's
        # do above (libtacky issue #71): a message between us and anyone
        # else is never filed under it, whatever the archive answered. The
        # chat with oneself (Saved messages) holds our notes alone: a page
        # of it that brought a peer's messages and our replies to them filed
        # another chat's conversation there. Our own message with no `to`
        # as the archive kept it (Prosody's copy of a note to ourselves has
        # none) is the chat's, as the archive filed it.
        if {!$roomCopy && !$gateway && ![IsMucChatJid $chatJid]} {
            set me [jid norm [jid bare [$client cget -jid]]]
            set peer [jid norm [jid bare $chatJid]]
            set from [xsearch $msgNode -get @from]
            set rawTo [xsearch [lindex [xsearch $fwdNode message] 0] -get @to]
            set fromBare [expr {[jid valid $from] ? [jid norm [jid bare $from]] : ""}]
            set toBare [expr {$rawTo ne "" && [jid valid $rawTo] ? [jid norm [jid bare $rawTo]] : ""}]
            set ok [expr {$fromBare eq $me ? $toBare in [list $peer ""] : $fromBare eq $peer}]
            if {!$ok} {
                jlog warn "MAM: a page of $peer holds a message from '$from' to '$rawTo'; not filed there"
                return [dict create verdict drop timestamp $ts]
            }
        }
        # A copy of a row stored already -- the rows the catch-up's newest
        # page stored, which the walk comes to again, or a page walked a
        # second time -- is a duplicate by its archive id alone, told
        # before anything of the payload is read (Classify's verdict for
        # it would be the same: reconcile finds the row by that id). Not a
        # sealed placeholder's copy, which is read to open it in order; and
        # not a subscribed room's copy, keyed by the room's id inside it.
        set known ""
        # An archive's tombstone (XEP-0424/0425, ArchiveTombstone) stands
        # where the message was: the row with its archive id is retracted.
        # Only the archive this chat is paged against says so (the room's
        # for a room, ours for a 1:1 or a PM), never a MUC/Sub copy in ours
        # nor a contact's (gwhistory).
        set tomb [expr {$roomCopy || $gateway || $serverId eq "" ? "" : [ArchiveTombstone $msgNode]}]
        # A room's tombstone keeps nothing the message said: a
        # copy with a body is an occupant's message, whatever it carries.
        if {$tomb ne "" && [IsRoomChatJid $chatJid] && [xsearch $msgNode body -get body] ne ""} {
            set tomb ""
        }
        if {$tomb ne ""} {
            set v [$self TombstoneOnRow $chatJid $msgNode $serverId $ts $tsClock $tomb]
            if {$v ne ""} { return $v }
        }
        if {!$roomCopy && $serverId ne ""} {
            set known [$messagestore knownArchiveId $chatJid $serverId]
            # A 1:1 row holding the archive's id that is another message
            # took it from a live copy that named it (a forged element): the
            # id leaves that row, and this copy is no duplicate of it.
            if {$known ne "" && !$gateway && ![IsMucChatJid $chatJid]} {
                set originId [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id]
                if {$originId eq ""} { set originId [xsearch $msgNode -get @id] }
                set fromJid [NormalizeAuthorJid $chatJid [xsearch $msgNode -get @from]]
                if {[SidHolderDiffers [dict get $known origin_id] [dict get $known from_jid] \
                        $fromJid $originId]} {
                    jlog warn "MAM: $chatJid's row from [dict get $known from_jid] had\
                        the archive's id '$serverId' of a message from $fromJid; taken off it"
                    $messagestore demote $chatJid $serverId
                    set known ""
                }
            }
            if {$known ne "" && ![dict get $known sealed]} {
                # A room's row of ours filed as another's before the room
                # vouched for our occupant id (ArchivedOwnOrHold).
                if {[IsRoomChatJid $chatJid]} { $self ArchivedOwnOrHold $chatJid $serverId $msgNode }
                return [dict create verdict duplicate timestamp $ts \
                    stored_ts [dict get $known timestamp] clock $tsClock \
                    sid_filled 0 sealed 0]
            }
        }
        # The second archive copy of a message the server archived twice
        # (RearchivedRow) is a duplicate of the row the other copy made.
        if {$known eq "" && !$roomCopy && !$gateway && $serverId ne ""
                && ![IsMucChatJid $chatJid]} {
            set at [$self RearchivedRow $chatJid $serverId $msgNode $ts]
            if {$at ne ""} {
                jlog debug "MAM: $chatJid's archive copy '$serverId' is a second copy of the row at $at"
                return [dict create verdict duplicate timestamp $ts stored_ts $at \
                    clock $tsClock sid_filled 0 sealed 0]
            }
        }
        if {$roomCopy} {
            set inner [$self MucsubArchived $msgNode]
            if {$inner ne ""} { set msgNode $inner }
            set idArgs {}
            set from [xsearch $msgNode -get @from]
            if {![jid valid $from] || [jid bare $from] ne [jid bare [$client cget -jid]]} {
                set ownId [$self SubscribedOwnId [regsub {\?join$} $chatJid {}] $msgNode]
                if {$ownId ne ""} { set idArgs [list -own_id $ownId] }
            }
            set ids [$self ExtractEnvelopeIds $msgNode $chatJid {*}$idArgs]
        } else {
            set idArgs [list -server_id $serverId]
            # The room's copy of a send of ours still pending (the last
            # run's, never acked nor echoed): it comes from the room, so
            # nothing above names it ours, and it would be filed as a second
            # row beside the pending one, which the retry then sent again.
            # Its origin-id (or id) naming that pending row confirms it, as
            # the room's echo does live. And one from our own occupant --
            # another device of ours, or this one before a reinstall --
            # is ours by the occupant id the room vouches for, as the live
            # copy is (muc.tcl OnGroupchatMessage) and as the MUC/Sub
            # archive's is (SubscribedOwnId): the same row the live copy
            # makes, outgoing, its id its own, so a caption of ours that
            # came one way folds into a file of ours that came the other
            # (AttachAuthorOk).
            if {[IsRoomChatJid $chatJid]} {
                set ownId [$self PendingOwnIdOf $chatJid $msgNode]
                if {$ownId eq ""} { set ownId [$self ArchivedOwnIdOf $chatJid $msgNode] }
                if {$ownId ne ""} {
                    lappend idArgs -own_id $ownId
                } else {
                    $self ArchivedOwnOrHold $chatJid $serverId $msgNode
                }
            }
            set ids [$self ExtractEnvelopeIds $msgNode $chatJid {*}$idArgs]
            # A peer's 1:1 message whose row took another id by our account
            # from its live copy: the archive's id wins (adoptArchiveId),
            # and the copy then reconciles by it as any other does.
            if {!$gateway && $known eq "" && $serverId ne "" && [lindex $ids 1] eq ""
                    && ![IsMucChatJid $chatJid]} {
                set fromJid [NormalizeAuthorJid $chatJid [xsearch $msgNode -get @from]]
                set moved [$messagestore adoptArchiveId $chatJid $serverId [lindex $ids 2] $fromJid \
                    [xsearch $msgNode body -get body]]
                if {$moved ne ""} {
                    jlog warn "MAM: $chatJid's row from $fromJid had stanza-id\
                        '[lindex $moved 1]', the archive's is '$serverId'; taking the archive's"
                }
            }
        }
        # History, not live traffic (NickIsOurs).
        dict set msgNode archived 1
        # A tombstone of a message never stored here: a row of its own, a
        # tombstone already, where history would otherwise have a gap
        # (unless an id of it names a row after all: adoptArchiveId above).
        if {$tomb ne ""} {
            set v [$self TombstoneOnRow $chatJid $msgNode $serverId $ts $tsClock $tomb]
            if {$v ne ""} { return $v }
            set v [$self TombstoneOnOwnRow $chatJid $serverId $ts $tsClock $tomb $ids]
            if {$v ne ""} { return $v }
            return [$self TombstoneRow $chatJid $msgNode $ts $ids $tomb]
        }
        # A 1:1 or PM message of ours: its archive id goes onto our row if
        # the row has none (messagestore reconcile). A room's rows keep
        # theirs from the room's echo.
        set archivedOwn [expr {!$roomCopy && ![IsRoomChatJid $chatJid]
            && [lindex $ids 1] ne ""}]
        return [$self Classify $chatJid $msgNode $ts $ids $tsClock $archivedOwn]
    }

    # An archive tombstone ($tomb, ArchiveTombstone) for the row of $chatJid
    # holding archive id $serverId: that row retracted, by the moderator
    # and for the reason the room's archive gives (the retraction stamped
    # when the tombstone says, else at $ts), and the result a duplicate of
    # it, as the message's own copy would have been. "" when no row holds
    # the id. In a 1:1 or a PM our own archive is the server's word, for a
    # row of the tombstone's author alone: one holding the id from a copy
    # of another's that named it (a forged stanza-id) is not this message.
    # A row that reads retracted already is left as it is.
    method TombstoneOnRow {chatJid msgNode serverId ts tsClock tomb} {
        set known [$messagestore knownArchiveId $chatJid $serverId]
        if {$known eq ""} { return "" }
        set dup [dict create verdict duplicate timestamp $ts \
            stored_ts [dict get $known timestamp] clock $tsClock sid_filled 0 sealed 0]
        if {![IsRoomChatJid $chatJid]} {
            set fromJid [NormalizeAuthorJid $chatJid [xsearch $msgNode -get @from]]
            if {[SidHolderDiffers "" [dict get $known from_jid] $fromJid ""]} {
                if {[IsMucChatJid $chatJid]} {
                    jlog warn "MAM: $chatJid's tombstone '$serverId' from $fromJid names\
                        another's row; not applied"
                    return $dup
                }
                # A 1:1 row of another author took the archive's id from a
                # live copy that named it (a forged element): the id leaves
                # it, as the walk takes it off for any other copy, and the
                # tombstone is the message's whose id it is.
                jlog warn "MAM: $chatJid's row from [dict get $known from_jid] had\
                    the archive's id '$serverId' of a tombstone from $fromJid; taken off it"
                $messagestore demote $chatJid $serverId
                return ""
            }
        }
        set row [$messagestore rowAt $chatJid [dict get $known timestamp]]
        if {$row eq "" || [dict get $row retracted]} { return $dup }
        set at [dict get $tomb stamp]
        set at [expr {$at eq "" ? $ts : [$self FromServerClock $at]}]
        lassign [TombstoneModeration $chatJid $msgNode $tomb] by reason
        $self ApplyRetractVerdict $chatJid [dict create timestamp $at \
            target_id $serverId target_ts [dict get $known timestamp] \
            moderated_by $by reason $reason]
        return $dup
    }

    # An archive tombstone of a 1:1 message of ours whose row never got the
    # archive's id (its echo or ack lost): the row is found by our own id
    # (ExtractEnvelopeIds names one only for a stanza from our bare JID),
    # among our rows alone, and only one holding no other archive id.
    # Filed as a row of its own it was the store's duplicate of
    # ours, and the message stood. "" when there is none.
    method TombstoneOnOwnRow {chatJid serverId ts tsClock tomb ids} {
        if {[IsMucChatJid $chatJid]} { return "" }
        set ownId [lindex $ids 1]
        if {$ownId eq ""} { return "" }
        set rowTs [$messagestore ownTargetTs $chatJid $ownId]
        if {$rowTs eq ""} { return "" }
        set row [$messagestore rowAt $chatJid $rowTs]
        if {$row eq "" || [dict get $row server_id] ni [list "" $serverId]} { return "" }
        set dup [dict create verdict duplicate timestamp $ts \
            stored_ts $rowTs clock $tsClock sid_filled 0 sealed 0]
        if {[dict get $row retracted]} { return $dup }
        set at [dict get $tomb stamp]
        set at [expr {$at eq "" ? $ts : [$self FromServerClock $at]}]
        $self ApplyRetractVerdict $chatJid [dict create timestamp $at \
            target_id $ownId target_ts $rowTs moderated_by "" reason ""]
        return $dup
    }

    # The `new` verdict for an archive tombstone whose message is not
    # stored: a row of the author's with the archive's ids, retracted, the
    # room's moderator and reason on it, and nothing it said.
    method TombstoneRow {chatJid msgNode ts ids tomb} {
        lassign $ids serverId ownId originId
        lassign [TombstoneModeration $chatJid $msgNode $tomb] by reason
        set rawFrom [xsearch $msgNode -get @from]
        set msg [dict create timestamp $ts chat_jid $chatJid \
            from_jid [NormalizeAuthorJid $chatJid $rawFrom] \
            from_resource [SplitFromResource $chatJid $rawFrom] \
            body "" server_id $serverId own_id $ownId origin_id $originId \
            occupant_id [$self OccupantIdOf $msgNode] server_status "" \
            retracted 1 moderated_by $by retract_reason $reason]
        return [dict create verdict new timestamp $ts msg $msg]
    }

    # A 1:1 message the server archived twice: MongooseIM re-routes what a
    # closing session never acked and archives the re-routed stanza again,
    # under a new id, with the first copy's <stanza-id by=us/> still in it
    # (catchup-rooms-drop-while-walking on its rig). Each copy
    # has an archive id of its own, so neither finds the other's row by
    # it. The stamp of the row the other copy made, "" for none: the row
    # holding the inner stanza-id of this copy (the first copy's), or a
    # row whose stanza names this copy's archive id as its inner one (the
    # second copy's, stored first). Only the same message counts
    # (RearchivedSame): the same author, and the same origin-id or, with
    # none, the same body. An inner stanza-id is the server's word only
    # where it strips a sender's (ArchiveStanzaId), so one a peer forged
    # can name nothing but a message of its own with its own words. The
    # second way finds the pair only within one process's life: a copy
    # filed first, the client restarted, and the other copy read is a
    # second row still.
    method RearchivedRow {chatJid serverId msgNode ts} {
        set me [jid bare [$client cget -jid]]
        set inner ""
        foreach node [xsearch $msgNode stanza-id -ns urn:xmpp:sid:0] {
            set by [xsearch $node -get @by]
            if {$by ne "" && [jid matches-bare $by $me]} { set inner [xsearch $node -get @id] }
        }
        set from [xsearch $msgNode -get @from]
        if {$from eq "" || ![jid valid $from]} { return "" }
        set fromJid [NormalizeAuthorJid $chatJid $from]
        set originId [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id]
        if {$originId eq ""} { set originId [xsearch $msgNode -get @id] }
        set body [xsearch $msgNode body -get body]
        # The scan for a second copy stored first runs only in a chat where
        # this process has filed one whose first was not there (below):
        # it reads every row of the author near the stamp, and nearly every
        # archive copy is no first of anything.
        set scan [dict exists $RearchivedChats $chatJid]
        set rows [$messagestore rearchivedCandidates $chatJid $serverId $inner $fromJid $ts \
            $originId $body $scan]
        if {![llength $rows] && $inner ne "" && $inner ne $serverId} {
            dict set RearchivedChats $chatJid 1
        }
        foreach row $rows {
            set raw [dict get $row raw_xml]
            if {$raw ne ""} {
                # The row's own stanza names this copy's id as its inner
                # stanza-id by our account.
                if {[catch {::tacky::core::xml::parse "<w xmlns='jabber:client'>$raw</w>"} wrap]} continue
                set node [lindex [dict get $wrap children] 0]
                if {$node eq ""} continue
                set names 0
                foreach sid [xsearch $node stanza-id -ns urn:xmpp:sid:0] {
                    if {[xsearch $sid -get @id] eq $serverId
                            && [jid matches-bare [xsearch $sid -get @by] $me]} { set names 1 }
                }
                if {!$names} continue
            }
            if {[RearchivedSame $row $fromJid $originId $body]} { return [dict get $row timestamp] }
        }
        return ""
    }

    # The own id a room's archived groupchat message from our own occupant
    # gets: its @id (what the live copy's row has, ingestLive), else its
    # origin-id; "" when the room vouches for no occupant ids, ours is not
    # known yet, or the message is someone else's. Only the room's word
    # counts (OccupantIdOf): by nick alone, history may be whoever held it
    # before us (NickIsOurs).
    method ArchivedOwnIdOf {chatJid msgNode} {
        if {[xsearch $msgNode -get @type] ne "groupchat"} { return "" }
        set occ [$self OccupantIdOf $msgNode]
        if {$occ eq ""} { return "" }
        set myOcc [$self MyOccupantIdFor [regsub {\?join$} $chatJid {}]]
        if {$myOcc eq "" || $occ ne $myOcc} { return "" }
        set id [xsearch $msgNode -get @id]
        if {$id eq ""} { set id [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] }
        return $id
    }

    # A room's archived message that ArchivedOwnIdOf could not call ours
    # because the room had not vouched for occupant ids yet (its
    # disco#info not in: a gateway still loading answers `wait`) or our
    # own id there was not known yet (the page read before our 110
    # self-presence, or a MUX channel's before its room's join): its
    # archive id, the id it carries and its own id are held
    # (ProvisionalOwn) until both are in (SettleProvisionalOwn), and the
    # row is ours then if the id is ours, as its live copy would have been
    # (else a message written from another client of the account while
    # this one was away would show as someone else's). Where both are
    # in already, a row of ours the archive names again (a page read
    # before, its copy a duplicate now) is made ours (RemarkArchivedOwn).
    # The nick never decides: only the id the room vouches for does.
    method ArchivedOwnOrHold {chatJid serverId msgNode} {
        if {$serverId eq "" || [xsearch $msgNode -get @type] ne "groupchat"} return
        regsub {\?join$} $chatJid {} room
        set raw [stanza_occupant_id $msgNode]
        if {$raw eq ""} return
        set ownId [xsearch $msgNode -get @id]
        if {$ownId eq ""} { set ownId [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] }
        if {$ownId eq ""} return
        set occ [$self OccupantIdOf $msgNode]
        set myOcc [if {![catch {$self MyOccupantIdFor $room} o]} {string cat $o}]
        if {$occ ne "" && $myOcc ne ""} {
            if {$occ eq $myOcc} { $self RemarkArchivedOwn $chatJid $serverId $ownId $occ }
            return
        }
        # A room that answered without the feature vouches for none.
        if {![catch {$client muc RoomInfoOf $room} info] && [dict getdef $info fetched 0]
                && ![$client muc TrustsOccupantId $room]} return
        # Appended in place: a copy of the chat's list held here while the
        # dict took a new one rebuilt up to 3 * MaxProvisionalOwn ids per
        # archived message.
        if {[llength [dict getdef $ProvisionalOwn $chatJid {}]] >= 3 * $MaxProvisionalOwn} return
        dict lappend ProvisionalOwn $chatJid $serverId $raw $ownId
    }

    # The same for a room's live copy (muc.tcl OnGroupchatMessage: the
    # history its join replays, our other device's message): its row is
    # found by the room's stanza-id on it.
    method RoomCopyOwnOrHold {chatJid stanza} {
        regsub {\?join$} $chatJid {} room
        foreach sid [xsearch $stanza stanza-id -ns urn:xmpp:sid:0] {
            if {[jid matches-bare [xsearch $sid -get @by] $room]} {
                $self ArchivedOwnOrHold $chatJid [xsearch $sid -get @id] $stanza
                return
            }
        }
    }

    # The rooms whose ids came in since (the room's disco#info answered,
    # our self-presence, a MUX room's native join): each held message
    # (ArchivedOwnOrHold) of a room that vouches for occupant ids now and
    # whose id there is ours becomes ours; one of a room that still waits
    # stays held, one of a room that vouches for none is let go.
    method SettleProvisionalOwn {args} {
        dict for {chatJid held} $ProvisionalOwn {
            regsub {\?join$} $chatJid {} room
            if {[catch {$client muc TrustsOccupantId $room} trusted]} { set trusted 0 }
            if {!$trusted} {
                if {![catch {$client muc RoomInfoOf $room} info] && [dict getdef $info fetched 0]} {
                    dict unset ProvisionalOwn $chatJid
                }
                continue
            }
            set myOcc [if {![catch {$self MyOccupantIdFor $room} o]} {string cat $o}]
            if {$myOcc eq ""} continue
            dict unset ProvisionalOwn $chatJid
            foreach {serverId occ ownId} $held {
                if {$occ eq $myOcc} { $self RemarkArchivedOwn $chatJid $serverId $ownId $occ }
            }
        }
    }

    # The row of a room's archived message $serverId, filed as another's,
    # made ours: own id $ownId and occupant id $occ, outgoing, not unread;
    # the host hears it as a patch of the row (<Edited>) and the chat's
    # tail again. Nothing when no such row is another's, or a row of the
    # chat holds that own id already.
    method RemarkArchivedOwn {chatJid serverId ownId occ} {
        set ts [$messagestore markArchivedOwn $chatJid $serverId $ownId $occ]
        if {$ts eq ""} return
        jlog debug "MAM: $chatJid's archived '$serverId' is ours by our occupant id"
        $self EmitMessagePatch $chatJid $ts
        $self EmitTail $chatJid
    }

    # Whether a room's copy of a message ($chatJid room?join; its reflection
    # or its archive's) is ours: from the room, under our own nick, or our
    # own occupant id where the room vouches for one ($occ, the copy's).
    # Another occupant's copy carrying our origin-id (a hostile room) must
    # not give our row its ids, which SameAuthor would then let correct or
    # retract it.
    method RoomCopyOfOurs {chatJid msgNode occ} {
        if {![IsRoomChatJid $chatJid]
                || [catch {jid bare [xsearch $msgNode -get @from]} fb]} { return 0 }
        regsub {\?join$} $chatJid {} roomBare
        if {[jid norm $fb] ne [jid norm $roomBare]} { return 0 }
        set nick [jid resource [xsearch $msgNode -get @from]]
        set myNick [if {![catch {$self MyNickFor $roomBare} n]} {string cat $n}]
        set myOcc [if {![catch {$self MyOccupantIdFor $roomBare} o]} {string cat $o}]
        set byOcc [expr {$myOcc ne "" && $occ ne "" && $occ eq $myOcc}]
        expr {($myNick ne "" && $nick eq $myNick) || $byOcc}
    }

    # The own_id of the send of ours still pending in $chatJid that the
    # stanza's origin-id, or else its id, names; "" when it names none.
    # Only a copy that is ours (RoomCopyOfOurs: our nick, or our occupant
    # id): an origin-id is its sender's to choose (XEP-0359 §6), and
    # another occupant's archived message under the same id must not
    # confirm our row with their stanza-id and occupant id. A copy under
    # the nick the pending row went out under is ours too, though we hold
    # another nick now and the room has not vouched for its ids yet (else
    # it would be filed as a second row and RetrySend send the message
    # again).
    method PendingOwnIdOf {chatJid msgNode} {
        # A room with no send of ours pending, as nearly every one is at
        # nearly every result of its walk, is answered without the two
        # row reads below.
        if {![$messagestore hasPendingIn $chatJid]} { return "" }
        set ours [$self RoomCopyOfOurs $chatJid $msgNode [$self OccupantIdOf $msgNode]]
        if {!$ours && ![IsRoomChatJid $chatJid]} { return "" }
        set nick [jid resource [xsearch $msgNode -get @from]]
        foreach id [list [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] \
                [xsearch $msgNode -get @id]] {
            if {$id eq ""} continue
            set row [$messagestore rowByOwnId $chatJid $id]
            if {$row eq "" || [dict get $row server_status] ne "pending"} continue
            if {$ours || ($nick ne "" && [jid resource [dict get $row from_jid]] eq $nick)} {
                return $id
            }
        }
        return ""
    }

    # A MUC/Sub messages-node event as ejabberd archives it under the
    # subscriber's JID: <message from='room'><event xmlns=pubsub#event>
    # <items node='urn:xmpp:mucsub:nodes:messages'><item><message
    # type='groupchat' from='room/nick'/>. The inner groupchat when the
    # wrapper is that, comes from the bare JID of a room we are subscribed
    # to, and the inner one is from that room or an occupant of it; else "".
    method MucsubArchived {msgNode} {
        set from [xsearch $msgNode -get @from]
        if {![jid valid $from] || [jid resource $from] ne ""} { return "" }
        set items [lindex [xsearch $msgNode event -ns http://jabber.org/protocol/pubsub#event \
            items @node urn:xmpp:mucsub:nodes:messages] 0]
        if {$items eq ""} { return "" }
        set room [jid norm $from]
        if {[catch {$client muc Subscribed $room} sub] || !$sub} { return "" }
        set inner [$client ingressAddresses [lindex [xsearch $items item message] 0]]
        if {$inner eq "" || [xsearch $inner -get @type] ne "groupchat"} { return "" }
        set innerFrom [xsearch $inner -get @from]
        if {![jid valid $innerFrom] || [jid norm [jid bare $innerFrom]] ne $room} { return "" }
        return $inner
    }

    # The single ingestion core, shared by the live path (ingestLive) and
    # every MAM path (via ParseResultNode). Envelope-first: reconcile on the
    # ids BEFORE decrypting, so a known send is confirmed and a known citizen
    # flagged duplicate without a decrypt; only a genuinely new message is
    # decrypted and parsed. `ids` is the {serverId ownId originId} triple the
    # caller extracted (the sources differ in where each id comes from).
    # Returns one verdict; `timestamp` (server stamp) rides every verdict
    # so the MAM loops can reason over the true archive span:
    #   {verdict confirmed timestamp T reconciled V}  pending send echoed
    #   {verdict duplicate timestamp T stored_ts S clock C}
    #                      already a citizen at S; T on clock C
    #   {verdict drop      timestamp T}               new but displayless
    #   {verdict new       timestamp T msg M}         new, store M
    #   {verdict unreadable timestamp T seen S reason R msg M}
    #                      an OMEMO message this device cannot read
    #                      (omemo_unreadable): S 1 when a run counts it
    #                      already (then no R or M), else R its reason and
    #                      M its placeholder row (OnUnreadable, AbsorbRun)
    #   {verdict reaction  timestamp T ...}           XEP-0444 reaction
    #   {verdict opened    timestamp T stored_ts S inner V}
    #                      the copy of a row stored sealed (the peek's,
    #                      Open) read now: V its verdict (ApplyOpened)
    # A `new` verdict marked `sealed 1` stores a placeholder (unreadable
    # `sealed`) the walk opens in order, not an arrival.
    # $clock is the clock $ts is on, `server` or `local` (ingestLive,
    # ParseResultNode); a patch verdict carries it as `clock`. $archivedOwn
    # 1: the archive's copy of a 1:1 or PM message of ours (reconcile).
    method Classify {chatJid msgNode ts ids {clock server} {archivedOwn 0}} {
        # Read off the stanza as it came, outside any encryption
        # (docs/protocol/silent-0.md).
        set silent [IsSilent $msgNode]
        # An error stanza reports a failed delivery; it is never content.
        # What it echoes back describes the original message, so storing any
        # of it files another author's text into this chat. Above the patch
        # branches: an echoed <reactions> or <replace> would otherwise
        # rewrite a message already stored.
        if {[xsearch $msgNode -get @type] eq "error"} {
            return [dict create verdict drop timestamp $ts]
        }
        if {[$self SecretArchived $msgNode]} {
            return [dict create verdict drop timestamp $ts]
        }
        # A room relaying that someone declined our invite: live, muc claims
        # it first (<Decline>); the archive's copy would otherwise be filed
        # under the room's bare JID as a 1:1 chat with the room.
        if {[xsearch $msgNode x -ns http://jabber.org/protocol/muc#user decline -get node] ne ""
                && [jid resource [xsearch $msgNode -get @from]] eq ""} {
            return [dict create verdict drop timestamp $ts]
        }
        # A reaction, correction or retraction patches a stored row rather
        # than adding one, so it short-circuits reconcile/ParseMessage (a
        # <replace> carries a body and a <retract> may carry a fallback body,
        # either of which would otherwise store as a fresh message). It is
        # read off the node that vouches for it: the stanza itself when that
        # is cleartext -- the live 1:1 path, which tacky_omemo decrypted
        # upstream, arrives so -- and for one still sealed, which the MUC and
        # MAM paths hand in as the wire form, the decrypted node: under
        # XEP-0420 the patch lives inside the envelope, and an outer copy is
        # the server's to forge (omemo.tcl's SynthesisePlain). A sealed one is
        # therefore reconciled on its ids first, envelope-first as below, and
        # opened only once it is new.
        # A bodyless receipt or chat marker is a peer signal in the clear, and
        # live 1:1 ones never get here (OnMessage takes them first): this is
        # the archive's copy, which moves the same state -- the peer's
        # remote_status, or our read point for a marker of our own.
        # XEP-0466: a message naming a timer sets the chat's when it is the
        # newest to (ephemeral.tcl Observe), whatever else it is; read off
        # the stanza as it came, where our sends put it (outside any
        # encryption). A sealed one (the MUC, MAM and catch-up paths hand
        # in the wire form) is read once it is opened, below: a timer
        # inside an OMEMO 2 envelope (section 5) wins there, as on the live
        # path, and one beside the ciphertext still counts (omemo.tcl
        # EITHER_SIDE).
        set sealed [expr {[$client omemo FindEncrypted $msgNode] ne ""
            || ([$client has matrix] && [$client matrix Sealed $msgNode])}]
        set eph [ephemeral::parse $msgNode]
        if {$eph ne "" && !$sealed && [$client has ephemeral]} {
            $client ephemeral Observe $chatJid $msgNode $ts
            # The negotiation is the notice Observe wrote, not a message:
            # a bodiless one, or one whose body is only the fallback of
            # the change (a gateway's words for it), never stored itself.
            if {[ephemeral::negotiation $msgNode]} {
                return [dict create verdict drop timestamp $ts]
            }
        }
        set marker [$self ParseMarker $chatJid $msgNode $ts]
        if {$marker ne ""} { return $marker }
        # XEP-0483 (meetings.tcl): an invitation to an online meeting (an
        # XEP-0482 <invite/> with an <external/>, stored below as its body
        # fallback) or an answer naming one is told to the meetings module
        # too. A sealed one is told once it is opened (Open), its envelope's
        # and never what lies beside the ciphertext.
        if {!$sealed} { $self ObserveMeeting $chatJid $msgNode [lindex $ids 0] }
        # XEP-0482 answers to a call invite patch that invite's row, and are
        # never stored themselves; one naming no invite is dropped.
        foreach tag {accept reject retract left} {
            set node [xsearch $msgNode $tag -ns urn:xmpp:call-invites:0 -get node]
            if {$node eq ""} continue
            set id [xsearch $node -get @id]
            if {$id eq ""} { return [dict create verdict drop timestamp $ts] }
            set sender [$self resolveSender $chatJid $msgNode]
            return [dict create verdict call timestamp $ts tag $tag id $id \
                is_own [dict get $sender is_own] sender_id [dict get $sender sender_id] \
                from [xsearch $msgNode -get @from]]
        }
        if {!$sealed} {
            set patch [$self ParsePatch $chatJid $msgNode $ts $ids $clock]
            if {$patch ne ""} { return $patch }
        }
        lassign $ids serverId ownId originId
        # A live 1:1 copy whose stanza-id a row holds already is that row's
        # duplicate only when it is the same message: the same author and,
        # where both have one, the same origin-id. Otherwise the id is one
        # a peer chose (a forged element its server kept) to have its
        # message dropped as another's copy; it is stored without it, and
        # its archive copy gives it the archive's (adoptArchiveId).
        if {$serverId ne "" && ![dict getdef $msgNode archived 0]
                && ![IsMucChatJid $chatJid]} {
            set held [$messagestore serverIdAuthor $chatJid $serverId]
            if {$held ne ""} {
                set fromJid [NormalizeAuthorJid $chatJid [xsearch $msgNode -get @from]]
                if {[SidHolderDiffers {*}$held $fromJid $originId]} {
                    jlog warn "stanza-id: '$serverId' from $fromJid names another\
                        message in $chatJid; not taken"
                    set serverId ""
                    lset ids 0 ""
                }
            }
        }
        # Pass the echo's occupant-id (a room's XEP-0421 id) so confirming our own
        # send backfills it (the original send stored occupant_id empty).
        set occ [$self OccupantIdOf $msgNode]
        # A copy from the room itself (its reflection, its archive) may give
        # an acked send of ours the room's stanza-id (messagestore reconcile).
        set fromRoom [$self RoomCopyOfOurs $chatJid $msgNode $occ]
        set v [$messagestore reconcile $chatJid $serverId $ownId $originId $ts $occ $archivedOwn $fromRoom]
        switch [dict get $v verdict] {
            confirmed {
                return [dict create verdict confirmed \
                    timestamp $ts reconciled $v]
            }
            duplicate {
                if {$sealed && [dict getdef $v sealed 0]} {
                    # The peek's placeholder (Open) met again: opened in its
                    # turn by the walk's copy, or tried once more ahead of
                    # it by a later page; one still sealed is a duplicate.
                    set inner [$self Open $chatJid $msgNode $ts $ids $clock $silent $eph $sealed]
                    if {[dict get $inner verdict] ne "new" || ![dict getdef $inner sealed 0]} {
                        return [dict create verdict opened timestamp $ts \
                            stored_ts [dict get $v stored_ts] clock $clock inner $inner]
                    }
                }
                return [dict create verdict duplicate timestamp $ts \
                    stored_ts [dict get $v stored_ts] clock $clock \
                    sid_filled [dict getdef $v sid_filled 0] \
                    sealed [dict getdef $v sealed 0]]
            }
        }
        # A message the user deleted here (`delete`): its copy -- the
        # archive's, a carbon, a room's reflection -- is known and dropped
        # before anything is opened. By its stanza-id or our own id here; by
        # an origin-id, which only its author names, once it is parsed
        # (messagestore store).
        if {[$messagestore isDeleted $chatJid $serverId $ownId ""]} {
            return [dict create verdict drop timestamp $ts]
        }
        # A scheduled message of ours that its scheduler released (a carbon,
        # the archive's copy): the row this device holds, plaintext and all,
        # becomes the history's, matched by origin-id before anything is
        # decrypted, so no message key is used twice (schedule.tcl Released).
        if {$originId ne "" || $ownId ne ""} {
            set held [$client schedule Released $chatJid $msgNode $ts $serverId $ownId $originId]
            if {$held ne ""} {
                return [dict create verdict new timestamp $ts msg $held]
            }
        }

        return [$self Open $chatJid $msgNode $ts $ids $clock $silent $eph $sealed]
    }

    # A message carrying XEP-0482 call-invites elements, told to meetings.tcl
    # (Classify, Open).
    # $serverId is the archive's stanza-id Classify trusted (a room's names
    # an invitation there, XEP-0482 0.1.0 section 3.1).
    method ObserveMeeting {chatJid msgNode {serverId ""}} {
        if {![$client has meetings]
                || ![llength [xsearch $msgNode * -ns urn:xmpp:call-invites:0]]} return
        set sender [$self resolveSender $chatJid $msgNode]
        if {[catch {$client meetings Observe $chatJid $msgNode \
                [dict get $sender is_own] $LiveUndelayed $serverId} err]} {
            jlog warn "meetings: $err"
        }
    }

    # Classify past the ids: a message no row holds yet, opened and parsed
    # into its verdict ($silent, $eph and $sealed as Classify read them off
    # the stanza). Also the reading of a row the peek stored sealed
    # (Classify's `opened`): the archive's copy of it brought again, in
    # order by the walk or ahead of it by another peek, which is then
    # sealed once more (a `new` verdict marked `sealed`) or opened.
    method Open {chatJid msgNode ts ids clock silent eph sealed} {
        lassign $ids serverId ownId originId
        # A sealed message a run counts already is not opened again: the
        # archive's page walked a second time, its side effects (a heal, a
        # key exchange answered) had on the first.
        if {$sealed && [$messagestore isAbsorbed $chatJid $serverId]} {
            return [dict create verdict unreadable timestamp $ts seen 1]
        }
        # decryptForwarded yields a synthesised plaintext stanza, or the
        # original on failure / when already plaintext (the live path is
        # decrypted upstream, so this is a no-op there); ParseMessage returns
        # "" for a displayless one.
        set wireNode $msgNode
        # A Matrix event (matrix.tcl) opened first: a plaintext node, a
        # placeholder waiting for its key, or "" for what is no row.
        if {[$client has matrix]} {
            set msgNode [$client matrix decryptForwarded $msgNode $ts]
            if {$msgNode eq ""} {
                return [dict create verdict drop timestamp $ts]
            }
            # A Megolm event's row is known by its event id, which the
            # opened node carries as its origin-id: between XMPP accounts
            # that is "$" and the stanza's own origin-id (megolm-0 §6), not
            # the wire's, and the live path files it so. The archive's copy
            # must be the same row under the same id, or a key that comes
            # after its event (always so at a catch-up, where the sender's
            # keys are read first) finds no row to open.
            if {[dict exists $msgNode matrix_decrypted]} {
                set megolmId [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id]
                if {$megolmId ne ""} { set originId $megolmId }
            }
            if {[dict getdef $msgNode matrix_unreadable ""] ne ""} {
                set msg [$self ParseMessage $msgNode \
                    -chat_jid $chatJid -timestamp $ts \
                    -server_id $serverId -own_id $ownId -origin_id $originId]
                if {$msg eq ""} {
                    return [dict create verdict drop timestamp $ts]
                }
                dict set msg unreadable [dict get $msgNode matrix_unreadable]
                return [dict create verdict new timestamp $ts msg $msg]
            }
        }
        set msgNode [$client omemo decryptForwarded $msgNode $ts \
            [expr {[$self DecryptPhase] eq "peek" ? "peek" : $FirstWalkLive}]]
        if {$msgNode eq ""} {
            return [dict create verdict drop timestamp $ts]
        }
        # The sealed message's timer, as it was opened (above).
        if {$sealed} {
            set opened [ephemeral::parse $msgNode]
            set named [expr {$opened ne "" ? $msgNode : $wireNode}]
            if {$opened ne ""} { set eph $opened }
            if {$eph ne "" && [$client has ephemeral]} {
                $client ephemeral Observe $chatJid $named $ts
                if {[ephemeral::negotiation $named]} {
                    return [dict create verdict drop timestamp $ts]
                }
            }
        }
        if {$sealed} { $self ObserveMeeting $chatJid $msgNode $serverId }
        # XEP-0491 (webxdc.tcl): an app's state update or realtime data,
        # read as it was opened, is the instance's and never a row.
        if {[$client has webxdc]
                && [$client webxdc Observe $chatJid $msgNode $ts $ids $LiveUndelayed]} {
            return [dict create verdict drop timestamp $ts]
        }
        # Read ahead of its turn and not opened (omemo_sealed, the peek):
        # its row is a placeholder with the stanza as it came, never a
        # verdict on what this device can read; the walk's copy, in order,
        # opens it in place (ApplyOpened). Marked `sealed` for the page not
        # to count it as an arrival.
        if {[dict exists $msgNode omemo_sealed]} {
            set msg [$self ParseMessage $msgNode \
                -chat_jid $chatJid -timestamp $ts \
                -server_id $serverId -own_id $ownId -origin_id $originId]
            if {$msg eq ""} {
                return [dict create verdict drop timestamp $ts]
            }
            dict set msg unreadable sealed
            dict set msg raw_xml [::tacky::core::xml::write $wireNode]
            if {$silent} { dict set msg silent 1 }
            dict set msg eph_ttl 0
            return [dict create verdict new timestamp $ts msg $msg sealed 1]
        }
        set why [dict getdef $msgNode omemo_unreadable ""]
        if {$why ne ""} {
            # A shared pin's marker beside a 0.3 ciphertext this device
            # cannot open is no row either (chats.tcl; the marker is
            # pointer enough, the fallback text not worth a placeholder).
            if {[llength [xsearch $msgNode pin -ns https://ns.another.im/pin/0]]} {
                return [dict create verdict drop timestamp $ts]
            }
            if {[$messagestore isAbsorbed $chatJid $serverId]} {
                return [dict create verdict unreadable timestamp $ts seen 1]
            }
            set msg [$self ParseMessage $msgNode \
                -chat_jid $chatJid -timestamp $ts \
                -server_id $serverId -own_id $ownId -origin_id $originId]
            if {$msg eq ""} {
                return [dict create verdict drop timestamp $ts]
            }
            dict set msg unreadable $why
            if {$silent} { dict set msg silent 1 }
            dict set msg eph_ttl [expr {$eph eq "" ? 0 : $eph}]
            return [dict create verdict unreadable timestamp $ts seen 0 reason $why msg $msg]
        }
        if {$sealed} {
            set patch [$self ParsePatch $chatJid $msgNode $ts $ids $clock]
            if {$patch ne ""} { return $patch }
        }
        set msg [$self ParseMessage $msgNode \
            -chat_jid $chatJid -timestamp $ts \
            -server_id $serverId -own_id $ownId -origin_id $originId]
        if {$msg eq ""} {
            return [dict create verdict drop timestamp $ts]
        }
        if {$silent} { dict set msg silent 1 }
        dict set msg eph_ttl [expr {$eph eq "" ? 0 : $eph}]
        return [dict create verdict new timestamp $ts msg $msg]
    }

    # The patch verdict a (decrypted) node carries -- reaction, edit or
    # retract, in that order of precedence -- or "" for none. `timestamp`
    # keeps the verdicts uniform with the others so the MAM parsed-list
    # consumers (SweepFetchedRange / PlaceFarEdgeHole) can span them; for a
    # reaction or a correction it is also the LWW ts, on `clock` ($clock,
    # as Classify has it). `ids` is the stanza's own
    # {serverId ownId originId}: a correction's ids become aliases of the
    # message it corrects (message_alias), so a later correction naming this
    # one reaches the original.
    #
    # A correction or retraction whose target is not stored yet -- a page of
    # the archive walked backwards brings it before the message it patches
    # -- is a verdict with `pending 1`: kept in message_patch, keyed by the id
    # it names, never stored as a message of its own, and applied (with the
    # same authorisation, against the row then) when a row carrying that id
    # is stored (OnInserted).
    method ParsePatch {chatJid msgNode ts {ids {}} {clock server}} {
        # A shared pin's marker (https://ns.another.im/pin/0, chats.tcl): pin state of
        # the message it names, never a row of its own, its fallback body
        # included; one its sender may not set is dropped there.
        if {[llength [xsearch $msgNode pin -ns https://ns.another.im/pin/0]]} {
            if {![$client has chats]} { return [dict create verdict drop timestamp $ts] }
            lassign $ids serverId ownId originId
            set markerId [lindex [lmap c [list $originId $ownId $serverId \
                [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] \
                [xsearch $msgNode -get @id]] { if {$c eq ""} continue; set c }] 0]
            return [$client chats SharedPinVerdict $chatJid $msgNode $ts $markerId $clock]
        }
        set reaction [$self ParseReaction $chatJid $msgNode]
        if {$reaction ne ""} {
            return [dict create verdict reaction timestamp $ts clock $clock {*}$reaction]
        }
        set edit [$self ParseCorrection $chatJid $msgNode $ids]
        if {[dict exists $edit drop]} {
            return [dict create verdict drop timestamp $ts]
        }
        if {$edit ne ""} {
            return [dict create verdict edit timestamp $ts clock $clock {*}$edit]
        }
        set retract [$self ParseRetraction $chatJid $msgNode]
        if {[dict exists $retract drop]} {
            return [dict create verdict drop timestamp $ts]
        }
        if {$retract ne ""} {
            return [dict create verdict retract timestamp $ts {*}$retract]
        }
        set sources [$self ParseLateSources $chatJid $msgNode]
        if {$sources ne ""} {
            return [dict create verdict sources timestamp $ts {*}$sources]
        }
        return ""
    }

    # Extract an XEP-0444 reaction from a <message> node into a descriptor,
    # or "" when the stanza carries no reactions. Resolves reactor identity
    # per chat kind: 1:1 uses the bare sender jid; MUC uses the XEP-0421
    # occupant-id (fail-closed - a groupchat reaction with no occupant-id
    # that isn't our own is dropped, but in a room that vouches for none a
    # live one is keyed by its present occupant's nick, as XEP-0444 has it
    # there). Own-detection and our own key are
    # resolveSender's: our occupant-id where the room vouches for one, our
    # nick where it does not (OwnReactionSenderId). `emojis` is the
    # reactor's full set ('' = retracted).
    method ParseReaction {chatJid msgNode} {
        set rxNode [lindex [xsearch $msgNode reactions -ns urn:xmpp:reactions:0] 0]
        if {$rxNode eq ""} { return "" }
        set targetId [xsearch $rxNode -get @id]
        if {$targetId eq ""} { return "" }
        # XEP-0444 §3: each <reaction/> is one emoji. One that is not -- a
        # word, two emoji, a kilobyte -- is dropped, the rest of the set
        # kept; and a set is at most MaxReactions of them.
        set emojis {}
        foreach e [xsearch $rxNode reaction -gather body] {
            if {[reaction_is_one_emoji $e] && $e ni $emojis} { lappend emojis $e }
        }
        set emojis [lrange $emojis 0 [expr {$MaxReactions - 1}]]
        set sender [$self resolveSender $chatJid $msgNode]
        set senderId [dict get $sender sender_id]
        set isOwn [dict get $sender is_own]
        # Fail-closed: a remote MUC reaction with no occupant-id has no
        # stable identity to attribute it to, so drop it.
        if {!$isOwn && $senderId eq ""} { return "" }
        if {[IsMucChatJid $chatJid]} {
            set senderLabel [jid resource [xsearch $msgNode -get @from]]
        } else {
            set senderLabel $senderId
        }
        return [dict create target_id $targetId sender_id $senderId \
            sender_label $senderLabel is_own $isOwn emojis $emojis]
    }

    # Resolve who sent a stanza into {sender_id is_own}. sender_id is the
    # stable identity to key/compare on: bare jid in 1:1, XEP-0421
    # occupant-id in a MUC. is_own carries the fail-open-to-nick policy, so
    # it is not derivable from sender_id alone (in a non-0421 room every
    # occupant-id is "", including ours). The display label is a per-feature
    # concern the caller attaches from the nick it already holds.
    method resolveSender {chatJid msgNode} {
        set rawFrom [xsearch $msgNode -get @from]
        if {![IsMucChatJid $chatJid]} {
            set bare [jid norm [jid bare $rawFrom]]
            return [dict create sender_id $bare \
                is_own [expr {$bare eq [jid bare [$client cget -jid]]}]]
        }
        regsub {\?join$} $chatJid {} roomJid
        set roomJid [jid bare $roomJid]
        set occ [$self OccupantIdOf $msgNode]
        set myOcc [$self MyOccupantIdFor $roomJid]
        set nick [jid resource $rawFrom]
        # As muc.tcl's OnGroupchatMessage: a stanza with an occupant-id is
        # ours only by that id, and never while ours is unknown (nick
        # equality would let another occupant take our nick) unless the
        # room shows the live sender's real JID (OwnByRealJid); without
        # one, by that JID, else by nick.
        set byJid ""
        catch {set byJid [$client muc OwnByRealJid $roomJid $nick $msgNode]}
        if {$occ ne "" && $myOcc ne ""} {
            set isOwn [expr {$occ eq $myOcc}]
        } elseif {$byJid ne ""} {
            set isOwn $byJid
        } elseif {$occ ne ""} {
            set isOwn 0
        } else {
            set myNick [$self MyNickFor $roomJid]
            set isOwn [expr {$myNick ne "" && $nick eq $myNick
                && [$self NickIsOurs $chatJid $msgNode]}]
        }
        # Key on the occupant-id whenever the stanza carries one (stable, ours
        # and peers'); else our nick for our own row (fail-open); else, in a
        # room that vouches for no occupant ids, the nick of an occupant
        # present now when the stanza is live (LiveNickSender: XEP-0308 §5,
        # XEP-0424 and XEP-0444 go by the full JID there); else "" - a
        # remote sender with no stable identity, which the caller drops.
        # A room's live stanza with an occupant-id also says since when its
        # nick has been that occupant's (nick_since): a row the room
        # stamped no id on (read before its disco#info answered) is
        # matched by that nick, as in a room that vouches for none.
        set since ""
        if {$occ ne ""} {
            set senderId $occ
            if {!$isOwn && [IsRoomChatJid $chatJid]} {
                set nickSince [$self LiveNickSender $roomJid $nick $msgNode 1]
            }
        } elseif {$isOwn} {
            set senderId $nick
        } else {
            set since [$self LiveNickSender $roomJid $nick $msgNode]
            set senderId [if {$since ne ""} {string cat $nick} else {string cat ""}]
        }
        set d [dict create sender_id $senderId is_own $isOwn]
        if {$since ne ""} { dict set d here_since $since }
        if {[info exists nickSince] && $nickSince ne ""} {
            dict set d nick $nick
            dict set d nick_since $nickSince
        }
        return $d
    }

    # When the occupant now in $roomJid under $nick came in (muc.tcl
    # here_since), where $msgNode is a live stanza (no <delay/>, not the
    # archive's) of a room that vouches for no occupant ids; else "". Live,
    # a nick is one occupant's, and that occupant has been the same one
    # since then: XEP-0308 §5 lets a room's correction go by the nick for a
    # message received since its sender joined, and no earlier one (a nick
    # left and taken again is somebody else). History and the archive
    # cannot say who held the nick, and stay dropped. $anyRoom 1 asks it
    # of a room that vouches for ids too (resolveSender's nick_since).
    method LiveNickSender {roomJid nick msgNode {anyRoom 0}} {
        if {$nick eq "" || [dict getdef $msgNode archived 0]
                || [llength [xsearch $msgNode delay -ns urn:xmpp:delay]]} { return "" }
        if {!$anyRoom && ([catch {$client muc TrustsOccupantId $roomJid} t] || $t)} { return "" }
        if {[catch {$client muc HereSince -jid $roomJid -nick $nick} since]} { return "" }
        return $since
    }

    # Whether a room's stanza with no occupant-id to go by, from the nick we
    # hold, is ours. Live it is: nicks are unique among those present. But
    # history -- a room's replay on join (<delay/>) or its archive
    # (ParseResultNode marks the node `archived`) -- may be whoever held the
    # nick before us, and is ours only when its origin-id or id names a send
    # of ours stored in that chat.
    method NickIsOurs {chatJid msgNode} {
        if {![dict getdef $msgNode archived 0]
                && ![llength [xsearch $msgNode delay -ns urn:xmpp:delay]]} { return 1 }
        foreach id [list [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] \
                [xsearch $msgNode -get @id]] {
            if {$id ne "" && [$messagestore rowByOwnId $chatJid $id] ne ""} { return 1 }
        }
        return 0
    }

    # Authorization fields of a stored target message, matched by its wire id
    # (the id-triple): {occupant_id from_jid isOwn encryption sender_fp}, where
    # isOwn is whether the target is our own send (own_id set). Returns "" when
    # none is stored.
    method TargetAuthFields {chatJid targetId} {
        set row [$messagestore rowByTarget $chatJid $targetId]
        if {$row eq ""} { return "" }
        return [list [dict get $row occupant_id] [dict get $row from_jid] \
            [expr {[dict get $row own_id] ne ""}] [dict get $row encryption] \
            [dict get $row sender_fp]]
    }

    # True iff a stanza from $chatJid may correct/retract a stored target:
    # same occupant-id in a room, the same occupant JID in a room's private
    # chat (and the same occupant-id where both carry one), same bare jid
    # in 1:1. `sender` is a
    # resolveSender dict for the incoming stanza. Also authorizes our own
    # correction of our own message via is_own - our sent messages may carry
    # no stored occupant_id yet (backfilled only when their echo confirms).
    # In a room that vouches for no occupant ids (resolveSender's
    # here_since), the same nick on a row that came in no earlier than its
    # sender did ($targetTs, the row's timestamp).
    method SameAuthor {chatJid sender targetOcc targetFrom targetOwn {targetTs ""}} {
        if {[dict get $sender is_own] && $targetOwn} { return 1 }
        if {[IsMucChatJid $chatJid] && ![IsRoomChatJid $chatJid]} {
            # A room's private chat (room/nick): all of it is the one
            # occupant JID the chat is, which the room may stamp no
            # occupant-id on (XEP-0308 §5: the same full JID), so a
            # correction from that JID patches the partner's row, and one
            # carrying an occupant-id must carry the row's when it has one.
            # From our own bare JID (a carbon of our other device's) it
            # patches ours alone.
            set from [dict getdef $sender from ""]
            if {![jid valid $from]} { return 0 }
            if {[jid norm [jid bare $from]] eq [jid norm [jid bare [$client cget -jid]]]} {
                return $targetOwn
            }
            if {$targetOwn || [jid norm $from] ne [jid norm $targetFrom]} { return 0 }
            set sid [dict get $sender sender_id]
            if {![dict exists $sender here_since] && $sid ne "" && $targetOcc ne ""} {
                return [expr {$sid eq $targetOcc}]
            }
            return 1
        }
        if {[IsMucChatJid $chatJid]} {
            set sid [dict get $sender sender_id]
            if {[dict exists $sender here_since]} {
                return [expr {$sid ne "" && $targetOcc eq "" && !$targetOwn
                    && $targetTs ne "" && $targetTs >= [dict get $sender here_since]
                    && [jid resource $targetFrom] eq $sid}]
            }
            if {$targetOcc eq "" && !$targetOwn && [dict exists $sender nick_since]} {
                # A row with no occupant-id in a room that vouches for them:
                # the occupant present under its nick since before it came.
                return [expr {$targetTs ne "" && $targetTs >= [dict get $sender nick_since]
                    && [jid resource $targetFrom] eq [dict get $sender nick]}]
            }
            return [expr {$sid ne "" && $sid eq $targetOcc}]
        }
        set from [jid bare [dict get $sender from]]
        return [expr {$from eq [jid bare $targetFrom]}]
    }

    # Extract an XEP-0308 correction into {target_id new_body raw_xml ...},
    # or "" when the stanza carries none or the sender may not correct the
    # target; `pending 1` when the target is not stored yet (ParsePatch);
    # {drop 1} for a room correction from another occupant with no
    # occupant-id (XEP-0421) and no live nick to go by (resolveSender's
    # LiveNickSender), which nothing ties to the original's author:
    # stored as a message of its own it showed the corrected text twice. Both
    # the <replace> and the body are read off the decrypted node: under
    # OMEMO 2 the hint travels inside the SCE envelope and an outer one is not
    # the sender's word, so omemo.tcl's SynthesisePlain drops it (keeping it
    # only for the legacy profile, which has nowhere else to put it). Reading
    # the wire stanza here would take it back.
    method ParseCorrection {chatJid msgNode {ids {}}} {
        set plainNode [$client omemo decryptForwarded $msgNode]
        set rep [lindex [xsearch $plainNode replace \
            -ns urn:xmpp:message-correct:0] 0]
        if {$rep eq ""} { return "" }
        set targetId [xsearch $rep -get @id]
        if {$targetId eq ""} { return "" }
        # No <body> is no correction (a key transport, say); an empty one
        # corrects the message to empty.
        if {![HasBody $plainNode]} { return "" }
        set body [xsearch $plainNode body -get body]
        set wireBody $body
        lassign [reply::parse $plainNode] replyId replyTo
        # Whether the corrected words hold no quote of the reply's left for
        # a host to strip (Message.reply_fallback): a
        # correction with no <reply/> carries no reply fallback at all, so a
        # quote at its start is the sender's own; one with <reply/> holds
        # none when its marked range went (ReplyBody) or when it marks an
        # empty one (ours since 1.3.1: its words are what the composer
        # held), and an unmarked quote stays the host's to strip.
        set replyFallback 1
        if {$replyId ne ""} {
            set body [ReplyBody $plainNode $body]
            set ranges [reply::fallback_ranges $plainNode $wireBody urn:xmpp:reply:0]
            if {($body eq $wireBody || ![llength $ranges])
                    && !(![llength $ranges] && [reply::fallback_explicit $plainNode])} {
                set replyFallback 0
            }
        }
        # What the correction carries besides words: a
        # place (a live location's move), a card, a poll (its close, a gateway's results), spans; each replaces the
        # row's. A live move or a poll's new tally keeps no revision.
        # ... and only where the words are the content's own rendering (a
        # geo: URI for a place, the poll's fallback, marked whole or under
        # its mark): a correction that rewrites the text beside the same
        # poll or place is a revision of what was said.
        set columns {}
        set norevision 0
        if {[llength [xsearch $plainNode geoloc -ns http://jabber.org/protocol/geoloc]]} {
            set loc [ParseLocation $plainNode $body]
            if {$loc ne ""} {
                dict set columns location $loc
                if {[dict exists $loc live_until] && ($body eq [LocationBody $loc]
                        || [regexp {^geo:[-+0-9.]+,[-+0-9.]+(;[^\s]*)?$} [string trim $body]])} {
                    set norevision 1
                }
            } elseif {[regexp {^geo:[-+0-9.]+,[-+0-9.]+(;[^\s]*)?$} [string trim $body]]} {
                # A move to a place that is none (out of range): its words
                # are only that place's geo: URI, and taking them would put
                # a body beside the row's place that is not it. The move is dropped
                # whole.
                return [dict create drop 1]
            }
        }
        set card [content::parse_contact $plainNode]
        if {$card ne ""} { dict set columns contact $card }
        if {[$client has polls]} {
            set poll [$client polls ParsePoll $plainNode]
            if {$poll ne "" && ![dict exists $poll closes]} {
                dict set columns poll $poll
                if {[WholeFallbackFor $plainNode urn:fluux:poll:0] || [string match "📊 *" $body]} {
                    set norevision 1
                }
            }
        }
        # XEP-0439: a correction carries the message's whole set of actions
        # and responses (a bot editing its keyboard); none takes them away.
        # Their fallback lines go from the words as the message's do.
        set quick [expr {[IsRoomChatJid $chatJid] ? "" : [ParseQuick $plainNode]}]
        set quickFors [expr {$quick ne "" ? "urn:xmpp:tmp:quick-response" : ""}]
        dict set columns quick $quick
        if {[llength [xsearch $plainNode spans -ns https://ns.another.im/spans/0]]
                || [llength [xsearch $plainNode markup -ns urn:xmpp:markup:0]]} {
            set fbR [reply::fallback_ranges $plainNode $wireBody \
                [list urn:xmpp:reply:0 https://ns.another.im/spans/0 {*}$quickFors]]
            dict set columns spans [concat [content::parse_spans $plainNode $wireBody $fbR] \
                [content::parse_markup $plainNode $wireBody $fbR]]
            set body [reply::strip_ranges $wireBody $fbR]
        } else {
            if {$quickFors ne ""} {
                set fbR [reply::fallback_ranges $plainNode $wireBody \
                    [list {*}[expr {$replyId ne "" ? "urn:xmpp:reply:0" : ""}] $quickFors]]
                if {[llength $fbR]} { set body [reply::strip_ranges $wireBody $fbR] }
            }
            if {![dict exists $columns poll] && ![dict exists $columns location]} {
                # Words corrected with no spans or markup lose the old ones.
                dict set columns spans ""
            }
        }
        if {$quick ne ""} { set body [string trimright $body] }
        # A quote of the replied-to message left at the start, as in
        # ParseMessage (reply::echo_len); not under spans, which index the
        # words as they are.
        if {$replyId ne "" && $quick eq "" && [dict getdef $columns spans ""] eq ""} {
            set n [reply::echo_len $body [$self ReplyTargetText $chatJid $replyId $replyTo]]
            if {$n > 0} {
                set body [string range $body $n end]
                set replyFallback 1
            }
        }
        set sender [$self resolveSender $chatJid $msgNode]
        if {[IsRoomChatJid $chatJid] && ![dict get $sender is_own]
                && [dict get $sender sender_id] eq ""} {
            return [dict create drop 1]
        }
        dict set sender from [xsearch $msgNode -get @from]
        set enc [OpenedBy $plainNode]
        set senderFp [dict getdef $plainNode sender_fp ""]
        set corr [dict create target_id $targetId new_body $body \
            columns $columns norevision $norevision reply_fallback $replyFallback \
            encryption $enc sender_fp $senderFp sender $sender \
            omemo_profiles [dict getdef $plainNode omemo_profile ""] \
            alias_ids [lsort -unique [lsearch -all -inline -not -exact $ids ""]] \
            raw_xml [::tacky::core::xml::write $plainNode]]
        lassign [$self PatchTarget $chatJid edit $corr] found row
        if {!$found} {
            dict set corr pending 1
            return $corr
        }
        if {$row eq ""} {
            # Not its author's to correct. A peer's refused correction stays a
            # message of its own (its words are theirs), but one from our own
            # other device naming a message we did not write (a peer's live
            # share, say) would become an outgoing row of words we never sent
            # as a message: XEP-0308 lets only the author correct, so it is
            # dropped.
            if {[dict get $sender is_own]} {
                jlog inform "correction of '$targetId' in $chatJid from [dict get $sender from] dropped: our own device naming a message not ours"
                return [dict create drop 1]
            }
            return ""
        }
        dict set corr target_ts [dict get $row timestamp]
        return $corr
    }

    # The stored row a correction or retraction ($kind edit|retract, the
    # parsed dict $patch) lands on, as {found row}. found is 0 when no
    # message carries the id it names, so it waits for one (pending). Else
    # row is the first of the messages the id names (rowsByTarget) that the
    # patch's author may patch -- an origin-id is the sender's to choose, so
    # two authors' rows can share one -- or "" when there is none. The
    # room's moderation names the room's stanza-id, which no occupant
    # chooses: when no row carries it (RetractionAllowed), it waits too.
    method PatchTarget {chatJid kind patch} {
        set rows [$messagestore rowsByTarget $chatJid [dict get $patch target_id]]
        if {![llength $rows]} { return {0 ""} }
        foreach row $rows {
            if {$kind eq "edit"
                    ? [$self CorrectionAllowed $chatJid $patch $row]
                    : [$self RetractionAllowed $chatJid $patch $row]} {
                return [list 1 $row]
            }
        }
        if {$kind eq "retract" && [IsRoomChatJid $chatJid]
                && [jid resource [dict get $patch from]] eq ""} {
            return {0 ""}
        }
        return {1 ""}
    }

    # Whether a correction (ParseCorrection's dict) may rewrite a stored row:
    # the same author (SameAuthor), and -- since authorship is
    # server-asserted -- the target's protection: no cleartext rewrite of an
    # encrypted row, and the same sender identity when the target names one.
    # Otherwise the server could swap an e2ee body and leave the padlock on it.
    method CorrectionAllowed {chatJid corr row} {
        if {![$self SameAuthor $chatJid [dict get $corr sender] \
                [dict get $row occupant_id] [dict get $row from_jid] \
                [expr {[dict get $row own_id] ne ""}] [dict get $row timestamp]]} {
            return 0
        }
        # `mls`: a 1.3 beta's row (MLS is not in 1.3), corrected by nothing.
        if {[dict get $row encryption] in {omemo matrix openpgp mls}
                && [dict get $corr encryption] ne [dict get $row encryption]} { return 0 }
        # A Matrix row opened from the key backup (sender_fp `backup`)
        # names no identity.
        set targetFp [dict get $row sender_fp]
        if {$targetFp ni {"" backup} && [dict get $corr sender_fp] ne $targetFp} { return 0 }
        return 1
    }

    # Extract an XEP-0424/0425 retraction into {target_id from sender
    # moderated_by reason}, or "" when the stanza carries none; `pending 1`
    # when the target is not stored yet (ParsePatch); {drop 1} when its
    # sender may not retract the message it names. That one is no message
    # either: XEP-0424 6.1 says a <body/> beside a <retract/> is never shown,
    # fallback or not, and stored as a row of its own a refused retraction
    # would put its fallback text in the chat.
    # Two forms: <retract> (a sender's own, or in a room the moderated
    # broadcast with <moderated by/> and <reason/> inside), and in a room the
    # legacy urn:xmpp:message-moderate:0 one inside a fastened <apply-to/>;
    # that one outside a room is {drop 1}.
    # moderated_by and reason are the room's word, kept only for a broadcast
    # from the bare room jid; RetractionAllowed says who may retract what.
    method ParseRetraction {chatJid msgNode} {
        set ret [lindex [xsearch $msgNode retract \
            -ns urn:xmpp:message-retract:1] 0]
        set by ""
        set reason ""
        if {$ret ne ""} {
            set targetId [xsearch $ret -get @id]
            set by [xsearch $ret moderated -ns urn:xmpp:message-moderate:1 -get @by]
            set reason [xsearch $ret reason -get body]
        } elseif {[IsRoomChatJid $chatJid]} {
            set applyTo [lindex [xsearch $msgNode apply-to -ns urn:xmpp:fasten:0] 0]
            if {$applyTo eq ""} { return "" }
            set mod [lindex [xsearch $applyTo moderated -ns urn:xmpp:message-moderate:0] 0]
            if {$mod eq "" || [xsearch $mod retract -ns urn:xmpp:message-retract:0] eq ""} {
                return ""
            }
            set targetId [xsearch $applyTo -get @id]
            set by [xsearch $mod -get @by]
            set reason [xsearch $mod reason -get body]
        } else {
            # The legacy form outside a room: nobody moderates a one-to-one
            # chat, so it is forged, and XEP-0425 has it discarded rather
            # than shown as the text beside it.
            set applyTo [lindex [xsearch $msgNode apply-to -ns urn:xmpp:fasten:0] 0]
            if {$applyTo ne "" && [llength [xsearch $applyTo moderated \
                    -ns urn:xmpp:message-moderate:0]]} {
                jlog inform "a moderation in $chatJid from [xsearch $msgNode -get @from] dropped: not a room's"
                return [dict create drop 1]
            }
            return ""
        }
        if {$targetId eq ""} { return "" }
        set rawFrom [xsearch $msgNode -get @from]
        if {![IsRoomChatJid $chatJid] || [jid resource $rawFrom] ne ""} {
            # Not the room's broadcast: an author retracting its own
            # message names no moderator.
            set by ""
            set reason ""
        }
        if {$by ne "" && ![jid valid $by]} { set by "" }
        set r [dict create target_id $targetId from $rawFrom \
            sender [$self resolveSender $chatJid $msgNode] \
            moderated_by $by reason $reason \
            encryption "" \
            sender_fp [dict getdef $msgNode sender_fp ""]]
        lassign [$self PatchTarget $chatJid retract $r] found row
        if {!$found} {
            dict set r pending 1
            return $r
        }
        if {$row eq ""} {
            jlog inform "retraction of '$targetId' in $chatJid from $rawFrom refused: not its author's"
            return [dict create drop 1]
        }
        dict set r target_ts [dict get $row timestamp]
        return $r
    }

    # Whether a retraction (ParseRetraction's dict) may tombstone a stored
    # row. In a room: the room's moderated broadcast (from its bare jid), or
    # an occupant retracting its own message (XEP-0424 in a groupchat), known
    # by its XEP-0421 occupant-id as a correction is -- a nick is not an
    # identity; in a room without occupant-ids by the nick of an occupant
    # live and present since the message came (SameAuthor), and its
    # history and archive leave only moderation. In a
    # PM the partner retracts its own row and we ours; in 1:1 the sender.
    # The room's moderation lands only on the row the room's stanza-id
    # names, its own or a correction's of it (message_alias): an origin-id
    # equal to that id is an occupant's choice and names nothing of the
    # room's.
    method RetractionAllowed {chatJid r row} {
        # A 1.3 beta's OpenPGP row (XEP-0374 or Delta Chat, both removed in
        # 1.3.0; encryption openpgp) was retracted only by a retraction that
        # came OpenPGP-encrypted itself, which nothing opens now: a cleartext
        # <retract/> does not hide it. Our own retraction is applied
        # locally, never through here.
        if {[dict get $row encryption] eq "openpgp"} { return 0 }
        set rawFrom [dict get $r from]
        set targetFrom [dict get $row from_jid]
        set targetOwn [expr {[dict get $row own_id] ne ""}]
        if {[IsRoomChatJid $chatJid]} {
            if {[jid resource $rawFrom] eq ""} {
                set targetId [dict get $r target_id]
                if {[dict get $row server_id] eq $targetId} { return 1 }
                set orig [$messagestore aliasOf $chatJid $targetId]
                return [expr {$orig ne "" && $orig in [list [dict get $row server_id] \
                    [dict get $row origin_id] [dict get $row own_id]]}]
            }
            return [$self SameAuthor $chatJid [dict get $r sender] \
                [dict get $row occupant_id] $targetFrom $targetOwn \
                [dict get $row timestamp]]
        } elseif {[IsMucChatJid $chatJid]} {
            # A PM: the partner retracts its own row (both room/nick), and
            # we ours (a carbon from any of our resources).
            set myBare [jid norm [jid bare [$client cget -jid]]]
            return [expr {[jid norm [jid bare $rawFrom]] eq $myBare
                ? $targetOwn
                : !$targetOwn && [jid norm $rawFrom] eq [jid norm $targetFrom]}]
        }
        return [expr {[jid bare $rawFrom] eq [jid bare $targetFrom]}]
    }

    # Apply a `reaction` verdict to the store and, when the target
    # message is present locally, emit a <Reactions> refreshing its aggregated
    # reactions. Shared by the live and every MAM dispatch path.
    method ApplyReactionVerdict {chatJid verdict} {
        set targetTs [$messagestore applyReaction $chatJid \
            [dict get $verdict target_id] [dict get $verdict sender_id] \
            [dict get $verdict sender_label] [dict get $verdict is_own] \
            [dict get $verdict emojis] [dict get $verdict timestamp] \
            [dict getdef $verdict clock server]]
        if {$targetTs eq ""} return
        $self EmitReactionPatch $chatJid $targetTs
    }

    method EmitReactionPatch {chatJid targetTs} {
        set agg [$messagestore reactionsForMessage $chatJid $targetTs]
        $client emit message <Reactions> -jid $chatJid \
            -timestamp $targetTs -reactions $agg
        # A poll's votes are its reactions (urn:fluux:poll:0).
        if {[$client has polls]} { $client polls OnReactions $chatJid $targetTs }
    }

    # Apply an `edit`/`retract` verdict to the store and, when the target is
    # stored, <Edited> its full row so the GUI redraws (edited body/marker or
    # tombstone). Shared by the live and every MAM dispatch path.
    method ApplyEditVerdict {chatJid verdict} {
        set targetId [dict get $verdict target_id]
        if {[dict getdef $verdict pending 0]} {
            $messagestore addPendingPatch $chatJid $targetId edit \
                [dict get $verdict timestamp] [PendingPatch $chatJid $verdict]
            return
        }
        # The row ParseCorrection (or ApplyPendingPatches) picked by author.
        set rowTs [dict getdef $verdict target_ts \
            [$messagestore resolveTargetTs $chatJid $targetId]]
        if {$rowTs eq ""} return
        # This very correction came before (its ids are the row's aliases
        # already): a replay after a lost <a/>, or our own back from the
        # archive or as a carbon. Applied again it would be a second revision
        # with the same words.
        if {[$messagestore aliasesRow $chatJid $rowTs [dict getdef $verdict alias_ids {}]]} {
            jlog debug "edit $chatJid: correction [dict getdef $verdict alias_ids {}] applied already, ignored"
            return
        }
        # A poll's close is for good (polls MergePoll).
        set columns [dict getdef $verdict columns {}]
        if {[dict exists $columns poll]} {
            set old [dict getdef [$messagestore rowAt $chatJid $rowTs] poll ""]
            dict set columns poll [$client polls MergePoll $old [dict get $columns poll] \
                [dict get $verdict timestamp]]
        }
        if {[$self QuickOnlyEdit $chatJid $rowTs $verdict $columns]} {
            # XEP-0439: a bot editing its keyboard, its words as they were,
            # is no revision of what was said and does not mark it edited.
            set targetTs [$messagestore applyQuickAt $chatJid $rowTs \
                [dict get $columns quick] [dict get $verdict timestamp] \
                [dict getdef $verdict clock server]]
        } else {
            set targetTs [$messagestore applyEditAt $chatJid \
                $rowTs [dict get $verdict new_body] \
                [dict get $verdict raw_xml] [dict get $verdict timestamp] \
                [dict create encryption [dict get $verdict encryption] \
                    sender_fp [dict get $verdict sender_fp] \
                    omemo_profiles [dict getdef $verdict omemo_profiles ""] \
                    columns $columns norevision [dict getdef $verdict norevision 0] \
                    reply_fallback [dict getdef $verdict reply_fallback 1] \
                    tie_wins [$self EditTieWins $chatJid $rowTs]] \
                [dict getdef $verdict clock server]]
            if {$targetTs ne ""} { dict set PageEdits $chatJid,$rowTs 1 }
        }
        # The correction's own ids now name the message it corrected, even
        # when a newer correction was applied already (LWW): a correction of
        # this correction is still one of that message.
        # In a room they name it by its stanza-id when it has one, which no
        # other message carries (RefTargetTs), not by the id the correction
        # named, which may be an origin-id two authors' messages share.
        set aliases [dict getdef $verdict alias_ids {}]
        set named $targetId
        if {[IsRoomChatJid $chatJid]} {
            set row [$messagestore rowAt $chatJid $rowTs]
            if {$row ne "" && [dict get $row server_id] ne ""} { set named [dict get $row server_id] }
        }
        foreach a $aliases { $messagestore addAlias $chatJid $a $named }
        if {$targetTs ne ""} {
            $self EmitMessagePatch $chatJid $targetTs
            if {[dict exists $columns poll]} { $client polls EmitRow $chatJid $targetTs }
        }
        # And whatever was waiting on those ids is due now.
        if {[llength $aliases]} {
            $self ApplyPendingPatches $chatJid $rowTs $aliases
        }
    }

    # Whether a correction of the row at $rowTs changes its XEP-0439
    # actions and responses alone: the same words, no content of another
    # kind, no spans where the row had none, and either side offering some.
    method QuickOnlyEdit {chatJid rowTs verdict columns} {
        if {![dict exists $columns quick]} { return 0 }
        if {[llength [dict keys [dict remove $columns quick spans]]]} { return 0 }
        if {[dict getdef $columns spans ""] ne ""} { return 0 }
        set row [$messagestore rowAt $chatJid $rowTs]
        if {$row eq "" || [dict get $row body] ne [dict get $verdict new_body]
                || [dict get $row spans] ne ""} { return 0 }
        set held [dict get $row quick]
        if {[catch {dict size $held}]} { set held {} }
        expr {[dict get $columns quick] ne ""
              || [llength [dict getdef $held actions {}]]
              || [llength [dict getdef $held responses {}]]}
    }

    method ApplyRetractVerdict {chatJid verdict} {
        if {[dict getdef $verdict pending 0]} {
            $messagestore addPendingPatch $chatJid [dict get $verdict target_id] retract \
                [dict get $verdict timestamp] [PendingPatch $chatJid $verdict]
            return
        }
        set rowTs [dict getdef $verdict target_ts \
            [$messagestore resolveTargetTs $chatJid [dict get $verdict target_id]]]
        if {$rowTs eq ""} return
        set by [dict getdef $verdict moderated_by ""]
        set reason [dict getdef $verdict reason ""]
        set targetTs [$self Retract $chatJid $rowTs [dict get $verdict timestamp] $by $reason]
        if {$targetTs eq ""} return
        $self EmitRetracted $chatJid $targetTs $by $reason
    }

    # What message_patch keeps of a pending correction or retraction: the
    # verdict, less its bookkeeping, with the `sender_key` messagestore caps
    # each sender's share by (addPendingPatch). The sender is the stable
    # identity resolveSender found (a room occupant's occupant-id, a 1:1
    # partner's bare JID), else the full JID it came from; the room's own
    # broadcast (its moderation) has none.
    proc PendingPatch {chatJid verdict} {
        set sender [dict getdef $verdict sender {}]
        set from [dict getdef $verdict from [dict getdef $sender from ""]]
        if {[IsRoomChatJid $chatJid] && [jid resource $from] eq ""} {
            set key ""
        } elseif {[dict getdef $sender sender_id ""] ne ""} {
            set key id:[dict get $sender sender_id]
        } else {
            set key from:$from
        }
        dict set verdict sender_key $key
        dict remove $verdict verdict pending timestamp
    }

    # A row was stored (messagestore:<Inserted>): the corrections and
    # retractions that arrived before it and name one of its ids are applied
    # now, each authorised against the row as it would have been live.
    #
    # Captions too (XEP-0367, FoldCaption): a caption stored is folded into
    # the media row it names when that is stored already, and a media row
    # stored takes the captions that came before it (an archive walked
    # backwards), which were shown as text rows meanwhile and go (<Removed>).
    method OnInserted {args} {
        set chatJid [dict get $args -jid]
        set patches [$messagestore hasPendingPatches $chatJid]
        foreach ts [dict get $args -timestamps] {
            set row [$messagestore rowFacts $chatJid $ts]
            if {$row eq "" || [dict get $row kind] ne "message"} continue
            set ids [list [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id] \
                [dict get $row wire_id]]
            # A caption: FoldCaption reads the whole row, as it was stored.
            set caption [expr {[dict get $row attach_to] ne "" && [dict get $row attached_ts] == 0}]
            if {$caption} { set row [$messagestore rowAt $chatJid $ts] }
            if {$patches} {
                $self ApplyPendingPatches $chatJid $ts $ids
            }
            # A poll or a poll's close (urn:fluux:poll:0): the close checked
            # against its poll, a late poll's creator asked (polls OnStored).
            if {[dict get $row poll] ne "" && [$client has polls]} {
                $client polls OnStored $chatJid $ts
            }
            # A room's invitation in room?join while another from the same
            # room still waits there: one row (FoldInvites).
            if {[IsRoomChatJid $chatJid] && [dict get $row invite_room] ne ""} {
                $self FoldInvites $chatJid [dict get $row invite_room]
            }
            if {$caption} {
                $self FoldCaption $chatJid $row 0
            } elseif {[llength [dict get $row attachments]] > 0} {
                foreach cap [$messagestore looseCaptions $chatJid $ids] {
                    $self FoldCaption $chatJid $cap 1
                }
            }
        }
    }

    # A room's invitations waiting in its room?join are one row: a second
    # one from the same room -- MongooseIM relays one of its own when an
    # owner makes us a member of a members-only room, beside the owner's
    # own mediated invitation -- is merged into the oldest, which takes its
    # reason and password where it had none, and goes (a local delete, so
    # the archive's copy of it is not stored again). Only invitations still
    # pending (not turned down) are merged; the kept row is patched.
    method FoldInvites {chatJid room} {
        set pending {}
        foreach at [$messagestore invitesToRoom $room room] {
            lassign $at chat ts
            if {$chat ne $chatJid} continue
            set inv [$messagestore inviteAt $chatJid $ts]
            if {$inv eq "" || [dict get $inv state] ne ""} continue
            lappend pending [list $ts [dict get $inv invite]]
        }
        if {[llength $pending] < 2} return
        set pending [lsort -integer -index 0 $pending]
        lassign [lindex $pending 0] keepTs keep
        set changed 0
        set ids {}
        foreach p [lrange $pending 1 end] {
            lassign $p ts inv
            foreach key {reason password} {
                if {[dict getdef $keep $key ""] eq "" && [dict getdef $inv $key ""] ne ""} {
                    dict set keep $key [dict get $inv $key]
                    set changed 1
                }
            }
            set row [$messagestore rowAt $chatJid $ts]
            if {$row ne "" && [dict get $row id] ne ""} { lappend ids [dict get $row id] }
        }
        if {$changed} { $messagestore setInvite $chatJid $keepTs $keep }
        if {[llength $ids]} {
            set gone [dict get [$messagestore deleteRows $chatJid $ids] ids]
            if {[llength $gone]} {
                $client emit message <Deleted> -jid $chatJid -ids $gone
            }
        }
        $self EmitMessagePatch $chatJid $keepTs
    }

    # Fold the caption row $cap (a column dict, attach_to set) into the media
    # row its attach-to names: one with attachments, not retracted, by the
    # same author (AttachAuthorOk), and for an encrypted one in the same
    # encryption from the same device. A newer caption already folded there
    # wins and this one stays a text row (the desktop's encrypted albums
    # attach one per file, each to its own); an older one is unfolded and
    # shown again. $shown: the caption was drawn as a text row, which goes.
    # Answers the media row's stamp, or "" when nothing was folded.
    method FoldCaption {chatJid cap shown} {
        set room [IsRoomChatJid $chatJid]
        foreach target [$messagestore rowsByTarget $chatJid [dict get $cap attach_to]] {
            # XEP-0367 §4.1: in a room the id is the room's stanza-id, never
            # the sender's origin-id or message id.
            if {$room && [dict get $target server_id] ne [dict get $cap attach_to]} continue
            if {![llength [dict get $target attachments]] || [dict get $target retracted]} continue
            if {[dict get $target attached_ts] != 0} continue
            if {![$self AttachAuthorOk $chatJid $cap $target]} continue
            set tts [dict get $target timestamp]
            set cts [dict get $cap timestamp]
            set cur [$messagestore captionOf $chatJid $tts]
            if {$cur ne "" && [dict get $cur timestamp] > $cts} { return "" }
            if {$cur ne ""} {
                $messagestore foldCaption $chatJid [dict get $cur timestamp] 0
                set row [lindex [$messagestore get ids $chatJid [list [dict get $cur timestamp]]] 0]
                if {$row ne ""} { $client emit message <New> -jid $chatJid -message $row }
            }
            $messagestore foldCaption $chatJid $cts $tts
            if {$shown} { $client emit message <Removed> -jid $chatJid -timestamp $cts }
            $self EmitMessagePatch $chatJid $tts
            return $tts
        }
        return ""
    }

    # Whether $cap (a caption's row, or late sources' sender as a row-shaped
    # dict: own_id occupant_id from_jid encryption sender_fp) may attach to
    # the stored row $target: ours to ours; in a room the same XEP-0421
    # occupant id, and in a room that vouches for none (neither carries
    # one) the same nick (weaker, so only where there is nothing better);
    # in a room's private chat the same
    # occupant; in a 1:1 the same bare JID. An encrypted target (OMEMO or
    # Matrix) takes only an attachment in its own encryption, from the
    # device that sent it when known.
    method AttachAuthorOk {chatJid cap target} {
        set capOwn [expr {[dict get $cap own_id] ne ""}]
        set tOwn [expr {[dict get $target own_id] ne ""}]
        if {$capOwn && $tOwn} {
            # Ours to ours.
        } elseif {($capOwn || $tOwn) && ![IsRoomChatJid $chatJid]} {
            return 0
        } elseif {[IsRoomChatJid $chatJid]} {
            # Both the room's word, or one ours and one the room's word
            # for our occupant (its archive, before ArchivedOwnIdOf; a
            # room without occupant ids): the same occupant, else the
            # same nick, as between two of the room's.
            set a [dict get $cap occupant_id]
            set b [dict get $target occupant_id]
            if {$a ne "" || $b ne ""} {
                if {$a ne $b} { return 0 }
            } elseif {[dict get $cap from_jid] eq "" || [dict get $cap from_jid] ne [dict get $target from_jid]} {
                return 0
            }
        } elseif {[IsMucChatJid $chatJid]} {
            if {[jid norm [dict get $cap from_jid]] ne [jid norm [dict get $target from_jid]]} { return 0 }
        } elseif {[jid norm [jid bare [dict get $cap from_jid]]] ne [jid norm [jid bare [dict get $target from_jid]]]} {
            return 0
        }
        # A Matrix target likewise (matrix.tcl): its gateway carries the
        # chat and could write a plaintext attachment as the peer.
        if {[dict get $target encryption] in {omemo matrix openpgp mls}
                && [dict get $cap encryption] ne [dict get $target encryption]} { return 0 }
        set fp [dict get $target sender_fp]
        if {$fp ni {"" backup} && [dict get $cap sender_fp] ne $fp} { return 0 }
        return 1
    }

    # The pending patches naming any of $ids, applied in arrival order to the
    # row at $ts (re-read for each: a correction changes what the next one
    # is checked against). One that fails its check is dropped, as it would
    # have been live.
    method ApplyPendingPatches {chatJid ts ids} {
        foreach p [$messagestore takePendingPatches $chatJid $ids] {
            lassign $p kind pts patch
            set row [$messagestore rowAt $chatJid $ts]
            if {$row eq ""} return
            dict set patch timestamp $pts
            dict set patch target_ts $ts
            # A patch authorised by a nick's tenure (a room that vouches
            # for no occupant ids: here_since, nick_since) names a message
            # its sender had sent: one that came after the patch is a
            # later holder's of the nick, who may have reused the id.
            if {$kind in {edit retract} && $ts > $pts
                    && ([dict exists $patch sender here_since] || [dict exists $patch sender nick_since])} {
                jlog debug "patch $chatJid: a waiting $kind by a nick's tenure does not reach a later message"
                continue
            }
            switch -- $kind {
                edit {
                    if {![$self CorrectionAllowed $chatJid $patch $row]} continue
                    $self ApplyEditVerdict $chatJid $patch
                }
                sources {
                    if {![$self AttachAuthorOk $chatJid [dict get $patch author] $row]} continue
                    $self ApplySourcesVerdict $chatJid $patch
                }

                retract {
                    if {![$self RetractionAllowed $chatJid $patch $row]} {
                        # The room's moderation names its stanza-id: a row
                        # that has it only as an origin-id is not the one,
                        # which may still come.
                        if {[IsRoomChatJid $chatJid] && [jid resource [dict get $patch from]] eq ""} {
                            $messagestore addPendingPatch $chatJid [dict get $patch target_id] \
                                retract $pts [dict remove $patch timestamp target_ts]
                        }
                        continue
                    }
                    $self ApplyRetractVerdict $chatJid $patch
                }
            }
        }
    }

    # <Edited> carries a message's whole enriched row so the GUI redraws it
    # in place (edited body, the "(edited)" marker). Reserved for genuine
    # content changes; send-status and upload transitions go through <Status>,
    # retractions through <Retracted>.
    # -- Secret chats (OTR v3, otr.tcl) ----------------------------------
    #
    # A secret chat's JID is the peer's full JID, and every write to one is
    # otr.tcl's: `send`, `edit` and `retract` go through its session, a
    # retry too (RetrySend), and what OTR cannot carry -- a file, an album,
    # a reaction, a forward in or out -- is refused with {OTR REFUSED
    # secret}, never sent in clear. No marker, MDS read point or chat state
    # goes out for one (the read point stays on this device), and an OTR
    # body in the archive is a secret chat's, never stored here (Classify).

    #
    # An MTProto secret chat (mtproto.tcl) is a private chat
    # too, keyed <peer>+e2e-<id>@D: `send`, a retry, `send_file` (its own
    # encrypted files), `retract`, `mark_displayed` (the read to the peer,
    # the self-destruct timers) and `chat_state` (typing) go to it, and
    # `edit`, reactions, forwards and albums are refused {MTPROTO REFUSED
    # <what>}. PrivateChat names the module, `client privateChat`'s answer.

    method PrivateChat {chatJid} {
        set private [$client privateChat $chatJid]
        if {$private ne ""} { return $private }
        # Defence in depth: a chat keyed by a full JID that holds a secret
        # chat's rows is one even should its module not know it (any more),
        # so its writes still go there and are refused (RefuseOutside,
        # NotReady), never the ordinary path's cleartext. A room's chat is
        # none. So is a bare JID of mtproto/1's chat shape (<peer>+e2e-<n>@D)
        # that holds its rows: a chat ended, its transport's subscription
        # gone or its domain's feature not said, is still no chat to write
        # to in clear (FR13 C4).
        if {[string match {*\?join} $chatJid]} { return "" }
        if {[string first / $chatJid] < 0} {
            if {[regexp {^[^@/]+\+e2e--?[0-9]{1,11}@[^@/]+$} $chatJid]
                    && [$messagestore hasEncryption $chatJid mtproto]} { return mtproto }
            return ""
        }
        foreach enc {otr mtproto} {
            if {[$messagestore hasEncryption $chatJid $enc]} { return $enc }
        }
        return ""
    }

    # A MUX channel's own chat, its lobby not (the lobby takes plain text).
    method IsMuxChannel {chatJid} {
        if {![$client has mux] || [string first / $chatJid] >= 0} { return 0 }
        if {[catch {jid norm [jid bare [regsub {\?join$} $chatJid ""]]} b]} { return 0 }
        if {[catch {$client mux ChannelOf $b} c] || $c eq ""} { return 0 }
        expr {[dict get $c room] ne $b}
    }

    method SecretChat {chatJid} {
        expr {[$self PrivateChat $chatJid] ne ""}
    }

    # A Megolm chat (matrix.tcl): one through a Matrix gateway, or one
    # between XMPP accounts in Megolm (https://ns.another.im/megolm/0);
    # MatrixRoutes when its sends are Megolm's.
    method MatrixChat {chatJid} {
        if {![$client has matrix] || [catch {$client matrix Enabled} e] || !$e} { return 0 }
        # A gateway's chat, or one between XMPP accounts whose Megolm is on
        # (megolm/0).
        expr {(![catch {$client matrix IsMatrix $chatJid} m] && $m)
            || (![catch {$client matrix IsMegolm $chatJid} g] && $g)}
    }
    method MatrixRoutes {chatJid} {
        expr {[$client has matrix] && ![catch {$client matrix Routes $chatJid} r] && $r}
    }

    method RefuseSecret {chatJid what} {
        set private [$self PrivateChat $chatJid]
        if {$private ne ""} { $client $private RefuseWrite $what }
        # An encrypted Matrix chat carries text, replies, edits, retractions
        # and, since phase 2, files (matrix.tcl SendFile, routed before this
        # is asked): a reaction or a forward is refused rather than sent
        # beside the Megolm events.
        if {[$self MatrixRoutes $chatJid]} { $client matrix RefuseWrite $what }
    }

    method SecretArchived {msgNode} {
        if {![catch {$client otr claimsArchived $msgNode} s] && $s} { return 1 }
        expr {![catch {$client mtproto claimsArchived $msgNode} s] && $s}
    }

    method SecretRead {chatJid ts} {
        $self AdvanceOwnRead $chatJid $ts
        return
    }

    # Whether a service message (service-0.md) is the chat's own word: in a
    # one-to-one chat the peer's bare JID, any resource of it; in a room the
    # room's bare JID. Never ours, and never a room occupant's.
    method ServiceFromChat {chatJid rawFrom} {
        if {$rawFrom eq "" || [catch {jid bare $rawFrom} bare]} { return 0 }
        if {[IsRoomChatJid $chatJid]} {
            regsub {\?join$} $chatJid {} room
            return [expr {[jid resource $rawFrom] eq "" && [jid norm $bare] eq [jid norm $room]}]
        }
        if {[IsMucChatJid $chatJid]} { return 0 }
        expr {[jid norm $bare] eq [jid norm [jid bare $chatJid]]
            && [jid norm $bare] ne [jid norm [jid bare [$client cget -jid]]]}
    }

    method EmitMessagePatch {chatJid targetTs} {
        # An attached caption is drawn as part of its media row.
        set at [dict getdef [$messagestore rowAt $chatJid $targetTs] attached_ts 0]
        if {$at ne "" && $at != 0} { set targetTs $at }
        set dbMsg [lindex [$messagestore get ids $chatJid [list $targetTs]] 0]
        if {$dbMsg eq ""} return
        $client emit message <Edited> -jid $chatJid -message $dbMsg
    }

    # <Retracted> flips the shown entry to a tombstone. The row is kept
    # (retracted=1, no content), so only jid + timestamp cross the wire; the
    # GUI already holds the header it needs to redraw the placeholder. A
    # room's moderation (XEP-0425) adds who moderated it and why.
    method EmitRetracted {chatJid targetTs {moderatedBy ""} {reason ""}} {
        # A retracted caption takes its words off its media row, which stays.
        set at [dict getdef [$messagestore rowAt $chatJid $targetTs] attached_ts 0]
        if {$at ne "" && $at != 0} {
            $self EmitMessagePatch $chatJid $at
            return
        }
        $client emit message <Retracted> -jid $chatJid -timestamp $targetTs \
            -moderated_by $moderatedBy -reason $reason
    }

    # {serverId ownId originId} off a <message>, derived once for the dedup
    # check and the parser. Callers override -server_id (MAM <result @id>)
    # and -own_id (live carbon). Otherwise server_id from <stanza-id>;
    # origin_id from <origin-id>, else @id; own_id from @id when the stanza
    # is from our own bare JID (it equals the own_id we stored on send, so
    # the row confirms rather than duplicates).
    method ExtractEnvelopeIds {msgNode chatJid args} {
        if {[dict exists $args -server_id]} {
            set serverId [dict get $args -server_id]
        } else {
            set serverId [$self ArchiveStanzaId $msgNode $chatJid]
        }
        set originId [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id]
        if {$originId eq ""} {
            set originId [xsearch $msgNode -get @id]
        }
        if {[dict exists $args -own_id]} {
            set ownId [dict get $args -own_id]
        } else {
            set rawFrom [xsearch $msgNode -get @from]
            if {$rawFrom ne "" && [jid bare $rawFrom] eq [jid bare [$client cget -jid]]} {
                set ownId [xsearch $msgNode -get @id]
                # One of ours sent with no id (an older direct invitation has none)
                # is ours all the same: its origin-id, else the archive's id, so it is
                # never filed as come to us (else a restart would notify each of our
                # own invitations from the archive's copies).
                # Only a device's (a resource): what our server sends from
                # the bare JID (PEP events) is no message of ours.
                if {$ownId eq "" && [jid resource $rawFrom] ne ""} {
                    set ownId $originId
                    if {$ownId eq "" && $serverId ne ""} { set ownId archive:$serverId }
                }
            } else {
                set ownId ""
            }
        }
        return [list $serverId $ownId $originId]
    }

    # The <stanza-id> of the archive this chat is paged against: the room for
    # groupchat, our own account otherwise (MUC PMs are queried -with). A
    # server only strips stanza-ids claiming to be itself (XEP-0359 3), so a
    # foreign `by` is peer-supplied: honouring one lets a peer replay a past
    # archive id and have the genuine message dropped as a duplicate.
    #
    # And only when that archive says it stamps stanza-ids (SidTrust): one
    # that does not never strips a forged one either. Until its disco#info
    # answers, an id is taken on trust and remembered (ProvisionalSids), to
    # be taken back if the answer is no.
    method ArchiveStanzaId {msgNode chatJid} {
        # The invite a room relays to us sits in its chat but was never the
        # room's traffic: it is in our account's archive.
        if {[regexp {(.*)\?join$} $chatJid -> roomJid]
                && [xsearch $msgNode -get @type] eq "groupchat"} {
            set owner $roomJid
            set key [jid norm [jid bare $roomJid]]
        } else {
            set owner [$client cget -jid]
            set key ""
        }
        # XEP-0359 §3 allows one per `by`. Two are a forged one the server
        # left in (Prosody keeps a sender's) and its own: the archive
        # stamps after it strips what it does, so the last is its own.
        set ids {}
        foreach node [xsearch $msgNode stanza-id -ns urn:xmpp:sid:0] {
            set by [xsearch $node -get @by]
            if {$by ne "" && [jid matches-bare $by $owner]} {
                lappend ids [xsearch $node -get @id]
            }
        }
        if {[llength $ids] > 1} {
            jlog warn "stanza-id: [llength $ids] by [jid bare $owner] on one message from\
                '[xsearch $msgNode -get @from]'; taking the last"
        }
        set id [lindex $ids end]
        if {$id eq ""} { return "" }
        set trust [$self SidTrust $key]
        if {$trust eq "0"} { return "" }
        if {$trust eq ""} {
            # Appended in place, as ProvisionalOwn is.
            if {[llength [dict getdef $ProvisionalSids $key {}]] < 2 * $MaxProvisionalSids} {
                dict lappend ProvisionalSids $key $chatJid $id
            }
        }
        return $id
    }

    # Build a message dict from a (decrypted) <message> node. Caller
    # supplies -chat_jid, -timestamp and the envelope ids
    # (-server_id/-own_id/-origin_id) from ExtractEnvelopeIds. Returns ""
    # for a displayless stanza (control type or bodyless payload).
    # What opened a node, as its row's `encryption`: `matrix` (matrix.tcl),
    # `omemo`, or "" for one that came in the
    # clear. Flags on the node dict alone, never serialised, so no peer can
    # set them.
    proc OpenedBy {node} {
        expr {[dict exists $node matrix_decrypted] ? "matrix"
            : [dict exists $node decrypted] ? "omemo" : ""}
    }

    method ParseMessage {msgNode args} {
        set chatJid [dict get $args -chat_jid]
        # A MUX room's membership event (muc.tcl MuxMembership, since
        # 1.3.0-rc4): a notice row with no sender, kept under the event's
        # stanza-id so its live copy and the archive's are one row; ours,
        # none.
        set muxNotice ""
        if {[IsRoomChatJid $chatJid]} {
            set muxNotice [$client muc MuxMembership [regsub {\?join$} $chatJid {}] $msgNode]
            if {[dict getdef $muxNotice own 0]} { return "" }
        }
        lassign [reply::parse $msgNode] replyId replyTo
        # XEP-0201: the thread the message is in, and the one it branched
        # from. Any client's id is kept as it came; THREADS.md §2 says which
        # ids a thread opened here uses.
        set thread [string trim [xsearch $msgNode thread -get body]]
        set threadParent [if {$thread ne ""} {xsearch $msgNode thread -get @parent}]
        set body [xsearch $msgNode body -get body]
        set wireBody $body
        set body [StripOtrTag $body]
        set fallbackFors {}
        if {$replyId ne ""} { lappend fallbackFors urn:xmpp:reply:0 }
        # https://ns.another.im/spans/0: a hidden link's " (url)" stands in for it.
        if {[llength [xsearch $msgNode spans -ns https://ns.another.im/spans/0]]} {
            lappend fallbackFors https://ns.another.im/spans/0
        }
        # XEP-0439: the buttons a client without it reads as text lines are
        # marked for it; the row keeps the actions and responses instead
        # (not in a room's chat, where nothing answers them yet).
        set quick [expr {[IsRoomChatJid $chatJid] ? "" : [ParseQuick $msgNode]}]
        if {$quick ne ""} { lappend fallbackFors urn:xmpp:tmp:quick-response }
        # XEP-0428 for XEP-0066: the url a sender put in the body for a
        # reader without OOB (Fluux: "caption\nurl", the url's range
        # marked) is not caption text where the OOB is the attachment we
        # show.
        set oobFallback [HasOobAttachment $msgNode]
        if {$oobFallback} { lappend fallbackFors jabber:x:oob }
        set fbRanges {}
        set quoteOnly 0
        # Whether the reply's quote the sender marked is what goes from the
        # body (Message.reply_fallback, since 1.3.0): a host then strips no
        # leading quote lines of its own from what is left.
        set replyFallback 0
        if {[llength $fallbackFors] > 0} {
            set fbRanges [reply::fallback_ranges $msgNode $body $fallbackFors]
            set stripped [reply::strip_ranges $body $fbRanges]
            if {$replyId ne "" && [llength [reply::fallback_ranges $msgNode $body urn:xmpp:reply:0]]} {
                set replyFallback 1
            }
            if {$quick ne "" && [llength $fbRanges]} {
                # The words above the buttons, without the blank line
                # between them; none at all is a message of buttons alone.
                set body [string trimright $stripped]
            } elseif {[string trim $stripped] eq "" && $body ne ""} {
                # A named span that would leave nothing is the sender's
                # count gone wrong, not a reply with no words (ReplyBody):
                # the body is kept whole, and the mentions index it whole.
                # A fallback naming no span says there is nothing but the
                # quote, and that is so: no message, whatever the <body/>.
                if {[reply::fallback_explicit $msgNode]} {
                    set fbRanges {}
                    set replyFallback 0
                } else {
                    set body $stripped
                    set quoteOnly 1
                }
            } else {
                set body $stripped
            }
            # The caption is what is left above the url, without the line
            # break before it (trimmed at the end alone, so no offset moves).
            if {$oobFallback && [llength $fbRanges]} { set body [string trimright $body] }
        }
        # A quote of the replied-to message still at the start of what is
        # left: one the sender did not mark (a client without XEP-0428),
        # or put in a second time after the one it marked. The banner shows
        # it, so it goes too, and only when it is where that message's text
        # begins (reply::echo_len): any other quote is the sender's words.
        if {$replyId ne "" && $quick eq "" && !$quoteOnly} {
            set n [reply::echo_len $body [$self ReplyTargetText $chatJid $replyId $replyTo]]
            if {$n > 0} {
                set fbRanges [reply::add_range $fbRanges [reply::unmap_offset $fbRanges 0] \
                    [expr {[reply::unmap_offset $fbRanges [expr {$n - 1}]] + 1}]]
                set body [string range $body $n end]
                set replyFallback 1
            }
        }
        # XEP-0372 and XEP-0513 mentions, moved from the body as sent onto
        # the body kept.
        set mentions [$self MessageMentions $chatJid $msgNode $wireBody $fbRanges]
        # Before the classification: a XEP-0447 share may come with no body
        # at all, and is a message for having something to show.
        set attachments [$self ExpectAttachmentHashes $chatJid \
            [HashAuthorKey $chatJid [xsearch $msgNode -get @from] [$self OccupantIdOf $msgNode]] \
            [ExtractAttachments $msgNode $body]]
        set attachments [$self FetchThumbnails $chatJid $msgNode $args $attachments]
        # XEP-0367: words attached to an earlier message that brings no
        # file of its own and no <sources/> (those are late sources,
        # ParseLateSources) are a caption of it, anotherim-desktop's form
        # (87f20b54): kept as a row with the id it names, and folded into the
        # media row that id names once it is the same author's (FoldCaption).
        set attachTo ""
        set atNode [lindex [xsearch $msgNode attach-to -ns urn:xmpp:message-attaching:1] 0]
        if {$atNode ne "" && ![llength $attachments] && [string trim $body] ne ""
                && ![llength [xsearch $msgNode sources -ns urn:xmpp:sfs:0]]} {
            set attachTo [string range [xsearch $atNode -get @id] 0 255]
        }
        # An invitation may come bodyless; it is still something to show.
        set ownId [dict getdef $args -own_id ""]
        set invite [ParseInvite $msgNode]
        set rawNode $msgNode
        if {$invite ne ""} {
            set relayed [dict get $invite relayed]
            dict unset invite relayed
            # A direct one from a room occupant (a private message) comes
            # from room/nick, whose bare JID is the room's, not the person's.
            if {!$relayed && [string match */* $chatJid]} { dict set invite inviter "" }
            # Always our own words, never the body that came with it: a
            # server writes the room's password into the one it puts on a
            # relayed invite (ejabberd: "..., the password is 'P'"), and a
            # stored body is what the host previews and notifies with. The
            # password stays in the
            # invite's fields alone, for accept_invite.
            set body [InviteBody $invite $ownId]
            # And the stanza kept for the XML view without it either.
            set rawNode [RedactInvitePassword $msgNode [dict get $invite password]]
        }
        # A group call invite is shown as the call, body or none. Our own
        # (echoed by the room, or a carbon) is a call we are in when this
        # device is in it; another device's is a call answered elsewhere,
        # and one this device sent while not in the call (groupcall invite,
        # which needs no media) waits as any other.
        set inviteState ""
        set callOwn 0
        if {$invite eq ""} {
            set invite [ParseCallInvite $msgNode]
            if {$invite ne ""} {
                set relayed 0
                set callOwn [expr {$ownId ne ""
                    || [dict get [$self resolveSender $chatJid $msgNode] is_own]}]
                dict set invite inviter [$self CallInviter $chatJid [xsearch $msgNode -get @from]]
                # One that came in the clear (no OMEMO around
                # it) is marked so, and our accept, reject and left answer
                # it in the clear (groupcall InviteClear): the invite told
                # the room and the call already, and a peer with OMEMO 0.3
                # alone cannot read a sealed one.
                if {[OpenedBy $msgNode] eq ""} {
                    dict set invite clear 1
                }
                if {$body eq ""} { set body [CallBody $invite $callOwn] }
                if {$callOwn} {
                    if {[$self InCall [dict getdef $invite room ""]]} {
                        set inviteState joined
                    } elseif {[xsearch $msgNode -get @from] ne [$client cget -jid]} {
                        set inviteState elsewhere
                    }
                }
            }
        }
        # A shared place (XEP-0080 <geoloc/>, or a geo: URI body); one that
        # came bodyless shows its geo: URI.
        set location [ParseLocation $msgNode $body]
        if {$location ne "" && $body eq ""} { set body [GeoUri $location] }
        # libtacky's own content (content.tcl, polls.tcl): a
        # contact card, a poll, hidden links and spoilers, and a
        # service message, which only the chat itself may send. One that
        # came bodyless shows its fallback text.
        set contact [content::parse_contact $msgNode]
        if {$contact ne "" && $body eq ""} { set body [content::contact_body $contact] }
        set poll [expr {[$client has polls] ? [$client polls ParsePoll $msgNode] : ""}]
        if {$poll ne "" && $body eq ""} { set body [$client polls FallbackBody $poll] }
        # Hidden links and spoilers, and XEP-0394 markup (the desktop's
        # Ctrl+B/I), kept together: RowToDict hands the first to the host as
        # `spans` and draws the second into `styled`.
        set spans [concat [content::parse_spans $msgNode $wireBody $fbRanges] \
            [content::parse_markup $msgNode $wireBody $fbRanges]]
        set notice ""
        set serviceCall ""
        set service [content::parse_service $msgNode]
        if {$service ne "" && [$self ServiceFromChat $chatJid [xsearch $msgNode -get @from]]} {
            if {[dict get $service kind] eq "call"} {
                set serviceCall [ServiceCall $service]
            } else {
                set notice [dict merge [dict create type service text $body] $service]
                if {$body eq ""} { set body [content::service_body $service] }
            }
        }
        # XEP-0449: a share with a <sticker/> beside it is a sticker.
        lassign [ParseSticker $msgNode $body $attachments] sticker stickerPack stickerJid stickerNode
        set stickerUri ""
        if {$sticker && $stickerPack ne ""} {
            # Where the pack is: the <sticker/>'s jid, else the sender's
            # bare JID as CallInviter reads it (the chat's in a 1:1, the
            # real JID a room vouches for, else none).
            if {$stickerJid eq ""} {
                set stickerJid [$self CallInviter $chatJid [xsearch $msgNode -get @from]]
            }
            if {$stickerJid ne ""} {
                set stickerUri [StickerPackUri $stickerJid $stickerNode $stickerPack]
            }
        }
        # A row the peek keeps sealed (omemo_sealed, Open) is a message
        # whatever stands beside its empty body -- the chat state or the
        # receipt request a sender writes beside the ciphertext, which the
        # synthesised node keeps -- since what it says is not known yet.
        if {$muxNotice ne ""} {
            set notice $muxNotice
        } elseif {([ClassifyMessage $msgNode $body] ne "message" || $quoteOnly && $body eq "")
                && [llength $attachments] == 0 && ![dict exists $msgNode omemo_sealed]} {
            return ""
        }
        # The body of a share that says it is only the url's stand-in is
        # not a caption (XEP-0428 for XEP-0447). attachment_caption catches
        # the plain case where the body *is* the attachment's url; this is
        # the encrypted one, where the body names the ciphertext and the
        # attachment the aesgcm:// form, and the two never compare equal.
        # Where the body is replaced below, the mentions and spans computed
        # over the wire body index text the row no longer has: cleared,
        # rather than handed to a host that would index out of range.
        if {[llength $attachments] > 0 && ([sfs_fallback_is_whole_body $msgNode]
                || [IsP2pFallbackBody $attachments $body])} {
            set body ""
            set mentions {}
            set spans {}
        } elseif {[llength $attachments] > 0 && [llength $fbRanges] == 0} {
            # An album's body (send_album): the caption, then the urls
            # marked by range as the shares' stand-in.
            set sfsRanges [reply::fallback_ranges $msgNode $body urn:xmpp:sfs:0]
            if {[llength $sfsRanges] > 0} {
                set body [string trim [reply::strip_ranges $body $sfsRanges]]
            }
        }
        # A sticker whose body stands in for it (StickerFallbackWire: the
        # picture's url, or under OMEMO its aesgcm:// copy's, which holds a
        # key) is no caption: its row's body is the sticker's name, its
        # share's <desc/>, as a sticker sent with its name for a body has.
        if {$sticker && ([sfs_fallback_is_whole_body $msgNode]
                || [sfs_fallback_is_whole_body $msgNode urn:xmpp:stickers:0])} {
            set body [string trim [dict getdef [lindex $attachments 0] desc ""]]
            set mentions {}
            set spans {}
        }
        # XEP-0297 as a user-visible forward: the outer body is the
        # XEP-0428 fallback, the inner message is what was forwarded.
        set forward ""
        set fwd [lindex [xsearch $msgNode forwarded -ns urn:xmpp:forward:0] 0]
        if {$fwd ne "" && [xsearch $msgNode fallback -ns urn:xmpp:fallback:0 -get node] ne ""
                || $fwd ne "" && [xsearch $fwd message -get node] ne ""} {
            set inner [xsearch $fwd message -get node]
            if {$inner ne ""} {
                set innerBody [xsearch $inner body -get body]
                if {$innerBody ne ""} {
                    set body $innerBody
                    # The outer references index the stand-in text.
                    set mentions {}
                    set spans {}
                } elseif {$body ne ""} {
                    # No words inside: Dino's forward of a file puts the
                    # share on the inner message only and its own stand-in
                    # line ahead of the url outside. The marked part goes;
                    # what is left is a caption, unless it is only the
                    # share's url.
                    set ranges [reply::fallback_ranges $msgNode $body urn:xmpp:forward:0]
                    if {[llength $ranges] > 0} {
                        set body [string trim [reply::strip_ranges $body $ranges]]
                        set mentions {}
                        set spans {}
                        foreach a $attachments {
                            if {$body eq [dict getdef $a url ""]} { set body ""; break }
                        }
                    }
                }
                set forward [$self ForwardHeader $fwd $inner]
            }
        }
        set rawFrom [xsearch $msgNode -get @from]
        set fromJid [NormalizeAuthorJid $chatJid $rawFrom]
        set fromRes [SplitFromResource $chatJid $rawFrom]
        # A MUX membership notice is the room's, as a plain room's is: no
        # sender (muc.tcl Membership).
        if {$muxNotice ne ""} {
            set fromJid ""
            set fromRes ""
        }
        # Drives the lock on peer messages, so it tracks what we actually
        # decrypted. The EME marker (XEP-0380) is a cleartext hint anyone can
        # attach to an unencrypted body, so it must not be read here.
        # (`unreadable:<namespace>`: a message encrypted with a method we
        # cannot read, which tacky_omemo replaced by a notice; no lock.)
        set enc [OpenedBy $msgNode]
        if {$enc eq ""} { set enc [dict getdef $msgNode unreadable ""] }
        set senderFp [dict getdef $msgNode sender_fp ""]
        set originId [dict getdef $args -origin_id ""]
        # The id attribute of a one-to-one or private message that is not
        # its origin-id (nor ours, own_id): XEP-0424 5.2 has a one-to-one
        # retraction name it, and a correction or a reaction may too, so the
        # row keeps it (wire_id) to be found by (messagestore DirectTargetTs).
        # A room's messages are
        # named by the room's stanza-id.
        set wireId ""
        if {$ownId eq "" && ![IsRoomChatJid $chatJid]} {
            set wireId [xsearch $msgNode -get @id]
            if {$wireId eq $originId} { set wireId "" }
        }
        # A relayed invite in a room's chat names us, as far as alerting goes.
        # And so does someone else's call invite there.
        set mentionsMe [expr {$invite ne "" && $ownId eq "" && [IsRoomChatJid $chatJid]
            && ($relayed || ([dict get $invite kind] eq "call" && !$callOwn)) ? 1
            : [$self MentionsMe $chatJid $body $ownId [jid resource $rawFrom] $mentions $replyId]}]
        dict create \
            timestamp  [dict get $args -timestamp] \
            chat_jid   $chatJid \
            from_jid   $fromJid \
            from_resource $fromRes \
            body       $body \
            server_id  [dict get $args -server_id] \
            own_id     $ownId \
            origin_id  $originId \
            wire_id    $wireId \
            occupant_id [if {$muxNotice eq ""} {$self OccupantIdOf $msgNode}] \
            reply_id   $replyId \
            reply_to   $replyTo \
            thread     $thread \
            thread_parent $threadParent \
            raw_xml    [::tacky::core::xml::write $rawNode] \
            attachments $attachments \
            forward    $forward \
            server_status "" \
            encryption $enc \
            sender_fp  $senderFp \
            omemo_profiles [dict getdef $msgNode omemo_profile ""] \
            mentions_me $mentionsMe \
            mentions   $mentions \
            invite     $invite \
            invite_state $inviteState \
            location   $location \
            sticker    $sticker \
            sticker_pack $stickerPack \
            sticker_pack_uri $stickerUri \
            unstyled   [expr {[llength [xsearch $msgNode unstyled -ns urn:xmpp:styling:0]] > 0}] \
            attach_to  $attachTo \
            contact    $contact \
            poll       $poll \
            spans      $spans \
            link_metadata [$self ReceivedLinks $msgNode $body] \
            notice     $notice \
            call       $serviceCall \
            quick      $quick \
            reply_fallback $replyFallback \
            {*}[ParsedJinglepub $msgNode]
    }

    # The hashes a share advertised for its file (XEP-0300 in its XEP-0446
    # or XEP-0385 metadata) go to the file module, which checks the bytes
    # against them when they are downloaded (file.tcl, ExpectHashes); the
    # row keeps its attachments as they were. A share with no source yet is
    # recorded under its XEP-0447 id, its author's and its chat's
    # (sfs_hash_key), for the <sources/> that attaches its url later.
    method ExpectAttachmentHashes {chatJid author attachments} {
        set out {}
        foreach att $attachments {
            if {[dict exists $att hashes]} {
                set key [dict get $att url]
                if {$key eq "" && [dict getdef $att sfs_id ""] ne ""} {
                    set key [sfs_hash_key $chatJid $author [dict get $att sfs_id]]
                }
                if {$key ne ""} {
                    catch {$client file ExpectHashes -url $key -hashes [dict get $att hashes] \
                        -from $author}
                }
                dict unset att hashes
            }
            lappend out $att
        }
        return $out
    }

    # A thumbnail named by a cid the message did not inline (XEP-0231 §4):
    # asked of the sender with an IQ, and put on the row when its bytes
    # check (modules/bob.tcl's fetch). Only when the sender is one whose files
    # we would fetch by ourselves (AutofetchAllowed) and the resource that
    # sent it is online: the question tells the sender the message was
    # rendered, and a message from the archive is not worth an IQ to a
    # resource long gone. The row is found again by the message's ids and
    # author once the answer comes. The cid never reaches the row.
    #
    # Never for a message that came inside encryption (OMEMO, Matrix, or
    # one sealed or unreadable here): XEP-0231 has no encrypted form, so
    # the IQ would put in clear, for the server to read, a cid only the
    # ciphertext named -- a hash of the picture and the fact that we drew
    # it. The host derives a thumbnail from the
    # bytes once the file is downloaded, as for a share with none.
    method FetchThumbnails {chatJid msgNode parseArgs attachments} {
        set out {}
        set rawFrom [xsearch $msgNode -get @from]
        set inside 0
        foreach key {decrypted matrix_decrypted omemo_sealed omemo_unreadable unreadable} {
            if {[dict exists $msgNode $key]} { set inside 1 }
        }
        set idx 0
        foreach att $attachments {
            # A received Matrix event's thumbnail (MergeThumbnail): fetched
            # by the library under the chat's automatic-download rule
            # (matrix FetchThumb), once the row is stored; the url and its
            # key never reach the row.
            if {[dict exists $att thumb_mxc]} {
                set targetId [dict getdef $parseArgs -origin_id ""]
                if {$targetId eq ""} { set targetId [dict getdef $parseArgs -server_id ""] }
                if {![$client has matrix]} { set targetId "" }
                if {$targetId ne ""} {
                    set att [lindex [$client matrix TakeThumbs $chatJid [list $att] $rawFrom \
                        [$self OccupantIdOf $msgNode] $targetId [NormalizeAuthorJid $chatJid $rawFrom] $idx] 0]
                } else {
                    dict unset att thumb_mxc
                    dict unset att thumb_mxc_info
                }
            }
            if {[dict exists $att thumb_cid]} {
                set cid [dict get $att thumb_cid]
                set mime [dict get $att thumb_cid_type]
                dict unset att thumb_cid
                dict unset att thumb_cid_type
                set targetId [dict getdef $parseArgs -origin_id ""]
                if {$targetId eq ""} { set targetId [dict getdef $parseArgs -server_id ""] }
                if {$targetId ne "" && !$inside} {
                    set author [NormalizeAuthorJid $chatJid $rawFrom]
                    if {[$self HoldsForArchived $chatJid]} {
                        lappend HeldThumbs [list $chatJid $rawFrom $cid $targetId $author $idx $mime]
                        if {[llength $HeldThumbs] > $MaxHeldThumbs} {
                            set HeldThumbs [lrange $HeldThumbs end-[expr {$MaxHeldThumbs - 1}] end]
                        }
                    } else {
                        $self FetchThumbnail $chatJid $rawFrom $cid $targetId $author $idx $mime
                    }
                }
            }
            lappend out $att
            incr idx
        }
        return $out
    }

    # The key the hashes of a share by $fromJid were recorded under
    # (HashAuthorKey), for the file module judging a download by its
    # sender: a room occupant (room/nick) is the occupant-id of whoever
    # holds that nick now, where the room vouches for one; anyone else is
    # NormalizeAuthorJid's. Live only: the nick's holder now.
    method hashAuthor {fromJid} {
        if {![jid valid $fromJid] || [jid resource $fromJid] eq ""} { return $fromJid }
        set room [jid norm [jid bare $fromJid]]
        if {[catch {$client muc occupant -jid $room -nick [jid resource $fromJid]} occ]
                || $occ eq ""} {
            return $fromJid
        }
        return [HashAuthorKey $room?join $fromJid [dict getdef $occ occupant_id ""]]
    }

    method FetchThumbnail {chatJid rawFrom cid targetId author idx mime} {
        if {![$self MayFetchThumbnail $rawFrom]} return
        catch {$client bob fetch $rawFrom $cid \
            [mymethod OnThumbnailFetched $chatJid $targetId $author $idx $mime]}
    }

    method MayFetchThumbnail {rawFrom} {
        if {$rawFrom eq "" || [jid resource $rawFrom] eq ""} { return 0 }
        if {![$client file AutofetchAllowed $rawFrom]} { return 0 }
        set res [jid resource $rawFrom]
        if {[catch {$client presence resources -jid [jid bare $rawFrom]} entries]} { return 0 }
        return [dict exists $entries $res]
    }

    method OnThumbnailFetched {chatJid targetId author idx mime blob} {
        if {$blob eq {}} return
        lassign $blob bobMime b64
        if {$mime eq ""} { set mime $bobMime }
        set data [thumb_data_uri $mime $b64]
        if {$data eq ""} return
        set row [$messagestore rowByTarget $chatJid $targetId]
        if {$row eq "" || [dict get $row from_jid] ne $author} return
        set atts [dict get $row attachments]
        if {$idx >= [llength $atts]} return
        set att [lindex $atts $idx]
        if {[dict getdef $att thumb ""] ne ""} return
        dict set att thumb $data
        $messagestore setP2pRow $chatJid [dict get $row timestamp] \
            -attachments [lreplace $atts $idx $idx $att]
        $self EmitMessagePatch $chatJid [dict get $row timestamp]
    }

    # --- XEP-0447 §4.2: sources attached after the share ------------------
    #
    # <message><attach-to xmlns='urn:xmpp:message-attaching:1' id=MSG/>
    #          <sources xmlns='urn:xmpp:sfs:0' id=FILE-SHARING-ID>...</sources>
    # names a file shared earlier, by the message's id and the share's, and
    # where it can now be had. It patches that row: only its author may
    # (SameAuthor, as a correction), a share sent encrypted takes sources
    # only from inside the same encryption (the key of an XEP-0448 source
    # rides in them), and only an attachment with no url yet is filled.

    # {target_id T target_ts TS sources {SFSID URL ...} author A}, or "".
    # The author A is the sender as a row-shaped dict (AttachAuthorOk). A
    # share not stored yet (an archive page walked backwards brings its
    # sources first) is a verdict with `pending 1`: kept in message_patch
    # and applied when the share is stored, never stored as a file row of
    # its own.
    method ParseLateSources {chatJid msgNode} {
        set at [lindex [xsearch $msgNode attach-to -ns urn:xmpp:message-attaching:1] 0]
        if {$at eq ""} { return "" }
        set targetId [xsearch $at -get @id]
        if {$targetId eq ""} { return "" }
        set plainNode [$client omemo decryptForwarded $msgNode]
        set sources {}
        foreach src [xsearch $plainNode sources -ns urn:xmpp:sfs:0] {
            set sfsId [xsearch $src -get @id]
            if {$sfsId eq ""} continue
            set url [sfs_source_url $src]
            if {$url ne ""} { lappend sources $sfsId $url }
        }
        if {[llength $sources] == 0} { return "" }
        set sender [$self resolveSender $chatJid $msgNode]
        set rawFrom [xsearch $msgNode -get @from]
        set author [dict create own_id [expr {[dict get $sender is_own] ? "own" : ""}] \
            occupant_id [$self OccupantIdOf $msgNode] \
            from_jid [NormalizeAuthorJid $chatJid $rawFrom] \
            encryption [OpenedBy $plainNode] \
            sender_fp [dict getdef $plainNode sender_fp ""]]
        set v [dict create target_id $targetId sources $sources author $author \
            sender [dict replace $sender from $rawFrom]]
        set rows [$messagestore rowsByTarget $chatJid $targetId]
        if {![llength $rows]} {
            dict set v pending 1
            return $v
        }
        foreach row $rows {
            if {[$self AttachAuthorOk $chatJid $author $row]} {
                dict set v target_ts [dict get $row timestamp]
                return $v
            }
        }
        return ""
    }

    method ApplySourcesVerdict {chatJid verdict} {
        if {[dict getdef $verdict pending 0]} {
            $messagestore addPendingPatch $chatJid [dict get $verdict target_id] sources \
                [dict get $verdict timestamp] [PendingPatch $chatJid $verdict]
            return
        }
        set row [expr {[dict exists $verdict target_ts]
            ? [$messagestore rowAt $chatJid [dict get $verdict target_ts]]
            : [$messagestore rowByTarget $chatJid [dict get $verdict target_id]]}]
        if {$row eq ""} return
        set sources [dict get $verdict sources]
        set changed 0
        set atts {}
        foreach att [dict get $row attachments] {
            set sfsId [dict getdef $att sfs_id ""]
            if {[dict getdef $att url ""] eq "" && $sfsId ne "" && [dict exists $sources $sfsId]} {
                set url [dict get $sources $sfsId]
                dict set att url $url
                dict unset att unreadable
                # The hashes its share advertised now stand for the url.
                set author [HashAuthorKey $chatJid [dict get $row from_jid] \
                    [dict get $row occupant_id]]
                set pending [$client file ExpectedHashes \
                    [sfs_hash_key $chatJid $author $sfsId]]
                if {[llength $pending]} {
                    catch {$client file ExpectHashes -url $url -hashes $pending \
                        -from $author}
                }
                set changed 1
            }
            lappend atts $att
        }
        if {!$changed} return
        $messagestore setP2pRow $chatJid [dict get $row timestamp] -attachments $atts
        $self EmitMessagePatch $chatJid [dict get $row timestamp]
    }

    # Send the sources of one of our own shares after it (XEP-0447 §4.2):
    # the row's attachments that have an sfs_id and a url, named by the
    # row's own id. A plaintext chat's only: an encrypted share's source
    # would carry its key and must ride inside the same encryption, which
    # this does not do. Answers the number of sources sent.
    method SendLateSources {chatJid ts} {
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row own_id] eq ""} { error "no message of ours at $ts" }
        if {[dict get $row encryption] ne ""} { error "late sources are sent for a plaintext share only" }
        lassign [$self DeriveAddressing $chatJid] msgType toJid
        set sent 0
        set nodes {}
        foreach att [dict get $row attachments] {
            set sfsId [dict getdef $att sfs_id ""]
            set url [dict getdef $att url ""]
            if {$sfsId eq "" || ![is_remote_attachment_url $url] || [is_media_key_url $url]} continue
            lappend nodes [j sources -ns urn:xmpp:sfs:0 -id $sfsId {
                j url-data -ns http://jabber.org/protocol/url-data -target $url
            }]
            incr sent
        }
        if {$sent == 0} { return 0 }
        set ownId [dict get $row own_id]
        $client write [j message -to $toJid -type $msgType -id [sfs_new_id] {
            j attach-to -ns urn:xmpp:message-attaching:1 -id $ownId
            foreach n $nodes { j #as-is $n }
            j store -ns urn:xmpp:hints
        }]
        return $sent
    }


    # Does this room message name us? A XEP-0372 mention of our occupant
    # (xmpp:room@service/ournick) or of our account; a XEP-0513 one of our
    # occupant id (only where the room vouches for ids: my_occupant_id is ""
    # elsewhere), of our bare JID, of everyone in the room, of a role or
    # an affiliation we hold or a hat we wear; a reply
    # to a message of ours. Our nick in the plain text is no mention (the
    # user's ruling of 2026-11-28, libtacky#55): only what the sender's
    # client marked, or a reply, counts. With the installation setting
    # muc_legacy_mentions on (LegacyMentions) it counts again as it did
    # before 1.3.0: our nick as a whole word anywhere in the text, caseless,
    # but never inside a link or a code span (nick_named_in), whether or
    # not the message marks mentions. A mention marked <noping/> is the sender's wish that we not be
    # alerted, and it never counts: one that names us (and none that would
    # alert does) keeps our nick in the text from counting too. <active/>
    # counts as any mention; what active means is the host's to judge.
    # Rooms only -- a 1:1 message has nothing to mention -- and nothing we
    # said counts, whether it echoed back with our id or under our nick.
    method MentionsMe {chatJid body ownId senderNick {mentions {}} {replyId ""}} {
        if {$ownId ne "" || $body eq ""} { return 0 }
        if {![string match {*\?join} $chatJid]} { return 0 }
        set room [regsub {\?join$} $chatJid {}]
        set nick [$self MyNickFor $room]
        if {$nick eq "" || $senderNick eq $nick} { return 0 }
        set myBare [jid norm [jid bare [$client cget -jid]]]
        set me [list $myBare [jid norm $room]/$nick]
        if {[catch {$self MyOccupantIdFor $room} myOcc]} { set myOcc "" }
        set myRole ""
        set myAff ""
        set myHats ""
        set quiet 0
        set mayGroup ""
        foreach m $mentions {
            set kind [dict getdef $m kind user]
            set named 0
            if {$kind in {everyone role affiliation hat}} {
                if {$mayGroup eq ""} { set mayGroup [$self MayMentionGroups $room $senderNick] }
                if {!$mayGroup} continue
            }
            if {$kind eq "everyone"} {
                set named [expr {![dict getdef $m noping 0]}]
            } elseif {$kind eq "role"} {
                if {$myRole eq "" && [catch {$client muc my_role -jid $room} myRole]} {
                    set myRole ""
                }
                set named [expr {$myRole ne "" && [dict getdef $m role ""] eq $myRole
                                 && ![dict getdef $m noping 0]}]
            } elseif {$kind eq "affiliation"} {
                # XEP-0513 0.1.1 #owners, #admins, #members, #none: our
                # affiliation as the room last told it.
                if {$myAff eq "" && [catch {$client muc my_affiliation -jid $room} myAff]} {
                    set myAff ""
                }
                set named [expr {$myAff ne "" && [dict getdef $m affiliation ""] eq $myAff}]
            } elseif {$kind eq "hat"} {
                # #hats: a hat the room shows us wearing (XEP-0317).
                if {$myHats eq ""} {
                    set myHats [list]
                    if {![catch {$client muc occupant -jid $room -nick $nick} occ] && $occ ne ""} {
                        set myHats [lmap h [dict getdef $occ hats {}] { dict getdef $h uri "" }]
                    }
                }
                set named [expr {[dict getdef $m hat ""] in $myHats}]
            } else {
                set occ [dict getdef $m occupant_id ""]
                set mjid [dict getdef $m jid ""]
                if {$occ ne "" && $occ eq $myOcc} {
                    set named 1
                } elseif {$mjid ne "" && ![catch {jid norm [jid bare $mjid]} b]
                        && $b eq $myBare && [jid resource $mjid] eq ""} {
                    set named 1
                } elseif {[set who [MentionUriJid [dict get $m uri]]] ne ""} {
                    # The JID without the ?query an xmpp: URI may carry (?message).
                    if {![catch {jid norm [jid bare $who]} bare]} {
                        set res [jid resource $who]
                        set named [expr {($res eq "" && $bare in $me) || "$bare/$res" in $me}]
                    }
                }
                if {$named && [dict getdef $m noping 0]} {
                    set quiet 1
                    set named 0
                }
            }
            if {$named} { return 1 }
        }
        if {$quiet} { return 0 }
        if {[$self RepliesToOurs $chatJid $room $replyId]} { return 1 }
        if {![$self LegacyMentions]} { return 0 }
        set present {}
        catch {set present [dict keys [$client muc OccupantsOf [jid norm $room]]]}
        return [nick_named_in $nick $body $present]
    }

    # The installation setting muc_legacy_mentions (since 1.3.0; "1" on,
    # unset or anything else off): our nick in a room message's text is a
    # mention, as it was before (MentionsMe). Read at each message.
    method LegacyMentions {} {
        set v ""
        catch {set v [tacky_setting_get $client muc_legacy_mentions 0]}
        expr {$v eq "1"}
    }

    # Whether a room message's XEP-0461 reply id is the room's stanza-id of
    # a message of ours (our send, or our occupant's from another device):
    # a reply to the user is an alert as a mention is, in every room. Only
    # the stanza-id counts, the id a groupchat reply
    # names (XEP-0461 §3); a row matched otherwise is no proof.
    method RepliesToOurs {chatJid room replyId} {
        if {$replyId eq ""} { return 0 }
        set ts [$messagestore resolveReply $chatJid $replyId]
        if {$ts eq ""} { return 0 }
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row server_id] ne $replyId} { return 0 }
        if {[dict get $row own_id] ne ""} { return 1 }
        if {[catch {$self MyOccupantIdFor $room} myOcc]} { return 0 }
        expr {$myOcc ne "" && [dict get $row occupant_id] eq $myOcc}
    }

    # Whether $senderNick may alert the whole room or a group in it with a
    # XEP-0513 group mention (#channel, a role, an
    # affiliation or a hat): a moderator, or an admin or owner
    # of the room, as our MUC state knows the occupant now. XEP-0513 §3.6
    # has the room set who may ("Receiving entities SHOULD ignore a given
    # mention if the sender does not have at least the minimum role
    # required by the room") and leaves rooms that set nothing to us ("it
    # is up to receiving entities to determine how to handle mentions in
    # rooms without configured permissions"); we read no such setting and
    # hold every room to moderators, since rooms default to muted with
    # mentions let through and anyone in a public room could otherwise
    # alert every member's devices, push included, on every message. An
    # occupant we know nothing of (gone, or a MAM page's sender) may not.
    method MayMentionGroups {room senderNick} {
        if {$senderNick eq ""
                || [catch {$client muc occupant -jid $room -nick $senderNick} occ]
                || $occ eq ""} { return 0 }
        expr {[dict getdef $occ role ""] eq "moderator"
              || [dict getdef $occ affiliation ""] in {admin owner}}
    }

    # The caller's mentions (CheckMentions) as the row keeps and the wire
    # sends them (MentionNodes): who each XEP-0513 <mention/> names,
    # settled once here, so a retry sends what the first send did. A
    # person (kind user, or none) keeps the caller's occupant_id or jid;
    # with neither, a uri naming an occupant of this room (room@service/
    # nick, the chat being room@service?join) takes the occupant id of
    # whoever is here under that nick where the room vouches for ids, else
    # their real JID where the room is non-anonymous (muc ShowsRealJids:
    # its disco#info answered muc_nonanonymous; what a moderator alone sees
    # in a semi-anonymous room never goes to the room), else nothing (the
    # reference goes out alone); a uri of a room we know names no person;
    # any other names its bare JID. In a room that neither vouches for ids
    # nor is non-anonymous a person's jid goes out only where it is the
    # uri's own bare JID (the reference names it already): a caller's jid
    # beside a room/nick uri is dropped. In a room that vouches for ids a person is never
    # sent by JID (XEP-0513 3.1: occupantid MUST be used there): a JID, the
    # caller's or the uri's, is looked up among the occupants by real JID
    # for their id, and without one the reference goes out alone. An
    # occupant_id is for a room alone. A group (everyone, role) is for a
    # room alone too, and names it: its uri, when the caller gave none, is
    # the room's, and one naming another room is an error.
    method ResolveMentions {chatJid mentions} {
        set room [if {[string match {*\?join} $chatJid]} {
            jid norm [regsub {\?join$} $chatJid {}]
        }]
        set vouches [expr {$room ne ""
            && ![catch {$client muc TrustsOccupantId $room} t] && $t}]
        set shows [expr {$room ne ""
            && ![catch {$client muc ShowsRealJids $room} t] && $t}]
        set out {}
        foreach m $mentions {
            set kind [dict getdef $m kind ""]
            if {$kind in {everyone role}} {
                if {$room eq ""} {
                    error "send: a mention of kind $kind is for a room, not $chatJid"
                }
                if {[dict get $m uri] eq ""} {
                    dict set m uri xmpp:$room
                } elseif {[MentionUriKey [dict get $m uri]] ne $room} {
                    error "send: a mention of kind $kind names this room, not \"[dict get $m uri]\""
                }
                lappend out $m
                continue
            }
            if {[dict getdef $m occupant_id ""] ne ""} {
                if {$room eq ""} {
                    error "send: a mention by occupant_id is for a room, not $chatJid"
                }
                lappend out [dict replace $m kind user]
                continue
            }
            if {[dict getdef $m jid ""] eq ""} {
                set who [MentionUriJid [dict get $m uri]]
                set bare [jid norm [jid bare $who]]
                set nick [jid resource $who]
                if {$room ne "" && $bare eq $room} {
                    if {$nick ne "" && ![catch {$client muc MentionIds $room $nick} ids]} {
                        lassign $ids occ real
                        if {$occ ne ""} {
                            dict set m occupant_id $occ
                        } elseif {$real ne "" && !$vouches && $shows} {
                            dict set m jid $real
                        }
                    }
                } elseif {$nick eq "" || [catch {$client muc IsKnown $bare} known] || !$known} {
                    dict set m jid $bare
                }
            } elseif {$room ne "" && !$vouches && !$shows
                    && [MentionUriKey [dict get $m uri]] ne [dict get $m jid]} {
                # The caller's jid for someone the uri does not name by JID
                # (room/nick): in a room that hides real JIDs it is what a
                # moderator alone sees, and it stays here.
                dict unset m jid
            }
            if {$vouches && [dict getdef $m jid ""] ne ""} {
                # A person's JID in a room that vouches: their occupant id.
                set real [dict get $m jid]
                dict unset m jid
                set occ ""
                if {![catch {$client muc NickOfMention $room "" $real} nick] && $nick ne ""
                        && ![catch {$client muc MentionIds $room $nick} ids]} {
                    set occ [lindex $ids 0]
                }
                # Someone not here: the id the room last gave them.
                if {$occ eq "" && [catch {$client muc KnownOccupantId $room $real} occ]} {
                    set occ ""
                }
                if {$occ ne ""} { dict set m occupant_id $occ }
            }
            if {[dict exists $m occupant_id] || [dict exists $m jid]} {
                dict set m kind user
            } else {
                dict unset m kind
            }
            lappend out $m
        }
        return $out
    }

    # The mentions a message carries, as the row keeps them: the XEP-0372
    # references (ParseMentions) and the XEP-0513 <mention/>s
    # (ParseExplicitMentions), a <mention/> given the uri of the occupant
    # here it names (by the occupant id the room vouches for, or the real
    # JID) or, for a group, the room's. A reference and a <mention/> over
    # the same span are one mention when they name the same uri, or when
    # they are the only two over it (a sender of both says it twice, the
    # one by nick, the other by id or JID); several over one span ("Hi
    # Spartacists") pair only by uri. Ordered by where they start, at most
    # 64. The "only two" pairing holds only where the <mention/> names no
    # occupant here (its uri "" or no room/nick): one that resolves to an
    # occupant other than the reference's is another person, and both are
    # kept. A person's <mention/> with no span (0 and 0) pairs with a
    # reference by uri alone, and takes the reference's span.
    method MessageMentions {chatJid msgNode wireBody fbRanges} {
        set refs [ParseMentions $msgNode $wireBody $fbRanges]
        set room [if {[string match {*\?join} $chatJid]} {
            jid norm [regsub {\?join$} $chatJid {}]
        }]
        set exps {}
        foreach m [ParseExplicitMentions $msgNode $wireBody $fbRanges $room] {
            if {[dict get $m kind] ne "user"} {
                dict set m uri xmpp:$room
            } elseif {$room ne "" && [dict get $m uri] eq ""} {
                if {[catch {$client muc NickOfMention $room \
                        [dict getdef $m occupant_id ""] [dict getdef $m jid ""]} nick]} {
                    set nick ""
                }
                if {$nick ne ""} {
                    dict set m uri xmpp:$room/$nick
                } elseif {[dict getdef $m jid ""] ne ""} {
                    dict set m uri xmpp:[dict get $m jid]
                }
            } elseif {[dict get $m uri] eq "" && [dict getdef $m jid ""] ne ""} {
                dict set m uri xmpp:[dict get $m jid]
            }
            lappend exps $m
        }
        if {[llength $exps] == 0} { return $refs }
        set out {}
        set used {}
        foreach r $refs {
            set span [list [dict get $r begin] [dict get $r end]]
            set refsHere 0
            foreach o $refs {
                if {[list [dict get $o begin] [dict get $o end]] eq $span} { incr refsHere }
            }
            set here {}
            set spanless {}
            set i -1
            foreach m $exps {
                incr i
                if {$i in $used || [dict get $m kind] ne "user"} continue
                set mspan [list [dict get $m begin] [dict get $m end]]
                if {$mspan eq $span} {
                    lappend here $i
                } elseif {$mspan eq {0 0}} {
                    lappend spanless $i
                }
            }
            set pick ""
            foreach i [concat $here $spanless] {
                if {[MentionUriKey [dict get [lindex $exps $i] uri]] eq [MentionUriKey [dict get $r uri]]} {
                    set pick $i
                    break
                }
            }
            if {$pick eq "" && [llength $here] == 1 && $refsHere == 1
                    && ![MentionUriInRoom [dict get [lindex $exps [lindex $here 0]] uri] $room]} {
                set pick [lindex $here 0]
            }
            if {$pick eq ""} {
                lappend out $r
                continue
            }
            lappend used $pick
            set m [lindex $exps $pick]
            dict set m begin [dict get $r begin]
            dict set m end [dict get $r end]
            # The uri a host draws: the occupant's room/nick where either
            # says it, the <mention/>'s (its id's current nick) first.
            set mu [dict get $m uri]
            if {$mu eq "" || ![MentionUriInRoom $mu $room] && [MentionUriInRoom [dict get $r uri] $room]} {
                dict set m uri [dict get $r uri]
            }
            lappend out $m
        }
        set i -1
        foreach m $exps {
            incr i
            if {$i ni $used} { lappend out $m }
        }
        set out [lmap pair [lsort -integer -index 0 [lmap m $out {list [dict get $m begin] $m}]] {
            lindex $pair 1
        }]
        return [lrange $out 0 63]
    }
}

# The bare JID, normalised, a held signal's chat or an omemo event's -jid
# names (FlushHeldSignals); "" for none or no JID.
proc SignalPeer {jid} {
    if {$jid eq "" || [catch {jid norm [jid bare $jid]} bare]} { return "" }
    return $bare
}

# Whether $body names $nick (MentionsMe's rule under muc_legacy_mentions):
# the nick as a whole word anywhere, with or without an "@", caseless; the
# characters either side are not word characters, so a nick that starts or
# ends with punctuation ("[bot]", "a.") is found as much as a word is.
# Links and code spans (XEP-0393 `inline` and ``` blocks) are taken out
# first, so "https://example.com/max-bridge" and "`max`" name nobody. A
# spot where a longer nick of $others (the room's present occupants) is
# written whole -- "ann.bee", "Ann-Marie", "Ann Bee" for "ann" -- names
# that one, not us.
proc nick_named_in {nick body {others {}}} {
    if {$nick eq ""} { return 0 }
    regsub -all {```(?:[^`]|`(?!``))*(?:```|$)} $body { } body
    regsub -all {`[^`\n]+`} $body { } body
    regsub -all -nocase {(?:[a-z][a-z0-9+.-]*://|www\.|xmpp:|mailto:)\S+} $body { } body
    set quoted [regsub -all {\W} $nick {\\&}]
    set longer {}
    foreach o $others {
        if {[string length $o] > [string length $nick]
                && [string equal -nocase -length [string length $nick] $o $nick]} {
            lappend longer [regsub -all {\W} $o {\\&}]
        }
    }
    foreach {whole at} [regexp -all -inline -indices -nocase -- "(?:^|\\W)(${quoted})(?=\\W|$)" $body] {
        set rest [string range $body [lindex $at 0] end]
        set theirs 0
        foreach q $longer {
            if {[regexp -nocase -- "^${q}(?=\\W|$)" $rest]} { set theirs 1; break }
        }
        if {!$theirs} { return 1 }
    }
    return 0
}

# The mentions a message carries (XEP-0372 <reference type='mention'/>), as
# {begin end uri} dicts indexing the body we keep: offsets into $wireBody
# (code points, end exclusive), moved past the fallback spans $fbRanges
# stripped from it (reply::fallback_ranges). A reference whose span is not a
# range of the body, falls inside a stripped span, or names anything but an
# xmpp: JID is not a mention and is left out.
proc ParseMentions {msgNode wireBody fbRanges} {
    set len [string length $wireBody]
    set out {}
    foreach ref [xsearch $msgNode reference -ns urn:xmpp:reference:0] {
        if {[xsearch $ref -get @type] ne "mention"} continue
        set b [xsearch $ref -get @begin]
        set e [xsearch $ref -get @end]
        set uri [xsearch $ref -get @uri]
        if {![string is entier -strict $b] || ![string is entier -strict $e]
                || $b < 0 || $e <= $b || $e > $len} continue
        set uri [MentionUriFromWire $uri]
        if {$uri eq ""} continue
        set nb [reply::map_offset $fbRanges $b]
        set ne [reply::map_offset $fbRanges [expr {$e - 1}]]
        if {$nb < 0 || $ne < 0} continue
        lappend out [dict create begin $nb end [expr {$ne + 1}] uri $uri]
        if {[llength $out] >= 64} break
    }
    return $out
}

# The XEP-0513 <mention/>s of a message (urn:xmpp:mentions:0), as Mention
# dicts indexing the body we keep (begin, end, uri "", kind, and jid,
# occupant_id, role, affiliation or hat, noping and active where set),
# their offsets moved past the fallback spans as ParseMentions moves a
# reference's. Two forms are read:
#   0.1.1 (what we send): XEP-0394 markup, <markup
#     xmlns='urn:xmpp:markup:0'><span start end><mention type target
#     active/></span></markup>, the span the mention's (several mentions
#     may share one). `type` is urn:xmpp:mentions:0# and #occupant (target
#     the occupant id: kind user), #channel (kind everyone), #moderators,
#     #participants, #visitors (kind role), #owners, #admins, #members,
#     #none (kind affiliation) or #hats (target the hat's uri: kind hat);
#     a target where its type names none, none where it needs one, or a
#     type of another name is no mention. active='true' (or '1') is active.
#   0.1.0: <mention begin end occupantid|jid|mentions> under the message,
#     its offsets a hint (begin 0 and end 0 without them), <noping/> and
#     <active/> children; a person by occupantid, else by jid (a room's
#     room@service/nick goes to uri: it is an occupant, not a person's
#     JID); a group by `mentions`, its uri naming this room or nothing.
# A group is read only in a room ($room, "" outside one). One whose span is
# not a range of the body or falls in a stripped span is left out. A 0.1.0
# mention naming what a 0.1.1 one over the same span names is that one
# (a sender of both forms). More than 64 of either form is a message
# mentioning everyone it can, and none of them are read.
proc ParseExplicitMentions {msgNode wireBody fbRanges room} {
    set len [string length $wireBody]
    # {el start end form}: 0.1.1's spans first (what a reader of both
    # forms would find first), then 0.1.0's.
    set items {}
    set markup [lindex [xsearch $msgNode markup -ns urn:xmpp:markup:0] 0]
    if {$markup ne ""} {
        foreach span [xsearch $markup span] {
            set start [content::markup_attr $span start]
            set end [content::markup_attr $span end]
            foreach el [xsearch $span mention -ns urn:xmpp:mentions:0] {
                lappend items [list $el $start $end 1]
            }
        }
    }
    foreach el [xsearch $msgNode mention -ns urn:xmpp:mentions:0] {
        lappend items [list $el [xsearch $el -get @begin] [xsearch $el -get @end] 0]
    }
    set n11 [llength [lsearch -all -index 3 $items 1]]
    if {$n11 > 64 || [llength $items] - $n11 > 64} { return {} }
    set out {}
    # MentionSameKey -> index in $out of a 0.1.1 mention.
    set seen [dict create]
    foreach item $items {
        lassign $item el b e v11
        if {!$v11 && $b eq "" && $e eq ""} {
            set nb 0
            set ne 0
        } else {
            if {![string is entier -strict $b] || ![string is entier -strict $e]
                    || $b < 0 || $e <= $b || $e > $len} continue
            set nb [reply::map_offset $fbRanges $b]
            set ne [reply::map_offset $fbRanges [expr {$e - 1}]]
            if {$nb < 0 || $ne < 0} continue
            incr ne
        }
        set m [dict create begin $nb end $ne uri ""]
        if {$v11} {
            set m [MentionOfType $m [xsearch $el -get @type] [xsearch $el -get @target] $room]
            if {$m eq ""} continue
            if {[string tolower [xsearch $el -get @active]] in {true 1}} { dict set m active 1 }
            if {[dict get $m kind] in {user everyone role}} {
                dict set seen [MentionSameKey $m] [llength $out]
            }
            lappend out $m
            continue
        }
        set group [xsearch $el -get @mentions]
        if {$group ne ""} {
            if {$room eq "" || ![regexp {^urn:xmpp:mentions:0#([a-z]+)$} $group -> what]} continue
            set uri [xsearch $el -get @uri]
            if {$uri ne "" && ([set uri [MentionUriFromWire $uri]] eq ""
                    || [catch {jid norm [MentionUriJid $uri]} u] || $u ne $room)} continue
            switch -- $what {
                channel     { dict set m kind everyone }
                moderators  { dict set m kind role; dict set m role moderator }
                participants { dict set m kind role; dict set m role participant }
                visitors    { dict set m kind role; dict set m role visitor }
                default     continue
            }
        } else {
            set occ [xsearch $el -get @occupantid]
            set who [xsearch $el -get @jid]
            if {$occ ne ""} {
                dict set m occupant_id $occ
            } elseif {$who ne "" && [jid valid $who]} {
                set bare [jid norm [jid bare $who]]
                if {[jid resource $who] ne "" && $bare eq $room} {
                    dict set m uri xmpp:$bare/[jid resource $who]
                } else {
                    dict set m jid $bare
                }
            } else continue
            dict set m kind user
        }
        if {[llength [xsearch $el noping -ns urn:xmpp:mentions:0]] > 0} { dict set m noping 1 }
        if {[llength [xsearch $el active -ns urn:xmpp:mentions:0]] > 0} { dict set m active 1 }
        # A sender of both forms (MentionNodes, during the move to 0.1.1)
        # says one mention twice: 0.1.0's over the span a 0.1.1 one already
        # names the same way is that one, its modifiers added.
        set key [MentionSameKey $m]
        if {[dict exists $seen $key]} {
            set i [dict get $seen $key]
            set kept [lindex $out $i]
            foreach f {noping active} {
                if {[dict exists $m $f]} { dict set kept $f 1 }
            }
            lset out $i $kept
            continue
        }
        lappend out $m
    }
    return $out
}

# What makes two parsed <mention/>s one (ParseExplicitMentions): the span
# and whom or which group it names.
proc MentionSameKey {m} {
    list [dict get $m begin] [dict get $m end] [dict getdef $m kind ""] \
        [dict getdef $m role ""] [dict getdef $m occupant_id ""]
}

# A XEP-0513 0.1.1 mention's `type` and `target` onto the Mention dict $m,
# or "" for none (ParseExplicitMentions): §4's rule that the target is
# there exactly where the type names one, and groups only in a room.
proc MentionOfType {m type target room} {
    if {![regexp {^urn:xmpp:mentions:0#([a-z]+)$} $type -> what]} { return "" }
    set roles {moderators moderator participants participant visitors visitor}
    set affs {owners owner admins admin members member none none}
    if {$what eq "occupant"} {
        if {$target eq ""} { return "" }
        dict set m kind user
        dict set m occupant_id [string range $target 0 255]
        return $m
    }
    if {$room eq ""} { return "" }
    if {$what eq "hats"} {
        if {$target eq ""} { return "" }
        dict set m kind hat
        dict set m hat [string range $target 0 1023]
        return $m
    }
    if {$target ne ""} { return "" }
    if {$what eq "channel"} {
        dict set m kind everyone
    } elseif {[dict exists $roles $what]} {
        dict set m kind role
        dict set m role [dict get $roles $what]
    } elseif {[dict exists $affs $what]} {
        dict set m kind affiliation
        dict set m affiliation [dict get $affs $what]
    } else {
        return ""
    }
    return $m
}

# A mention's uri has two forms. The row, the host's -mentions and every
# comparison here keep it as xmpp: and the JID as it is: room@service/nick
# with the nick's spaces, '#', '%' and letters untouched (MentionUriJid
# reads it, a ?query cut off as libtacky's JIDs cut one). The wire carries
# an RFC 5122 URI: the localpart and the resourcepart percent-encoded as
# UTF-8 (MentionUriWire), so a nick such as "Anna Bee" or "No #1" names
# that occupant for every RFC 5122 reader; what arrives is parsed as one
# (MentionUriFromWire): the ?query and #fragment cut off, the parts
# decoded. A part whose percent-encoding does not decode is taken as it
# is, the raw form older senders wrote (a '%' in a nick); a
# raw nick's spaces and letters need no decoding and read as they did.

# The JID a mention uri of the row's form names, without the ?query a URI
# may add, or "" when it names none.
proc MentionUriJid {uri} {
    if {![regexp -nocase {^xmpp:(.+)$} $uri -> who]} { return "" }
    set who [lindex [split $who ?] 0]
    if {$who eq "" || ![jid valid $who]} { return "" }
    return $who
}

# A JID's localpart, domain and resourcepart (a resourcepart may hold '/'
# and '@'), and whether it has a resource at all: split as RFC 7622 3.1
# splits one, at the first '/' and then the first '@' before it.
proc MentionJidParts {who} {
    set slash [string first / $who]
    if {$slash >= 0} {
        set bare [string range $who 0 [expr {$slash - 1}]]
        set res [string range $who [expr {$slash + 1}] end]
    } else {
        set bare $who
        set res ""
    }
    set at [string first @ $bare]
    set node [if {$at >= 0} {string range $bare 0 [expr {$at - 1}]}]
    list $node [string range $bare [expr {$at + 1}] end] $res [expr {$slash >= 0}]
}

# The RFC 5122 URI a mention of the row's form goes out as: the localpart
# and resourcepart percent-encoded (everything but RFC 3986's unreserved
# characters, which RFC 5122 lets any part hold encoded), the domain as it
# is. A plain JID (bob@example.com, room@service/Alice) is unchanged.
proc MentionUriWire {uri} {
    set who [MentionUriJid $uri]
    if {$who eq ""} { return $uri }
    lassign [MentionJidParts $who] node domain res hasRes
    set out xmpp:
    if {$node ne ""} { append out [::tacky::UriEncode $node] @ }
    append out $domain
    if {$hasRes} { append out / [::tacky::UriEncode $res] }
    return $out
}

# A mention uri off the wire (RFC 5122, or the raw form of older senders)
# in the row's form, xmpp: and the JID decoded, or "" when it names no JID.
# The authority form (xmpp://account/jid) names the JID after it. A part
# that decodes to a '?' ("Anna%3Fx") names nobody the row's form can say
# (a JID's '?' starts its query here, as in room@service?join): such a
# reference is left out rather than read as room/Anna, someone else.
proc MentionUriFromWire {uri} {
    if {![regexp -nocase {^xmpp:([^?#]*)} [string trim $uri] -> path]} { return "" }
    if {[string range $path 0 1] eq "//"} {
        set slash [string first / $path 2]
        if {$slash < 0} { return "" }
        set path [string range $path [expr {$slash + 1}] end]
    }
    lassign [MentionJidParts $path] node domain res hasRes
    set parts {}
    foreach p [list $node $domain $res] {
        if {[catch {::tacky::UriDecode $p} d]} { set d $p }
        lappend parts $d
    }
    lassign $parts node domain res
    set who [if {$node ne ""} {string cat $node@$domain} else {string cat $domain}]
    if {$hasRes} { append who /$res }
    if {$who eq "" || [MentionUriJid xmpp:$who] ne $who} { return "" }
    return xmpp:$who
}

# A mention uri compared as its JID: normalised, without the ?query.
proc MentionUriKey {uri} {
    set who [MentionUriJid $uri]
    if {$who eq "" || [catch {jid norm $who} n]} { return $uri }
    return $n
}

# Whether a mention uri names an occupant of $room (room@service/nick).
proc MentionUriInRoom {uri room} {
    if {$room eq ""} { return 0 }
    set who [MentionUriJid $uri]
    expr {$who ne "" && ![catch {jid norm [jid bare $who]} bare] && $bare eq $room
          && [jid resource $who] ne ""}
}

# An xmpp: URI naming a JID (RFC 5122), without the query a URI may add.
proc MentionUriOk {uri} {
    expr {[MentionUriJid $uri] ne ""}
}

# The caller's -mentions for a body we send, as the dicts the row keeps;
# an error for the first that does not fit the body or names no JID.
# $text without the characters XML 1.0 has no place for (production [2]:
# C0 controls other than tab, LF and CR, lone surrogates, U+FFFE and U+FFFF),
# for a body the user typed or pasted. tacky-core refuses a tree holding one
# (tree.rs check_text), so a send with an ESC in it would be refused
# whole (or, parked for OMEMO, at every retry); dropped here, the rest of what was
# typed goes out, and the row keeps what was sent.
proc XmlText {text} {
    regsub -all {[\x00-\x08\x0B\x0C\x0E-\x1F\uD800-\uDFFF\uFFFE\uFFFF]} $text {}
}

# $mentions, offsets into $raw, as offsets into [XmlText $raw]: each
# begin and end moved back by the characters XmlText drops before it, so
# a mention still marks the words it marked (XEP-0426 §2 counts in the
# body sent). Whatever is not a mention's span is left for CheckMentions.
proc XmlTextMentions {raw mentions} {
    set gone [regexp -all -indices -inline \
        {[\x00-\x08\x0B\x0C\x0E-\x1F\uD800-\uDFFF\uFFFE\uFFFF]} $raw]
    if {![llength $gone] || ![llength $mentions]} { return $mentions }
    lmap m $mentions {
        if {![catch {dict size $m}]} {
            foreach k {begin end} {
                if {![dict exists $m $k] || ![string is entier -strict [dict get $m $k]]} continue
                set at [dict get $m $k]
                set n 0
                foreach g $gone {
                    if {[lindex $g 0] >= $at} break
                    incr n
                }
                dict set m $k [expr {$at - $n}]
            }
        }
        set m
    }
}

# A person (kind user, or none) is {begin B end E uri xmpp:...}, as strict
# as it always was, with an occupant_id or a jid (a bare JID) of the
# caller's kept beside; a group, kind everyone or kind role (with role
# moderator, participant or visitor), may leave out its span (or give 0
# and 0) and its uri, and a uri it gives is an xmpp: JID. Whatever else a
# mention carries (noping, active) is dropped.
# A caption's -mentions (send_file, send_album, set_caption)
# as CheckMentions takes them for the caption as sent: offsets into RAW as
# the host gave it, moved past what XmlText drops and the white space
# trimmed off its start; none
# for an empty caption.
proc CaptionMentions {raw caption mentions} {
    if {$caption eq "" || ![llength $mentions]} { return {} }
    set mentions [XmlTextMentions $raw $mentions]
    set text [XmlText $raw]
    set lead [expr {[string length $text] - [string length [string trimleft $text]]}]
    if {$lead} {
        set mentions [lmap m $mentions {
            if {![catch {dict size $m}] && !([dict getdef $m begin 0] == 0 && [dict getdef $m end 0] == 0)} {
                foreach k {begin end} {
                    if {[dict exists $m $k] && [string is entier -strict [dict get $m $k]]} {
                        dict set m $k [expr {[dict get $m $k] - $lead}]
                    }
                }
            }
            set m
        }]
    }
    return [CheckMentions $caption $mentions]
}

proc CheckMentions {body mentions} {
    set len [string length $body]
    set out {}
    foreach m $mentions {
        if {[catch {dict size $m}]} {
            error "send: a mention is {begin B end E uri xmpp:...}, got \"$m\""
        }
        set kind [dict getdef $m kind ""]
        if {$kind ni {"" user everyone role}} {
            error "send: mention kind \"$kind\" is not user, everyone or role"
        }
        set group [expr {$kind in {everyone role}}]
        if {$group && ![dict exists $m begin] && ![dict exists $m end]} {
            set b 0
            set e 0
        } elseif {[catch {dict get $m begin} b] || [catch {dict get $m end} e]
                || !$group && ![dict exists $m uri]} {
            error "send: a mention is {begin B end E uri xmpp:...}, got \"$m\""
        }
        set uri [dict getdef $m uri ""]
        if {$group && [string is entier -strict $b] && [string is entier -strict $e]
                && $b == 0 && $e == 0} {
            # No span: the group is named, no word of the body marked.
        } elseif {![string is entier -strict $b] || ![string is entier -strict $e]
                || $b < 0 || $e <= $b || $e > $len} {
            error "send: mention $b-$e is not a range of the body"
        }
        if {!($group && $uri eq "") && ![MentionUriOk $uri]} {
            error "send: mention uri \"$uri\" is not an xmpp: JID"
        }
        set d [dict create begin [expr {$b}] end [expr {$e}] uri $uri]
        if {$kind eq "role"} {
            set role [dict getdef $m role ""]
            if {$role ni {moderator participant visitor}} {
                error "send: a role mention names moderator, participant or visitor, not \"$role\""
            }
            dict set d kind role
            dict set d role $role
        } elseif {$kind eq "everyone"} {
            dict set d kind everyone
        } else {
            set occ [dict getdef $m occupant_id ""]
            set who [dict getdef $m jid ""]
            if {$occ ne ""} {
                dict set d occupant_id $occ
            } elseif {$who ne ""} {
                if {![jid valid $who] || [jid resource $who] ne ""} {
                    error "send: mention jid \"$who\" is not a bare JID"
                }
                dict set d jid [jid norm $who]
            }
        }
        lappend out $d
    }
    return $out
}

# The nodes of the mentions a row keeps, their offsets moved $shift code
# points on (the reply quote the wire body starts with): a person's XEP-0372
# <reference type='mention'/>; XEP-0513 0.1.0's <mention/> under the message
# as 0.1.0 has it (begin and end where it marks a span; a
# person by occupantid, else by bare jid, a group by mentions='...#channel'
# or the role's group), which mod_apush, the Matrix gateway and readers of
# 0.1.0 take; and beside
# it the 0.1.1 <mention/> in one XEP-0394 <markup/>, a <span/> per range
# marked: #occupant with the id, #channel, or the role's group. 0.1.1 names
# a person by occupant id alone and cannot say a group that marks no span,
# so those go as 0.1.0's alone. A reader of both takes the two as one
# mention (ParseExplicitMentions).
proc MentionNodes {mentions shift} {
    set out {}
    # span key {begin end} -> the 0.1.1 <mention/>s over it, in order.
    set spans [dict create]
    foreach m $mentions {
        set b [dict get $m begin]
        set e [dict get $m end]
        set hasSpan [expr {$e > $b}]
        set span [expr {$hasSpan ? [list -begin [expr {$b + $shift}] -end [expr {$e + $shift}]] : {}}]
        set kind [dict getdef $m kind ""]
        if {$kind in {"" user}} {
            lappend out [j reference -ns urn:xmpp:reference:0 -type mention \
                {*}$span -uri [MentionUriWire [dict get $m uri]]]
        }
        set what {}
        switch -- $kind {
            user {
                if {[dict getdef $m occupant_id ""] ne ""} {
                    set who [list -occupantid [dict get $m occupant_id]]
                    set what [list -type urn:xmpp:mentions:0#occupant -target [dict get $m occupant_id]]
                } elseif {[dict getdef $m jid ""] ne ""} {
                    set who [list -jid [dict get $m jid]]
                } else continue
            }
            everyone {
                set who {-mentions urn:xmpp:mentions:0#channel}
                set what {-type urn:xmpp:mentions:0#channel}
            }
            role {
                set who [list -mentions urn:xmpp:mentions:0#[dict get $m role]s]
                set what [list -type urn:xmpp:mentions:0#[dict get $m role]s]
            }
            default  continue
        }
        lappend out [j mention -ns urn:xmpp:mentions:0 {*}$span {*}$who]
        if {$hasSpan && $what ne {}} {
            dict lappend spans [list [expr {$b + $shift}] [expr {$e + $shift}]] \
                [j mention -ns urn:xmpp:mentions:0 {*}$what]
        }
    }
    if {[dict size $spans]} {
        set spanNodes [lmap key [dict keys $spans] {
            lassign $key sb se
            set els [dict get $spans $key]
            j span -start $sb -end $se { foreach el $els { j #as-is $el } }
        }]
        lappend out [j markup -ns urn:xmpp:markup:0 { foreach n $spanNodes { j #as-is $n } }]
    }
    return $out
}

# Whether a string is one emoji, as a XEP-0444 <reaction/> must be: one
# grapheme of pictographs, at most 16 code points and 64 bytes. A sequence
# counts as one when its parts are joined by ZWJ (U+200D) or are modifiers
# of the one before -- the variation selectors, the skin tones, the keycap
# mark, the tag characters of a subdivision flag -- and two regional
# indicators are one flag. Letters, digits, punctuation, spaces and control
# characters are not emoji, save a keycap's base (0-9 # *) before its mark
# and the five emoji Unicode files under punctuation or letters (‼ ⁉ ℹ 〰 〽).
# Nor is a code point Tcl's Unicode tables call no graphic character: an
# unassigned one, a private-use one (whose picture is the sender's font's
# guess), a lone surrogate (which no UTF-8 encodes).
proc reaction_is_one_emoji {e} {
    set n [string length $e]
    if {$n == 0 || $n > 16 || [catch {encoding convertto utf-8 $e} bytes]
            || [string length $bytes] > 64} { return 0 }
    set clusters 0
    set joined 0
    set ri 0
    set keycapBase 0
    set keycap 0
    foreach ch [split $e ""] {
        scan $ch %c cp
        if {$cp == 0x200D} {
            if {$clusters == 0 || $joined} { return 0 }
            set joined 1
            continue
        }
        if {$cp == 0xFE0E || $cp == 0xFE0F || ($cp >= 0x1F3FB && $cp <= 0x1F3FF)
                || ($cp >= 0xE0020 && $cp <= 0xE007F) || $cp == 0x20E3} {
            if {$clusters == 0} { return 0 }
            if {$cp == 0x20E3} { set keycap 1 }
            continue
        }
        if {$cp >= 0x1F1E6 && $cp <= 0x1F1FF} {
            # The second of a pair completes a flag; any other starts one.
            if {$ri % 2 == 1 && !$joined} { incr ri; continue }
            incr ri
        } elseif {$ch in {0 1 2 3 4 5 6 7 8 9 # *}} {
            set keycapBase 1
        } elseif {$cp == 0x203C || $cp == 0x2049 || $cp == 0x2139
                  || $cp == 0x3030 || $cp == 0x303D} {
            # Emoji=Yes (emoji-data.txt), though Po, Ll or Pd.
        } elseif {$cp < 0xA9 || [string is space $ch] || [string is control $ch]
                  || [string is alnum $ch] || [string is punct $ch]
                  || ![string is graph $ch]} {
            return 0
        }
        if {$joined} {
            set joined 0
            continue
        }
        incr clusters
        if {$clusters > 1} { return 0 }
    }
    if {$joined} { return 0 }
    # A digit, # or * alone is text; with the keycap mark it is an emoji.
    if {$keycapBase && !$keycap} { return 0 }
    return [expr {$clusters == 1}]
}

# A <body> is a "message", an empty one too: the sender sent a message,
# and the recipient learns it came. A stanza with no text is a control type
# (receipt/marker/chatstate/reaction) when it carries one, even beside an
# empty <body/>; with neither it is "" (e.g. a decrypted keytransport, which
# omemo.tcl synthesises with no <body> at all). Only "message" is stored;
# the rest are not rows (a receipt or marker from the archive was applied
# by Classify already). $body is the text to show, which may stand in for a
# missing <body> (an invite's, a call's).
proc ClassifyMessage {msgNode body} {
    if {$body ne ""} { return message }
    foreach {kind ns} {
        receipt   urn:xmpp:receipts
        marker    urn:xmpp:chat-markers:0
        chatstate http://jabber.org/protocol/chatstates
        reaction  urn:xmpp:reactions:0
    } {
        if {[llength [xsearch $msgNode * -ns $ns]] > 0} { return $kind }
    }
    if {[HasBody $msgNode]} { return message }
    return ""
}

# Whether a <message> carries a <body> element, empty or not.
proc HasBody {msgNode} {
    expr {[llength [xsearch $msgNode body]] > 0}
}

# A reply's body with its quoted fallback dropped. A named span that would
# leave nothing is the sender's count gone wrong, not a reply with no words:
# the body is kept whole rather than lose the message. A fallback naming no
# span (the whole body declared the quote) leaves "", as it says.
proc ReplyBody {msgNode body} {
    set stripped [reply::strip_fallback $msgNode $body]
    if {[string trim $stripped] eq "" && $body ne "" && [reply::fallback_explicit $msgNode]} {
        return $body
    }
    return $stripped
}

# A group chat invitation carried by a <message> (message.tcl, "Invites"),
# as {kind room room R inviter I reason T password P relayed 0|1}, or "".
#   mediated  XEP-0045 7.8.2: the room relays it, so the stanza is from the
#             room's bare JID and <x muc#user><invite from=.../> names who
#             asked -- the room's word (relayed 1);
#   direct    XEP-0249: <x jabber:x:conference jid=.../> from the inviter.
# A relayed one often carries both; the mediated reading wins, since the
# direct element's sender there is the room. `inviter` is a bare JID, ""
# when the room does not say or names the inviter by occupant JID (7.8.2
# allows that; its bare JID is the room's own). `decline_to` is the address
# a decline names, the inviter as the room gave it: the occupant JID kept
# whole, a real JID bare (muc decline_invite).
proc ParseInvite {msgNode} {
    set from [xsearch $msgNode -get @from]
    # Neither kind is a room's traffic: an occupant posting one to the room
    # invites nobody in particular, and its sender is the room's bare JID.
    if {![jid valid $from] || [xsearch $msgNode -get @type] eq "groupchat"} { return "" }
    set mucX [lindex [xsearch $msgNode x -ns http://jabber.org/protocol/muc#user] 0]
    set inviteNode [expr {$mucX eq "" ? "" : [lindex [xsearch $mucX invite] 0]}]
    if {$inviteNode ne "" && [jid resource $from] eq ""} {
        set room $from
        set inviter [xsearch $inviteNode -get @from]
        set reason [xsearch $inviteNode reason -get body]
        set password [xsearch $mucX password -get body]
        set relayed 1
    } else {
        set confX [lindex [xsearch $msgNode x -ns jabber:x:conference] 0]
        if {$confX eq ""} { return "" }
        set room [xsearch $confX -get @jid]
        set inviter $from
        set reason [xsearch $confX -get @reason]
        set password [xsearch $confX -get @password]
        set relayed 0
    }
    if {![jid valid $room] || [jid username $room] eq ""
            || [jid resource $room] ne "" || [jid query $room] ne ""} { return "" }
    set declineTo ""
    if {[jid valid $inviter]} {
        set bare [jid norm [jid bare $inviter]]
        if {$relayed && $bare eq [jid norm $room] && [jid resource $inviter] ne ""} {
            # An occupant of the room: a decline to the room's bare JID
            # would be addressed to the room itself and reach nobody.
            set declineTo [jid norm $inviter]
            set inviter ""
        } else {
            set inviter $bare
            set declineTo $bare
        }
    } else {
        set inviter ""
    }
    dict create kind room room [jid norm $room] inviter $inviter \
        reason $reason password $password relayed $relayed decline_to $declineTo
}

# An XEP-0482 invite to a Muji call (urn:xmpp:call-invites:0 <invite> with
# a <muji room/>), as {kind call room R id I video 0|1}, or "". An invite
# to a direct Jingle session is a one-to-one call's, not ours.
proc ParseCallInvite {msgNode} {
    set inv [lindex [xsearch $msgNode invite -ns urn:xmpp:call-invites:0] 0]
    if {$inv eq ""} { return "" }
    set video [expr {[xsearch $inv -get @video] in {true 1}}]
    # "Come to voice": a MUX voice channel's <voice channel/>
    # (the MUX service's mux-voice-0), a call row naming the channel with
    # `voice` 1, joined through muxvoice (groupcall join).
    set ch [xsearch $inv voice -ns https://ns.another.im/mux/voice/0 -get @channel]
    if {$ch ne ""} {
        if {![jid valid $ch] || [jid username $ch] eq "" || [jid resource $ch] ne ""} { return "" }
        return [dict create kind call room [jid norm $ch] id [xsearch $inv -get @id] \
            video $video voice 1]
    }
    set room [xsearch $inv muji -ns urn:xmpp:jingle:muji:0 -get @room]
    if {$room eq ""} {
        # An invite to a direct Jingle session (XEP-0482
        # section 3.2.1): <jingle sid/> and the JID the session-initiate
        # will come from, the sender when it names none. A 1:1 call, with
        # no room; its sid what the session will carry (calls OnInviteRing).
        set jn [lindex [xsearch $inv jingle -ns urn:xmpp:call-invites:0] 0]
        if {$jn eq ""} { return "" }
        set sid [xsearch $jn -get @sid]
        if {![regexp {^[A-Za-z0-9._~:@+=/-]{1,128}$} $sid]} { return "" }
        set peer [xsearch $jn -get @jid]
        if {$peer ne "" && [jid resource $peer] eq ""} { return "" }
        set from [xsearch $msgNode -get @from]
        if {$peer eq ""} { set peer $from }
        if {$peer eq "" || ![jid valid $peer]} { return "" }
        # The jid is the inviter's word: only one of the inviter's own
        # resources is taken, so the session's peer is the account the
        # stranger rule judged and <Incoming> names. An
        # invite naming another account is no call invite.
        if {$from eq "" || ![jid valid $from] || ![jid matches-bare $peer $from]} { return "" }
        return [dict create kind call room "" id [xsearch $inv -get @id] \
            video $video sid $sid peer $peer jingle_jid [xsearch $jn -get @jid]]
    }
    if {![jid valid $room] || [jid username $room] eq ""} { return "" }
    dict create kind call room [jid norm [jid bare $room]] id [xsearch $inv -get @id] \
        video $video
}

# XEP-0439 Quick Responses (urn:xmpp:tmp:quick-response, version 0.1.0):
# the <action/>s and <response/>s a <message> offers, in the order sent, as
# {actions {{id I label L} ...} responses {{value V label L} ...}}, or ""
# when it offers none. An action needs an id and a response a value, each
# at most 256 characters with no control or bidi-override character in it:
# they go back on the wire as they came (select_action's <action-selected
# id/>, a response's value as a body), so one that would not is left out
# rather than altered. A label is cleaned and cut for showing; an action
# without one shows its id, a response its value. At most 64 of each.
# Anything else in the namespace (a row-break hint) is ignored.
proc ParseQuick {msgNode} {
    set actions {}
    set responses {}
    foreach node [xsearch $msgNode * -ns urn:xmpp:tmp:quick-response] {
        switch -- [dict get $node tag] {
            action {
                set id [xsearch $node -get @id]
                if {![QuickWord $id] || [llength $actions] >= 64} continue
                set label [QuickLabel [xsearch $node -get @label]]
                if {$label eq ""} { set label [QuickLabel $id] }
                lappend actions [dict create id $id label $label]
            }
            response {
                set value [xsearch $node -get @value]
                if {![QuickWord $value] || [llength $responses] >= 64} continue
                set label [QuickLabel [xsearch $node -get @label]]
                if {$label eq ""} { set label [QuickLabel $value] }
                lappend responses [dict create value $value label $label]
            }
        }
    }
    if {![llength $actions] && ![llength $responses]} { return "" }
    dict create actions $actions responses $responses
}
proc QuickWord {s} {
    expr {$s ne "" && [string length $s] <= 256 && [string trim $s] ne ""
          && ![regexp {[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]} $s]}
}
proc QuickLabel {s} {
    set s [regsub -all {[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]+} $s " "]
    set s [string trim [regsub -all {\s+} $s " "]]
    if {[string length $s] > 64} { set s "[string trimright [string range $s 0 62]]…" }
    return $s
}

# The quick responses a host asks `message send` or `message edit` to offer
# -- -responses {value ...} and -actions {{id I label L} ...} --
# as the set ParseQuick reads, {actions {...} responses {...}}, or "" for
# none. Held to the reader's bounds, so what we send is what a reader of
# ours keeps: at most 64 of each, a value or an id a QuickWord, a label
# that cleans to 1..64 characters (a response's label is its value, an
# action's its id when it names none), and no two values, ids or labels
# alike (XEP-0439 §4: MUST NOT). Anything else is an error in words,
# before a row is stored or a stanza written.
proc QuickFromArgs {who responses actions} {
    if {[catch {llength $responses}] || [catch {llength $actions}]} {
        error "$who: -responses and -actions are lists"
    }
    if {[llength $responses] > 64 || [llength $actions] > 64} {
        error "$who: at most 64 quick responses and 64 actions"
    }
    set rs {}
    set seen {}
    foreach v $responses {
        set label [QuickClean $v]
        if {![QuickWord $v] || [string length $label] > 64} {
            error "$who: a quick response is 1 to 64 characters with no control character: \"$v\""
        }
        if {[dict exists $seen v$v] || [dict exists $seen l$label]} {
            error "$who: the quick response \"$v\" is there twice"
        }
        dict set seen v$v 1
        dict set seen l$label 1
        lappend rs [dict create value $v label $label]
    }
    set as {}
    set seen {}
    foreach a $actions {
        if {[catch {dict size $a}] || ![dict exists $a id]} {
            error "$who: an action is {id ID label LABEL}"
        }
        set id [dict get $a id]
        set label [QuickClean [dict getdef $a label ""]]
        if {$label eq ""} { set label [QuickClean $id] }
        if {![QuickWord $id]} {
            error "$who: an action's id is 1 to 256 characters with no control character: \"$id\""
        }
        if {[string length $label] > 64} {
            error "$who: an action's label is at most 64 characters: \"$label\""
        }
        if {[dict exists $seen i$id] || [dict exists $seen l$label]} {
            error "$who: the action \"$id\" or its label \"$label\" is there twice"
        }
        dict set seen i$id 1
        dict set seen l$label 1
        lappend as [dict create id $id label $label]
    }
    if {![llength $rs] && ![llength $as]} { return "" }
    dict create actions $as responses $rs
}
# A label as QuickLabel cleans it, not cut.
proc QuickClean {s} {
    set s [regsub -all {[\u0000-\u001f\u007f-\u009f​-‏‪-‮⁠-⁩﻿]+} $s " "]
    string trim [regsub -all {\s+} $s " "]
}

# What a message offering $quick (QuickFromArgs, or a row's `quick`) sends:
# {wireBody nodes}. The body gets the buttons as lines after a blank line
# -- the responses' labels on one, "[Yes] [No]", the actions' on the next
# -- so a reader without XEP-0439 (or of OMEMO 0.3 alone, whose envelope
# holds the body only) sees what it may answer; the nodes are the
# <response/>s and <action/>s and the XEP-0428 fallback naming those lines
# for urn:xmpp:tmp:quick-response, which ParseMessage strips them by. The
# nodes are content: inside an OMEMO 2 envelope with the body. A body of
# buttons alone is their lines alone. Offsets count the characters of the
# body as sent, a reply's quote included ($body is that).
proc QuickWire {body quick} {
    if {$quick eq "" || [catch {dict size $quick}]} { return [list $body {}] }
    set rs [dict getdef $quick responses {}]
    set as [dict getdef $quick actions {}]
    if {![llength $rs] && ![llength $as]} { return [list $body {}] }
    set lines {}
    if {[llength $rs]} {
        lappend lines [join [lmap r $rs { string cat "\[" [dict get $r label] "\]" }] " "]
    }
    if {[llength $as]} {
        lappend lines [join [lmap a $as { string cat "\[" [dict get $a label] "\]" }] " "]
    }
    set sep [expr {$body eq "" ? "" : "\n\n"}]
    set start [expr {[string length $body] + [string length $sep]}]
    set wire $body$sep[join $lines \n]
    set end [string length $wire]
    set nodes {}
    foreach r $rs {
        if {[dict get $r label] ne [dict get $r value]} {
            lappend nodes [j response -ns urn:xmpp:tmp:quick-response \
                -value [dict get $r value] -label [dict get $r label]]
        } else {
            lappend nodes [j response -ns urn:xmpp:tmp:quick-response -value [dict get $r value]]
        }
    }
    foreach a $as {
        lappend nodes [j action -ns urn:xmpp:tmp:quick-response \
            -id [dict get $a id] -label [dict get $a label]]
    }
    lappend nodes [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:tmp:quick-response {
        j body -start $start -end $end
    }]
    list $wire $nodes
}

# A row's quick-response set ("" for none): its `quick` column as stored,
# or the `actions` and `responses` of a row as hosts see it.
proc RowQuick {row} {
    set q [dict getdef $row quick ""]
    if {$q eq "" || [catch {dict size $q}]} {
        set q [dict create actions [dict getdef $row actions {}] \
            responses [dict getdef $row responses {}]]
    }
    if {![llength [dict getdef $q actions {}]] && ![llength [dict getdef $q responses {}]]} {
        return ""
    }
    dict create actions [dict getdef $q actions {}] responses [dict getdef $q responses {}]
}

# The place a <message> shares, as {lat lon accuracy text}, or "": its
# XEP-0080 <geoloc/> when that has a valid lat and lon (geoloc_parse), else
# a body that is nothing but a geo: URI (RFC 5870, WGS84, `u=` the
# accuracy in metres), which Conversations and others send alone. A geo:
# URI inside other words is a link in a text, not a location.
proc ParseLocation {msgNode body} {
    set node [lindex [xsearch $msgNode geoloc -ns http://jabber.org/protocol/geoloc] 0]
    if {$node ne ""} {
        set loc [geoloc_parse $node]
        if {$loc ne ""} {
            # A live location's <live/> beside it (live-location-0.md).
            set live [content::parse_live $msgNode]
            if {$live ne ""} { set loc [dict merge $loc $live] }
            return $loc
        }
    }
    set num {[+-]?[0-9]+(?:\.[0-9]+)?}
    set re [string map [list N $num] {^geo:(N),(N)(?:,N)?((?:;[^;\s]*)*)$}]
    if {![regexp -nocase $re [string trim $body] -> lat lon params]} {
        return ""
    }
    if {$lat < -90 || $lat > 90 || $lon < -180 || $lon > 180} { return "" }
    set acc ""
    foreach p [split [string range $params 1 end] ";"] {
        lassign [split $p =] k v
        if {[string tolower $k] eq "crs" && [string tolower $v] ne "wgs84"} { return "" }
        if {[string tolower $k] eq "u" && [string is double -strict $v] && $v >= 0} {
            set acc [expr {double($v)}]
        }
    }
    dict create lat [expr {double($lat)}] lon [expr {double($lon)}] accuracy $acc text ""
}

# The geo: URI (RFC 5870) of a location dict: geo:LAT,LON with ;u=ACCURACY.
proc GeoUri {loc} {
    set uri "geo:[dict get $loc lat],[dict get $loc lon]"
    if {[dict getdef $loc accuracy ""] ne ""} { append uri ";u=[dict get $loc accuracy]" }
    return $uri
}

# XEP-0449: a sticker as it goes out (stickers send, RetrySend) -- the
# <sticker/> naming its pack (no attribute for none) and the XEP-0447
# <file-sharing/> whose XEP-0446 metadata is the pack item's: media type,
# description (the sticker's name), size, <dimensions/> WxH as the XEP's
# examples write them, and the hashes; one <url-data/> source. $att is
# the row's attachment: url, mime, desc, size, width, height and `hashes`,
# a list of {algo base64}. $jid, when not "", is the <sticker/>'s jid
# attribute: where the pack is, when not on the sender's own node as its
# readers would find it (StickerJid).
proc StickerNodes {pack att {jid ""}} {
    set sticker [expr {$pack ne ""
        ? [j sticker -ns urn:xmpp:stickers:0 -pack $pack]
        : [j sticker -ns urn:xmpp:stickers:0]}]
    if {$pack ne "" && $jid ne ""} { dict set sticker attrs jid $jid }
    set share [j file-sharing -ns urn:xmpp:sfs:0 {
        j file -ns urn:xmpp:file:metadata:0 {
            if {[dict getdef $att mime ""] ne ""} { j media-type -body [dict get $att mime] }
            if {[dict getdef $att desc ""] ne ""} { j desc -body [dict get $att desc] }
            set size [dict getdef $att size ""]
            if {[string is entier -strict $size] && $size >= 0} { j size -body $size }
            set w [dict getdef $att width 0]
            set h [dict getdef $att height 0]
            if {[string is entier -strict $w] && [string is entier -strict $h] && $w > 0 && $h > 0} {
                j dimensions -body ${w}x$h
            }
            foreach pair [dict getdef $att hashes {}] {
                lassign $pair algo value
                j hash -ns urn:xmpp:hashes:2 -algo $algo -body $value
            }
        }
        j sources {
            j url-data -ns http://jabber.org/protocol/url-data -target [dict get $att url]
        }
    }]
    list $sticker $share
}

# A sticker's fallback for a reader without XEP-0449, the standard way:
# the body is the picture's url, and a XEP-0428 <fallback/> for both the
# XEP-0447 share and the sticker says the whole body stands in for them, so
# a reader of either (ours, Dino's) draws the share and not the url. In the
# clear ($oob 1) the url is the sticker's own https one with a XEP-0066
# <x/> beside it (its <desc/> the sticker's name): body == OOB url is what
# Conversations, Monal, Gajim and Cheogram draw as a picture. Under OMEMO
# ($oob 0) it is the aesgcm:// url of an encrypted copy
# (PrepareStickerFallback), which they draw with no OOB, as their own.
# Answers {body nodes}: $body and no nodes when $att's url is no such url.
proc StickerFallbackWire {att body oob} {
    set url [dict getdef $att url ""]
    set scheme [expr {$oob ? {^https?://} : {^aesgcm://}}]
    if {![regexp -nocase $scheme $url]} { return [list $body {}] }
    set nodes {}
    if {$oob} {
        set desc [dict getdef $att desc ""]
        lappend nodes [j x -ns jabber:x:oob {
            j url -body $url
            if {$desc ne ""} { j desc -body $desc }
        }]
    }
    foreach fbFor {urn:xmpp:sfs:0 urn:xmpp:stickers:0} {
        lappend nodes [j fallback -ns urn:xmpp:fallback:0 -for $fbFor { j body }]
    }
    return [list $url $nodes]
}

# A received message is a XEP-0449 sticker when a <sticker/> rides beside a
# <file-sharing/> that itself made the row's attachment (not a sourceless
# share beside an OOB or SIMS link, which would make a sticker of that
# file): {1 pack jid node} then, the pack the sticker's pack attribute
# names ("" for none), the JID its jid attribute names ("" for none or one
# that is no JID) and its node attribute (urn:xmpp:stickers:0 for none),
# else {0 "" "" ""}. Our own reader takes the nodes where the message
# module takes every share's: the message, or the OMEMO 2 envelope
# synthesised onto it.
proc ParseSticker {msgNode body attachments} {
    set node [lindex [xsearch $msgNode sticker -ns urn:xmpp:stickers:0] 0]
    if {$node eq "" || [llength $attachments] == 0} { return {0 "" "" ""} }
    set sfs [lmap a [ExtractSfsAttachments $msgNode $body] { dict get $a url }]
    if {[lsearch -exact $sfs [dict get [lindex $attachments 0] url]] < 0
            || [dict get [lindex $attachments 0] url] eq ""} {
        return {0 "" "" ""}
    }
    set pack [string trim [xsearch $node -get @pack]]
    # An item id is base64; anything else is not one we could look up.
    if {[string length $pack] > 128 || ![regexp {^[A-Za-z0-9+/=_-]*$} $pack]} { set pack "" }
    set jid [string trim [xsearch $node -get @jid]]
    if {$jid ne "" && ([string length $jid] > 3071 || ![jid valid $jid])} { set jid "" }
    set pnode [string trim [xsearch $node -get @node]]
    if {[string length $pnode] > 256 || [regexp {[\x00-\x20\x7f]} $pnode]} { set pnode "" }
    if {$pnode eq ""} { set pnode urn:xmpp:stickers:0 }
    list 1 $pack $jid $pnode
}

# The jid attribute our own <sticker/> carries in $chatJid: our bare JID
# $own in a room's groupchat, whose occupants cannot tell whose node the
# pack is on; "" everywhere else, where the sender is who we are.
proc StickerJid {chatJid own} {
    if {[IsRoomChatJid $chatJid]} {string cat $own} else {string cat ""}
}

# The XEP-0449 import URI of pack $item on node $node of $jid:
# xmpp:JID?pubsub;action=retrieve;node=NODE;item=ID, the id percent-encoded
# as the XEP's example has it (+ as %2B), the JID and the node with every
# character an IRI query or path does not take as it is escaped too.
proc StickerPackUri {jid node item} {
    if {$node eq ""} { set node urn:xmpp:stickers:0 }
    return "xmpp:[StickerUriPart $jid {@}]?pubsub;action=retrieve;node=[StickerUriPart $node {:/@}];item=[::tacky::UriEncode $item]"
}

# $s percent-encoded but for RFC 3986's unreserved characters and those in
# $keep.
proc StickerUriPart {s keep} {
    set out ""
    foreach byte [split [encoding convertto utf-8 $s] ""] {
        if {[regexp {^[A-Za-z0-9._~-]$} $byte] || [string first $byte $keep] >= 0} {
            append out $byte
        } else {
            binary scan $byte cu n
            append out [format %%%02X $n]
        }
    }
    return $out
}

# A location's <geoloc/> (XEP-0080), its children in the schema's order.
proc GeolocNode {loc} {
    j geoloc -ns http://jabber.org/protocol/geoloc {
        if {[dict getdef $loc accuracy ""] ne ""} { j accuracy -body [dict get $loc accuracy] }
        if {[dict getdef $loc description ""] ne ""} { j description -body [dict get $loc description] }
        j lat -body [dict get $loc lat]
        j lon -body [dict get $loc lon]
        if {[dict getdef $loc text ""] ne ""} { j text -body [dict get $loc text] }
    }
}

# The content elements a stored row of ours carries again on a retry, each
# with its XEP-0428 fallback: its card, its poll as it stands
# (results are a gateway's, never ours).
proc ContentNodes {row} {
    set out {}
    set card [dict getdef $row contact ""]
    if {$card ne ""} {
        lappend out [content::contact_node $card] [content::fallback_node https://ns.another.im/contact/0]
    }
    set poll [dict getdef $row poll ""]
    if {$poll ne "" && ![catch {dict size $poll}] && [llength [info commands ::tacky_polls::Nodes]]} {
        lappend out {*}[::tacky_polls::Nodes $poll]
    }
    return $out
}

# A service message of kind `call` (service-0.md): the call record it
# stands for -- one the gateway did not bridge, missed or busy, or ended
# with its length.
proc ServiceCall {service} {
    set attrs [dict get $service attrs]
    set reason [dict getdef $attrs reason ""]
    set secs [dict getdef $attrs duration 0]
    if {![string is entier -strict $secs] || $secs < 0} { set secs 0 }
    dict create type call direction in sid "" reason $reason \
        state [expr {$reason in {missed busy} ? "missed" : "ended"}] \
        duration_ms [expr {$reason in {missed busy} ? 0 : $secs * 1000}] \
        video [expr {[dict getdef $attrs video 0] in {1 true}}]
}

# The body of a location share: its geo: URI, after "Name, Address" on a
# line of its own when the place has a name (content-spec.md §1.1).
# Whether $node marks its whole body as the fallback for $ns (XEP-0428: a
# <fallback for=$ns/> with no <body start end/> range under it).
proc WholeFallbackFor {node ns} {
    foreach fb [xsearch $node fallback -ns urn:xmpp:fallback:0] {
        if {[xsearch $fb -get @for] ne $ns} continue
        set ranged 0
        foreach b [xsearch $fb body] {
            if {[xsearch $b -get @start] ne "" || [xsearch $b -get @end] ne ""} { set ranged 1 }
        }
        if {!$ranged} { return 1 }
    }
    return 0
}

proc LocationBody {loc} {
    set words [lsearch -all -inline -not -exact \
        [list [dict getdef $loc description ""] [dict getdef $loc text ""]] ""]
    if {[dict getdef $loc description ""] eq "" || ![llength $words]} { return [GeoUri $loc] }
    return "[join $words {, }]\n[GeoUri $loc]"
}

proc CallBody {call own} {
    set what [expr {[dict get $call video] ? "video call" : "call"}]
    if {[dict getdef $call room ""] eq ""} {
        # A direct Jingle session's invite: no group.
        return [expr {$own ? "You started a $what" : [string totitle $what 0 0]}]
    }
    return [expr {$own ? "You started a group $what" : "Group $what"}]
}

# A stored stanza (raw_xml) as a node, or "" when it does not parse.
proc RawNode {xml} {
    if {$xml eq "" || [catch {::tacky::core::xml::parse \
            "<w xmlns='jabber:client'>$xml</w>"} wrap]} { return "" }
    lindex [dict getdef $wrap children {}] 0
}

# A room invite's stanza as it is kept (raw_xml, the XML view):
# as it came, but for the room's password -- a XEP-0249 <x/>'s password
# attribute, a mediated invite's <password/> and, where a server wrote it
# into the body (ejabberd: "..., the password is 'P'"), its words there --
# each "[hidden]". The password to join by stays in the row's invite.
proc RedactInvitePassword {node password} {
    set hidden {[hidden]}
    set kids {}
    foreach c [dict getdef $node children {}] {
        set tag [dict get $c tag]
        set ns [dict get $c ns]
        if {$tag eq "x" && $ns eq "jabber:x:conference"} {
            set attrs [dict getdef $c attrs {}]
            if {[dict getdef $attrs password ""] ne ""} {
                dict set attrs password $hidden
                dict set c attrs $attrs
            }
        } elseif {$tag eq "x" && $ns eq "http://jabber.org/protocol/muc#user"} {
            set inner {}
            foreach g [dict getdef $c children {}] {
                if {[dict get $g tag] eq "password" && [dict getdef $g body ""] ne ""} {
                    dict set g body $hidden
                }
                lappend inner $g
            }
            dict set c children $inner
        } elseif {$tag eq "body" && $password ne ""} {
            dict set c body [string map [list $password $hidden] [dict getdef $c body ""]]
        }
        lappend kids $c
    }
    dict set node children $kids
    return $node
}

# The text of an invite's row, whatever body it came with,
# worded like the bodies servers put on the ones they relay, without what
# they add (a room password). Ours (ownId set) names no inviter.
proc InviteBody {invite ownId} {
    set room [dict get $invite room]
    set inviter [dict get $invite inviter]
    if {$ownId ne "" || $inviter eq ""} {
        return "Invitation to the room $room"
    }
    return "$inviter invites you to the room $room"
}

# Derive the attachment list for an incoming <message>. An attachment is
# signalled by an XEP-0066 Out-of-Band <x><url/></x> child (what
# Conversations/Dino/Gajim send for XEP-0363 shares). A plaintext body that
# merely *is* a URL is just a link, not an attachment, so it is left as text.
#
# XEP-0454 (OMEMO media) is the exception: the encrypted share has no OOB (the
# aesgcm:// URL carries the key and so lives only in the OMEMO body), so a body
# that is itself an aesgcm:// URL is recognised as the attachment.
# Returns a (possibly empty) Tcl list of attachment dicts.
proc ExtractAttachments {msgNode body} {
    # XEP-0447 first: the envelope with the most in it -- metadata, a
    # thumbnail, and under XEP-0448 the key -- and a sender that speaks it
    # repeats the same url in SIMS or OOB for older readers, so taking it
    # instead of them loses nothing.
    set atts [ExtractSfsAttachments $msgNode $body]
    if {[llength $atts] > 0} { return $atts }
    # XEP-0385 next, and instead of the OOB rather than beside it: a sender
    # that speaks SIMS puts the same url in both, and the SIMS one carries the
    # name, the size, the media type and -- the reason to prefer it -- a
    # thumbnail we can draw without fetching anything.
    set atts [ExtractSimsAttachments $msgNode $body]
    if {[llength $atts] > 0} { return $atts }
    # An XEP-0483 meeting invitation's OOB fallback is the meeting's link,
    # no file: its row keeps the body.
    set meetingUris [xsearch $msgNode invite -ns urn:xmpp:call-invites:0 \
        external -ns urn:xmpp:call-invites:0 -gather @uri]
    xsearch $msgNode x -ns jabber:x:oob url -script u {
        set url [dict get $u body]
        if {[string trim $url] in $meetingUris} continue
        if {[is_remote_attachment_url $url]} {
            lappend atts [attachment_dict $url]
        }
    }
    if {[llength $atts] == 0 && [is_aesgcm_url [string trim $body]]} {
        lappend atts [attachment_dict [string trim $body]]
    }
    return $atts
}

# The tombstone an archive keeps in a retracted message's place, as
# {by B reason R stamp S} (S microseconds, "" when it gives none), or "":
# XEP-0424's <retracted xmlns='urn:xmpp:message-retract:1' stamp/>, with
# XEP-0425's <moderated by xmlns='urn:xmpp:message-moderate:1'/> and
# <reason/> inside for a room's moderation, and the legacy <moderated
# xmlns='urn:xmpp:message-moderate:0' by><retracted
# xmlns='urn:xmpp:message-retract:0'/><reason/></moderated>. The moderator
# and reason are a room's word alone (TombstoneModeration); a moderator
# that is no JID is none.
proc ArchiveTombstone {msgNode} {
    set by ""
    set reason ""
    set ret [lindex [xsearch $msgNode retracted -ns urn:xmpp:message-retract:1] 0]
    if {$ret ne ""} {
        set by [xsearch $ret moderated -ns urn:xmpp:message-moderate:1 -get @by]
        set reason [xsearch $ret reason -get body]
        set stamp [xsearch $ret -get @stamp]
    } else {
        set mod [lindex [xsearch $msgNode moderated -ns urn:xmpp:message-moderate:0] 0]
        if {$mod eq ""} { return "" }
        set old [lindex [xsearch $mod retracted -ns urn:xmpp:message-retract:0] 0]
        if {$old eq ""} { return "" }
        set by [xsearch $mod -get @by]
        set reason [xsearch $mod reason -get body]
        set stamp [xsearch $old -get @stamp]
    }
    if {$by ne "" && ![jid valid $by]} { set by "" }
    set us [expr {$stamp eq "" ? "" : [ParseTimestamp $stamp]}]
    dict create by [string range $by 0 3071] reason [string range $reason 0 1023] stamp $us
}

# {moderated_by reason} a tombstone leaves on the row: a room's word alone,
# as a live moderation's (ParseRetraction). A tombstone in a message's place
# keeps its author's room/nick as its from (Prosody's), which an occupant can
# send as well, so its moderator and reason are nobody's: the
# room's archived broadcast of the moderation, from the bare room JID, names
# them on the row (ApplyRetractVerdict fills a retracted row that names
# none). Only a tombstone from the bare room JID, moderated by one of the
# room's own occupants, names them itself. Nobody moderates a 1:1 or a PM.
proc TombstoneModeration {chatJid msgNode tomb} {
    if {![IsRoomChatJid $chatJid]} { return {"" ""} }
    set room [jid norm [regsub {\?join$} $chatJid {}]]
    set from [xsearch $msgNode -get @from]
    set by [dict get $tomb by]
    if {![jid valid $from] || [jid resource $from] ne "" || [jid norm $from] ne $room
            || $by eq "" || [jid norm [jid bare $by]] ne $room} {
        return {"" ""}
    }
    list $by [dict get $tomb reason]
}

# Whether a message carries an XEP-0066 <x/> url ExtractAttachments takes
# as an attachment (a remote url that is no XEP-0483 meeting's link): the
# message whose body a <fallback for='jabber:x:oob'/> may mark.
proc HasOobAttachment {msgNode} {
    set urls [xsearch $msgNode x -ns jabber:x:oob url -gather body]
    if {![llength $urls]} { return 0 }
    set meetingUris [xsearch $msgNode invite -ns urn:xmpp:call-invites:0 \
        external -ns urn:xmpp:call-invites:0 -gather @uri]
    foreach url $urls {
        if {[string trim $url] ni $meetingUris && [is_remote_attachment_url $url]} { return 1 }
    }
    return 0
}

# XEP-0447 Stateless File Sharing: a <file-sharing/> carrying XEP-0446
# metadata and the <sources/> it can be had from -- a plain
# <url-data target=.../> (XEP-0103), or under XEP-0448 an <encrypted/> with
# the key, the iv and its own sources, which becomes the aesgcm:// url the
# download path already knows how to open (file.tcl's esfs_url). Several
# <file-sharing/> children are several attachments. A share with no source we
# would fetch is not an attachment, as for SIMS below.
#
# In an OMEMO 2 message the share rides inside the SCE envelope and reaches
# here on the synthesised plaintext stanza (omemo.tcl's SynthesisePlain keeps
# the envelope's other children), which is the only place a XEP-0448 key may
# legitimately appear. Under the legacy profile it rides beside the
# ciphertext with no source of its own: $body, the aesgcm:// url the ratchet
# covered, is its source (BuildMessageStanza's `legacyOutside`).
proc ExtractSfsAttachments {msgNode {body ""}} {
    set atts {}
    # A file sent directly to one device: a share whose source is its
    # Jingle session (XEP-0447 §2.1, XEP-0358's <jinglepub/>), or, as a
    # build of the older form sent it, a share with no source beside a
    # <p2p xmlns='https://ns.another.im/p2p/0' sid/>. It is an attachment with no url
    # -- the bytes are on the device the session went to, or nowhere here.
    set oldP2pSid [xsearch $msgNode p2p -ns https://ns.another.im/p2p/0 -get @sid]
    set author [xsearch $msgNode -get @from]
    if {$author ne "" && [jid valid $author]} { set author [jid bare $author] } else { set author "" }
    set body [string trim $body]
    xsearch $msgNode file-sharing -ns urn:xmpp:sfs:0 -script fs {
        set p2pSid $oldP2pSid
        set p2pFrom ""
        lassign [jinglepub_of [xsearch $fs sources -get node]] pubSid pubFrom
        # A session is offered by the share's own author, or by none: a
        # <jinglepub/> naming another account's device would have our
        # file land under this message from whoever that is.
        if {$pubSid ne "" && ($author eq "" || $pubFrom eq ""
                || [jid norm [jid bare $pubFrom]] eq [jid norm $author])} {
            set p2pSid $pubSid
            set p2pFrom $pubFrom
        }
        set url ""
        foreach target [xsearch $fs sources url-data -gather @target] {
            if {[is_remote_attachment_url $target]} {
                set url $target
                break
            }
        }
        # A XEP-0448 source we cannot open (a cipher this build does not
        # read, a key or iv of the wrong size, no https source) still makes
        # the share an attachment: its name, size and hashes,
        # no url, `unreadable` saying why. The share's OOB or body url is the
        # ciphertext's, which offered as a plain file would download as
        # noise named after the url, so it is never taken
        # in its place.
        set unreadable ""
        if {$url eq ""} {
            set encs [xsearch $fs sources encrypted -ns urn:xmpp:esfs:0]
            foreach enc $encs {
                set url [esfs_url $enc]
                if {$url ne ""} break
            }
            if {$url eq "" && [llength $encs]} {
                set unreadable [expr {[lsearch -exact [lmap e $encs { esfs_cipher_known $e }] 1] >= 0
                    ? "source" : "cipher"}]
            }
        }
        if {$url eq "" && $oldP2pSid eq "" && [llength [xsearch $fs sources]] == 0
                && ([is_aesgcm_url $body] || [is_remote_attachment_url $body])} {
            set url $body
        }
        # A share with no <sources/> yet but an id (XEP-0447 §4.2) is an
        # attachment whose url a later <sources/> brings (ParseLateSources).
        # One whose <sources/> name nothing we fetch is no attachment, and
        # leaves the SIMS, OOB or body url beside it in charge.
        set pending [expr {$url eq "" && $p2pSid eq "" && [xsearch $fs -get @id] ne ""
                           && [llength [xsearch $fs sources]] == 0}]
        if {$url eq "" && $p2pSid eq "" && !$pending && $unreadable eq ""} continue
        if {$pending} {
            set att [attachment_dict [xsearch $fs file name -get body]]
            dict set att url ""
        } elseif {$url eq "" && $p2pSid eq ""} {
            set att [attachment_dict [xsearch $fs file name -get body]]
            dict set att url ""
            dict set att unreadable $unreadable
        } elseif {$url eq ""} {
            set att [attachment_dict [xsearch $fs file name -get body]]
            dict set att url ""
            dict set att p2p 1
            dict set att p2p_sid $p2pSid
            if {$p2pFrom ne ""} { dict set att p2p_from $p2pFrom }
        } else {
            set att [attachment_dict $url]
        }
        set name [xsearch $fs file name -get body]
        if {$name ne ""} {
            dict set att name [attachment_display_name $name]
            dict set att type [attachment_kind $name]
        }
        set mime [xsearch $fs file media-type -get body]
        if {$mime ne ""} {
            dict set att mime $mime
            if {[string match "image/*" [string tolower $mime]]} {
                dict set att type image
            }
        }
        set size [attachment_size [xsearch $fs file size -get body]]
        if {$size ne ""} { dict set att size $size }
        set att [MergeFileMetadata $att [xsearch $fs file -get node]]
        set sfsId [xsearch $fs -get @id]
        if {$sfsId ne ""} { dict set att sfs_id $sfsId }
        # XEP-0446's <hash/>, peer data the download checks the file
        # against (ParseMessage hands it to the file module).
        set hashes [hash_nodes [xsearch $fs file -get node]]
        if {[llength $hashes] && ([dict get $att url] ne "" || $sfsId ne "")} {
            dict set att hashes $hashes
        }
        set att [MergeMediaKind $att [xsearch $fs file length -get body] \
            [xsearch $fs -get @disposition]]
        # The thumbnail sits on <file/> as it does in SIMS, and $fs has that
        # child where MergeThumbnail looks for it.
        lappend atts [MergeThumbnail $msgNode $fs $att]
    }
    return $atts
}

# The url a XEP-0447 <sources/> element names: the first http(s) <url-data/>,
# else the aesgcm:// form of a XEP-0448 <encrypted/> one; "" for none.
proc sfs_source_url {sourcesNode} {
    foreach target [xsearch $sourcesNode url-data -gather @target] {
        if {[is_remote_attachment_url $target]} { return $target }
    }
    foreach enc [xsearch $sourcesNode encrypted -ns urn:xmpp:esfs:0] {
        set url [esfs_url $enc]
        if {$url ne ""} { return $url }
    }
    return ""
}

# The file module's key for the hashes of a share that has no url yet: its
# chat, its author (as a row's from_jid names it) and its XEP-0447 id.
proc sfs_hash_key {chatJid author sfsId} {
    return "sfs:$chatJid|$author|$sfsId"
}

# XEP-0428 for XEP-0447: a <fallback for='urn:xmpp:sfs:0'/> whose <body/>
# names no range says the whole body stands in for the share -- the url, for
# a reader without XEP-0447 -- and is not text to show beside it. $for names
# another feature's fallback (urn:xmpp:stickers:0, a sticker's).
proc sfs_fallback_is_whole_body {msgNode {for urn:xmpp:sfs:0}} {
    foreach fb [xsearch $msgNode fallback -ns urn:xmpp:fallback:0] {
        if {[xsearch $fb -get @for] ne $for} continue
        foreach b [xsearch $fb body] {
            if {[xsearch $b -get @start] eq "" && [xsearch $b -get @end] eq ""} {
                return 1
            }
        }
    }
    return 0
}

# XEP-0385 Stateless Inline Media Sharing: a <reference> carrying the file's
# metadata, its XEP-0264 <thumbnail/> and the <sources> it can be had from.
#
# Only sources we would fetch count, and a share with none is not an
# attachment: a `<reference>` naming a file:// path or a bare filename is a
# description of something we cannot get, and leaving it in the row would send
# it down the download path.
proc ExtractSimsAttachments {msgNode {body ""}} {
    set atts {}
    set body [string trim $body]
    xsearch $msgNode reference -ns urn:xmpp:reference:0 \
            media-sharing -ns urn:xmpp:sims:1 -script ms {
        set url ""
        foreach candidate [xsearch $ms sources reference -gather @uri] {
            if {[is_remote_attachment_url $candidate]} {
                set url $candidate
                break
            }
        }
        # A SIMS with no <sources/> at all is our own share beside a legacy
        # ciphertext (BuildMessageStanza's `legacyOutside`, LegacySimsNode):
        # its source is the aesgcm:// body the ratchet covered, never a
        # source a server wrote beside it (omemo.tcl's legacyShare strips
        # any). Its <length/> is then ours too, which only a note carries,
        # so the note reads as inline.
        set sourceless [expr {[llength [xsearch $ms sources]] == 0
            && ([is_aesgcm_url $body] || [is_remote_attachment_url $body])}]
        if {$url eq "" && $sourceless} { set url $body }
        if {$url eq ""} continue
        set att [attachment_dict $url]
        set name [xsearch $ms file name -get body]
        if {$name ne ""} {
            # The sender's filename decides what is *displayed*, so it goes
            # through the same scrubbing a url-derived one does -- a name with
            # a bidi override in it reads as a different extension than it has.
            dict set att name [attachment_display_name $name]
            dict set att type [attachment_kind $name]
        }
        set mime [xsearch $ms file media-type -get body]
        if {$mime ne ""} {
            dict set att mime $mime
            # The media type is better evidence than the filename, which SIMS
            # does not require and an upload url need not carry: a share at
            # `https://host/AbCdEf` with `image/png` is a picture, and reading
            # the kind off the extension would file it as a document.
            if {[string match "image/*" [string tolower $mime]]} {
                dict set att type image
            }
        }
        set size [attachment_size [xsearch $ms file size -get body]]
        if {$size ne ""} { dict set att size $size }
        set att [MergeFileMetadata $att [xsearch $ms file -get node]]
        set hashes [hash_nodes [xsearch $ms file -get node]]
        if {[llength $hashes]} { dict set att hashes $hashes }
        set length [xsearch $ms file length -get body]
        set disposition [expr {$sourceless && [string is entier -strict $length]
            && $length > 0 ? "inline" : ""}]
        set att [MergeMediaKind $att $length $disposition]
        lappend atts [MergeThumbnail $msgNode $ms $att]
    }
    return $atts
}

# XEP-0446's <date/>, <desc/>, <width/> and <height/> (the XEP-0234 <file/>
# of SIMS has the first two) on an attachment: the date as unix seconds, a
# description as text, the pixels as positive integers; anything else is
# left out, as a missing one is.
proc MergeFileMetadata {att fileNode} {
    if {$fileNode eq ""} { return $att }
    set stamp [string trim [xsearch $fileNode date -get body]]
    if {$stamp ne ""} {
        set us [ParseTimestamp $stamp]
        if {$us ne "" && $us > 0} { dict set att date [expr {$us / 1000000}] }
    }
    set desc [xsearch $fileNode desc -get body]
    if {$desc ne ""} { dict set att desc $desc }
    foreach key {width height} {
        set v [string trim [xsearch $fileNode $key -get body]]
        if {[string is entier -strict $v] && $v > 0 && $v < 1000000} { dict set att $key $v }
    }
    # XEP-0446 before 0.2 (and XEP-0449's examples): <dimensions>WxH</...>.
    if {[regexp {^\s*(\d{1,6})x(\d{1,6})\s*$} [xsearch $fileNode dimensions -get body] -> w h]
            && $w > 0 && $h > 0} {
        if {[dict getdef $att width 0] == 0} { dict set att width [scan $w %d] }
        if {[dict getdef $att height 0] == 0} { dict set att height [scan $h %d] }
    }
    # https://ns.another.im/animation/0 (docs/protocol/animation-0.md): a GIF, or a
    # clip to be drawn as one -- playing at once, muted, looping -- such as
    # Telegram's (a silent MP4) through a gateway. Only a video or a GIF
    # picture is one; on anything else the hint is ignored.
    if {[llength [xsearch $fileNode animation -ns https://ns.another.im/animation/0]]} {
        set mime [string tolower [dict getdef $att mime ""]]
        if {[string match video/* $mime] || $mime eq "image/gif"} { dict set att kind animation }
    }
    return $att
}

# The running time and the kind a stanza states for a note or a clip.
#
# XEP-0446's <length/> is milliseconds; it becomes `duration`. The kind is
# what our own sends mean by it (`SfsNode`): an SFS share `inline` with an
# audio type is a voice note and one with a video type a video note, the
# things a reader plays in place. SIMS has no disposition, so there only
# audio with a length is a note -- the reading both clients already made of
# a length-bearing audio file from a client that marks nothing.
proc MergeMediaKind {att length disposition} {
    if {[string is entier -strict $length] && $length > 0} {
        dict set att duration $length
    }
    if {[dict get $att kind] ne ""} { return $att }
    set mime [string tolower [dict get $att mime]]
    if {$disposition eq "inline"} {
        if {[string match "audio/*" $mime]} { dict set att kind voice }
        if {[string match "video/*" $mime]} { dict set att kind video_note }
    } elseif {[string match "audio/*" $mime] && [dict get $att duration] > 0} {
        dict set att kind voice
    }
    return $att
}

# Put the stanza's XEP-0264 thumbnail on an attachment, if it has one we can
# use. Left alone otherwise: a missing thumbnail is the normal case, and the
# host derives one after downloading, from the bytes `file read` hands it.
proc MergeThumbnail {msgNode ms att} {
    set thumbs [xsearch $ms file thumbnail -ns urn:xmpp:thumbs:1]
    if {![llength $thumbs]} { return $att }
    # A received Matrix event's thumbnail (matrix.tcl MediaShare: its
    # mxc:// or megolm+https:// url, the key in the fragment), taken only
    # from a node the matrix module made, never off the wire: kept for
    # FetchThumbnails, which has the library fetch it (matrix FetchThumb)
    # and never puts the url on the row.
    if {[dict exists $msgNode matrix_decrypted] || [dict exists $msgNode matrix_media]} {
        foreach t $thumbs {
            set u [xsearch $t -get @uri]
            if {![is_mxc_url $u]} continue
            set info [dict create mime [xsearch $t -get @media-type]]
            foreach a {size width height} { dict set info $a [xsearch $t -get @$a] }
            dict set att thumb_mxc $u
            dict set att thumb_mxc_info $info
            break
        }
    }
    # A `cid:` whose bytes the stanza carries first, else an
    # inline `data:` picture of at most 16 KiB -- what anotherim-desktop
    # sends, and only that; the largest of several, as a share of ours
    # names a small PNG for Dino before its own (SfsNode) -- else the
    # first `cid:`, to fetch.
    set pick ""
    set inline ""
    set inlineLen 0
    foreach t $thumbs {
        set u [xsearch $t -get @uri]
        if {[string match "cid:*" $u]} {
            if {$pick eq ""} { set pick $t }
            if {[lindex [BobData $msgNode [string range $u 4 end]] 1] ne ""} {
                set pick $t
                set inline ""
                break
            }
        } elseif {[regexp {^data:(image/(?:png|jpeg|webp));base64,([A-Za-z0-9+/]+={0,2})$} $u -> dMime dData]
                && [string length $dData] <= 21848
                && [string length $dData] > $inlineLen} {
            set inline [thumb_data_uri $dMime $dData]
            set inlineLen [string length $dData]
            set inlineNode $t
        }
    }
    if {$inline ne "" && ($pick eq "" || [lindex [BobData $msgNode \
            [string range [xsearch $pick -get @uri] 4 end]] 1] eq "")} {
        dict set att thumb $inline
        foreach {attr key} {@width thumb_width @height thumb_height} {
            set v [xsearch $inlineNode -get $attr]
            if {[string is entier -strict $v] && $v > 0} { dict set att $key $v }
        }
        return $att
    }
    if {$pick eq ""} { return $att }
    set uri [xsearch $pick -get @uri]
    set mime [xsearch $pick -get @media-type]
    # Only a `cid:` is resolved, and only from this stanza (see file.tcl):
    # an http(s) thumbnail would be a second request to the sender's host,
    # made on render, which is exactly what having a thumbnail is meant to
    # avoid.
    if {![string match "cid:*" $uri]} { return $att }
    set cid [string range $uri 4 end]
    lassign [BobData $msgNode $cid] bobMime b64
    if {$b64 eq ""} {
        # Not inlined (or not what its cid says): the cid is kept for
        # ParseMessage to fetch from the sender when it may (FetchThumbnails).
        if {[::tacky::bob::valid $cid]} {
            dict set att thumb_cid $cid
            dict set att thumb_cid_type $mime
            foreach {attr key} {@width thumb_width @height thumb_height} {
                set v [xsearch $pick -get $attr]
                if {[string is entier -strict $v] && $v > 0} { dict set att $key $v }
            }
        }
        return $att
    }
    if {$mime eq ""} { set mime $bobMime }
    set data [thumb_data_uri $mime $b64]
    if {$data eq ""} { return $att }
    dict set att thumb $data
    foreach {attr key} {@width thumb_width @height thumb_height} {
        set v [xsearch $pick -get $attr]
        if {[string is entier -strict $v] && $v > 0} { dict set att $key $v }
    }
    return $att
}

# XEP-0231: the <data/> in this stanza with that content id, as {mime base64}.
# Only a <data/> whose bytes hash to its cid (::tacky::bob::check) counts:
# a stanza could otherwise carry any picture under a name that promises
# another.
proc BobData {msgNode cid} {
    foreach node [xsearch $msgNode data -ns urn:xmpp:bob] {
        if {[xsearch $node -get @cid] ne $cid} continue
        if {[catch {::tacky::bob::check $cid [xsearch $node -get body] [thumb_max_bytes]} bytes]} continue
        return [list [xsearch $node -get @type] [binary encode base64 $bytes]]
    }
    return {}
}

# A received attachment has no `path`: only our own send sets one.
#
# `thumb` is a `data:` URI when the message carried a XEP-0264 thumbnail, so a
# client renders it with no request and no decoding of its own. The two sizes
# beside it are the *thumbnail's* own, as XEP-0264 defines them -- not the
# original's, which the stanza never states. They still give a view the aspect
# ratio to reserve a box with, which is the thing it actually needs.
proc attachment_dict {url} {
    set name [attachment_url_name $url]
    # The media type is guessed from the name, as it is for an outgoing share
    # (`ShareAttachment`), rather than left empty for a plain XEP-0066 one:
    # empty is what a client has to hand a blob, and a browser handed an
    # `application/octet-stream` image offers to save it instead of showing it.
    # SIMS overwrites this with the type its sender actually stated.
    dict create url $url path "" type [attachment_kind $url] \
        name $name size "" mime [attachment_mime $name] \
        thumb "" thumb_width 0 thumb_height 0 kind "" duration 0 \
        date 0 desc "" width 0 height 0
}

# A stated file <size/> (XEP-0234's, under SIMS or SFS) as a byte count the
# store's 64-bit column holds: plain digits, at most 2^63-1, else "" (the
# size not known). -1, 2^64 or a word are no size; XEP-0446 types it
# xs:unsignedLong, and a negative one is nothing a sender can mean.
proc attachment_size {v} {
    set v [string trim $v]
    if {![regexp {^[0-9]{1,19}$} $v] || $v > 9223372036854775807} { return "" }
    return [scan $v %lld]
}

# Display text for a message with attachments: the body, emptied when it is
# just the (OOB-duplicated) attachment URL, kept when it carries real text.
proc attachment_caption {body attachments} {
    set trimmed [string trim $body]
    foreach att $attachments {
        if {$trimmed eq [dict get $att url]} { return "" }
    }
    # A body that is one aesgcm:// url beside an attachment is the share's
    # stand-in, never words: an older forward of an OMEMO file into the
    # clear carried the original's aesgcm:// body inside its <forwarded/>
    # while the share went up again under a fresh url, and such a row is
    # not to show its key as text.
    if {[llength $attachments] > 0 && [is_media_key_url $trimmed]
            && ![regexp {\s} $trimmed]} {
        return ""
    }
    return $body
}

# The media-kinds set a message row carries (MEDIA.md §3, schema v12's
# `media` column): a space-separated, ordered set of `image video audio
# file webxdc link`. Each attachment contributes one kind, read from its
# mime first (image/*, video/*, audio/*), then its `kind` (a video note is
# video, a voice note audio), then its `type`, and `file` for
# anything else; a XEP-0491 app (application/webxdc+zip, or a .xdc) is a
# `file` and a `webxdc` both; the body contributes `link` when it names an http(s) URL
# that is not one of the message's own attachment URLs (an OOB-duplicated
# body is the share, not a link). '' for a text-only message.
proc media_kinds {attachments body} {
    set found {}
    set urls {}
    foreach att $attachments {
        if {[catch {dict size $att}]} continue
        set mime [string tolower [dict getdef $att mime ""]]
        set kind [dict getdef $att kind ""]
        set url  [dict getdef $att url ""]
        if {$url ne ""} { lappend urls $url }
        if {[string match image/* $mime]} {
            set k image
        } elseif {[string match video/* $mime] || $kind eq "video_note"} {
            set k video
        } elseif {[string match audio/* $mime] || $kind eq "voice"} {
            set k audio
        } elseif {[dict getdef $att type ""] eq "image"} {
            set k image
        } else {
            set k file
        }
        dict set found $k 1
        if {$k eq "file" && [llength [info commands ::webxdc::is_app_attachment]]
                && [::webxdc::is_app_attachment $att]} { dict set found webxdc 1 }
    }
    foreach link [body_links $body] {
        if {$link ni $urls} { dict set found link 1; break }
    }
    set out {}
    foreach k {image video audio file webxdc link} {
        if {[dict exists $found $k]} { lappend out $k }
    }
    return [join $out " "]
}

# The http(s), mailto: and geo: URLs a body names, in order, trailing
# punctuation dropped. The rule the `link` kind and a browser's Links tab
# share.
proc body_links {body} {
    # Kept in a dict for the dedup, in the order first seen: a list's `ni`
    # looked at every link found before each one.
    set out [dict create]
    foreach url [regexp -all -inline {(?:https?://|mailto:|geo:)[^\s<>"']+} $body] {
        regexp {^(?:https?://|mailto:|geo:)} $url scheme
        set url [TrimLinkTail $url]
        # A scheme with nothing after it (the trim may have taken its colon).
        if {[string length $url] <= [string length $scheme]} continue
        dict set out $url 1
    }
    return [dict keys $out]
}

# Punctuation that ends the sentence rather than the link, and a closing
# bracket the link never opened: "(see https://example.com/a)" leaves the
# paren out, "https://example.com/a_(b)" keeps it.
# One walk back from the end, the brackets counted once and a closing one
# taken off the count as it goes, then one cut: a range and two splits of
# the whole URL per character trimmed made a long run of punctuation
# quadratic.
proc TrimLinkTail {url} {
    set pairs [dict create ) ( \] \[ \} \{]
    set end [expr {[string length $url] - 1}]
    set counted 0
    while {$end >= 0} {
        set ch [string index $url $end]
        if {$ch in {. , ; : ! ?}} {
            incr end -1
            continue
        }
        if {[dict exists $pairs $ch]} {
            if {!$counted} {
                foreach c {( ) [ ] \{ \}} { set n($c) 0 }
                foreach c [regexp -all -inline {[][(){}]} [string range $url 0 $end]] {
                    incr n($c)
                }
                set counted 1
            }
            if {$n($ch) > $n([dict get $pairs $ch])} {
                incr n($ch) -1
                incr end -1
                continue
            }
        }
        break
    }
    return [string range $url 0 $end]
}

# Character ranges where $query matched $text, as a flat {offset length ...}
# list, offsets in characters (code points) into the string they index.
# Mirrors the store's match: each query word against the start of a body word,
# folded as unicode61 folds. Diacritics are the one thing it can't follow, so
# a hit found only through those is marked nowhere rather than wrongly.
proc search_match_ranges {text query} {
    if {$text eq ""} { return {} }
    set haystack [string tolower $text]
    set ranges {}
    foreach word [search_query_words $query] {
        set needle [string tolower $word]
        set len [string length $needle]
        set pos 0
        while {[set at [string first $needle $haystack $pos]] >= 0} {
            set before [string index $haystack [expr {$at - 1}]]
            if {$at == 0 || ![string is alnum -strict $before]} {
                lappend ranges [list $at $len]
            }
            set pos [expr {$at + 1}]
        }
    }
    # Repeated or prefix-overlapping query words can land on one spot.
    return [concat {*}[lsort -integer -index 0 [lsort -unique $ranges]]]
}

# Everything about an outgoing share except its url, which does not exist
# until the bytes are on a server.
#
# Two kinds of caller, and the difference between them is the whole reason
# this is a value passed along rather than a path read twice. One hands over a
# local `-path` and lets the file module do the upload: name, size and type
# are read off the file. The other did the upload itself -- a browser holds a
# `File`, not a path, and has an HTTP client of its own -- and says what it
# knows, the url standing in for anything it left out.
proc ShareAttachment {args} {
    array set opts {-path "" -name "" -size "" -mime "" -url "" \
        -thumb "" -thumb-width 0 -thumb-height 0 -thumb-png "" -kind "" -duration 0 \
        -width 0 -height 0 -desc ""}
    array set opts $args
    # A thumbnail only ever comes from the caller: it is made from the file,
    # and the one caller holding a file we never see is the one that uploads
    # its own bytes. `thumb_data_uri` is not applied here -- the caller passes
    # a `data:` URI or nothing, and `BuildMessageStanza` checks it before it
    # can reach a wire.
    set thumb [dict create thumb $opts(-thumb) \
        thumb_width $opts(-thumb-width) thumb_height $opts(-thumb-height) \
        kind $opts(-kind) duration $opts(-duration)]
    # The host's small PNG beside it (since 1.3.0), kept on the row for a
    # retry; SfsNode checks it (thumb_png_parts) and names it first.
    if {$opts(-thumb-png) ne ""} { dict set thumb thumb_png $opts(-thumb-png) }
    # XEP-0446's other metadata: the pixels of the original (the host's to
    # say, as Tacky decodes no picture), a description, the file's date, and
    # the XEP-0447 id a later <sources/> names.
    foreach {key opt} {width -width height -height} {
        set v $opts($opt)
        dict set thumb $key [expr {[string is entier -strict $v] && $v > 0 ? $v : 0}]
    }
    dict set thumb desc $opts(-desc)
    dict set thumb sfs_id [sfs_new_id]
    set path $opts(-path)
    dict set thumb date [expr {$path ne "" && [file isfile $path] ? [file mtime $path] : 0}]
    if {$path ne ""} {
        # The user's name for the file, not the one the host keeps its
        # bytes under.
        set name [attachment_file_name $opts(-name)]
        if {$name eq ""} { set name [file tail $path] }
        # The kind and type by the path's extension, else the name's, else
        # the host's -mime: a file downloaded from an
        # encrypted upload is kept under a name with no extension, its url
        # having none (upload_hidden_slot).
        set kind [attachment_kind $path]
        if {$kind eq "file"} { set kind [attachment_kind $name] }
        set mime [attachment_mime $path]
        if {$mime eq "application/octet-stream"} { set mime [attachment_mime $name] }
        if {$mime eq "application/octet-stream" && [string trim $opts(-mime)] ne ""} {
            set mime [string tolower [string trim $opts(-mime)]]
        }
        return [dict merge $thumb [dict create path $path \
            type $kind \
            name $name \
            size [expr {[file isfile $path] ? [file size $path] : ""}] \
            mime $mime]]
    }
    set name $opts(-name)
    if {$name eq ""} { set name [attachment_url_name $opts(-url)] }
    set mime $opts(-mime)
    if {$mime eq ""} { set mime [attachment_mime $name] }
    return [dict merge $thumb [dict create path "" \
        type [attachment_kind $name] \
        name $name size $opts(-size) mime $mime]]
}

# https://ns.another.im/animation/0 (docs/protocol/animation-0.md, written since
# 1.3.0): the hint in a share's <file/> that the clip is drawn playing,
# muted and looping. The media type an animation send goes as: the path's
# own when its extension names one, else the host's -mime, else the name's
# (or the url's); an error in words when that is no GIF, WebM or MP4, or
# when the file is also a note (KIND). Nothing is converted.
proc AnimationMime {path url name mime kind} {
    if {$kind ni {"" animation}} {
        error "an animation cannot also be a $kind"
    }
    set m ""
    if {$path ne ""} { set m [attachment_mime $path] }
    if {$m in {"" application/octet-stream}} { set m [string tolower [string trim $mime]] }
    if {$m eq ""} {
        set m [attachment_mime [if {$name ne ""} {string cat $name} else {attachment_url_name $url}]]
    }
    if {$m ni {image/gif video/webm video/mp4}} {
        error "an animation is a GIF, WebM or MP4 file, not $m"
    }
    return $m
}

# Whether an album file (send_album's dict) asks to go as an animation.
proc AlbumAnimation {f} {
    set v [dict getdef $f animation 0]
    expr {[string is true -strict $v] && $v}
}

proc AnimationNode {} {
    j animation -ns https://ns.another.im/animation/0
}

# Whether $h is a SHA-256 in base64 (XEP-0300): 32 bytes.
proc ValidSha256 {h} {
    if {$h eq "" || ![regexp {^[A-Za-z0-9+/]{43}=$} $h]} { return 0 }
    return 1
}

# A fresh id for a stanza we send, its @id and its XEP-0359 origin-id: a
# random UUID (RFC 9562 version 4), as XEP-0359 §2.1 recommends, which says
# nothing of when it was sent and cannot be guessed (XEP-0359 §3, XEP-0424
# §5.2: globally unique). The row's key stays the send's `clock
# microseconds`. rand() stands in where the CSPRNG is missing (an id is
# no secret, but such ids can be guessed): said once in the log.
proc new_wire_id {} {
    if {[catch {::tacky::omemo::random 16} r] || [string length $r] != 16} {
        if {![info exists ::tacky_message_weak_ids]} {
            set ::tacky_message_weak_ids 1
            jlog warn "message: no CSPRNG (::tacky::omemo::random): stanza ids come from rand() and can be guessed"
        }
        set r ""
        for {set i 0} {$i < 16} {incr i} {
            append r [binary format c [expr {int(rand() * 256)}]]
        }
    }
    binary scan $r H* hex
    set hex [string replace $hex 12 12 4]
    set hex [string replace $hex 16 16 [string index 89ab [expr {"0x[string index $hex 16]" & 3}]]]
    return [string range $hex 0 7]-[string range $hex 8 11]-[string range $hex 12 15]-[string range $hex 16 19]-[string range $hex 20 31]
}

# A fresh XEP-0447 file-sharing id.
proc sfs_new_id {} {
    if {[catch {binary encode hex [::tacky::omemo::random 8]} id]} {
        set id [format %08x%08x [expr {int(rand() * 0xffffffff)}] [clock clicks]]
    }
    return sfs-$id
}

# The single-element list a message row carries. `url` is empty while an
# upload is still in flight, which is what marks the row `uploading` to a
# client reading it.
proc ShareAttachments {att url} {
    return [list [dict replace $att url $url]]
}

# The shares a forward carries on, one forward each (an album's files):
# the row's attachments that have a url, in their order, each with every
# key a share dict is read by; {} when the row has none. `kind` and
# `duration` go with it, so a voice note forwards as a voice note, and so
# does `path`: the local copy the target chat draws without fetching, and
# what a forward re-uploads when the url cannot be reused.
proc ForwardShares {row} {
    if {![dict exists $row attachments]} { return {} }
    set out {}
    foreach att [dict get $row attachments] {
        if {[dict exists $att url] && [dict get $att url] ne ""} {
            lappend out [dict merge {url "" path "" type file name "" size "" mime "" \
                thumb "" thumb_width 0 thumb_height 0 kind "" duration 0} $att]
        }
    }
    return $out
}

# The attachments of $row at the 0-based places $files names (a host's
# choice of the files of Message.content.attachments), in the row's order,
# each once. An empty list, a place that is no integer or is out of range,
# or (for a forward) a chosen file with no url yet is an error naming
# $what, so a call fails before it does anything.
proc ChosenAttachments {row files what} {
    set atts [dict getdef $row attachments {}]
    if {![llength $files]} { error "$what: -files names no file" }
    set picked {}
    foreach i $files {
        if {![string is entier -strict $i] || $i < 0 || $i >= [llength $atts]} {
            error "$what: no file $i in the message (it has [llength $atts])"
        }
        dict set picked [expr {$i + 0}] 1
    }
    set out {}
    set n 0
    foreach att $atts {
        if {[dict exists $picked $n]} {
            if {$what eq "forward" && [dict getdef $att url ""] eq ""} {
                error "$what: file $n of the message has nothing to share yet"
            }
            lappend out $att
        }
        incr n
    }
    return $out
}

# $body without the url of any of $atts, trimmed; "" when nothing else
# is left.
proc WithoutAttachmentUrls {body atts} {
    set map {}
    foreach att $atts {
        set u [dict getdef $att url ""]
        if {$u ne ""} { lappend map $u "" }
    }
    if {![llength $map]} { return $body }
    set out [string map $map $body]
    if {$out eq $body} { return $body }
    return [string trim $out]
}

# A forwarded body as it may go out in the clear: without the share's url
# (a XEP-0454 share's body is its aesgcm:// url, which a fresh url replaces)
# and without any other aesgcm:// url, whose fragment is a media key. What
# is left, trimmed, is the caption; "" when the body was only urls. A body
# with no aesgcm:// url in it and no share url is returned as it is.
proc ForwardPlainBody {body shareUrl} {
    set out $body
    if {$shareUrl ne "" && [is_media_key_url $shareUrl]} {
        set out [string map [list $shareUrl ""] $out]
    }
    if {[regexp -nocase {aes(?:gcm|cbc)://} $out]} {
        regsub -all -nocase {aes(?:gcm|cbc)://[^\s<>"']+} $out "" out
    }
    if {$out eq $body} { return $body }
    return [string trim $out]
}

# Author identity within a chat: full `room/nick` for MUC chats (resource
# is the participant's stable nick), bare JID for 1:1 (resource is an
# ephemeral client tag with no identity meaning). chat_jid shapes:
# `room@muc?join` (groupchat) and `room@muc/nick` (PM) are MUC; anything
# else is 1:1.
# Whether the row holding a stanza-id (its origin_id and from_jid) is another
# message than one from $fromJid with origin-id (or @id) $originId: another
# author, or both origin-ids known and different. A resource on the row's
# (a row from before authors were stored bare) or a bare JID's case is no
# difference.
proc SidHolderDiffers {heldOrigin heldFrom fromJid originId} {
    if {![catch {jid bare $heldFrom} b]} { set heldFrom $b }
    expr {![string equal -nocase $heldFrom $fromJid]
        || ($heldOrigin ne "" && $originId ne "" && $heldOrigin ne $originId)}
}

# Whether a stored row ($held: its origin_id, from_jid and body) is the
# message of an archive copy from $fromJid with origin-id (or @id)
# $originId and body $body (message.tcl RearchivedRow): the same author,
# and the same origin-id, or with either missing the same body.
proc RearchivedSame {held fromJid originId body} {
    set heldOrigin [dict get $held origin_id]
    if {[SidHolderDiffers $heldOrigin [dict get $held from_jid] $fromJid $originId]} { return 0 }
    if {$heldOrigin ne "" && $originId ne ""} { return 1 }
    expr {$body ne "" && [dict get $held body] eq $body}
}

proc NormalizeAuthorJid {chatJid fromJid} {
    if {[IsMucChatJid $chatJid]} {
        return $fromJid
    }
    return [jid bare $fromJid]
}

# The author a reply quotes (messagestore RowToDict's reply_author_jid), as
# NormalizeAuthorJid has it, or "" when there is none to tell: the reply's
# to= is a SHOULD (XEP-0461) and arrives missing, or is the peer's attribute
# stored as sent and no JID, and a quoted row the store lacks has no from_jid
# to fall back on. Reading a row back never fails over it, which would fail
# every history page and chat-list update that row is on.
proc ReplyAuthorJid {chatJid jid} {
    if {$jid eq "" || [catch {NormalizeAuthorJid $chatJid $jid} author]} { return "" }
    return $author
}

# Who a share's advertised hashes are recorded for (file.tcl ExpectHashes
# -from, sfs_hash_key): the author as NormalizeAuthorJid has it, except a
# room occupant the room vouches an occupant-id for (XEP-0421; OccupantIdOf,
# a row's occupant_id), which is that id in the room, written
# `occupant-id:ID@room`: a nick is not an identity, and another occupant
# who takes it later must not be judged by the hashes the first one gave,
# nor have its own judged by them. No JID is spelt so (a localpart has no
# ':'), so neither a contact nor a nick can stand for it. A room's
# occupant with none stays room/nick. The real JID behind a nick is not
# used: the occupant list says who holds the nick now, which for a page of
# the archive is not who held it then.
proc HashAuthorKey {chatJid fromJid occupantId} {
    if {$occupantId ne "" && [IsRoomChatJid $chatJid] && [jid valid $fromJid]
            && [jid resource $fromJid] ne ""} {
        return "occupant-id:$occupantId@[jid norm [jid bare $fromJid]]"
    }
    return [NormalizeAuthorJid $chatJid $fromJid]
}

# Resource component for 1:1 senders (the ephemeral client tag — useful
# for debug / per-resource features). Empty for MUC, where the resource
# is the nick and lives in from_jid.
proc SplitFromResource {chatJid fromJid} {
    if {[IsMucChatJid $chatJid]} {
        return ""
    }
    return [jid resource $fromJid]
}

# The sorted features of a disco#info answer, or "unknown" for an error or a
# result that carries no <query/> -- no answer at all, rather than an entity
# with no features.
proc DiscoFeatures {stanza} {
    if {[xsearch $stanza -get @type] ne "result"} { return unknown }
    set q [xsearch $stanza query -ns http://jabber.org/protocol/disco#info]
    if {[llength $q] == 0} { return unknown }
    lsort -unique [xsearch [lindex $q 0] feature -gather @var]
}

# The 'id' attribute a stored incoming row's stanza carried -- what a XEP-0333
# marker names in a 1:1 -- read off its raw_xml (the decrypted form for
# OMEMO keeps the outer attributes); the origin-id when there is no stanza
# to read, which is the @id wherever the sender sent no <origin-id/>.
proc RowStanzaId {row} {
    set xml [dict getdef $row raw_xml ""]
    if {$xml ne "" && ![catch {::tacky::core::xml::parse "<w xmlns='jabber:client'>$xml</w>"} wrap]} {
        set node [lindex [dict get $wrap children] 0]
        if {$node ne ""} {
            set id [xsearch $node -get @id]
            if {$id ne ""} { return $id }
        }
    }
    return [dict getdef $row origin_id ""]
}

# Whether a stored incoming row's stanza carried XEP-0333 <markable/>: its
# raw_xml is the stanza as received (the decrypted form for OMEMO, where the
# element may ride inside the envelope), written with the stream's default
# namespace left off, so it is read inside a jabber:client wrapper. A row
# with none is not markable.
proc RowMarkable {row} {
    set xml [dict getdef $row raw_xml ""]
    if {$xml eq ""} { return 0 }
    if {[catch {::tacky::core::xml::parse "<w xmlns='jabber:client'>$xml</w>"} wrap]} { return 0 }
    set node [lindex [dict get $wrap children] 0]
    if {$node eq ""} { return 0 }
    expr {[llength [xsearch $node markable -ns urn:xmpp:chat-markers:0]] > 0}
}

proc IsMucChatJid {chatJid} {
    expr {[string match {*\?join} $chatJid] || [string match */* $chatJid]}
}

# A room's groupchat (`room@muc?join`) alone, not a PM: what the room itself
# stamps and moderates. A PM's partner never sees the room's archive id and
# retracts its own messages, as a 1:1 peer does.
proc IsRoomChatJid {chatJid} {
    string match {*\?join} $chatJid
}

# The source of a directly sent file's announcement: XEP-0358's
# <jinglepub/> as XEP-0447 §2.1 names it, `from` the full JID that
# initiated the session and `id` the session's sid, with the XEP-0234
# description it is a session of. Inside the share's <sources/> in a plain
# chat or the OMEMO 2 envelope; alone beside a legacy ciphertext.
proc jinglepub_node {share} {
    return [j jinglepub -ns urn:xmpp:jinglepub:1 -from [dict getdef $share p2p_from ""] \
            -id [dict getdef $share p2p_sid ""] {
        j description -ns urn:xmpp:jingle:apps:file-transfer:5
    }]
}

# {sid from} of a XEP-0447 share's or a message's own <jinglepub/> for a
# XEP-0234 session, or {}: one with no id, for another application, or
# whose from is no JID.
proc jinglepub_of {node} {
    if {$node eq ""} { return {} }
    foreach pub [xsearch $node jinglepub -ns urn:xmpp:jinglepub:1] {
        if {[llength [xsearch $pub description -ns urn:xmpp:jingle:apps:file-transfer:5]] == 0} continue
        set sid [xsearch $pub -get @id]
        if {$sid eq ""} continue
        set from [xsearch $pub -get @from]
        if {$from ne "" && ![jid valid $from]} continue
        return [list $sid $from]
    }
    return {}
}

# A message's own <jinglepub/> (XEP-0358 §2.1, beside a legacy OMEMO
# ciphertext: a direct file's announcement) as the `jinglepub {sid from}`
# its parsed dict carries for MergeP2pAnnouncement, or nothing.
proc ParsedJinglepub {msgNode} {
    set pub [jinglepub_of $msgNode]
    if {![llength $pub]} { return {} }
    return [list jinglepub $pub]
}

# OTR's whitespace tag (OTR v3, "Tagged plaintext messages": 16 bytes of
# spaces and tabs, then an 8-byte tag per version offered) ending a body,
# cut off: the protocol says it is stripped before the message is shown,
# and the row would keep it. Only a tag at the end (what
# the clients that send one do) is cut, so no offset into the body moves.
proc StripOtrTag {body} {
    set base " \t  \t\t\t\t \t \t \t  "
    set at [string last $base $body]
    if {$at < 0} { return $body }
    set rest [string range $body [expr {$at + 16}] end]
    if {[string length $rest] % 8} { return $body }
    for {set i 0} {$i < [string length $rest]} {incr i 8} {
        if {[string range $rest $i [expr {$i + 7}]] ni
                [list " \t \t  \t " "  \t\t  \t " "  \t\t  \t\t"]} { return $body }
    }
    string range $body 0 [expr {$at - 1}]
}

# The <body/> of a row's stanza as it came (raw_xml: the decrypted form
# for OMEMO), before any fallback was cut from it; "" when there is none.
proc RawBody {xml} {
    if {$xml eq ""} { return "" }
    if {[catch {::tacky::core::xml::parse "<w xmlns='jabber:client'>$xml</w>"} wrap]} { return "" }
    set node [lindex [dict get $wrap children] 0]
    if {$node eq ""} { return "" }
    return [xsearch $node body -get body]
}

# A message whose direct-file marker is not the sender's word (a legacy
# OMEMO message that is no announcement, MergeP2pAnnouncement) without it:
# no session, no attachment without bytes, and, when that leaves it with
# no attachment, its text as it came ($text) in place of what a share's
# fallback cut.
proc WithoutP2pMarker {msg text} {
    dict unset msg jinglepub
    set atts [lmap a [dict getdef $msg attachments {}] {
        if {![catch {dict size $a}] && [dict getdef $a p2p 0] && [dict getdef $a url ""] eq ""} continue
        set a
    }]
    dict set msg attachments $atts
    if {![llength $atts] && [dict getdef $msg body ""] eq ""} { dict set msg body $text }
    return $msg
}

# The fallback body of the announcement: what a reader without XEP-0447
# (or, under the legacy OMEMO profile, every reader) sees. Nothing beyond
# what the share says (XEP-0447 §2.1): the name, and that the file is
# offered over a direct session rather than at a url.
proc p2p_fallback_body {name} {
    return "📎 $name (file offered directly)"
}

# Whether $body is the fallback body of the one direct file among
# $attachments that has no bytes here (p2p_fallback_body of its name): the
# announcement's own words, which its file row stands for. Older
# builds sent it under OMEMO 2 with no XEP-0428 <fallback/> inside the
# envelope, so the words are recognised instead.
proc IsP2pFallbackBody {attachments body} {
    if {[llength $attachments] != 1} { return 0 }
    set a [lindex $attachments 0]
    if {[catch {dict size $a}] || ![dict getdef $a p2p 0] || [dict getdef $a url ""] ne ""} {
        return 0
    }
    expr {[string trim $body] eq [p2p_fallback_body [dict getdef $a name ""]]}
}

# The sender's XEP-0421 <occupant-id/> off a message node, or "": the one key
# message.tcl stores as occupant_id and compares a room's authors by.
proc stanza_occupant_id {msgNode} {
    return [xsearch $msgNode occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
}

# https://ns.another.im/silent/0 (docs/protocol/silent-0.md): the marker a silent
# message carries beside everything else, outside any encryption.
proc SilentEl {} {
    j silent -ns https://ns.another.im/silent/0
}

# The stanza with the silent marker as a direct child, once.
proc WithSilent {stanza} {
    if {[IsSilent $stanza]} { return $stanza }
    dict lappend stanza children [SilentEl]
    return $stanza
}

# Whether a message asks to be announced quietly: https://ns.another.im/silent/0's
# <silent/> or XEP-0334's proposed <no-notify/>, as a direct child (one
# inside an encryption is never read: omemo.tcl SERVER_SIDE drops it from
# the decrypted message).
proc IsSilent {msgNode} {
    foreach c [dict getdef $msgNode children {}] {
        set tag [dict get $c tag]
        set ns [dict get $c ns]
        if {($tag eq "silent" && $ns eq "https://ns.another.im/silent/0")
                || ($tag eq "no-notify" && $ns eq "urn:xmpp:hints")} { return 1 }
    }
    return 0
}

# A <message/> as it goes to a scheduler (schedule.tcl): its XEP-0085
# chat state left out (it is sent hours from now, when nobody is typing),
# and the silent marker added for a silent one.
proc ScheduledStanza {stanza silent} {
    set kids {}
    foreach c [dict get $stanza children] {
        if {[dict get $c ns] eq "http://jabber.org/protocol/chatstates"} continue
        lappend kids $c
    }
    dict set stanza children $kids
    if {[string is true -strict $silent] && $silent} { set stanza [WithSilent $stanza] }
    return $stanza
}

# Drop the oldest key (the first in its order) of the dict in the caller's
# variable $var, in place: the bounded memories evict so. `dict keys` built
# a list of every key to take the first, and the dict was copied whenever
# that list or a `dict remove` held it beside the variable.
proc DropOldestKey {var} {
    upvar 1 $var d
    dict for {k -} $d break
    if {[info exists k]} { dict unset d $k }
}
