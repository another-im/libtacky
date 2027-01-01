# Overview: see messagestore.tcl for the sparse-cache complexities.

# Message dict keys: timestamp, chat_jid, from_jid, from_resource, body,
#   server_id, own_id, origin_id, reply_id, reply_to, raw_xml (debug),
#   server_status, encryption, fail_reason, attachments, thread,
#   thread_parent (XEP-0201: '' on the chat's timeline; see message/chatthreads.tcl),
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
    # A 1:1 chat's history from the contact's own archive (contactarchive.tcl).
    component gwhistory -public gwhistory
    # Our server's clock against ours, XEP-0202 (serverclock.tcl). Its
    # methods keep their names here for the other modules (calls, client,
    # gwhistory, muc) and for this one's own stamps.
    component serverclock -public serverclock
    # The read points shared with our other devices, XEP-0490 (mds.tcl).
    component mds -public mds
    # Our corrections, retractions and reactions until the server has them,
    # and what a refusal of one puts back (message/changes.tcl). The names
    # the other modules and the suites know it by:
    component changes -public changes
    delegate method SetReactions to changes as react
    delegate method SendReactions to changes as sendReaction
    delegate method HoldReactions to changes as keepRow
    delegate method ReadHeldReactions to changes as read
    delegate method FlushHeldReactions to changes as pumpAll
    delegate method ChangesWaiting to changes as waiting
    delegate method ChangeFailed to changes as failed
    delegate method OpReplay to changes as replay
    delegate method HoldRoomOp to changes as holdStanza
    # A line of ours, from the call to the wire (message/sending.tcl).
    component sending -public sending
    tackymethod send {args} { $sending send {*}$args }
    tackymethod send_location {args} { $sending send_location {*}$args }
    tackymethod send_contact {args} { $sending send_contact {*}$args }
    # The stanza of a message of ours (message/compose.tcl).
    component compose -public compose
    delegate method BuildMessageStanza to compose as build
    # How fast a room takes our messages (message/roompace.tcl).
    component roompace -public roompace
    # A line acked and refused with nobody there to hear it (message/roomlost.tcl).
    component roomlost -public roomlost
    # What a reply of ours names and quotes (message/replies.tcl).
    component replies -public replies
    delegate method ReplyTargetText to replies as text
    delegate method TidyQuotes to replies as tidy
    # How a file is told of in a message (message/shares.tcl).
    component shares -public shares
    # Which encryption a message goes under, and who makes it (message/sealing.tcl).
    component sealing -public sealing
    delegate method OutgoingEncMode to sealing as mode
    delegate method OpenpgpChosen to sealing as openpgpChosen
    delegate method OpenpgpRefuses to sealing as refuses
    delegate method CanSeal to sealing as can
    delegate method Sealer to sealing as sealer
    delegate method OpenpgpOff to sealing as openpgpOff
    delegate method SealedMarker to sealing as marker
    delegate method SealedFallback to sealing as fallback
    delegate method SealAs to sealing as as
    delegate method MustEncrypt to sealing as mustEncrypt
    delegate method EncryptsNow to sealing as encryptsNow
    delegate method UploadPeer to sealing as uploadPeer
    # Who writes a chat's messages (message/writers.tcl).
    component writers -public writers
    # What goes encrypted or not at all (message/sealedonly.tcl).
    component sealedonly -public sealedonly
    delegate method PrivateChat to writers as private
    delegate method SecretChat to writers as isPrivate
    delegate method MatrixRoutes to writers as routed
    delegate method WriterOf to writers as of
    delegate method carriers to writers
    delegate method MarkCarried to writers as mark
    delegate method CarriedBy to writers as marked
    delegate method IsCarried to writers as carried
    delegate method RefuseSecret to writers as refuse
    # What waits until a room has said what it is (message/lobby.tcl).
    component lobby -public lobby
    delegate method RowUndecided to lobby as undecided
    delegate method RoomSaid to lobby as said
    delegate method LobbyCancel to lobby as cancel
    # Receipts and markers, sealed where they can be (message/sealedsignals.tcl).
    component sealedsignals -public sealedsignals
    delegate method SealedSignal to sealedsignals as form
    delegate method SendSignal to sealedsignals as send
    delegate method FlushHeldSignals to sealedsignals as flush
    delegate method FlushSignalsOf to sealedsignals as flushOf

    # The sealed ones that wait, as they may not be needed (message/tickwait.tcl).
    component tickwait -public tickwait
    # XEP-0297: a message sent on to another chat (message/files/forwarding.tcl).
    component forwarding -public forwarding
    tackymethod forward {args} { $forwarding forward {*}$args }
    delegate method OnForwardFetched to forwarding as Fetched
    delegate method OnForwardUploaded to forwarding as fileUp
    delegate method ForwardWire to forwarding as wire
    # XEP-0449 in an encrypted chat: the picture beside a sticker
    # (message/files/stickercopy.tcl).
    component stickercopy -public stickercopy
    delegate method PrepareStickerFallback to stickercopy as prepare
    # XEP-0367: what follows a media message of ours, its caption and an
    # album's sources (message/files/followups.tcl).
    component followups -public followups
    tackymethod set_caption {args} { $followups set_caption {*}$args }
    delegate method AfterWrite to followups as written
    delegate method SendAttachTail to followups as send
    delegate method FlushAttachTails to followups as flush
    delegate method ResendSources to followups as resend
    delegate method FlushSealedSources to followups as flushSealed
    delegate method AckSources to followups as acked
    # XEP-0447: several files as one album (message/files/albums.tcl).
    component albums -public albums
    tackymethod send_album {args} { $albums send_album {*}$args }
    delegate method AlbumNext to albums as next
    delegate method OnAlbumUploaded to albums as FileUp
    delegate method AlbumSend to albums as Send
    delegate method AlbumAnnouncement to albums as announcement
    delegate method AlbumWire to albums as wire
    # XEP-0234: a file's row while it goes, or came, straight from device to
    # device (message/files/directs.tcl).
    component directs -public directs
    tackymethod p2p_target {args} { $directs p2p_target {*}$args }
    tackymethod send_direct {args} { $directs send_direct {*}$args }
    delegate method DirectTarget to directs as target
    delegate method DirectOffer to directs as canOffer
    delegate method DirectRefusal to directs as refusal
    delegate method HostUploads to directs as hostUploads
    delegate method OnP2pOutcome to directs as ended
    delegate method insert_p2p_offer to directs
    delegate method mark_p2p_received to directs
    delegate method MarkP2pRetry to directs as retried
    delegate method MarkP2pThumb to directs as thumb
    delegate method mark_p2p_state to directs
    delegate method MergeP2pAnnouncement to directs as merge
    # XEP-0363: a file goes up, and its message out (message/files/httpupload.tcl).
    component httpupload -public httpupload
    tackymethod send_file {args} { $httpupload send_file {*}$args }
    tackymethod uploaded {args} { $httpupload uploaded {*}$args }
    tackymethod pending_uploads {args} { $httpupload pending_uploads {*}$args }
    tackymethod retry_upload {args} { $httpupload retry_upload {*}$args }
    delegate method StartUpload to httpupload as start
    delegate method FailUpload to httpupload as fail
    delegate method OnUploaded to httpupload as Arrived
    # The same for a host that puts files up itself, or ahead of their
    # messages (message/files/hostupload.tcl).
    component hostupload -public hostupload
    tackymethod upload_encrypt {args} { $hostupload upload_encrypt {*}$args }
    delegate method upload_slot to hostupload
    delegate method upload_file to hostupload
    # The invitations to rooms that wait in the history
    # (message/roominvites.tcl).
    component roominvites -public roominvites
    delegate method InvitesAccepted to roominvites as accepted
    delegate method InviteChat to roominvites as chatOf
    delegate method FoldInvites to roominvites as fold

    # The invites to a call and what is answered to them, XEP-0482
    # (message/callanswers.tcl).
    component callanswers -public callanswers
    delegate method SetCallInviteState to callanswers as settle
    delegate method PatchCallRows to callanswers as roomMoved
    delegate method SettleCall to callanswers as settleRoom
    delegate method ApplyCallVerdict to callanswers as apply
    delegate method CallInviteRef to callanswers as refOf
    delegate method StoreOwnInvite to callanswers as storeOwn
    delegate method ParseCallAnswer to callanswers as read
    delegate method ObserveMeeting to callanswers as tellMeetings

    # Rows this device writes itself, nobody's message: a call that ended, a
    # notice (message/callrows.tcl).
    component callrows -public callrows
    delegate method CallLogged to callrows as logged
    delegate method log_call to callrows
    delegate method LogCall to callrows as log
    delegate method call_history to callrows

    # What an older version left in the store, put right once
    # (message/tidying.tcl).
    component tidying -public tidying
    delegate method TidyAcceptedInvites to tidying as acceptedInvites
    delegate method TidyInvites to tidying as invites
    delegate method TidyRoomChats to tidying as roomChats
    delegate method UncountCorrections to tidying as corrections

    # The threads of a chat, XEP-0201, and that they moved
    # (message/chatthreads.tcl).
    component chatthreads -public chatthreads
    tackymethod threads {args} { $chatthreads threads {*}$args }
    delegate method ThreadsTouched to chatthreads as touched
    delegate method LearnThreadTitle to chatthreads as titled
    tackymethod thread_id {args} { $chatthreads thread_id {*}$args }

    # A search of the messages, here and in the archive
    # (message/searches.tcl).
    component searches -public searches
    delegate method search to searches

    # A page of a chat for the host, the store's and the archive's, a jump, a
    # message by its id, the media browser, and the tags such calls are
    # cancelled by (message/pages.tcl).
    component pages -public pages
    delegate method history to pages
    delegate method cancel to pages
    delegate method goto to pages
    delegate method fetch to pages
    delegate method goto_reply to pages
    tackymethod media {args} { $pages media {*}$args }
    tackymethod media_counts {args} { $pages media_counts {*}$args }

    # Who is typing, both ways, XEP-0085 (message/chatstates.tcl).
    component chatstates -public chatstates
    delegate method NoteChatState to chatstates
    delegate method NoteStatesSeen to chatstates
    delegate method ChatStatesSupported to chatstates
    delegate method WantsActive to chatstates
    delegate method ChatStatesEnabled to chatstates
    tackymethod chat_state {args} { $chatstates chat_state {*}$args }

    # What a peer had and read of ours and we of theirs, as each side is told
    # it, XEP-0184 and XEP-0333 (message/markers.tcl).
    component markers -public markers
    delegate method FlushSyncMarkers to markers
    delegate method MarkersEnabled to markers
    delegate method WriteMarker to markers
    delegate method SendMarker to markers
    delegate method IfMarkerParty to markers
    delegate method AutoReceipt to markers
    delegate method HandleMarker to markers
    delegate method ParseMarker to markers
    delegate method ApplyMarkerVerdict to markers
    delegate method SendDisplayed to markers
    delegate method RoomDisplayed to markers
    delegate method RoomMarkersAllowed to markers
    delegate method ReleaseRoomMarker to markers
    tackymethod readers {args} { $markers readers {*}$args }

    # What a message says, read into its row (message/content/parse.tcl).
    component parse -public parse
    delegate method ParseMessage to parse as message
    # The archives read after a connect (message/sync/): the syncs in
    # flight, where a walk goes on from, the account's archive, the rooms',
    # the chats' peeks, and one page filed. The names the other modules, the
    # rest of this one and the suites know them by:
    component syncs -public syncs
    delegate method CatchupStart to syncs as start
    delegate method CatchupRun to syncs as run
    delegate method CatchupCurrent to syncs as current
    delegate method CatchupSettled to syncs as settled
    delegate method CatchupBusy to syncs as busy
    delegate method Syncing to syncs as syncing
    delegate method Quiet to syncs as quiet
    component walkstarts -public walkstarts
    delegate method ProbeIds to walkstarts as probeIds
    delegate method StoredCursorBelow to walkstarts as storedBelow
    delegate method LostStarts to walkstarts as lostStarts
    delegate method KeepLostStarts to walkstarts as keepLost
    delegate method LostStart to walkstarts as lostStart
    delegate method LostAsked to walkstarts as lostAsked
    component accountwalk -public accountwalk
    delegate method DoCatchup to accountwalk as catchUp
    delegate method ArchivedCalls to accountwalk
    delegate method CatchupAnchor to accountwalk
    delegate method CatchupFromStart to accountwalk
    delegate method CatchupIsLast to accountwalk
    delegate method OnCatchup to accountwalk
    delegate method SettleCatchup to accountwalk
    delegate method PlacePeekHoles to accountwalk
    delegate method FirstSyncWindowUs to accountwalk as windowUs
    delegate method OnBookmarksFetched to accountwalk as bookmarksIn
    delegate method walkComplete to accountwalk
    component roomwalks -public roomwalks
    delegate method DoMucCatchup to roomwalks as catchUp
    delegate method DoMucWalk to roomwalks
    delegate method MucWalkStart to roomwalks
    delegate method PinRoomStart to roomwalks as pinStart
    delegate method PumpRoomWalks to roomwalks
    delegate method RoomFrontier to roomwalks
    delegate method RoomSyncing to roomwalks as syncing
    delegate method RoomHistoryEdge to roomwalks as historyEdge
    component unreadspans -public unreadspans
    delegate method StoredEdge to unreadspans as storedEdge
    delegate method MarkOlderThanStored to unreadspans as olderThanStored
    delegate method StoredSpan to unreadspans as storedSpan
    delegate method SweepFetchedRange to unreadspans as sweepRange
    delegate method SweepFetchedSpan to unreadspans as sweepSpan
    delegate method PlaceFarEdgeHole to unreadspans as farEdge
    delegate method ClearBoundingHole to unreadspans as clearBounding
    delegate method AddSeam to unreadspans as add
    delegate method SeamsSoon to unreadspans as soon
    component chatpeek -public chatpeek
    delegate method ChatPeekStatus to chatpeek as status
    delegate method KnownChats to chatpeek as known
    component archivepage -public archivepage
    delegate method CatchupPage to archivepage as filePage
    delegate method HoldsForArchived to archivepage as holds
    delegate method ReplaySealedPage to archivepage as fileSealed
    delegate method WalkMax to archivepage as walkMax
    delegate method UnsavedRow to archivepage as fileUnsaved
    # Who sent a room's message, whether it is ours, who may change it
    # (message/sender.tcl).
    component senders -public senders
    delegate method resolveSender to senders as resolve
    delegate method NickIsOurs to senders as nickIsOurs
    delegate method SameAuthor to senders as mayChange
    delegate method MyNickFor to senders as myNick
    delegate method MyOccupantIdFor to senders as myOccupant
    delegate method OccupantIsMine to senders as isMine
    delegate method OccupantIdOf to senders as occupantOf
    delegate method RowOccupantId to senders as rowOccupant
    delegate method SubscribedOwnId to senders as subscribedOwnId
    delegate method RoomCopyOfOurs to senders as copyIsOurs
    delegate method ArchivedOwnIdOf to senders as archivedOwnId
    delegate method PendingOwnIdOf to senders as pendingOwnId
    delegate method ArchivedOwnOrHold to senders as archivedLater
    delegate method RoomCopyOwnOrHold to senders as replayedLater
    # A stanza's ids and whose word they are (message/ids.tcl).
    component stanzaids -public stanzaids
    delegate method NeedOwnFeatures to stanzaids as askOwn
    delegate method OwnFeatureList to stanzaids as ownFeatures
    delegate method OnOwnFeatures to stanzaids as ownSaid
    delegate method OnMucRoomInfo to stanzaids as roomSaid
    delegate method SidTrust to stanzaids as believed
    delegate method RoomInfoFirst to stanzaids as afterRooms
    delegate method ExtractEnvelopeIds to stanzaids as envelope
    delegate method ArchiveStanzaId to stanzaids as archiveId
    # Who is a stranger, the domains and rooms we know, and what the rule
    # kept out (message/strangers.tcl).
    component strangers -public strangers
    delegate method IsKnownRoom to strangers as knowsRoom
    delegate method KnownRoom to strangers as knowsRoom
    delegate method OwnRecipients to strangers as weWroteTo
    delegate method HoldStranger to strangers as hold
    delegate method TakeStrangerHeld to strangers as takeHeld
    delegate method ArchiveStrangerBlocked to strangers as archivedBlocked
    delegate method PageWithheld to strangers as withheld
    delegate method AskAdmitted to strangers as askAll
    delegate method AskDropped to strangers as ask
    delegate method StrangerBlocked to strangers as blocked
    delegate method CallStrangerBlocked to strangers as callBlocked
    delegate method IsStranger to strangers as isStranger
    delegate method StrangerVerdict to strangers as verdict
    delegate method StrangerDoor to strangers as door
    delegate method MailGateway to strangers as mailGateway
    # StrangerDropped add|keep|remove|has|since|list ?JID? ?AT?
    method StrangerDropped {op args} {
        $strangers [dict get {add dropped keep opened remove forget has remembers since since list remembered} $op] {*}$args
    }
    delegate method KnownDomain to strangers as knowsDomain
    delegate method RoomServices to strangers as roomServices
    delegate method KnownDomains to strangers as domains
    delegate method DomainsTold to strangers as domainsTold
    delegate method ReadPastWithheld to strangers as readPast
    # A room's private chat, which follows its occupant (message/pmchats.tcl).
    component pmchats -public pmchats
    # When a stanza that came was sent (message/stamps.tcl).
    component stamps -public stamps
    delegate method TrustedStamp to stamps as trusted
    # What waits for the list of the rooms we are subscribed to
    # (message/unlisted.tcl).
    component unlisted -public unlisted
    delegate method HoldUnlisted to unlisted as hold
    delegate method DropUnlisted to unlisted as drop
    delegate method OnMucsubListed to unlisted as listed
    delegate method ReadPointsPending to mds as pending
    delegate method readPointsKnown to mds as known
    delegate method ServerOffset to serverclock as offset
    delegate method ServerOffsetFresh to serverclock as fresh
    delegate method FromServerClock to serverclock as fromServer
    delegate method ToServerClock to serverclock as toServer
    delegate method VerdictOffset to serverclock as verdictOffset
    delegate method ServerOffsetAnswered to serverclock as answered

    variable client
    # How long a retraction waits for its keys, and behind a line that has
    # not left, counted on a live stream (changes.tcl).
    typevariable RetractionHoldMs 30000
    # The old names of https://ns.another.im/hints/0 (hints-0.md): <silent/>'s
    # namespace (read by IsSilent, advertised beside hints/0) and the sealed
    # signals feature (accepted beside the new one). Old names, read until
    # the release after 1.4.0; remove then.
    typevariable OLD_HINTS {silent https://ns.another.im/silent/0
        sealed-signals https://ns.another.im/push/sealed-signals/0}
    # The suites' words for `file services` and for whether this backend
    # uploads by itself (files/directs.tcl); "" asks them.
    typevariable UploadServicesForTest ""
    typevariable HostUploadsForTest ""
    # How long a signal is held for its seal, and how many at most
    # (sealedsignals.tcl).
    typevariable SignalHoldMs 15000
    typevariable MaxHeldSignals 256
    # omemo.tcl's keys of the message Classify has in hand, once opened.
    variable OpenedKeys {}
    # The messages that wait for their sender's OMEMO device to be known
    # (omemo.tcl KeyWait): {chat id} -> {jid J since T reads N}, id the
    # room's or archive's stanza-id, else the sender's; J the sender the room
    # named when it came. Each is a row `sealed` with its stanza as it came,
    # opened in place (ReadKeyWaits). Kept in the store (KEY_WAITS), "" until
    # read from it. At most KeyWaitMax, KeyWaitPerJid of one sender, and
    # KeyWaitS long; past that a message is what it was without the wait,
    # unreadable.
    variable KeyWaits ""
    typevariable KEY_WAITS omemo_wait
    typevariable KeyWaitMax 200
    typevariable KeyWaitPerJid 20
    # Those that wait for the list to name their device, or to be read again
    # (`pool` unlisted), in places of their own: one of an account's phones
    # may have written a long run before it signed out.
    typevariable KeyWaitUnlisted 500
    typevariable KeyWaitPerUnlisted 100
    typevariable KeyWaitS 86400
    # What a message does (`acts`) waits this long for a list that may name
    # its device, connected, and is done as ever then.
    typevariable KeyWaitActsS 120
    # Tried again this long after a connect or the last new one, then on.
    typevariable KeyWaitTriesMs {15000 60000 300000 900000 3600000}
    variable KeyWaitTimer ""
    variable KeyWaitTry 0
    # wait or end while ReadKeyWaits reads one.
    variable KeyWaitHow ""
    variable PendingRetry

    # The most emoji one reactor's set keeps (ParseReaction).
    typevariable MaxReactions 20
    # What a request only the server can answer says while the host says
    # there is no network (NoSession).
    proc NotConnected {} { return "the account is not connected" }

    # 1 while a page paged back into (IngestMamBatch) is filed: ahead of
    # its turn too while the account's run is in flight.
    variable HistoryBack 0
    # XEP-0231 thumbnails an archived row named while its chat was quiet,
    # {chatJid from cid targetId author idx mime} each, asked once it is
    # not (flushQuiet): the host draws a walk's rows at its end, and the
    # sender's device may have gone by then, which MayFetchThumbnail asks
    # again. At most MaxHeldThumbs, the newest kept: a long walk of
    # thumbnailed rows asks no more than that many IQs at its settle, and
    # the rows past it keep the share without the small picture.
    variable HeldThumbs {}
    typevariable MaxHeldThumbs 200
    # The archives' reading (message/sync/): what a suite sets of it.
    # The first walk's cap, pages of 50 lines (a new account's archive,
    # newest first). Twenty (1,000 items) with the chats' peeks too: a
    # smaller walk was measured (2026-12-14: 4 pages list the same chats at
    # half the bytes on a busy account) and not taken, for what the walk
    # gives an account with fewer items than its cap: the whole window read
    # to its start in the first run (walkComplete: the sealed rows opened,
    # no hole left, every sender listed whoever can name it).
    typevariable MaxCatchupPages 20
    # How many JIDs StrangerDropped keeps, and how many new ones it takes
    # in an hour (StrangerDroppedPerHour): a flood from rotating JIDs past
    # that is not remembered, so it neither pushes out the JIDs held before
    # it nor writes the store for each of its stanzas.
    typevariable StrangerDroppedMax 256
    typevariable StrangerDroppedPerHour 32
    typevariable RosterSaidMax 1024
    typevariable DroppedMarginUs 120000000
    typevariable DroppedPagesMax 40
    typevariable UnlistedMax 256
    # The peek's page, and how many of them it asks at most until one brings
    # a peer's row (OnPeek).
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
    # What an unlock's client asks for after the last id it holds, on the
    # session it had (accountwalk.tcl OnwardFrom); more than that is peeked
    # at first.
    typevariable OnwardPageMax 50
    # How many stranger-dropped results one account run keeps for a later
    # page that may show we wrote to their sender (HoldStranger).
    typevariable StrangerHeldMax 500
    # How far back it reads (FirstSyncWindowUs).
    typevariable FirstWalkWindowUs [expr {30 * 86400 * 1000000}]
    # The first walk's first page waits at most this long for the bookmarks
    # fetch to answer (with rooms, with none or with an error:
    # bookmarks:<Fetched>), so the rooms appear before the account archive
    # floods the list; the query itself goes at the
    # <Ready> (FirstWalk). 0 processes the page as it comes, which is what
    # the suites set.
    typevariable FirstWalkWaitMs 3000
    # The chats' peeks (StartChatPeeks): how many chats a pass asks at most
    # (0 switches them off).
    typevariable ChatPeekChatsMax 500
    # How long a pass waits for this stream's roster fetch and read points
    # (the node's answer), which name the chats it asks; 0 never waits.
    typevariable ChatPeekWaitMs 5000
    # How long a pass may take from its first query: past it the chats
    # still to ask are let go and the pass ends as one that went through.
    # What a `with` query costs is the server's: an index read on ejabberd
    # with SQL (500 chats in seconds), a scan of the user's whole archive
    # on Prosody's internal store, where a busy account's contacts would
    # keep the server at it for minutes. The chats our read points name
    # are asked first, so they are the ones the time goes to.
    typevariable ChatPeekBudgetMs 20000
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

    # The rooms we are in: <Joined> told and no <Left> yet (OnMucLeft).
    variable InRooms {}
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
    # How far before the previous stream was last heard a stamp may fall
    # (walkstarts.tcl heardFloor).
    typevariable BackdateMarginUs [expr {60 * 1000000}]
    # As far back as the offline floor reaches on a first session.
    typevariable OfflineFloorBoundUs [expr {30 * 86400 * 1000000}]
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

    # How long the gap query (AskGap) waits for our own presence.
    typevariable GapWaitMs 5000
    # 0 asks no gap query: the unit suites' mock server reflects no
    # presence and answers each query by hand (tests/client/helpers.tcl);
    # the gap's own cases there turn it back on.
    typevariable GapCheck 1
    # 1 while ingestLive classifies a stanza that arrived undelayed (a
    # WebXDC app's realtime data is told then only, webxdc.tcl Observe, and
    # a meeting invitation rings then only, meetings.tcl Observe).
    variable LiveUndelayed 0
    # 1 while it classifies any stanza, one the server held included.
    variable Arriving 0
    # Chat -> the read point it had
    # before this device moved it (mark_own_read, a send of ours:
    # ReadBySend) and no mark_displayed has read since: the 1:1 marker then
    # names the newest received markable message past it, not only the one
    # at the read point, which may be our own. Memory only, taken by the
    # next mark_displayed.
    variable LocalReadFrom {}
    typevariable MaxProvisionalSids 1000
    # A room's corrections shown as messages of their own (RefusedEdit):
    # {chat target sender} -> {ids timestamp} of the one shown, so its
    # sender's next correction of the same message goes onto it. In memory,
    # the latest MaxRefusedEdits.
    variable RefusedEdits {}
    typevariable MaxRefusedEdits 500
    typevariable MaxProvisionalOwn 1000
    # Chats (-> 1) where an archive copy carrying another copy's stanza-id
    # was filed before that copy (RearchivedRow): where the scan for it
    # runs.
    variable RearchivedChats {}
    # The id-less 1:1 rows of this session a live copy stands for already
    # (chat, stamp -> 1): each stands for one (LiveCopyOf). The newest
    # MaxLiveTaken.
    variable LiveTaken {}
    typevariable MaxLiveTaken 1000
    # When this session was seen available (our presence came back), "" not
    # yet: what the server archives from then on it hands over live too.
    variable AvailableUs ""
    # How near two stamps of one message are: the server's own two (its
    # archive's and its <delay/>'s, up to 160 ms apart on Openfire), or the
    # archive's and our arrival's, which comes behind it by the way here
    # and, moved onto our clock, may read a little before it.
    typevariable IdlessNearUs 1000000
    typevariable IdlessLateUs 5000000
    # How long after a message the server may route it once more
    # (messagestore RearchiveWindowUs).
    typevariable IdlessHeldUs 900000000
    # How long after a send a bounce (type=error with our id) still fails
    # the row once our server has acked it (OnMessage).
    typevariable BounceWindowUs [expr {10 * 60 * 1000000}]
    # How much later than the server a line that came live may be stamped
    # (ParseResultNode, ingestLive).
    typevariable ArrivalLagUs 10000000
    # Our latest attempt to send each row (WriteOrFail, PmReplay): own id ->
    # {when, on our clock; our full JID then}, memory-only. A refusal that
    # names a send of the row older than this one is no word on it
    # (StaleRefusal). SendTriesMax bounds it.
    variable SendTries {}
    typevariable SendTriesMax 2000
    # The clocks' disagreement a <delay/> on a refusal is forgiven before it
    # counts as older than our latest send (StaleRefusal).
    typevariable StaleRefusalMarginUs 2000000
    # XEP-0439: the action a peer last pressed of a message of ours, by
    # {chat message_id}, ActionPicksMax at most (ActionSelected); in memory
    # only, nothing stored.
    variable ActionPicks {}
    typevariable ActionPicksMax 1024
    # XEP-0439: our presses a bounce may still name (select_action,
    # ActionBounced, ActionPmBounced): stanza id -> {chat
    # to occ message_id id at} (`to` where it went: the chat, or a room's
    # occupant), the newest ActionPressesMax.
    variable ActionPresses {}
    typevariable ActionPressesMax 64
    # The constructor's `preserve_history` sweep (SweepKept), pending.
    variable SweepTimer ""

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        install messagestore using tacky_messagestore $self.messagestore \
            -store [$client store] -account [$client account_id] -client $client \
            -invitecmd [mymethod InviteContent] \
            -sendertrustcmd [mymethod SenderUntrusted] \
            -undecidedcmd [mymethod RowUndecided]
        install writers using tacky_message_writers $self.writers -client $client -message $self -store $messagestore
        install sealedonly using tacky_message_sealedonly $self.sealedonly -client $client -message $self -store $messagestore
        install sealing using tacky_message_sealing $self.sealing -client $client -message $self -store $messagestore
        install shares using tacky_message_shares $self.shares -client $client -message $self -store $messagestore
        install roompace using tacky_message_roompace $self.roompace -client $client -message $self
        install roomlost using tacky_message_roomlost $self.roomlost -client $client -message $self -store $messagestore
        install replies using tacky_message_replies $self.replies -client $client -message $self -store $messagestore
        install compose using tacky_message_compose $self.compose -client $client -message $self -store $messagestore
        install sending using tacky_message_sending $self.sending -client $client -message $self -store $messagestore
        install lobby using tacky_message_lobby $self.lobby -client $client -message $self -store $messagestore
        install gwhistory using tacky_gwhistory $self.gwhistory \
            -client $client -message $self
        install serverclock using tacky_serverclock $self.serverclock \
            -client $client -message $self
        install senders using tacky_message_sender $self.senders -client $client -message $self -store $messagestore
        install stanzaids using tacky_message_ids $self.stanzaids -client $client -message $self -store $messagestore
        install pmchats using tacky_message_pmchats $self.pmchats -client $client -message $self -store $messagestore
        install stamps using tacky_message_stamps $self.stamps -client $client -message $self -store $messagestore
        install strangers using tacky_message_strangers $self.strangers -client $client -message $self \
            -store $messagestore
        install roominvites using tacky_message_roominvites $self.roominvites -client $client -message $self -store $messagestore
        install callanswers using tacky_message_callanswers $self.callanswers -client $client -message $self -store $messagestore
        install callrows using tacky_message_callrows $self.callrows -client $client -message $self -store $messagestore
        install tidying using tacky_message_tidying $self.tidying -client $client -message $self -store $messagestore
        install chatthreads using tacky_message_chatthreads $self.chatthreads -client $client -message $self -store $messagestore
        install searches using tacky_message_searches $self.searches -client $client -message $self -store $messagestore
        install pages using tacky_message_pages $self.pages -client $client -message $self -store $messagestore
        install unlisted using tacky_message_unlisted $self.unlisted -client $client -message $self
        install mds using tacky_mds $self.mds -client $client -message $self \
            -messagestore $messagestore
        # The archive's parts ask each other, so some are given the name of one
        # made only further down: a name, asked for nothing before all are here.
        install syncs using tacky_message_syncs $self.syncs -client $client -message $self \
            -accountwalk $self.accountwalk -roomwalks $self.roomwalks -unreadspans $self.unreadspans
        install walkstarts using tacky_message_walkstarts $self.walkstarts -client $client -message $self \
            -store $messagestore
        install accountwalk using tacky_message_accountwalk $self.accountwalk -client $client -message $self \
            -store $messagestore -syncs $syncs -walkstarts $walkstarts -archivepage $self.archivepage \
            -chatpeek $self.chatpeek -unreadspans $self.unreadspans
        install roomwalks using tacky_message_roomwalks $self.roomwalks -client $client -message $self \
            -store $messagestore -syncs $syncs -walkstarts $walkstarts -archivepage $self.archivepage \
            -unreadspans $self.unreadspans
        install unreadspans using tacky_message_unreadspans $self.unreadspans -client $client -message $self \
            -store $messagestore -syncs $syncs -accountwalk $accountwalk -archivepage $self.archivepage
        install chatpeek using tacky_message_chatpeek $self.chatpeek -client $client -message $self \
            -store $messagestore -accountwalk $accountwalk
        install archivepage using tacky_message_archivepage $self.archivepage -client $client -message $self \
            -store $messagestore -syncs $syncs -roomwalks $roomwalks
        array set PendingRetry {}
        $client bus subscribe $self ask:<Enrolled> [mymethod OnEnrolled]
        $self OnEnrolled
        $client bus subscribe $self sm:<Ack>     [mymethod OnSmAck]
        $client bus subscribe $self sm:<Refused> [mymethod OnSmRefused]
        $client bus subscribe $self muc:<Joined> [mymethod OnMucJoined]
        $client bus subscribe $self muc:<Joining> [mymethod OnMucJoining]
        # An occupant's new nick: their private chat follows.
        $client bus subscribe $self muc:<NickChanged> [list $pmchats renamed]
        $client bus subscribe $self muc:<Left>   [mymethod OnMucLeft]
        # A destroyed room is left too, told as <Destroyed> alone, and for
        # good: no -involuntary, so its walk's frontier goes.
        $client bus subscribe $self muc:<Destroyed> [mymethod OnMucLeft]
        $client bus subscribe $self muc:<Subject> [list $stamps joined]
        $client bus subscribe $self muc:<RoomInfo> [list $stanzaids roomSaid]
        # A MUX room's native join says our occupant id in all its
        # channels (MyOccupantIdFor).
        $client bus subscribe $self mux:<Joined> [list $senders settle]
        $client bus subscribe $self mux:<Left> [list $roominvites left]
        $client bus subscribe $self mucsub:<Subscribed> [list $unlisted listed]
        $client bus subscribe $self messagestore:<Inserted> [mymethod OnInserted]
        $client bus subscribe $self messagestore:<Inserted> [list $chatthreads inserted]
        $client bus subscribe $self omemo:<SessionReady> \
            [mymethod OnOmemoSessionReady]
        # A peer's device_list resolving (to devices or empty) also wakes
        # a blocked send: re-running encrypt either warms further, or
        # TERMINAL-fails on an empty list so the message stops hanging.
        $client bus subscribe $self omemo:<DevicelistResolved> \
            [mymethod OnOmemoSessionReady]
        $client bus subscribe $self omemo:<DeviceKeyed> [mymethod OnDeviceKeyed]
        $client bus subscribe $self <RolledBack> [mymethod OnRolledBack]
        # omemo's account-level prerequisites (store, own device_list) may
        # land either side of the catchup that drives RetryPending, so
        # retry pending OMEMO sends once they do.
        $client bus subscribe $self omemo:<SelfReady> \
            [mymethod OnOmemoSelfReady]
        # The user switched OMEMO off for a chat: its sends still parked
        # for keys fail (OnOmemoSwitchedOff).
        $client bus subscribe $self omemo:<SwitchedOff> \
            [mymethod OnOmemoSwitchedOff]
        # The same two for a chat under OpenPGP (openpgp.tcl).
        $client bus subscribe $self ox:<SessionReady> [mymethod OnOmemoSessionReady -encryption openpgp]
        $client bus subscribe $self ox:<SwitchedOff> [mymethod OnOmemoSwitchedOff -encryption openpgp]
        $client bus subscribe $self ox:<SwitchedOn> [mymethod OnOpenpgpSwitchedOn]
        $client bus subscribe $self omemo:<Enabled> [mymethod OnOmemoEnabled]
        # A MUX room said whether its lobby is encrypted: what waited to
        # hear goes on (lobby wake).
        $client bus subscribe $self mux:<ModeSettled> [list $lobby settled]
        # A notice for the chat (callrows.tcl).
        $client bus subscribe $self omemo:<LegacySession> \
            [list $callrows omemoSession]
        # A change of ours that waits for keys also waits for its chat's
        # archive to be read and for its room to be joined.
        install changes using tacky_message_changes $self.changes -client $client -message $self \
            -store $messagestore
        install sealedsignals using tacky_message_sealedsignals $self.sealedsignals -client $client -message $self
        install tickwait using tacky_message_tickwait $self.tickwait -client $client -message $self -store $messagestore
        install hostupload using tacky_message_hostupload $self.hostupload -client $client -message $self
        install httpupload using tacky_message_httpupload $self.httpupload -client $client -message $self -store $messagestore
        install directs using tacky_message_directs $self.directs -client $client -message $self -store $messagestore
        install albums using tacky_message_albums $self.albums -client $client -message $self -store $messagestore
        install followups using tacky_message_followups $self.followups -client $client -message $self -store $messagestore
        install stickercopy using tacky_message_stickercopy $self.stickercopy -client $client -message $self -store $messagestore
        install forwarding using tacky_message_forwarding $self.forwarding -client $client -message $self -store $messagestore
        install chatstates using tacky_message_chatstates $self.chatstates -client $client -message $self -store $messagestore
        install markers using tacky_message_markers $self.markers -client $client -message $self -store $messagestore
        install parse using tacky_message_parse $self.parse -client $client -message $self
        $client bus subscribe $self message:<Settled> [list $changes pumpAll]
        $client bus subscribe $self message:<Status> [list $followups status]
        $client bus subscribe $self muc:<Subject> [list $changes pumpAll]
        $client bus subscribe $self <Ready>      [mymethod OnReady]
        # Every message and presence holds the offline and resume windows
        # open (stamps.tcl Tick).
        $client bus subscribe $self <Message>    [list $stamps inbound]
        $client bus subscribe $self <Presence>   [mymethod OnPresenceIn]
        # A resumed stream is a reconnect too: the server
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
        $client bus subscribe $self bookmarks:<Fetched> [list $accountwalk bookmarksIn]
        # The rooms we are out of (RoomWaits): one asked no more, one left.
        $client bus subscribe $self bookmarks:<JoinOver> [mymethod OnJoinOver]
        $client bus subscribe $self muc:<Error> [mymethod OnRoomRefused]
        $client bus subscribe $self muc:<Left> [mymethod OnRoomLeft]
        $client bus subscribe $self muc:<Destroyed> [mymethod OnRoomLeft -destroyed 1]
        $client bus subscribe $self muc:<Subject> [mymethod RoomHistoryOver]
        set StartedUs [tacky::clock microseconds]
        # One the stranger rule dropped messages from may be a contact now.
        $client bus subscribe $self roster:<Changed> [list $strangers rosterChanged]
        # Likewise a bare domain dropped, once something says it is known.
        foreach ev {search:<Listed> bookmarks:<Changed> muc:<Joined> mux:<Joined>} {
            $client bus subscribe $self $ev [list $strangers domainsChanged]
        }
        $client bus subscribe $self roster:<Changed> [list $chatpeek rosterIn]
        $client bus subscribe $self roster:<Unavailable> [list $chatpeek rosterIn]
        $client bus subscribe $self message:<ReadPointsIn> [list $chatpeek sourcesIn]
        # XEP-0490: our other devices' read points arrive as PEP events on
        # this node, and ours go out from mark_displayed.
        $client pubsub handler urn:xmpp:mds:displayed:0 -own-only [list $mds OnEvent]
        $client caps addFeature urn:xmpp:mds:displayed:0+notify
        # Back from inactive (XEP-0352): the events held meanwhile were
        # thinned by the server (mds refetch).
        $client bus subscribe $self <Active> [list $mds refetch]
        $client bus subscribe $self disco:<Pinged> [list $mds pinged]
        $client bus subscribe $self presence:<OwnDevice> [list $mds deviceCame]
        # What this module reads and writes, so a peer's client knows to
        # send it (XEP-0030 disco, the caps hash): corrections (XEP-0308),
        # retractions (XEP-0424), fallback spans (XEP-0428), styling
        # (XEP-0393), replies (XEP-0461), OOB and SIMS shares (XEP-0066,
        # XEP-0385), mentions (XEP-0372, and XEP-0513's explicit ones with
        # their room-wide #channel group, 0.1.1's #associations, every role
        # and affiliation of which is read, and #hats), a silent message's
        # marker (https://ns.another.im/hints/0, hints-0.md, and its old
        # name in OLD_HINTS), captions
        # (XEP-0367), contact cards (https://ns.another.im/contact/0; polls.tcl
        # says its own), XEP-0439's quick responses and XEP-0380's marker,
        # which its 3.3 has every entity that reads it advertise, and
        # XEP-0382 spoilers (whole messages, ParseSpoiler).
        foreach feature {urn:xmpp:message-correct:0 urn:xmpp:message-retract:1
                         urn:xmpp:fallback:0 urn:xmpp:styling:0 urn:xmpp:reply:0
                         jabber:x:oob urn:xmpp:sims:1 urn:xmpp:reference:0
                         urn:xmpp:mentions:0 urn:xmpp:mentions:0#channel
                         urn:xmpp:mentions:0#associations urn:xmpp:mentions:0#hats
                         https://ns.another.im/hints/0 urn:xmpp:message-attaching:1
                         https://ns.another.im/contact/0 urn:xmpp:tmp:quick-response
                         urn:xmpp:eme:0 urn:xmpp:spoiler:0} {
            $client caps addFeature $feature
        }
        $client caps addFeature [dict get $OLD_HINTS silent]
        set WiredNow [dict create]
        # An 'uploading' row from a previous run was never sent (PUT isn't
        # resumable); reconcile it to 'failed' so the user can retry.
        $messagestore failStaleUploads
        # A direct offer from a previous run that never completed is over:
        # its session died with the process.
        $messagestore failStaleP2pOffers
        # What an earlier version held for a scheduler (removed in 1.4.0)
        # moves into the history, unsent ones failed (adoptScheduled).
        $messagestore adoptScheduled
        # What the account kept before `preserve_history` was turned off
        # while this client did not exist goes as it starts: deferred, as
        # the file module that drops the files is installed after this one.
        set SweepTimer [tacky::clock after idle [mymethod SweepKept]]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler urn:xmpp:mds:displayed:0}
        if {$SweepTimer ne ""} { tacky::clock after cancel $SweepTimer }
        $self DropRoomWaits
        if {$KeyWaitTimer ne ""} { tacky::clock after cancel $KeyWaitTimer }
        catch {$gwhistory destroy}
        catch {$serverclock destroy}
        catch {$mds destroy}
        catch {$writers destroy}
        catch {$sealing destroy}
        catch {$sealedonly destroy}
        catch {$shares destroy}
        catch {$replies destroy}
        catch {$roompace destroy}
        catch {$roomlost destroy}
        catch {$compose destroy}
        catch {$sending destroy}
        catch {$lobby destroy}
        catch {$tickwait destroy}
        catch {$sealedsignals destroy}
        catch {$httpupload destroy}
        catch {$hostupload destroy}
        catch {$directs destroy}
        catch {$albums destroy}
        catch {$followups destroy}
        catch {$stickercopy destroy}
        catch {$forwarding destroy}
        catch {$changes destroy}
        foreach part [list $archivepage $chatpeek $unreadspans $roomwalks $accountwalk $walkstarts $syncs] {
            catch {$part destroy}
        }
        catch {$roominvites destroy}
        catch {$callanswers destroy}
        catch {$callrows destroy}
        catch {$tidying destroy}
        catch {$chatthreads destroy}
        catch {$searches destroy}
        catch {$pages destroy}
        catch {$chatstates destroy}
        catch {$markers destroy}
        catch {$parse destroy}
        catch {$senders destroy}
        catch {$stanzaids destroy}
        catch {$strangers destroy}
        catch {$unlisted destroy}
        catch {$stamps destroy}
        catch {$pmchats destroy}
        catch {$messagestore destroy}
    }

    method OnReady {args} {
        $sealedsignals up
        $self KeyWaitLater 1
        $self UncountCorrections
        # A fresh stream. The session keeps every stanza it was handed until
        # the server acks it, across a refused resume and a fresh bind as
        # much as across a resume (sm.tcl's replay at the session's
        # Ready): before this <Ready> it has already confirmed what a
        # <failed h/> covered and written the rest to the new stream. So
        # what SM held stays wired -- resending it here too is what put o-6
        # on the wire twice. What went out on a
        # stream without SM left the session as it was written; the archive
        # judges that (RetryPending). And what the session just replayed
        # onto a stream without SM is in the same case from now on.
        $self RefreshSmHolds
        set RefusedUnacked {}
        $self RoomQueueOut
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
        $roomlost fresh [dict keys $WiredNow]
        $changes replayed
        # An album's source message the session just replayed onto a stream
        # without SM went out and nothing will ack it: sent, as SourceWrite
        # takes one written there.
        if {[llength $replayed]} { $self AckSources $replayed }
        $changes up
        $self NoteFirstUp
        $accountwalk fresh
        set AvailableUs ""
        set LiveTaken {}
        # What the server stored while we were away comes now, none of it
        # from before the previous session's last activity.
        $stamps up [$walkstarts heardFloor]
        # A bracket left open by a run whose link died -- the rooms rejoin
        # and the account walks again; nothing stale may block either. The
        # room walks waiting go first, so settling a stale one starts none.
        $roomwalks fresh
        $syncs restart settleStale
        $stanzaids up
        # Our server's clock against ours, asked at once on every fresh
        # stream (XEP-0202), before the archive is (serverclock ready).
        $serverclock ready
        # XEP-0490 §4.3: what our other devices displayed while we were away.
        $mds ready
        $chatpeek fresh
        # RetryPending runs from OnCatchup, not here. Catchup confirms
        # whatever the server actually archived, so the retry only has to
        # deal with what genuinely never landed - and by then omemo's
        # store and devicelists have had a full MAM round-trip to warm,
        # where a retry at <Ready> is guaranteed to hit NOT_READY (the
        # message module is constructed before omemo, so its <Ready>
        # handler runs first).
        $accountwalk catchUp
        # An upload asked for while there was no stream: its room is joined
        # for it now, where nothing else does (lobby away).
        $lobby up
        # A server with no archive to walk opens no bracket: what was held
        # goes now.
        $syncs flushQuiet
        $tickwait up
    }

    # The stream resumed: the wired set and the rooms stay, the archive is
    # walked for whatever the server let go of meanwhile.
    method OnResumed {args} {
        # What the server queued for us while the link was down comes now,
        # under its own <delay/> (stamps.tcl).
        # What the server has not acked by the resume the session wrote again:
        # a second copy (sm.tcl), whose refusal says nothing of the first.
        dict for {oid held} $WiredNow {
            if {$held && [dict exists $RoomCopies $oid] && ![dict exists $RoomQueued $oid]} {
                dict incr RoomCopies $oid
                # Nor has the archive been asked about the first.
                dict unset ArchiveJudged $oid
            }
        }
        $self RoomQueueOut
        $changes up
        $roompace resumed
        # The session stayed available on the server: no gap.
        $accountwalk gapReset
        $stamps resumed [$walkstarts heardFloor]
        $self RefreshSmHolds
        $mds resumed
        $roomwalks hold 1
        try { $syncs restart settled "" 0 } finally { $roomwalks hold 0 }
        $accountwalk catchUp
        # An upload asked for before the stream had said that it resumed.
        $lobby up
        $roomwalks resumed
        $syncs flushQuiet
        $tickwait up
    }

    # Put out of a room, we missed whatever it broadcast while we were gone.
    # DoMucCatchup fetches one page on the way back in, so a longer absence
    # still leaves a gap: bracket it with a `newer` hole as a reconnect does,
    # and pagination reaches the rest. A voluntary leave has no gap to record.
    method OnMucLeft {args} {
        array set opts {-jid "" -involuntary 0}
        array set opts $args
        $stamps joined -jid $opts(-jid)
        # Its invitations that came while we were in it, too. A join that
        # never got in used none.
        if {[dict exists $InRooms $opts(-jid)]} {
            dict unset InRooms $opts(-jid)
            $self InvitesAccepted $opts(-jid)
        }
        $roomwalks left $opts(-jid) $opts(-involuntary)
    }

    # The thumbnails held while their chats were being read (HeldThumbs),
    # asked: a sync has settled (syncs.tcl flushQuiet).
    method FlushThumbs {} {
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
    }

    # Whether there is a current stream (the components' question:
    # serverclock, mds).
    method IsLive {} { return $Live }
    method NoArchive {} { expr {[$accountwalk archive] eq "0"} }
    # Our account's own features came: whether it has an archive.
    method ArchiveSaid {feats} { $accountwalk archiveSaid $feats }

    method OnBookmarksChanged {args} {
        $roominvites changed {*}$args
        $self OnBookmarksFetched
    }

    # How long filing one page may stand over the stream (WalkMax), us.
    typevariable PageBudgetUs 1000000

    method OnDisconnect {args} {
        # The link's last moment, not this one: a drop noticed at a wake
        # ends a link that died hours before. What was read
        # since the sleep began is stamped at the wake, and the walks look
        # under it (walkstarts.tcl Suspect).
        # (The rooms first, while what they said they are still stands.)
        $roomwalks Settle
        lassign [$stamps down] heard slept
        $walkstarts dropped $heard $slept
        # A send from here on waits in the session's queue for the next
        # stream, which holds it whatever that stream offers.
        set Live 0
        $strangers down
        $changes down
        $unreadspans down
        $mds down
        $walkstarts noteLinkHeard
        $accountwalk down
        # The next session asks again (a room's or the server's software may
        # have changed); what was taken on trust from this one stays.
        $stanzaids down
        array unset PendingRetry
        $self DropRoomWaits
        $chatpeek down
        # The chats opened so far fill again on the next connection.
        $gwhistory reset
        # The query settles these itself, but not until the session is back -
        # too long to leave a sync showing as running.
        $roomwalks down
        $syncs settleStale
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
                # A room we do not track (its join refused, the next waiting)
                # refusing a line, a reaction or a correction of ours.
                if {!$isOwn && [jid resource [xsearch $stanza -get @from]] eq ""
                        && [$self RoomRefused $chatJid $stanza]} return
                # A shared pin of ours refused: the entry as it was (chats.tcl).
                if {[$client has chats]} { catch {$client chats SharedPinBounced $id [xsearch $stanza -get @from]} }
                # A reaction of ours refused: no row to fail, the set reverted.
                if {[$changes refused $chatJid $id $condition [dict get $serr text] react]} return
                # A press of ours refused (XEP-0439): no row to fail, told.
                if {[$self ActionBounced $chatJid $id $condition [dict get $serr text]]} return
                # A correction or a retraction of ours refused: the row back
                # as it was.
                if {[$changes refused $chatJid $id $condition [dict get $serr text]]} return
                # The server's own words, when it gave any, are kept with it.
                $self MarkOutgoingFailed $chatJid $id $condition 1 [dict get $serr text]
            }
            return
        }
        # The stranger rule: with messages_from_strangers
        # off, a 1:1 stanza from a bare JID we have no subscription with is
        # dropped whole -- body, chat state, receipt or marker -- and told
        # once as <Blocked>, so a client may count it. What passes mirrors
        # mod_block_strangers's allow rules: a roster contact, a user of a
        # transport we are subscribed to (allow_transports: the sender's
        # domain a bare domain JID in the roster at to or both), our own
        # server and the bare domains KnownDomain names, a joined room (its occupants' PMs are
        # claimed by the MUC module before this), and our own copies. A subscription request is
        # presence and never comes here. The modules ahead of this one in
        # the chain that would answer a stranger on their own -- omemo (a
        # key exchange's reply, a heal) and captcha (a form to the host) --
        # ask StrangerBlocked first and hand what it drops here, sealed or
        # not, so the stranger is told exactly once and exactly so.
        if {!$isOwn && [set verdict [$strangers verdict $fromBare $stanza]] ne "no"} {
            # (Unsure: logged, and remembered to be read later; nobody was
            # found to be a stranger, so none is told.)
            if {$verdict eq "unsure"} return
            jlog debug "message from $fromBare dropped: no subscription and messages_from_strangers is off"
            set at [$stamps heldAt $stanza]
            $strangers dropped $fromBare \
                [expr {$at eq "" ? [tacky::clock microseconds] : [$self FromServerClock $at]}]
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
        # A carrier that failed to say has not admitted it (AdmitFailed).
        if {[catch {$self Admitted $chatJid $stanza} got opts]} {
            set got [$self AdmitFailed $stanza $got $opts]
        }
        set stanza $got
        if {$stanza eq ""} return
        # A marker or receipt is taken; a body beside it is a message all
        # the same, stored as the archive's copy of it is (ParseMarker).
        if {$isOwn} {
            $tickwait heard $chatJid $stanza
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
    # §7.5) or by the peer's bare JID being a room we know. The <x/> alone,
    # which any sender can add, makes no room of a contact, nor of somebody
    # we wrote to one-to-one.
    # The chat of a bounce from our own JID (OnMessage): $selfChat when a
    # send of ours with that id is there, else the one chat where a send
    # of ours with that id waits or was acked within BounceWindowUs, else
    # $selfChat again (a reaction or a correction to ourselves has no row
    # under its id), which fails nothing that is not there.
    method OwnBounceChat {selfChat id} {
        set chat [$changes sentChat $id]
        if {$chat ne ""} { return $chat }
        if {[$messagestore rowByOwnId $selfChat $id] ne ""} { return $selfChat }
        set chats [$messagestore ownIdChats $id \
            [expr {[tacky::clock microseconds] - $BounceWindowUs}]]
        if {[llength $chats] == 1} {lindex $chats 0} else {string cat $selfChat}
    }

    method PeerChat {peer stanza} {
        set bare [jid norm [jid bare $peer]]
        set nick [jid resource $peer]
        if {$nick eq ""} { return $bare }
        if {[$strangers knowsRoom $bare]
                || ([llength [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]] > 0
                    && ![$client muc IsContact $bare] && ![$messagestore hasOwn $bare])} {
            set from [xsearch $stanza -get @from]
            set incoming [expr {[jid valid $from] && [jid norm [jid bare $from]] eq $bare}]
            return [$pmchats chatOf $bare $nick $stanza $incoming]
        }
        return $bare
    }

    # The chat $from is $to from now on (pmchats move): a refusal of a change
    # that is with the session finds it, and the lines not out yet go from
    # there.
    method ChatMoved {from to} {
        $changes moved $from $to
        dict for {o v} $Held { if {[lindex $v 0] eq $from} { dict set Held $o [lreplace $v 0 0 $to] } }
        # What is remembered of the chat: read here and not told yet, marked
        # already, and whether its occupant takes chat states.
        if {[dict exists $LocalReadFrom $from]} {
            set at [dict get $LocalReadFrom $from]
            dict set LocalReadFrom $to [expr {min($at, [dict getdef $LocalReadFrom $to $at])}]
            dict unset LocalReadFrom $from
        }
        $markers moved $from $to
        $chatstates moved $from $to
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
        if {[$strangers knowsRoom $fromBare]} { return "" }
        string trim [xsearch $msgNode nick -ns http://jabber.org/protocol/nick -get body]
    }

    # Archived relayed invitations from rooms that answered as conferences
    # once asked (muc ArchivedInvite, OnInviteVetted): filed as their page
    # would have filed them, bounding and sweeping nothing (CatchupPage's
    # replay).
    method FileVettedInvites {resultNodes} {
        $self CatchupPage [dict create messages $resultNodes complete 0] "" "" 0 "" 1
        return
    }

    # When the account's first session here came up (our clock, us; "" before
    # it), kept in the store. What the archive's first reading brings from
    # before that is history. The reading itself says nothing of it: one
    # that found an empty archive is made again at every session, until there
    # is a row to walk on from.
    variable FirstUpUs ""
    method NoteFirstUp {} {
        if {$FirstUpUs ne ""} return
        set acc [$client account_id]
        catch {set FirstUpUs [[$client store] module_get_text $acc message first_up]}
        if {[string is entier -strict $FirstUpUs]} return
        set FirstUpUs [tacky::clock microseconds]
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text $acc message first_up $FirstUpUs]]}
    }
    method FirstUp {} { return $FirstUpUs }
    # Whether an archived message stamped $stamp (the server's) is history of
    # a device's first reading: told as nothing new.
    method BeforeFirstUp {stamp} {
        if {[$accountwalk firstRun] eq ""} { return 0 }
        set ts [$self FromServerClock [ParseTimestamp $stamp]]
        expr {$ts eq "" || $FirstUpUs eq "" || $ts < $FirstUpUs}
    }

    # Whether a carrier ("Carriers") took a stranger's archived message for
    # one of a group of ours, and filed it there; 2 when it is to be filed here
    # as anybody's.
    method CarrierAdmitted {chatJid resultNode msgNode} {
        if {![$client ask asked carries]} { return 0 }
        set ts [$self FromServerClock [ParseTimestamp \
            [xsearch $resultNode forwarded -ns urn:xmpp:forward:0 delay -ns urn:xmpp:delay -get @stamp]]]
        if {$ts eq ""} { return 0 }
        set ids [list [xsearch $resultNode -get @id] "" [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id]]
        foreach mod [$writers carriers] {
            if {![catch {$client $mod Admitted $msgNode $ts [list $chatJid $ids server]} took] && $took} { return $took }
        }
        return 0
    }

    # Whether DOMAIN (normalised) is the server of OWNJID or a subdomain of
    # it: KnownDomain's, and the call tier's, which has no message module
    # (lockedinbox.tcl stranger).
    proc own_domain {domain ownJid} {
        set own [jid norm [jid domain $ownJid]]
        expr {$domain eq $own || [string equal .$own \
            [string range $domain end-[string length $own] end]]}
    }

    # What a chat said of chat states, kept for the most recent
    # MaxChatStatesSeen chats (the one noted moves to the newest end): a
    # PM nick or a 1:1 JID each adds one, and anyone can mint those.
    typevariable MaxChatStatesSeen 1024

    # A `displayed` marker from our own bare jid is another of our devices
    # reporting how far it has read, so it moves our watermark rather than
    # the peer's remote_status. Returns 1 if the stanza was such a marker
    # (consumed here), else 0 so OnMessage falls through to ingestLive.
    # An unresolvable target id is a message we don't have: no-op.
    method HandleOwnMarker {chatJid stanza} {
        set targetId [xsearch $stanza displayed \
            -ns urn:xmpp:chat-markers:0 -get @id]
        if {$targetId eq ""} { return 0 }
        set ts [$messagestore ownMarkerTs $chatJid $targetId]
        if {$ts ne ""} { $self AdvanceOwnRead $chatJid $ts }
        # When that device read, by the stamp the server put on a copy it
        # held (stamps.tcl), so a replayed old marker starts no grace.
        $client bus publish message:<Elsewhere> -jid $chatJid \
            -at [$stamps trusted $chatJid $stanza]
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
        $stamps active
        if {[IsRoomChatJid $chatJid]} { $self RoomHasOurs $chatJid $stanza $isOwn }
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
        # Asked before `live`, which may close the window it reads.
        set trusted [$stamps trusted $chatJid $stanza]
        set ts [$stamps live $chatJid $stanza]
        # A trusted stamp is the server's word on when (moved onto our
        # clock, stamps.tcl, "One clock"); anything else is our
        # arrival time (messagestore's PatchWins compares a correction's or
        # reaction's time on one clock).
        if {$trusted ne ""} {
            set tsClock server
            set ts [$stamps withinSecond $chatJid $stanza $ts]
            # What the server held for us came after all we had read before:
            # a line of that stands at its arrival, by our clock, and the
            # server's stamp may lie a little before it.
            if {[$stamps held $stanza]} {
                set read [$accountwalk storedBefore $chatJid]
                if {$read ne "" && $read >= $ts && $read - $ts < $ArrivalLagUs} { set ts [expr {$read + 1}] }
            }
            $messagestore noteArchiveTs $chatJid $ts
        } else {
            set tsClock local
            # A server's clock a little ahead of ours (serverclock's deadband
            # leaves that be) put the archive's rows after now: what comes
            # after them goes below them.
            set newest [$messagestore newestTsBetween $chatJid $ts [expr {$ts + $ArrivalLagUs}]]
            if {$newest ne ""} { set ts [expr {$newest + 1}] }
            if {![IsRoomChatJid $chatJid]} { $accountwalk readLive $chatJid $ts }
        }
        set idArgs {}
        if {$isOwn} {
            if {$ownId eq ""} { set ownId [xsearch $stanza -get @id] }
            set idArgs [list -own_id $ownId]
        }
        set ids [$stanzaids envelope $stanza $chatJid {*}$idArgs]
        $changes seen $ids
        if {$isOwn && [lindex $ids 0] eq "" && [IsRoomChatJid $chatJid]} {
            $messagestore markRoomShown $chatJid [lindex $ids 1]
        }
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
        set delayed [expr {$trusted ne "" && ![$stamps copyIsLive $stanza $trusted]}]
        set LiveUndelayed [expr {!$held && !($delayed && [dict exists $stanza room_stamp])}]
        set Arriving 1
        # One that comes sealed is opened in there, and is filed unopened where
        # that fails (Unopened). So is one that fails once it was opened, as it is
        # parsed: nothing tells the two apart here, and nothing is lost by it; read
        # again it is a duplicate, and says that it could not be opened. The error
        # of one that is not sealed is no opener's.
        # One whose carrier failed to say whether it is let in: AdmitFailed.
        if {[catch {$self Classify $chatJid $stanza $ts $ids $tsClock} verdict opts]} {
            if {[lrange [dict getdef $opts -errorcode ""] 0 2] eq {ASK CLOSED admits}} {
                set LiveUndelayed 0
                set stanza [$self AdmitFailed $stanza $verdict $opts]
                if {$stanza eq ""} { set Arriving 0; return }
            } elseif {[HasTag $stanza {encrypted openpgp event mail}]} {
                set stanza [$self Unopened $stanza $verdict $opts]
            } else {
                set LiveUndelayed 0
                set Arriving 0
                return -options $opts $verdict
            }
            set verdict [$self Classify $chatJid $stanza $ts $ids $tsClock]
        }
        set LiveUndelayed 0
        set Arriving 0
        if {[dict get $verdict verdict] eq "new"} {
            set verdict [$self LiveCopyOf $chatJid $stanza $verdict $isOwn]
        }
        # History a room replays on join, or what the server kept while we
        # were away, is not news: no call invite rings for it. Only a stamp
        # `trusted` believes says so; a <delay/> is the sender's to
        # write, and any sender's would otherwise silence its own ring.
        dict set verdict delayed $delayed
        if {[dict exists $stanza room_archived]} { dict set verdict archived 1 }
        # The copy of a mention (mux.tcl FileMention) of a message that came
        # another way first, where nothing said whom it names.
        if {[dict getdef $stanza mentions_us 0] && ![dict exists $stanza room_quiet]} { dict set verdict names_us 1 }
        # From a new device's first reading of the archive (mux.tcl
        # ArchivedMention): history, in its place and told as nothing new.
        if {[dict exists $stanza room_quiet] && [dict get $verdict verdict] eq "new"} {
            $messagestore store [list [dict get $verdict msg]]
            $self EmitTail $chatJid
            return
        }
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
                && ![IsRoomChatJid $chatJid] && [$stamps held $stanza]} {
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

    # A live message no row holds by an id ($verdict, Classify's `new`):
    # that verdict, its row marked `live` where words alone are not to match
    # it (messagestore IsDuplicate), or `duplicate` when it is the copy of a
    # 1:1 row though neither names an id. A server that stamps no stanza-id
    # live (Openfire) hands over a sender's id-less message twice in two
    # ways, and only these are taken for one message, on the whole stanza
    # being the same (SameStanza) and each row standing for one live copy a
    # session (LiveTaken), so two real ones stay two:
    #   - the archive's page brought it first: a row from the archive
    #     stamped after we were available, so its live copy is still to
    #     come, within IdlessNearUs of now;
    #   - it was delivered to a session that closed before acking it, and is
    #     routed on with our server's <delay/>, the time it first came: a
    #     row within IdlessNearUs of that. Only where the archive speaks for
    #     this chat (ArchiveSpeaks): should it be another message after all,
    #     the archive's copy of it finds no row left and is stored. The
    #     <delay/> may be the sender's own forgery, so not when we wrote
    #     something since: all it can hide is a sender's repeat of its own
    #     words with nothing of ours between.
    # An opened OMEMO message is never a copy: its key opens one ciphertext
    # once, and the ratchet dropped a second one before this.
    method LiveCopyOf {chatJid stanza verdict isOwn} {
        set msg [dict get $verdict msg]
        # An invitation is still matched by its words: the same one twice is
        # one to the reader.
        set invite [dict getdef $msg invite ""]
        if {$invite ne "" && [dict getdef $invite kind ""] ne "meeting"} { return $verdict }
        if {[IsMucChatJid $chatJid]} {
            if {![llength [xsearch $stanza delay -ns urn:xmpp:delay]]} {
                dict set verdict msg live 1
            }
            return $verdict
        }
        dict set verdict msg live 1
        if {$isOwn || [dict get $msg server_id] ne "" || [dict get $msg origin_id] ne ""
                || [dict get $msg encryption] ne ""} { return $verdict }
        set now [tacky::clock microseconds]
        set held [$stamps heldAt $stanza]
        if {$held ne ""} {
            if {![$self ArchiveSpeaks $chatJid]} { return $verdict }
            set near [$self FromServerClock $held]
            set which any
        } elseif {![$stamps held $stanza] && $AvailableUs ne ""} {
            set near $now
            set which named
        } else {
            return $verdict
        }
        foreach row [$messagestore idlessRows $chatJid [dict get $msg from_jid] \
                [dict get $msg from_resource] [dict get $msg body] \
                [expr {$near - $IdlessNearUs}] [expr {$near + $IdlessNearUs}] $near $which] {
            set at [dict get $row timestamp]
            if {[dict exists $LiveTaken [list $chatJid $at]]} continue
            if {$held eq "" && $at < $AvailableUs} continue
            if {$held ne "" && [$messagestore ownBetween $chatJid $at $now]} continue
            if {![$self SameStanza $stanza [RawNode [dict get $row raw_xml]]]} continue
            $self TakeLive $chatJid $at
            jlog debug "live: an id-less message of $chatJid is the row at $at"
            return [dict create verdict duplicate timestamp [dict get $verdict timestamp] \
                stored_ts $at clock server sid_filled 0 sealed 0]
        }
        return $verdict
    }

    # The row of $chatJid at $at stands for a live copy of this session.
    method TakeLive {chatJid at} {
        dict set LiveTaken [list $chatJid $at] 1
        if {[dict size $LiveTaken] > $MaxLiveTaken} {
            set LiveTaken [lrange $LiveTaken end-[expr {$MaxLiveTaken - 1}] end]
        }
    }

    # Whether our archive holds $chatJid's messages, so that one taken for
    # a copy by mistake is stored from there: it answers, and it named a row
    # of the chat (a XEP-0313 preference may leave a contact out).
    method ArchiveSpeaks {chatJid} {
        expr {[$accountwalk archive] ne "0" && [$messagestore hasArchived $chatJid]}
    }

    # Whether a 1:1 archive copy with no id of the sender's (ids {$serverId
    # own ""}) is a message stored already: the stamp of the row it is the
    # server's second archive copy of, or "" -- also when it gave a row
    # stored live its archive id, by which reconcile then finds it. Where
    # the live copy has no stanza-id (Openfire) nothing names one in the
    # other. Taken for one message only:
    #   - the whole stanza is the same (SameStanza), the sender's resource
    #     and the addressee included, and no copy names an id;
    #   - live and archived: the row holds no archive id yet, so it takes
    #     one copy's and two real messages, two copies in the archive, are
    #     two rows; stamped where the archive's stamp is, by arrival or by
    #     the <delay/> our server wrote on it. Should the copy be another
    #     message than the row's, the row's own copy, in the archive too,
    #     finds the row taken and is stored: the count is right;
    #   - archived twice (Openfire archives again what it routes on from a
    #     session that closed before acking it, its <delay/> the first
    #     copy's time): a row the archive named, within IdlessNearUs of that
    #     <delay/>. The routed copy is never a message of its own: its first
    #     copy lies below it in the same archive. The sender may have forged
    #     the <delay/>, so not when we wrote something in between: all it can
    #     hide is a sender's repeat of its own words.
    # The first copy met after the routed one (a page's border between them,
    # newest first) stays a second row: nothing says then which of two equal
    # messages the routed one is.
    method IdlessCopy {chatJid serverId msgNode ts ids} {
        lassign $ids _ ownId originId
        if {$serverId eq "" || $originId ne ""} { return "" }
        set body [xsearch $msgNode body -get body]
        set rawFrom [xsearch $msgNode -get @from]
        if {$body eq "" || ![jid valid $rawFrom]} { return "" }
        set fromJid [NormalizeAuthorJid $chatJid $rawFrom]
        set res [SplitFromResource $chatJid $rawFrom]
        set own [expr {$ownId ne ""}]
        set held [$stamps heldAt $msgNode]
        if {$held ne "" && !$own} {
            set first [$self FromServerClock $held]
            foreach row [$messagestore idlessRows $chatJid $fromJid $res $body \
                    [expr {$first - $IdlessNearUs}] [expr {min($first + $IdlessNearUs, $ts)}] \
                    $first named] {
                set at [dict get $row timestamp]
                if {[$messagestore ownBetween $chatJid $at $ts]} continue
                # A row with a <delay/> of its own is this one's first copy
                # only where it came routed on at the same time (its live
                # copy), long after it was sent: an archive may hold first
                # copies with one, each its own.
                set node [RawNode [dict get $row raw_xml]]
                set rowHeld [$stamps heldAt $node]
                if {$rowHeld ne "" && ($rowHeld ne $held || $ts - $first < $IdlessNearUs)} continue
                if {[$self SameStanza $msgNode $node]} { return $at }
            }
        }
        foreach row [$messagestore idlessRows $chatJid $fromJid $res $body \
                [expr {$ts - $IdlessNearUs}] [expr {$ts + $IdlessHeldUs}] $ts unnamed $own] {
            set at [dict get $row timestamp]
            set node [RawNode [dict get $row raw_xml]]
            set rowHeld [$stamps heldAt $node]
            if {$held ne ""} {
                if {$rowHeld ne $held} continue
            } elseif {$rowHeld ne ""} {
                if {abs([$self FromServerClock $rowHeld] - $ts) > $IdlessNearUs} continue
            } elseif {$at - $ts > $IdlessLateUs} {
                continue
            }
            if {![$self SameStanza $msgNode $node]} continue
            if {[$messagestore nameRow $chatJid $at $serverId]} {
                jlog debug "MAM: $chatJid's row at $at, stored live with no id, is the archive's '$serverId'"
                return ""
            }
        }
        return ""
    }

    # Whether two copies are one stanza but for what our server adds to one:
    # its <delay/> and its <stanza-id/>. The type, the addresses and every
    # element beside the body count, so a correction, a hint or a file is
    # never taken for the plain message with its words.
    method SameStanza {a b} {
        if {$a eq "" || $b eq ""} { return 0 }
        set me [jid bare [$client cget -jid]]
        # Both read back from text, so they compare as one parser has them.
        set a [CanonicalStanza [RawNode [::tacky::core::xml::write $a]] $me]
        expr {$a ne "" && $a eq [CanonicalStanza $b $me]}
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
            $roomwalks copyCame ${room}?join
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
                [mymethod ReadHeld [mymethod OnSubscribedRoomMessage $room $stanza 1]]} held] && $held} {
            $self HeldCopy
            return
        }
        set copy [dict filter $stanza key mentions_us room_stamp room_quiet room_archived]
        if {[catch {$client omemo decryptRoomMessage $room $stanza} opened opts]} {
            set opened [$self Unopened $stanza $opened $opts]
        }
        set stanza $opened
        if {$stanza eq ""} return
        # (what the copy said beside the message, which decrypting leaves out)
        set stanza [dict merge $stanza $copy]
        set ownId [$senders subscribedOwnId $room $stanza]
        # Not in the room: the room's walk start is kept before this row
        # becomes the chat's newest (PinRoomStart).
        $self PinRoomStart ${room}?join
        $self ingestLive ${room}?join $stanza [expr {$ownId ne ""}] $ownId
    }

    # A subscribed room's message held in memory (muc HoldForSubRoomInfo,
    # mucsub OnUnknown) is acked like any other: a store that fails as it is read, or a process that
    # ends before, would leave it in our archive alone, below what is stored
    # after it. So with the first one held the account's next walk is given its
    # start (LostStarts), in the commit its ack waits for, and the start goes
    # once all that were held are stored. One that stands already lies below
    # them and is left as it is, its serial too: the walk that began from it
    # takes it away (walkstarts lostRead), and where some are held still then, a start of
    # theirs is noted in its place (HeldStill).
    variable HeldCopies 0
    # When the first of them came.
    variable HeldSince 0
    # The serial of that start, "" for none of ours, and whether one held was
    # not stored.
    variable HeldStart ""
    variable HeldLost 0

    method HeldCopy {} {
        if {[incr HeldCopies] == 1} { set HeldSince [tacky::clock microseconds] }
        $self HeldStill 0
    }

    # LATE: rows were stored since the first of them came, and say nothing.
    method HeldStill {{late 1}} {
        if {!$HeldCopies || [llength [$self LostStart ""]]} return
        set starts [$self LostStarts {} $HeldSince $late]
        $self KeepLostStarts $starts
        set HeldStart [lindex [dict get $starts ""] 4]
    }

    # CMD reads one that was held.
    method ReadHeld {cmd} {
        set stored 0
        try {
            $client asOne $cmd
            set stored 1
        } finally {
            $self HeldOver 1 $stored
        }
    }

    # N of them are held no more; DONE 0 when the archive's copies are wanted.
    method HeldOver {n done} {
        if {!$done} { set HeldLost 1 }
        if {[incr HeldCopies -$n] > 0} return
        if {!$HeldLost} { $self walkstarts lostRead "" $HeldStart }
        set HeldCopies 0
        set HeldStart ""
        set HeldLost 0
    }

    # A presence in: the windows' clock, and our own initial
    # presence reflected by the server, from which on the session is
    # available and everything sent to it comes live (AskGap).
    method OnPresenceIn {stanza args} {
        $stamps inbound
        if {[$accountwalk presenceSeen]} return
        if {[xsearch $stanza -get @type] ne ""} return
        if {[catch {expr {[jid norm [xsearch $stanza -get @from]] eq [jid norm [$client cget -jid]]}} own]
                || !$own} return
        set AvailableUs [tacky::clock microseconds]
        $accountwalk presence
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
            edit     {
                # From an archive's page (UnreadAgain leaves its alert to
                # the catch-up's).
                if {$archive} { dict set r archive 1 }
                $self ApplyEditVerdict $chatJid $r
            }
            retract  { $self ApplyRetractVerdict $chatJid $r }
            sources  { $self ApplySourcesVerdict $chatJid $r }
            call     { $self ApplyCallVerdict $chatJid $r }
            sharedpin { $client chats ApplySharedPin $chatJid $r }
            drop     { $self NoteOpened $r; return 0 }
            default  { return 0 }
        }
        $self NoteOpened $r
        return 1
    }

    method DispatchLive {chatJid verdict} {
        if {[$self ApplyPatchVerdict $chatJid $verdict]} return
        switch [dict get $verdict verdict] {
            unreadable {
                # A count whose reason changed (messagestore
                # recountAbsorbed) is told.
                if {[dict get $verdict seen]} {
                    $self FlushRuns
                    $self LiveAfterAll $chatJid $verdict
                    return
                }
                $self OnUnreadable $chatJid $verdict
            }
            opened {
                set ts [dict get $verdict stored_ts]
                set row [$messagestore rowAt $chatJid $ts]
                set waited [expr {$row ne "" && [$self KeyWaitOf $chatJid $row] ne ""}]
                if {[$self ApplyOpened $chatJid $verdict] && $waited} { $self KeyWaitOpened $chatJid $ts }
                $self FlushRuns
            }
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
                if {[dict getdef $verdict names_us 0]} {
                    $self NamedAfterAll $chatJid [dict get $verdict stored_ts] \
                        [dict getdef $verdict archived 0]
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
                # A sealed signal that waits for its device's list: no line.
                if {[dict getdef $msg attached_ts 0] == -1} { $messagestore store [list $msg]; return }
                if {[$self MergeP2pAnnouncement $chatJid msg]} return
                set result [$messagestore store [list $msg]]
                # An id-less 1:1 row stands for this copy alone (LiveCopyOf).
                if {[dict getdef $msg live 0] && ![IsMucChatJid $chatJid]
                        && [dict get $msg server_id] eq "" && [dict get $msg origin_id] eq ""} {
                    foreach at [dict get $result inserted] { $self TakeLive $chatJid $at }
                }
                # A message a run counted, opened by this copy: the run
                # told (messagestore ReleaseCounted).
                $self FlushRuns
                set confirmed [dict get $result confirmed]
                if {[llength $confirmed] > 0} {
                    $self HandleConfirmation $chatJid $confirmed
                } else {
                    set NewArchived [dict getdef $verdict archived 0]
                    try { $self HandleInsertion $chatJid [dict get $result inserted] } finally { set NewArchived 0 }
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
    # a chat's preview, unread or notified, but for the ones that came live
    # in a 1:1 chat (CountsUnreadable; messagestore liveUnreadable,
    # notify.tcl Unreadable). A run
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
        # The runs a readable row took a message out of (messagestore
        # ReleaseCounted): told as the others, and one left counting
        # nothing as <Removed>.
        set ids {}
        foreach {chatJid day before id} [$messagestore takeReleased] {
            if {![dict exists $touched $chatJid $day]} {
                dict set touched $chatJid $day $before
            }
            dict set ids $chatJid $day $id
        }
        dict for {chatJid days} $touched {
            dict for {day before} $days {
                set run [$messagestore runOf $chatJid $day]
                if {$run eq ""} {
                    if {$before ne "" && [dict exists $ids $chatJid $day]} {
                        $client emit message <Removed> -jid $chatJid -timestamp $before \
                            -id [dict get $ids $chatJid $day]
                    }
                    continue
                }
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
    # One that counts (CountsUnreadable) is marked so on its own record,
    # wherever it goes, and alerted for.
    method OnUnreadable {chatJid verdict} {
        set counts [$self CountsUnreadable $chatJid $verdict]
        dict set verdict msg unreadable_live $counts
        set msg [dict get $verdict msg]
        $self PlaceUnreadable $chatJid $verdict
        if {$counts} { $client notify Unreadable $chatJid $msg [dict get $verdict reason] }
    }

    # A live message this device cannot read whose archive copy came first
    # (a walk's page, or one the call tier kept, answered while the message
    # was on its way) is counted by a run already, as an archive's: it is
    # news all the same.
    method LiveAfterAll {chatJid verdict} {
        if {![dict exists $verdict msg] || ![$self CountsUnreadable $chatJid $verdict]
                || ![$messagestore countedLive $chatJid [dict get $verdict msg server_id]]} return
        $self EmitTail $chatJid
        $client notify Unreadable $chatJid [dict get $verdict msg] [dict get $verdict reason]
    }

    # Whether an unreadable message counts as unread and alerts: a contact's,
    # in a 1:1 chat (no room, no room's private message), that came live.
    # Not from the archive, the server's offline queue or a resumed one
    # (`delayed`), nor our own other device's. One the call tier kept while
    # this tier was shut carries a stamp of our own writing, and came live
    # all the same (client.tcl replayingLive).
    method CountsUnreadable {chatJid verdict} {
        expr {[dict get $verdict reason] in {not_for_us crypto}
            && [dict get $verdict msg own_id] eq ""
            && ![IsRoomChatJid $chatJid] && [jid resource $chatJid] eq ""
            && (![dict getdef $verdict delayed 0]
                || (![catch {$client replayingLive} live] && $live))}
    }

    method PlaceUnreadable {chatJid verdict} {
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

    # Whether an OMEMO row's sender device is not trusted now, for
    # messagestore's RowToDict (-sendertrustcmd): omemo's word, the bare JID
    # of a 1:1 sender (a room's row names an occupant, which omemo looks
    # past): 0, 1, or 2 for a device that is on no list. OCCUPANT the row's occupant id, for a carrier whose rooms' rows
    # name their author there.
    method SenderUntrusted {fromJid fp {occupant ""}} {
        # A Matrix row opened with a session restored from the key backup
        # (eventsin.tcl FpOf): its sender is vouched for by
        # nothing.
        if {$fp eq "backup"} { return 1 }
        # An OMEMO key (hex): of a device its owner's list did not name when
        # the message was read (omemo strays.tcl). 2 says so.
        if {[regexp {^claimed:([0-9a-f]{64})\+?$} $fp -> key]} {
            if {![$client has omemo] || [catch {$client omemo unlistedSender [jid norm [jid bare $fromJid]] $key} r]} { return 2 }
            return $r
        }
        # One that stands under two occupants (eventsin.tcl RowFp).
        if {[string match claimed:* $fp]} { return 1 }
        # An OpenPGP row's signer, pgp:<fingerprint>: a carrier's ("Carriers")
        # or openpgp.tcl's to vouch for, nobody's while both are off.
        if {[string match pgp:* $fp]} {
            foreach mod [$writers carriers] {
                if {[catch {$client $mod senderUntrusted $fromJid $fp $occupant} r]} { return 1 }
                if {$r ne ""} { return $r }
            }
            set r [$client ask of untrusted pgp $fromJid $fp]
            if {$r eq ""} { return 1 }
            return $r
        }
        # A Matrix device's key is 43 characters of base64 (matrix.tcl),
        # an OMEMO fingerprint hex.
        if {[string length $fp] == 43 && ![string is xdigit $fp]} {
            set r [$client ask of untrusted device $fromJid $fp]
            if {$r eq ""} { return 0 }
            return $r
        }
        if {![$client has omemo]} { return 0 }
        if {[catch {$client omemo senderUntrusted [jid bare $fromJid] $fp} r]} {
            jlog warn "whether $fromJid's device is trusted cannot be read, taken as not: $r"
            return 1
        }
        return $r
    }

    # The lines $jid (bare) wrote one-to-one under the OMEMO key $fp since
    # $since (seconds), marked as by a device its list does not name: the
    # marks taken back (`lift`), or left as they are (`show`); told to the host
    # where $tell (omemo strays.tcl Lines). What they named for the chat's
    # timer counts with the lift.
    method UnlistedLines {how jid fp since tell} {
        set own [expr {$jid eq [jid norm [jid bare [$client cget -jid]]]}]
        foreach {chatJid ts} [$messagestore unlistedLines $how $jid $fp $own $since] {
            if {$tell} { $self EmitMessagePatch $chatJid $ts }
        }
        if {$how eq "lift" && [$client has ephemeral]} { $client ephemeral named $fp }
    }
    # The timer that $node, one that names one, opened as OPENED, came with:
    # the chat's, or, on the word of a device no list names, kept until one
    # does (omemo_no_timer {KEY STRICT}, read.tcl PlainOf); STRICT 0 lets one
    # with no words count, which waited for the list already.
    method TimerCame {chatJid opened node ts} {
        lassign [dict getdef $opened omemo_no_timer ""] fp strict
        if {$fp eq "" || (!$strict && [ephemeral::negotiation $node])} {
            $client ephemeral Observe $chatJid $node $ts
        } else {
            $client ephemeral Later $fp $chatJid $node $ts
        }
    }

    # A row's content, for messagestore's RowToDict (-invitecmd). An invitation
    # is a message, so that it waits in the chat on the user's answer.
    method InviteContent {row} {
        switch -- [dict getdef [dict get $row invite] kind ""] {
            room { return [$roominvites content $row] }
            call { return [$callanswers content $row] }
        }
        dict create type text body [dict get $row body]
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
        set storedTs [dict get $verdict stored_ts]
        set ts [dict get $verdict timestamp]
        if {$ts eq "" || $storedTs eq "" || $storedTs - $ts <= $ResumeSkewUs} return
        if {![$walkstarts inSuspect $storedTs]} return
        $self MoveRow $chatJid $storedTs $ts
    }

    # The row at $storedTs moved to $ts (messagestore relocate), told as
    # Relocate's header has it; with $keep one still unread stays so
    # (KeepUnread).
    method MoveRow {chatJid storedTs ts {keep 0}} {
        set newTs [$messagestore relocate $chatJid $storedTs $ts]
        if {$newTs eq "" || $newTs == $storedTs} return
        catch {$client notify RowMoved $chatJid $storedTs $newTs}
        if {$keep} { $self KeepUnread $chatJid $storedTs $newTs }
        $client emit message <Removed> -jid $chatJid -timestamp $storedTs \
            -id [$messagestore idAt $chatJid $newTs]
        set row [lindex [$messagestore get ids $chatJid [list $newTs]] 0]
        if {$row ne ""} { $client emit message <New> -jid $chatJid -message $row }
        $self EmitTail $chatJid
    }

    # The row at $ts, which stood at $was until it could be read: unread
    # there, it is not read for standing at or below the read point now, but
    # unread again (messagestore's "Unread again") until the user reads it.
    method KeepUnread {chatJid was ts} {
        set readTs [dict get [$messagestore ownRead $chatJid] read_ts]
        if {$was <= $readTs || $ts > $readTs} return
        set reason [if {[dict getdef [$messagestore rowAt $chatJid $ts] mentions_me 0] == 1} {string cat mention} else {string cat waited}]
        if {[$messagestore setUnreadAgain $chatJid $ts $reason]} {
            $client emit message <OwnRead> -jid $chatJid -timestamp $readTs
        }
    }

    # $ownSend 1: the row is a send of this device's (a forward, our own
    # call invite, a send of a secret or encrypted Matrix chat), which reads
    # the chat (ReadBySend). A carbon or a room's echo of another device's
    # send moves the read point alone (ReadByOwn).
    method HandleInsertion {chatJid inserted {ownSend 0}} {
        if {[llength $inserted] == 0} return
        set dbMsg [lindex [$messagestore get ids $chatJid $inserted] 0]
        # A caption folded as it was stored (FoldCaption): its media row
        # was told already.
        if {$dbMsg eq ""} return
        if {$ownSend && [dict get $dbMsg is_outgoing]} {
            $self ReadBySend $chatJid [dict get $dbMsg timestamp]
        } else {
            $self ReadByOwn $chatJid $inserted 1
        }
        # An XEP-0490 item that named this message before it got here (a
        # sibling read it first, or a server with no archive to walk).
        $mds resolve $chatJid [expr {![dict get $dbMsg is_outgoing] && [dict get $dbMsg server_id] eq ""}]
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
    # The row at $ts, which came as naming nobody of us, does name us: counted
    # so, and told once, by the rules of a new message (notify OnNew).
    method NamedAfterAll {chatJid ts late} {
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row own_id] ne "" || [dict get $row retracted]
                || ![$messagestore setMentionsMe $chatJid $ts 1]} return
        $client emit message <OwnRead> -jid $chatJid \
            -timestamp [dict get [$messagestore ownRead $chatJid] read_ts]
        set msg [lindex [$messagestore get ids $chatJid [list $ts]] 0]
        if {$msg eq ""} return
        $self EmitTail $chatJid
        set NewArchived $late
        try { $client notify OnNew -jid $chatJid -message $msg } finally { set NewArchived 0 }
    }

    # Whether the row being told as <New> came from our archive (DispatchLive,
    # a mention's copy): notify holds its alert for our other devices' read
    # points, as it does a catch-up's.
    variable NewArchived 0
    method NewIsArchived {} { return $NewArchived }

    # Whether the row at $ts, one in our name, is of a device our own list
    # never named (omemo strays.tcl): it says nothing of what we did.
    method NotOurWord {chatJid ts} {
        regexp {^claimed:[0-9a-f]+$} [dict getdef [$messagestore rowAt $chatJid $ts] sender_fp ""]
    }

    method NoteElsewhere {chatJid inserted} {
        if {[llength $inserted] == 0} return
        set dbMsg [lindex [$messagestore get ids $chatJid $inserted] 0]
        if {$dbMsg eq "" || ![dict get $dbMsg is_outgoing]} return
        if {[$self NotOurWord $chatJid [dict get $dbMsg timestamp]]} return
        $client bus publish message:<Elsewhere> -jid $chatJid \
            -at [dict get $dbMsg timestamp]
    }

    method AdvanceOwnRead {chatJid ts} {
        if {![$messagestore markOwnRead $chatJid $ts]} { return 0 }
        $client emit message <OwnRead> -jid $chatJid -timestamp $ts
        # Its threads' unread counts moved with it, whoever moved it: our
        # other device's XEP-0490 item, a send, a read here (issue #103).
        if {[$messagestore hasThreads $chatJid]} { $self ThreadsTouched $chatJid }
        return 1
    }

    # Rows just stored in $chatJid, live or from an archive's page, at the
    # stamps $inserted: a line of the other side older than a line of ours,
    # from whichever device, is not unread, so the newest of ours moves the
    # read point to it. XEP-0490 §5.1 would leave that to the other device's
    # item, which comes a moment after its message, or never (a client
    # without XEP-0490), and what we had answered showed as unread till
    # then. Here alone: nothing is published and no marker sent for it.
    # The other side's lines it passes are marked displayed once the user
    # reads the chat here, as before ($live 1, or a chat read before;
    # LocalReadFrom). While the chat syncs the event waits for its end
    # (markers.tcl).
    method ReadByOwn {chatJid inserted {live 0}} {
        if {![llength $inserted]} return
        set readTs [dict get [$messagestore ownRead $chatJid] read_ts]
        foreach ts [lsort -integer -decreasing $inserted] {
            if {$ts <= $readTs} return
            set row [$messagestore rowFacts $chatJid $ts]
            if {$row eq "" || [dict get $row own_id] eq "" || [dict get $row kind] ne "message"
                    || [$self NotOurWord $chatJid $ts]} continue
            if {($live || $readTs > 0) && ![dict exists $LocalReadFrom $chatJid]} {
                dict set LocalReadFrom $chatJid $readTs
            }
            $mds readByRow $chatJid $readTs $ts
            $markers ownReadTo $chatJid $ts
            return
        }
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
        if {[$writers private $chatJid] ne ""} return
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
        if {$oid eq "" || $ts eq ""} return
        dict set Held $oid [list $chatJid $ts]
        # Held for the room's pace, no copy of it out: a restart is to know.
        if {[$roompace known $chatJid] && ![dict exists $RoomMarks $oid] && [$self NeverIn $chatJid $oid]} {
            $self RoomKept $oid 1
        }
    }

    # The chat a held row waits in, which may have moved (pmchats move); "" for
    # one that is not held.
    method HeldIn {oid} { lindex [dict getdef $Held $oid {}] 0 }

    # Whether a held row is still waiting to go: pending or uploading, and
    # not on the wire.
    method StillHeld {chatJid oid} {
        if {[$self IsWired $oid]} { return 0 }
        set row [$messagestore rowByOwnId $chatJid $oid]
        expr {$row ne "" && [dict get $row server_status] in {pending uploading}}
    }

    # Whether a send of ours to $chatJid earlier than $ts (other than $oid)
    # is held off the wire: one made after it must wait behind it. Or the
    # room takes nothing at this moment (roompace.tcl).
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
        expr {[$changes blocks $chatJid $ts] || [$roompace holds $chatJid]}
    }

    # The held sends to $chatJid go, oldest first, while each can: one
    # still waiting for something of its own (keys, a preview, an upload)
    # keeps the rest behind it. Run when a held row left or failed, and
    # before a fresh send, so a row whose wait ended another way (deleted,
    # confirmed) holds nothing up. The changes that wait there (changes' pump)
    # go among them, each before the first line written after it.
    method FlushHeld {chatJid} {
        if {[dict exists $Flushing $chatJid]} return
        $self FlushHeldRows $chatJid
        if {[$changes pump $chatJid]} { $self FlushHeldRows $chatJid }
    }

    # A row that held later sends up is over: they go.
    method Unhold {chatJid oid} {
        if {![dict exists $Held $oid]} return
        dict unset Held $oid
        $self FlushHeld $chatJid
    }

    method FlushHeldRows {chatJid} {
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
    method SmHolds {} { return $SmHolds }

    # Whether a message of $chatJid goes in the clear although OMEMO is on
    # by default there: the peer has none (omemo DefaultPlaintext).
    method PlainByDefault {chatJid} {
        expr {![catch {$client [$sealing sealerOf $chatJid] DefaultPlaintext $chatJid} plain] && $plain}
    }
    method ClearWired {oid} { dict unset WiredNow $oid }
    method IsWired {oid} { return [dict exists $WiredNow $oid] }

    # Pages one history fill will walk while nothing displayable turns up.
    typevariable MaxFillPages 20

    # A room's own address is no chat: a room's is <room>?join, and what is
    # written to the bare JID would go as to a person, whose devices nobody
    # finds. An error for the bare JID of a room known here (muc, bookmarks,
    # MUC/Sub, mux), by $who. A gateway's domain holds rooms and people both,
    # so only that address itself tells, and a contact in the roster is a
    # person whatever a room's list says of them.
    method RefuseRoomAddress {who chat} {
        if {[IsRoomChatJid $chat] || [catch {jid norm $chat} bare] || $bare eq ""
                || [jid username $bare] eq "" || [jid resource $bare] ne ""} return
        if {![$strangers knowsRoom $bare] && ![$client ask of isRoom $bare]} return
        if {![catch {$client roster itemOf $bare} item] && $item ne ""} return
        return -code error -errorcode {TACKY_MESSAGE ROOM_ADDRESS} \
            "$who: $bare is a room: its chat is $bare?join"
    }

    # Compute (msgType, toJid, fromJid, fromRes) from a chat jid.
    # MUC chats use the `?join` suffix tacky uses internally for the
    # "self as room member" identity.
    method DeriveAddressing {chatJid} {
        if {[string match {*\?join} $chatJid]} {
            set msgType groupchat
            regsub {\?join$} $chatJid {} toJid
            set nick [$senders myNick $toJid]
            return [list $msgType $toJid $toJid/$nick ""]
        }
        return [list chat $chatJid \
            [jid bare [$client cget -jid]] \
            [jid resource [$client cget -jid]]]
    }

    # Who we are to the readers of $chatJid, a room or one of its private
    # chats (room/nick): room/ournick, the room alone where no nick of ours
    # is known. Our own JID goes into no such chat (issue #140): in a
    # semi-anonymous room its reader does not know it.
    method OwnAddressIn {chatJid} {
        regsub {\?join$} $chatJid {} room
        set room [jid norm [jid bare $room]]
        set nick ""
        catch {set nick [$senders myNick $room]}
        if {$nick eq "" && ![catch {$client bookmarks Row $room} bm] && $bm ne ""} {
            set nick [dict get $bm nick]
        }
        if {$nick eq ""} {string cat $room} else {string cat $room/$nick}
    }

    # $jid, or our address in $chatJid (OwnAddressIn) where that is a room's
    # chat and $jid our own.
    method AuthorIn {chatJid jid} {
        if {$jid eq "" || ![IsMucChatJid $chatJid] || [catch {jid norm [jid bare $jid]} bare]
                || $bare ne [jid norm [jid bare [$client cget -jid]]]} { return $jid }
        $self OwnAddressIn $chatJid
    }

    # ox:<SwitchedOn> -jid J: what was written to J before and has not left
    # goes under OpenPGP with the rest (RetrySend). One the session has
    # queued while there is no stream comes off its queue first. One the
    # live stream has written is gone as it was.
    method OnOpenpgpSwitchedOn {args} {
        set jid [dict get $args -jid]
        $changes recallClear $jid
        $self RecallRows $jid
    }
    # Whether an encryption switched on for $jid (a room by its bare JID or as
    # its chat) is the chat $chatJid's: a room's is not its private chats'.
    method SwitchCovers {jid chatJid} {
        set bare [SignalPeer [regsub {\?join$} $jid {}]]
        if {[SignalPeer [regsub {\?join$} $chatJid {}]] ne $bare} { return 0 }
        expr {[IsRoomChatJid $chatJid] || [jid resource $chatJid] eq "" || ![$strangers knowsRoom $bare]}
    }

    # The rows of $jid's chat that have not left and may not go as they were
    # written, now that it is encrypted: again, as it is. One written to a
    # stream that ended before the server's ack may have arrived: it is not
    # written in the clear again, and goes, under its id, once the archive
    # has not shown it (RetryPending).
    method RecallRows {jid} {
        foreach msg [$self PendingSends all] {
            set chatJid [dict get $msg chat_jid]
            set oid [dict get $msg own_id]
            if {![$self SwitchCovers $jid $chatJid]
                    || (![$sealing notOpenpgp $chatJid [dict get $msg encryption]]
                        && ([dict get $msg encryption] ne "" || ![$sealing encryptsNow $chatJid $oid]))} continue
            if {[$self IsWired $oid]} {
                if {$Live || [catch {$client conn withdraw $oid [lindex [$self DeriveAddressing $chatJid] 1]} n]} continue
                lassign $n unwritten written
                if {!$unwritten && !$written} continue
                $self ClearWired $oid
                if {$written} continue
                # No copy of it is out to the room (RoomCopyOut).
                if {[dict exists $RoomCopies $oid]} {
                    dict set RoomCopies $oid [expr {max([dict get $RoomCopies $oid] - 1, 0)}]
                    dict unset RoomQueued $oid
                }
            } elseif {![NeverLeft $msg] && ![dict exists $Held $oid]} {
                continue
            }
            $self RetrySend $msg
        }
    }

    # An archived OpenPGP message whose signer is known now (openpgp.tcl Sign):
    # its row is told, or, when it left none -- a pin, an app's update, a
    # reaction, refused or not while nobody had signed it -- $node, the
    # stanza as it came with the stamp $ts, is read again.
    method SetSigner {chatJid id fp node ts} {
        set rows 0
        foreach row [$messagestore rowsByTarget $chatJid $id] {
            if {[dict get $row encryption] ne "openpgp" || [dict get $row sender_fp] ne ""} continue
            $messagestore setSenderFp $chatJid [dict get $row timestamp] $fp
            $self EmitMessagePatch $chatJid [dict get $row timestamp]
            set rows 1
        }
        if {$rows || $ts eq ""} return
        $self ApplyPatchVerdict $chatJid \
            [$self Classify $chatJid $node $ts [$stanzaids envelope $node $chatJid]] 1
        if {[$client has notify]} { $client notify AppNotes $chatJid }
    }

    # Whether a chat JID is the account's own bare JID: the chat with oneself.
    method IsSelfChat {chatJid} {
        return [expr {[jid norm [jid bare $chatJid]] eq
            [jid norm [jid bare [$client cget -jid]]]}]
    }

    # A received message's XEP-0511 previews as shown (linkmeta Received):
    # "" for none, or without the module (a call-tier client).
    method ReceivedLinks {msgNode body} {
        if {![$client has linkmeta]} { return "" }
        $client linkmeta Received $msgNode $body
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
    # hands compose wire so the message stays in its thread.
    proc RowThread {row} {
        list [dict getdef $row thread ""] [dict getdef $row thread_parent ""]
    }

    method OnSmAck {args} {
        set stanzas [dict get $args -stanzas]
        set ownIds {}
        foreach stanza $stanzas {
            if {[dict get $stanza tag] ne "message"} continue
            set oid [xsearch $stanza -get @id]
            # The ack of a copy the room has refused meanwhile (RoomRefused):
            # the server took it, the room did not.
            if {[dict exists $RefusedUnacked $oid]} {
                dict unset RefusedUnacked $oid
                continue
            }
            if {$oid ne ""} {
                lappend ownIds $oid
            }
        }
        if {[llength $ownIds] == 0} return
        $changes done $ownIds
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
            if {$reason eq ""} {
                # A change goes again at the next settle.
                $changes unwire [lmap stanza [dict get $args -stanzas] { xsearch $stanza -get @id }]
                return
            }
        }
        foreach stanza [dict get $args -stanzas] {
            if {[dict get $stanza tag] ne "message"} continue
            set oid [xsearch $stanza -get @id]
            if {$oid eq ""} continue
            $self ClearWired $oid
            $changes failed $oid $reason $text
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
            peer-omemo - peer-openpgp {
                # Those written to one of its full JIDs too.
                set rows [lmap row [$messagestore pendingSends [string range $scope 5 end]] {
                    if {[dict get $row chat_jid] ne $peerJid
                            && [SignalPeer [dict get $row chat_jid]] ne $peerJid} continue
                    set row
                }]
            }
        }
        set pending {}
        foreach row $rows {
            dict set row parked [$self OxParked $row]
            if {$scope ne "all" && ([$self IsWired [dict get $row own_id]]
                    || (![NeverLeft $row]
                        && ![dict exists $ArchiveJudged [dict get $row own_id]]))} continue
            lappend pending [dict create \
                chat_jid [dict get $row chat_jid] body [dict get $row body] \
                own_id [dict get $row own_id] encryption [dict get $row encryption] \
                reply_id [dict get $row reply_id] reply_to [dict get $row reply_to] \
                timestamp [dict get $row timestamp] \
                omemo_profiles [dict get $row omemo_profiles] \
                parked [dict get $row parked]]
        }
        return $pending
    }

    # Whether ROW, a send under OpenPGP, still waits to be encrypted: no
    # stanza was built for it yet (an OMEMO row's omemo_profiles say so).
    method OxParked {row} {
        expr {[dict getdef $row encryption ""] eq "openpgp"
            && ([dict getdef $row raw_xml ""] eq "" || [dict exists $Held [dict get $row own_id]])}
    }

    # Whether a pending send never left this device: an OMEMO row no stanza
    # was built for yet (parked for keys, NOT_READY), whose omemo_profiles
    # are empty until one is (send, RetrySend, the forward; a media row's
    # goes through RetrySend). No archive holds a copy of it.
    proc NeverLeft {msg} {
        expr {[dict getdef $msg parked 0] || ([dict getdef $msg encryption ""] eq "omemo"
            && [dict getdef $msg omemo_profiles ""] eq "")}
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
        # What waited for a room's mode over the last connection (an
        # upload, a host's slot) is asked for again on this one.
        $lobby wakeAll
        $changes awaitRooms
        foreach msg [$self PendingSends all] {
            set chatJid [dict get $msg chat_jid]
            # Written to the current stream: SM owns it for ack or replay,
            # so it isn't ours to re-send or judge. Nor one whose room is
            # asked whether it refused it for itself (RefusedInRoom).
            if {[$self IsWired [dict get $msg own_id]]} continue
            if {[IsRoomChatJid $chatJid] && [$self AsksRefused [RoomOfChat $chatJid] [dict get $msg own_id]]} continue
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
                if {($joined && ![$self RoomSyncing $chatJid] && [$self RoomProven $chatJid $msg])
                        || (!$joined && [catch {$client muc Subscribed $roomJid} sub] == 0 && $sub)} {
                    dict set ArchiveJudged [dict get $msg own_id] 1
                    $self RetrySend $msg
                } else {
                    $self AwaitRoom $chatJid [dict get $msg own_id]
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
        $changes retryAll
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
    # -encryption openpgp: ox:<SwitchedOff>, for the sends under OpenPGP,
    # those to a full JID of the contact with them.
    method OnOmemoSwitchedOff {args} {
        set jid [dict get $args -jid]
        set ox [expr {[dict getdef $args -encryption ""] eq "openpgp"}]
        # A room whose rows waited for its mode or the user's choice of it
        # (lobby marks): this is the choice, and they go by it.
        if {[dict exists [$lobby marks] ${jid}?join] && ![$lobby pending ${jid}?join]} {
            $lobby wake ${jid}?join
        }
        foreach msg [$self PendingSends all] {
            set chatJid [dict get $msg chat_jid]
            if {$ox} {
                if {[dict get $msg encryption] ne "openpgp" || [SignalPeer $chatJid] ne $jid} continue
            } elseif {$chatJid ne $jid && $chatJid ne "${jid}?join"} continue
            if {[$self IsWired [dict get $msg own_id]] || ![NeverLeft $msg]} continue
            jlog debug "OMEMO switched off for $jid: oid=[dict get $msg own_id] marked not sent"
            dict unset ParkedPasses [dict get $msg own_id]
            $self MarkOutgoingFailed $chatJid [dict get $msg own_id] encrypt 0 \
                "encryption was turned off before it could be sent"
        }
        $changes turnedOff $jid
        $self FlushSignalsOf $jid
        $changes pumpAll -jid $jid
    }

    # Bus callback for omemo:<SessionReady>/<DevicelistResolved> on
    # $peerJid. Retries pending OMEMO sends to $peerJid still parked off
    # the wire: re-running encrypt either succeeds, stays pending (still
    # warming), or TERMINAL-fails (empty device_list).
    # -encryption openpgp: ox:<SessionReady>, for the sends under OpenPGP.
    method OnOmemoSessionReady {args} {
        array set opts [list -encryption omemo {*}$args]
        set peerJid $opts(-jid)
        # A room that said its mode, or whose wait for it ran out: what
        # waited for that first (lobby wake).
        if {[$lobby any]} {
            $lobby wake $peerJid
        }
        set pending [$self PendingSends peer-$opts(-encryption) $peerJid]
        # Said only when there is something to retry: a connect hears this
        # for every contact's device lists, two or three times each.
        if {[llength $pending]} {
            jlog debug "omemo:<SessionReady> $peerJid: [llength $pending] pending omemo send(s) to retry"
        }
        foreach msg $pending {
            $self RetrySend $msg
        }
        $self FlushSignalsOf $peerJid
        $changes pumpAll -jid $peerJid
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
        $sealedsignals flush
        $changes pumpAll
        $self FlushSealedSources
    }

    method OnMucJoining {args} { $roomwalks joining [dict get $args -jid] }

    # Called via bus when a MUC room is joined - sync its archive; the
    # pending retries RetryPending marked for the room go out once that
    # walk settles (FlushRoomRetry), so a send the room already has is
    # confirmed by its copy rather than sent twice. <Joined> fires on the
    # first self-presence, so the archive page races the room's own
    # replay; whichever lands second dedups.
    method OnMucJoined {args} {
        set roomJid [dict get $args -jid]
        # The room's history follows our self-presence.
        catch {$stamps joining $roomJid}
        dict set InRooms $roomJid 1
        $self InvitesAccepted $roomJid
        # Whether the room's stanza-ids are its own (ArchiveStanzaId): muc
        # asks the room's disco#info on joining and tells its answer as
        # <RoomInfo> (OnMucRoomInfo); one already in is taken here.
        if {![catch {jid norm [jid bare $roomJid]} room] && ![$stanzaids roomAnswered $room]
                && ![catch {$client muc room_info -jid $room} info]
                && [dict getdef $info fetched 0]} {
            $stanzaids roomSaid -jid $room -info $info
        }
        # A read held while we were not in the room (RoomDisplayed).
        if {![catch {jid norm [jid bare $roomJid]} room]} { $self ReleaseRoomMarker $room }
        # Our occupant id there is in now (ArchivedOwnOrHold).
        $senders settle
        $self DoMucCatchup ${roomJid}?join
    }

    # The room's walk settled: what RetryPending marked for it and is
    # still pending goes out now, if we are in the room. The rows are read
    # from the store here, not kept from when RetryPending marked the
    # room: one confirmed or failed since (the walk's copy, a resume's SM
    # ack, the room's own echo) is not sent again, and two runs that
    # marked the room send each row once.
    method FlushRoomRetry {roomChatJid} {
        if {[$roomwalks inLine $roomChatJid]} return
        regsub {\?join$} $roomChatJid {} roomJid
        if {![info exists PendingRetry($roomJid)]} return
        if {[catch {$client muc is_joined -jid $roomJid} joined] || !$joined} return
        # A room that keeps no archive: its history is what can say whether
        # it has a line of ours that went out before (RoomProven).
        if {![$self RoomArchives $roomJid] && [$stamps joins $roomJid]
                && [$self RoomUnproven $roomChatJid]} {
            if {![dict exists $HistoryWaits $roomJid]} {
                dict set HistoryWaits $roomJid [tacky::clock after $HistoryWaitMs \
                    [mymethod RoomHistoryOver -jid $roomJid]]
            }
            return
        }
        unset PendingRetry($roomJid)
        dict unset RoomAsks $roomJid
        set waited [dict getdef $RoomWaits $roomJid ids {}]
        if {[dict exists $RoomWaits $roomJid]} {
            tacky::clock after cancel [dict get $RoomWaits $roomJid timer]
            dict unset RoomWaits $roomJid
        }
        $self RoomSinceOver [dict keys $waited]
        # The room's own rows, and the private ones that waited here: another
        # of those is the account's catch-up's to judge.
        foreach msg [$self PendingSends all] {
            set oid [dict get $msg own_id]
            if {[dict get $msg chat_jid] ne $roomChatJid && ![dict exists $waited $oid]} continue
            if {[$self IsWired $oid] || [$self AsksRefused $roomJid $oid]} continue
            if {[dict get $msg chat_jid] eq $roomChatJid && ![$self RoomProven $roomChatJid $msg]} {
                $self MarkOutgoingFailed $roomChatJid $oid delivery 0 \
                    "The room keeps no archive, and did not say whether it has this message"
                continue
            }
            dict set ArchiveJudged $oid 1
            $self RetrySend $msg
        }
        foreach chat [$changes roomChats $roomJid] { $self FlushHeld $chat }
    }

    # =====================================================================
    # Rooms we are out of (since 1.5.0)
    # =====================================================================
    # What the user writes to a room we mean to be in while we are not in it
    # (muc WaitsOutside, HeldForJoin) waits here, its row pending, and leaves
    # once when we are: after the room's catch-up has settled, oldest first
    # (FlushRoomRetry, which a line held over a restart goes through too).
    # Nothing is sent on silence: a row leaves again only when the room's
    # complete archive does not have it, or when every copy of it that went
    # out was refused, an error with our id being the proof that one copy was
    # not taken. It ends otherwise in one of these:
    #   the room is asked no more (bookmarks <JoinOver>: banned, members only,
    #       gone, ...), or was left: failed `not-in-room` with those words
    #   RoomWaitMs passed since it began to wait for the room: the same, with
    #       the time. Counted over streams and restarts (RoomSince, kept in the
    #       store), as no stream of a phone lasts that long, from the first
    #       connect that found the room out, not from the writing: what was
    #       written with no network has not waited for the room yet. At a
    #       connect the room is asked first (RoomWaitDue)
    #   a room without an archive whose history does not reach back to a line
    #       that may have got in: failed `delivery`, for the user to judge
    #
    # room -> {ids {own id -> since, ms} text (the last refusal's) timer at
    # (when the wait on this stream began, ms)}
    variable RoomWaits {}
    typevariable RoomWaitMs 1800000
    # How long a room has at a connect before a row past RoomWaitMs fails: its
    # join refused, RoomChanceMs, or not at all once the row has waited twice
    # RoomWaitMs (streams shorter than that chance); no answer, RoomSilentMs
    # (a join's wait and its one retry).
    typevariable RoomChanceMs 60000
    typevariable RoomSilentMs 150000
    # room -> {at answered}: when a join was last refused (answered 1), or one
    # was asked out of turn before what waited RoomWaitMs fails (0;
    # RoomWaitDue), as bookmarks' own are up to half an hour apart by then.
    # One is asked, unless the room refused us within RoomChanceMs. Refused,
    # the rows fail; not answered, after RoomSilentMs.
    variable RoomAsks {}
    # own id -> 1: kept in the store with its since (RoomSince).
    variable RoomSinces {}
    # own id -> how many copies of a room's line went out in this process and
    # were not refused; the newest RoomCopiesMax.
    variable RoomCopies {}
    typevariable RoomCopiesMax 1000
    # own id -> 1: marked in the store as with no copy out (RoomKept).
    variable RoomMarks {}
    # When this client was made: a row written since is this process's.
    variable StartedUs 0
    # own id -> 1: the room showed the line (its reflection, its archive).
    variable RoomHas {}
    # own id -> 1: refused by the room while the session still waits for the
    # server's ack of that copy (OnSmAck).
    variable RefusedUnacked {}
    # own id -> 1: written while no stream was up, so in the session's queue.
    variable RoomQueued {}
    # own id -> how often a line was refused and held, to go again after a
    # join: RoomHoldsMax times, then it fails, whatever the words. Several, as
    # a service may crash again before it takes the line; the joins are a minute
    # apart (bookmarks JoinedAt), so a room that takes our joins and not our
    # line has a few of each. Until the room shows it or the user sends it
    # again; in memory, so a restarted process counts a line still pending anew.
    variable RoomHolds {}
    typevariable RoomHoldsMax 3
    # room -> {own id -> the refusal's words}: lines a room we take ourselves
    # to be in refused, until it has said whether it has us (RefusedInRoom).
    variable RefusedHere {}
    # room -> the oldest stamp its history brought at this join, and the timer
    # that ends the wait for a history no subject ends.
    variable HistoryFloor {}
    variable HistoryWaits {}
    typevariable HistoryWaitMs 10000

    # Whether $chatJid is the room's chat or a private one in it.
    proc RowOfRoom {roomJid chatJid} {
        expr {$chatJid eq "$roomJid?join" || [string equal -length [string length $roomJid/] $roomJid/ $chatJid]}
    }

    proc RoomOfChat {chatJid} {
        jid norm [jid bare [regsub {\?join$} $chatJid {}]]
    }

    # Our pending row $oid of a room (its chat, a private one) waits until we
    # are in it. $text: why we are not, as the room said it.
    method AwaitRoom {chatJid oid {text ""}} {
        set room [RoomOfChat $chatJid]
        $self ClearWired $oid
        set PendingRetry($room) 1
        $self RoomWaitStart $room
        if {![dict exists $RoomWaits $room ids $oid]} {
            dict set RoomWaits $room ids $oid [$self RoomSince $room $oid]
            $self RoomWaitArm $room
        }
        if {$text ne ""} { dict set RoomWaits $room text $text }
        if {[IsRoomChatJid $chatJid] && ![dict exists $RoomMarks $oid] && [$self NeverIn $chatJid $oid]} {
            $self RoomKept $oid 1
        }
        $self RoomRetrySoon $room
    }

    method RoomWaitStart {room} {
        if {[dict exists $RoomWaits $room]} return
        dict set RoomWaits $room [dict create ids {} text "" timer "" at [tacky::clock milliseconds]]
        $self RoomWaitArm $room
    }

    # Since when, ms, row $oid has waited for $room: as kept, else now and
    # kept, unless the room has us (its catch-up runs) or there is no stream to
    # ask it on.
    method RoomSince {room oid} {
        set now [tacky::clock milliseconds]
        set acct [$client account_id]
        set v ""
        catch {set v [[$client store] module_get_text $acct message_room_since [list $oid]]}
        if {[string is entier -strict $v]} {
            dict set RoomSinces $oid 1
            return [expr {min($v, $now)}]
        }
        if {[$client muc InRoomNow $room]} { return $now }
        dict set RoomSinces $oid 1
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            $acct message_room_since [list $oid] $now]]}
        return $now
    }

    # The rows $oids wait no more: gone, failed, or their room has us.
    method RoomSinceOver {oids} {
        set acct [$client account_id]
        set ops {}
        foreach oid $oids {
            if {![dict exists $RoomSinces $oid]} continue
            dict unset RoomSinces $oid
            lappend ops [::tacky::core::storage::op_module_delete $acct message_room_since [list $oid]]
        }
        if {[llength $ops]} { catch {[$client store] commit $ops} }
    }

    # What waits for $room began to: every since, ms.
    method RoomWaitSinces {room} {
        set out [dict values [dict getdef $RoomWaits $room ids {}]]
        lappend out {*}[$changes sinces $room]
        return $out
    }

    # The room looked at again when its oldest wait may be over, 10 s on where
    # that is past.
    method RoomWaitArm {room} {
        tacky::clock after cancel [dict get $RoomWaits $room timer]
        set now [tacky::clock milliseconds]
        set oldest $now
        foreach since [$self RoomWaitSinces $room] { set oldest [expr {min($oldest, $since)}] }
        set at [expr {max($oldest + $RoomWaitMs, [dict get $RoomWaits $room at] + $RoomChanceMs)}]
        if {$oldest + 2 * $RoomWaitMs <= $now} { set at [expr {$now + 5000}] }
        dict set RoomWaits $room timer [tacky::clock after [expr {$at > $now ? $at - $now : 10000}] \
            [mymethod RoomWaitDue $room]]
    }

    # The room has us and its catch-up is over already: what waits goes at
    # idle.
    method RoomRetrySoon {room} {
        if {[catch {$client muc InRoomNow $room} in] || !$in || [$self RoomSyncing $room?join]} return
        tacky::clock after idle [mymethod RoomRetryNow $room?join]
    }

    # Unless its catch-up began meanwhile, whose end does it.
    method RoomRetryNow {roomChatJid} {
        if {![$self RoomSyncing $roomChatJid]} { $self FlushRoomRetry $roomChatJid }
    }

    # Whether a row of $room other than $oid waits: one written after it goes
    # behind it.
    method RoomQueue {room {oid ""}} {
        expr {[dict exists $RoomWaits $room]
            && [dict size [dict remove [dict get $RoomWaits $room ids] $oid]] > 0}
    }

    # matrix.tcl: whether our Megolm line $oid to a room waits for us to be in
    # it, or behind one that does; 1 when it was kept. $blind: the room's
    # members are not known, so not even one that takes a line from outside
    # can be written to before the join.
    method MegolmWaits {chatJid oid {blind 0}} {
        if {![IsRoomChatJid $chatJid]} { return 0 }
        # Or for the room's pace, in its turn.
        if {[$roompace known $chatJid] && [set row [$messagestore rowByOwnId $chatJid $oid]] ne ""
                && [$self HeldBefore $chatJid [dict get $row timestamp] $oid]} {
            $self Hold $chatJid $oid [dict get $row timestamp]
            return 1
        }
        set room [RoomOfChat $chatJid]
        if {[catch {$client muc WaitsOutside $room} out]
                || !($out || [$self RoomQueue $room $oid] || $blind && [$client muc OutForNow $room])} { return 0 }
        $self AwaitRoom $chatJid $oid
        $client bookmarks JoinSoon $room
        return 1
    }

    # The store's mark that no copy of $oid is out: a restart has no
    # RoomCopies, and in a room without an archive nothing else says it.
    method RoomKept {oid on} {
        set key [list $oid]
        set acct [$client account_id]
        if {$on} { dict set RoomMarks $oid 1 } else { dict unset RoomMarks $oid }
        catch {[$client store] commit [list [expr {$on
            ? [::tacky::core::storage::op_module_put_text $acct message_room_kept $key 1]
            : [::tacky::core::storage::op_module_delete $acct message_room_kept $key]}]]}
    }

    method IsKept {oid} {
        expr {[dict exists $RoomMarks $oid]
            || (![catch {[$client store] module_get_text [$client account_id] message_room_kept [list $oid]} v]
                && $v ne "")}
    }

    # Whether the room can not have our row $oid: every copy that went out was
    # refused, or none went. A row of an earlier run is known by its mark.
    method NeverIn {chatJid oid} {
        if {[dict exists $RoomCopies $oid]} { return [expr {[dict get $RoomCopies $oid] <= 0}] }
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row ne "" && [dict get $row timestamp] >= $StartedUs} { return 1 }
        $self IsKept $oid
    }

    # A copy of the room's line $oid goes out.
    method RoomCopyOut {chatJid oid} {
        $roompace wrote $chatJid $oid
        $roomlost wrote $oid
        if {[dict exists $RoomMarks $oid]} {
            $self RoomKept $oid 0
        } elseif {![dict exists $RoomCopies $oid]} {
            set row [$messagestore rowByOwnId $chatJid $oid]
            if {$row ne "" && [dict get $row timestamp] < $StartedUs && [$self IsKept $oid]} {
                $self RoomKept $oid 0
            }
        }
        set n [dict getdef $RoomCopies $oid 0]
        dict unset RoomCopies $oid
        dict set RoomCopies $oid [expr {$n + 1}]
        if {[dict size $RoomCopies] > $RoomCopiesMax} { DropOldestKey RoomCopies }
        # In the session's queue: gone with the process, should it end.
        if {!$Live && $n == 0} {
            dict set RoomQueued $oid 1
            $self RoomKept $oid 1
        }
    }

    # A groupchat of the room under an id of ours: the room has that line.
    method RoomHasOurs {chatJid stanza {isOwn 0}} {
        set room [RoomOfChat $chatJid]
        if {[$stamps joins $room]} {
            set at [ParseTimestamp [xsearch $stanza delay -ns urn:xmpp:delay -get @stamp]]
            if {$at ne ""} { set at [$self FromServerClock $at] }
            set floor [dict getdef $HistoryFloor $room ""]
            if {$at ne "" && ($floor eq "" || $at < $floor)} { dict set HistoryFloor $room $at }
        }
        set oid [xsearch $stanza -get @id]
        if {$isOwn && $oid ne ""} { $roompace shown $chatJid $oid [dict exists $RoomCopies $oid] }
        if {![dict exists $RoomCopies $oid]} return
        dict set RoomHas $oid 1
        dict unset RoomHolds $oid
        if {[dict size $RoomHas] > $RoomCopiesMax} { DropOldestKey RoomHas }
    }

    # A stream is up: what waited in the session's queue is on the wire.
    method RoomQueueOut {} {
        foreach oid [dict keys $RoomQueued] { $self RoomKept $oid 0 }
        set RoomQueued {}
    }

    method RoomArchives {roomJid} {
        if {[catch {$client muc RoomInfoOf $roomJid} info] || ![dict get $info fetched]} { return 1 }
        dict get $info archived
    }

    # Whether pending row $msg may go to the room again, its catch-up over:
    # it can not have it, or it would have shown it -- its archive was read,
    # or its history began before the row was written.
    method RoomProven {roomChatJid msg} {
        set room [RoomOfChat $roomChatJid]
        if {[NeverLeft $msg] || [$self RoomArchives $room]
                || [$self NeverIn $roomChatJid [dict get $msg own_id]]} { return 1 }
        set floor [dict getdef $HistoryFloor $room ""]
        expr {$floor ne "" && $floor < [dict getdef $msg timestamp 0]}
    }

    method RoomUnproven {roomChatJid} {
        foreach msg [$self PendingSends all] {
            if {[dict get $msg chat_jid] eq $roomChatJid && ![$self IsWired [dict get $msg own_id]]
                    && ![$self RoomProven $roomChatJid $msg]} { return 1 }
        }
        return 0
    }

    # The room's history is over (its subject), or nothing ended it in time.
    # (Any subject line says so, one changed later or inside the history too.)
    method RoomHistoryOver {args} {
        if {[catch {jid norm [jid bare [dict get $args -jid]]} room]} return
        $walkstarts historyIn $room?join
        if {![dict exists $HistoryWaits $room]} return
        tacky::clock after cancel [dict get $HistoryWaits $room]
        dict unset HistoryWaits $room
        $stamps joined -jid $room
        $self FlushRoomRetry $room?join
    }

    # A room's refusal (from its bare JID) of something of ours while we are
    # not in it: 1 when it names one. This copy was not taken; was another?
    #   the room showed the line: a replay, the row stays as it is
    #   refused for what it is (muc RefusedAsItIs), or by a room we do not mean
    #       to be in: failed
    #   refused as from outside, or the service was not there: the row
    #       pending again, for when we are in; the room is joined now. A copy
    #       still out unrefused may have got in: the catch-up at that join
    #       settles it before the row goes (RoomProven)
    # A correction or a reaction is undone, as in a room we are in.
    typevariable RefusedOutside {not-acceptable forbidden item-not-found recipient-unavailable
        remote-server-not-found remote-server-timeout service-unavailable internal-server-error}
    method RoomRefused {roomJid stanza} {
        set chat $roomJid?join
        set id [xsearch $stanza -get @id]
        if {$id eq ""} { return 0 }
        if {[$self RoomSaysWait $roomJid $stanza]} { return 1 }
        set serr [stanza_error $stanza]
        set condition [dict get $serr condition]
        set text [dict get $serr text]
        if {$condition eq "unknown"} { set condition delivery }
        if {[$changes refused $chat $id $condition $text]} { return 1 }
        set row [$messagestore rowByOwnId $chat $id]
        if {$row eq ""} { return 0 }
        if {[dict get $row server_status] ni {pending ""}} { return 1 }
        if {[dict get $row server_status] eq ""
                && [dict get $row timestamp] < [tacky::clock microseconds] - $BounceWindowUs} { return 1 }
        set stale [$self StaleRefusal $id $stanza]
        if {$stale ne ""} {
            jlog inform "$roomJid: a refusal of our message $id ignored: $stale"
            return 1
        }
        set copies [expr {[dict getdef $RoomCopies $id 1] - 1}]
        dict set RoomCopies $id [expr {max($copies, 0)}]
        set asIs [$client muc RefusedAsItIs $roomJid $stanza]
        set waits [expr {$condition in $RefusedOutside && !$asIs && [$client muc MeantOrIn $roomJid]}]
        if {[dict get $row server_id] ne "" || [dict exists $RoomHas $id] || ($copies > 0 && !$waits)} {
            jlog debug "$roomJid: a copy of $id refused while not joined; the room has an earlier one, or may"
            return 1
        }
        if {[dict getdef $WiredNow $id 0]} { dict set RefusedUnacked $id 1 }
        if {$waits && [$self HoldLine $roomJid $id]} {
            jlog inform "$roomJid: our message $id refused ($condition) while not in the room; it waits for the join"
            $self RowWaits $chat $row
            $self AwaitRoom $chat $id $text
            $client bookmarks JoinSoon $roomJid
            return 1
        }
        if {$condition eq "not-acceptable" && !$asIs} { set condition not-in-room }
        $self MarkOutgoingFailed $chat $id $condition 1 $text
        return 1
    }

    # A room's answer (from its bare JID) that it takes nothing of ours at
    # this moment: type wait, and resource-constraint (ejabberd, MongooseIM) or
    # policy-violation (Prosody's mod_muc_limits, whose type modify, a line too
    # long, is final). 1 when it was to a message of ours still out. This copy
    # was not taken: the line, change or album's file waits again and goes
    # under the same id, in its turn (roompace.tcl). A line fails after
    # GiveUpMs of such answers.
    # Where an earlier copy may be in the room (a resumed stream's) the line
    # stays as it is till the archive has said (roomlost.tcl).
    method RoomSaysWait {roomJid stanza} {
        set id [xsearch $stanza -get @id]
        if {$id eq "" || [xsearch $stanza error -get @type] ne "wait"} { return 0 }
        set serr [stanza_error $stanza]
        set condition [dict get $serr condition]
        if {$condition ni {resource-constraint policy-violation}} { return 0 }
        set chat $roomJid?join
        set over [$roompace over $chat]
        set unacked [dict getdef $WiredNow $id 0]
        set row [$messagestore rowByOwnId $chat $id]
        if {$row eq ""} {
            set how [if {!$over} {$changes later $chat $id}]
            if {$how eq "" && ![$followups refused $chat $id [if {$over} {list $condition [dict get $serr text]}]]} {
                return 0
            }
            if {$unacked || $how eq "unacked"} { dict set RefusedUnacked $id 1 }
            $roompace refused $chat $id
            return 1
        }
        # The room has it, or this copy was refused already.
        if {[dict exists $Held $id] || [dict get $row server_id] ne "" || [dict exists $RoomHas $id]
                || [$self StaleRefusal $id $stanza] ne ""} { return 1 }
        set copies [dict getdef $RoomCopies $id 0]
        if {$copies <= 0 || [dict get $row server_status] ni {pending ""}} { return 0 }
        dict set RoomCopies $id [incr copies -1]
        if {$unacked} { dict set RefusedUnacked $id 1 }
        if {$copies > 0 && ![dict exists $ArchiveJudged $id]} {
            jlog inform "$roomJid: a copy of our message $id refused for now; an earlier one may be in"
            $roomlost doubt $chat $id
            return 1
        }
        dict set RoomCopies $id 0
        $roompace refused $chat $id
        $self RowWaits $chat $row
        if {$over} {
            $self MarkOutgoingFailed $chat $id $condition 0 [dict get $serr text]
            return 1
        }
        jlog debug "$roomJid: our message $id refused for now; it waits"
        $self ClearWired $id
        $self Hold $chat $id [dict get $row timestamp]
        return 1
    }

    # A row the server took, or that failed, is pending again, and told so.
    method RowWaits {chatJid row} {
        if {[dict get $row server_status] eq "pending"} return
        $messagestore unsend $chatJid [dict get $row timestamp]
        $client emit message <Status> -jid $chatJid -timestamp [dict get $row timestamp] \
            -server_status pending -fail_reason ""
    }

    # muc: our line $oid refused not-acceptable ($text) in a room we take
    # ourselves to be in, which is asked now whether it has us: held until it
    # has said (RefusedStands, OnRoomLeft), and 1. A stream that ends first
    # leaves the row pending for the next one (RetryPending). 0 for one that is
    # none of ours to hold: no row, the room has shown it, or it was held
    # RoomHoldsMax times (HoldLine).
    method RefusedInRoom {roomJid oid text} {
        set row [$messagestore rowByOwnId $roomJid?join $oid]
        if {$row eq "" || [dict get $row server_status] ni {pending ""} || [dict get $row server_id] ne ""
                || [dict get $row timestamp] < [tacky::clock microseconds] - $BounceWindowUs} { return 0 }
        dict set RoomCopies $oid [expr {max([dict getdef $RoomCopies $oid 1] - 1, 0)}]
        if {[dict exists $RoomHas $oid] || [dict get $RoomCopies $oid] > 0} { return 0 }
        if {[dict getdef $WiredNow $oid 0]} { dict set RefusedUnacked $oid 1 }
        if {![$self HoldLine $roomJid $oid]} { return 0 }
        $self RowWaits $roomJid?join $row
        $self ClearWired $oid
        dict set RefusedHere $roomJid $oid $text
        return 1
    }

    # Our line $oid refused: 1 when it is held for a join, counted; 0 when it
    # was RoomHoldsMax times. One that waits already is, however many of its
    # copies are refused.
    method HoldLine {roomJid oid} {
        if {[dict exists $RoomWaits $roomJid ids $oid] || [$self AsksRefused $roomJid $oid]} { return 1 }
        if {![$self MayHold $oid]} { return 0 }
        set n [dict getdef $RoomHolds $oid 0]
        dict unset RoomHolds $oid
        dict set RoomHolds $oid [expr {$n + 1}]
        if {[dict size $RoomHolds] > $RoomCopiesMax} { DropOldestKey RoomHolds }
        return 1
    }
    method MayHold {oid} { expr {[dict getdef $RoomHolds $oid 0] < $RoomHoldsMax} }

    # Whether a line refused so waits for the room's answer; $oid: that one.
    method AsksRefused {roomJid {oid ""}} {
        if {$oid ne ""} { return [dict exists $RefusedHere $roomJid $oid] }
        dict exists $RefusedHere $roomJid
    }

    # The room has us: what it refused it refused for itself.
    method RefusedStands {roomJid} {
        set refused [dict getdef $RefusedHere $roomJid {}]
        dict unset RefusedHere $roomJid
        dict for {oid text} $refused { $self MarkOutgoingFailed $roomJid?join $oid not-acceptable 1 $text }
    }

    # Out of a room (muc <Left>, <Destroyed>).
    method OnRoomLeft {args} {
        set room [jid norm [jid bare [dict get $args -jid]]]
        dict unset HistoryFloor $room
        set refused [dict getdef $RefusedHere $room {}]
        dict unset RefusedHere $room
        if {[dict getdef $args -destroyed 0]} {
            $self RoomWaitsOver $room "The room was destroyed"
        } elseif {![string is true -strict [dict getdef $args -involuntary 0]]} {
            $self RoomWaitsOver $room "You left this room"
        } elseif {![dict getdef $args -failed 0]} {
            dict for {oid text} $refused {
                if {![llength [$messagestore pendingChatsOf $oid]]} continue
                jlog inform "$room: did not have us when it refused our message $oid; it waits for the join"
                $self AwaitRoom $room?join $oid $text
            }
        }
    }

    # A join refused (muc <Error>), of a room bookmarks does not ask again: the
    # last word on what waited for it.
    method OnRoomRefused {args} {
        set room [jid norm [jid bare [dict get $args -jid]]]
        if {![$client muc InRoomNow $room] && ![$client muc Meant $room]} {
            $lobby awayOver $room [$client bookmarks JoinErrorText [dict get $args -error]]
        }
        if {[$client muc InRoomNow $room] || ![dict exists $RoomWaits $room]} return
        dict set RoomAsks $room [list [tacky::clock milliseconds] 1]
        if {[$client muc Meant $room]} {
            # Asked again by bookmarks, once this event is through: a row that
            # has waited long enough fails with it.
            tacky::clock after idle [mymethod RoomWaitDue $room]
            return
        }
        set text [dict get $RoomWaits $room text]
        if {$text eq ""} { set text [$client bookmarks JoinErrorText [dict get $args -error]] }
        $self RoomWaitsOver $room $text [dict get $args -error]
    }

    method OnJoinOver {args} {
        set room [dict get $args -jid]
        set text [dict getdef $RoomWaits $room text ""]
        if {$text eq ""} { set text [dict get $args -text] }
        $lobby awayOver $room $text
        $self RoomWaitsOver $room $text [dict get $args -condition]
    }

    # What has waited RoomWaitMs for $room fails, the room having had its
    # chance on this stream (RoomChanceMs, RoomSilentMs).
    method RoomWaitDue {room} {
        if {![dict exists $RoomWaits $room]} return
        set now [tacky::clock milliseconds]
        lassign [dict getdef $RoomAsks $room {0 1}] asked answered
        set up [expr {$now - ($answered ? [dict get $RoomWaits $room at] : max($asked, [dict get $RoomWaits $room at]))}]
        set meant [$client muc Meant $room]
        set refused [expr {!$meant || ($answered && ![catch {$client bookmarks JoinWaits $room} waits] && $waits)}]
        set until ""
        set ask 0
        if {[$client muc InRoomNow $room]} {
            # In it, its catch-up still running.
        } elseif {$up >= ($refused ? $RoomChanceMs : $RoomSilentMs)} {
            set until [expr {$now - $RoomWaitMs}]
            set ask [expr {$meant && $answered && $now - $asked >= $RoomChanceMs}]
        } elseif {$refused} {
            set until [expr {$now - 2 * $RoomWaitMs}]
        }
        set due 0
        if {$until ne ""} {
            foreach since [$self RoomWaitSinces $room] { if {$since <= $until} { set due 1; break } }
        }
        if {!$due} {
            if {[llength [$self RoomWaitSinces $room]]} {
                $self RoomWaitArm $room
            } else {
                tacky::clock after cancel [dict get $RoomWaits $room timer]
                dict unset RoomWaits $room
            }
            return
        }
        if {$ask} {
            dict set RoomAsks $room [list $now 0]
            $self RoomWaitArm $room
            $client bookmarks JoinSoon $room
            return
        }
        if {!$answered} { dict set RoomAsks $room [list $now 1] }
        set text [dict get $RoomWaits $room text]
        if {$text eq "" && ![catch {$client bookmarks ResolveMucError $room} condition] && $condition ne ""} {
            set text [$client bookmarks JoinErrorText $condition]
        }
        set text "Not in the room for [expr {$RoomWaitMs / 60000}] minutes[expr {$text ne "" ? ": $text" : ""}]"
        $self RoomWaitsOver $room $text "" $until
    }

    # What waited for the room fails, not-in-room with $text: all of it, or
    # what has waited since $until (ms).
    method RoomWaitsOver {room text {condition not-in-room} {until ""}} {
        if {$condition eq ""} { set condition not-in-room }
        set ids [dict getdef $RoomWaits $room ids {}]
        # One parked for what the room is or who is in it, too.
        if {$until eq ""} {
            foreach msg [$self PendingSends all] {
                if {[dict get $msg chat_jid] eq "$room?join" && ![$self IsWired [dict get $msg own_id]]} {
                    dict set ids [dict get $msg own_id] 0
                }
            }
        }
        set at [dict getdef $RoomWaits $room at [tacky::clock milliseconds]]
        if {[dict exists $RoomWaits $room]} {
            tacky::clock after cancel [dict get $RoomWaits $room timer]
            dict unset RoomWaits $room
        }
        dict for {oid since} $ids {
            if {$until ne "" && $since > $until} continue
            dict unset ids $oid
            $self RoomSinceOver [list $oid]
            foreach chat [$messagestore pendingChatsOf $oid] {
                if {[RowOfRoom $room $chat]} { $self MarkOutgoingFailed $chat $oid not-in-room 0 $text }
            }
        }
        # No row to fail: undone, as a refused one is.
        $changes roomOver $room $condition $text $until
        dict set RoomWaits $room [dict create ids $ids text "" timer "" at $at]
        if {[llength [$self RoomWaitSinces $room]]} {
            $self RoomWaitArm $room
        } else {
            dict unset RoomWaits $room
            unset -nocomplain PendingRetry($room)
        }
    }

    # The stream is gone: the next one lines the rows up again (RetryPending).
    method DropRoomWaits {} {
        catch {$roompace down}
        dict for {room w} $RoomWaits { tacky::clock after cancel [dict get $w timer] }
        set RoomWaits {}
        set RoomAsks {}
        dict for {room t} $HistoryWaits { tacky::clock after cancel $t }
        set HistoryWaits {}
        set HistoryFloor {}
        # A line whose room had not said yet whether it has us was not held for
        # a join: that one does not count.
        dict for {room refused} $RefusedHere {
            foreach oid [dict keys $refused] {
                if {[dict exists $RoomHolds $oid]} { dict incr RoomHolds $oid -1 }
            }
        }
        set RefusedHere {}
    }

    # Whether a line of ours written to $chatJid before $at has not left yet.
    method LineBefore {chatJid at} {
        dict for {o v} $Held {
            if {[lindex $v 0] eq $chatJid && [lindex $v 1] < $at && [$self StillHeld $chatJid $o]} { return 1 }
        }
        foreach row [$messagestore pendingSends "" $chatJid] {
            if {[dict get $row timestamp] >= $at} break
            if {[dict get $row own_id] ne "" && ![$self IsWired [dict get $row own_id]]} { return 1 }
        }
        return 0
    }

    # A chat encrypted from now on while there is no stream: what the
    # session holds for it in the clear waits to be sealed.
    method OnOmemoEnabled {args} {
        if {![string is true -strict [dict get $args -value]]} return
        set jid [dict get $args -jid]
        if {!$Live} { $changes recallClear $jid }
        $self RecallRows $jid
    }

    # A refusal of a change of ours, by its kind (muc.tcl's names).
    method RevertReaction {chatJid id {condition ""} {text ""}} { $changes refused $chatJid $id $condition $text react }
    method RevertEdit {chatJid id condition text} { $changes refused $chatJid $id $condition $text edit }
    method RevertRetraction {chatJid id condition text} { $changes refused $chatJid $id $condition $text retract }

    # A room is waited for by something that has no row (changes.tcl).
    method RoomWaitFor {room} {
        set PendingRetry($room) 1
        $self RoomWaitStart $room
    }

    # Retry a still-pending message. Uses compose wire so OMEMO
    # chats get re-encrypted against the current device_list (the
    # device_list may have changed since the original send; replaying a
    # stored stanza would either leak cleartext or send to a
    # stale recipient set). Honors the row's stamped `encryption` —
    # automatic retries never downgrade an OMEMO message to plaintext
    # even if the per-chat toggle was flipped off in the meantime.
    method RetrySend {msg} {
        set chatJid [dict get $msg chat_jid]
        set private [$writers private $chatJid]
        if {$private ne ""} { return [$client $private Resend $msg] }
        if {[dict getdef $msg encryption ""] eq "matrix"
                || [dict getdef [$messagestore rowByOwnId $chatJid [dict get $msg own_id]] encryption ""] eq "matrix"} {
            set writer [$client ask of stamps matrix]
            if {$writer ne ""} { return [$client $writer Resend $msg] }
            return
        }
        if {[$self Closed $chatJid [dict get $msg own_id] [dict getdef $msg encryption ""]]} return
        # A carried chat's is its carrier's to send again; one whose carrier
        # is off waits for it.
        if {[catch {$writers carrier $chatJid} carrier]} {
            jlog inform "RetrySend $chatJid oid=[dict get $msg own_id]: $carrier"
            return
        }
        if {$carrier ne ""} { return [$client $carrier Resend $msg] }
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
            $stickercopy forget $oid
            return
        }
        if {[$self IsWired $oid]} {
            jlog debug "RetrySend $chatJid oid=$oid: on the wire already, not sent"
            return
        }
        set rowTs [expr {$dbRow eq "" ? "" : [dict get $dbRow timestamp]}]
        # A MUX room that has not said yet whether its lobby is encrypted
        # (mux-0 §6.4 rule 1): the row waits as it is, whatever its stamp,
        # and fails when the room cannot be heard (lobby holds). One that
        # has said since: the rows written meanwhile are judged by it first.
        if {[IsRoomChatJid $chatJid]} {
            if {[$lobby pending $chatJid]} {
                if {[$lobby holds $chatJid $oid $rowTs]} return
            } elseif {[dict exists [$lobby marks] $chatJid]} {
                $lobby rejudge $chatJid
                $lobby soon $chatJid
                return [$self RetrySend [dict remove $msg encryption]]
            }
        }
        # Taken back before it left, and the archive has no copy: it stays here.
        if {$dbRow ne "" && [string is true -strict [dict get $dbRow retracted]]} {
            jlog debug "RetrySend $chatJid oid=$oid: taken back, not sent"
            $self ConfirmOwnIds [list $oid]
            # What waited behind it goes.
            dict unset Held $oid
            $self FlushHeld $chatJid
            return
        }
        # Behind an earlier send to the chat still held off the wire: it
        # goes once that one has (FlushHeld), and so with an earlier change.
        if {$rowTs ne ""} { $changes pump $chatJid $rowTs }
        if {$rowTs ne "" && [$self HeldBefore $chatJid $rowTs $oid]} {
            jlog debug "RetrySend $chatJid oid=$oid: an earlier send is held, waiting behind it"
            $self Hold $chatJid $oid $rowTs
            return
        }
        # The chat's first line, whose contact shows no OMEMO: asked about once
        # more before it goes in the clear (sealing asksFirst).
        if {[dict getdef $dbRow encryption ""] eq "omemo" && [$sealing asksFirst $chatJid]} {
            jlog debug "RetrySend $chatJid oid=$oid: the contact's device lists are asked for once more"
            $self Hold $chatJid $oid $rowTs
            return
        }
        # What it goes under now (sealing rowMode), and its stamp with it.
        $sealing byUser $oid [dict getdef $msg plaintext 0]
        lassign [$sealing rowMode $chatJid $oid $dbRow [dict getdef $msg encryption ""]] encMode stamp failed words
        # To go encrypted or not at all: its stamp stays, and a retry may find
        # the chat encrypted.
        if {!$failed && ![Encrypts $encMode] && [$sealedonly held $oid]} {
            $stickercopy forget $oid
            $sealedonly over $oid $chatJid
            return
        }
        if {$stamp ne "" && $dbRow ne ""} {
            dict set dbRow encryption $encMode
            $sealing stamp $chatJid $rowTs $encMode pending {*}$stamp
        }
        if {$failed} {
            jlog warn "RetrySend $chatJid oid=$oid: failed rather than sent as it is: $words"
            $stickercopy forget $oid
            $self MarkOutgoingFailed $chatJid $oid encrypt 0 {*}[if {$words ne ""} {list $words}]
            return
        }
        set out [$compose row $chatJid $msg $dbRow $encMode]
        if {$out eq ""} {
            # Waiting on its link preview or its sticker's fallback.
            $self Hold $chatJid $oid $rowTs
            return
        }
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
            set built [$compose wire $out]
        } trap TACKY_OMEMO_NOT_READY {} {
            # Warming still in flight; the row stays pending and waits for
            # the next tick. Warming is bounded by omemo's own per-device
            # deadline, and a row that never gets out is failed by the
            # archive-floor rule on the next connect - so there's no
            # attempt counter here.
            jlog debug "RetrySend $chatJid oid=$oid: still NOT_READY, staying pending"
            $self Hold $chatJid $oid $rowTs
            return
        } trap TACKY_OMEMO_TERMINAL {emsg eopts} {
            jlog debug "RetrySend $chatJid oid=$oid: TERMINAL, marking failed"
            $self MarkOutgoingFailed $chatJid $oid [TerminalReason $eopts] 0 $emsg
            return
        }

        jlog debug "RetrySend $chatJid oid=$oid: built stanza, writing to wire"
        # raw_xml is refreshed only as a debug record (readable form, not
        # the wire ciphertext).
        $messagestore setRawXml $chatJid $oid [::tacky::core::xml::write [dict get $built record]]
        $replies drop $oid
        # The versions it goes out in this time: a first send parked for keys
        # had none, and a device list may have changed since.
        # So may whom a room send leaves out (omemo_left_out).
        set leftOut [dict get $built leftOut]
        set profiles [dict get $built profiles]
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
        $self WriteOrFail $chatJid $oid [dict get $built stanza]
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
    #
    # -require_encryption 1: from now on it goes encrypted or not at all
    # (sealedonly.tcl), and its <Status> says so where it does not go.
    # -plaintext 1 takes that off a row, the two together are an error.
    method resend {args} {
        set args [$self RowArgs $args]
        array set opts {-plaintext 0 -require_encryption 0}
        array set opts $args
        set chatJid $opts(-chat)
        set ts      $opts(-timestamp)

        if {[string is true -strict $opts(-require_encryption)]} {
            if {$opts(-plaintext)} { error "resend: plaintext and require_encryption together" }
            set raw [$messagestore rowAt $chatJid $ts]
            if {$raw ne ""} { $sealedonly hold $chatJid $raw }
        }
        if {!$opts(-plaintext)} { $lobby retried $chatJid $ts }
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
            # Nothing written under OpenPGP, nor in a chat set to it, goes
            # without it: the user's way is to turn it off and write again.
            # (A carried chat's row goes by its carrier, sealed all the same.)
            if {$raw ne "" && ![$writers carried $chatJid] && ([dict get $raw encryption] eq "openpgp" || [$sealing openpgpChosen $chatJid])} {
                set why [if {[$sealing openpgpChosen $chatJid]} {
                    string cat "this chat is set to OpenPGP: nothing goes in it without encryption"
                } else {
                    string cat "a message written under OpenPGP is not sent without encryption"
                }]
                jlog warn "resend $chatJid oid=$oid: $why"
                $messagestore setFailText $chatJid [dict get $raw timestamp] $why
                $client emit message <Status> -jid $chatJid \
                    -timestamp [dict get $raw timestamp] \
                    -server_status [dict get $raw server_status] \
                    -fail_reason [dict getdef $raw fail_reason ""] \
                    -error $why
                return
            }
            # Nor anything into a MUX channel: its service refuses a body
            # without OMEMO (megolm-0 §5.2), and would have read it first
            # (FR13 A1).
            if {$raw ne "" && [$sealing mustEncrypt $chatJid]} {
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
            # Nor anything into a chat encrypted with Megolm, whether that
            # is on here or not: `retry` seals it again where it is.
            if {$raw ne "" && [set why [$writers closed $chatJid]] ne ""} {
                jlog warn "resend $chatJid oid=$oid: $why"
                $messagestore setFailText $chatJid [dict get $raw timestamp] $why
                $client emit message <Status> -jid $chatJid \
                    -timestamp [dict get $raw timestamp] \
                    -server_status [dict get $raw server_status] \
                    -fail_reason [dict getdef $raw fail_reason ""] \
                    -error $why
                return
            }
            # So too a single file and a forwarded one (since 1.5.0-rc2):
            # the body is the encrypted file's url with its key. (A carried
            # chat's row goes by its carrier, sealed all the same.)
            set album [expr {$raw ne "" && [dict getdef [dict get $raw attach] form ""] in {album files}}]
            if {$raw ne "" && ($album || ![$writers carried $chatJid]) && [RowCarriesAesgcm $raw]} {
                set why "an encrypted [expr {$album ? "album" : "file"}] is not sent without encryption"
                jlog warn "resend $chatJid oid=$oid: $why"
                # Kept as the row's `error` too, as the <Status> says it.
                $messagestore setFailText $chatJid [dict get $raw timestamp] $why
                $client emit message <Status> -jid $chatJid \
                    -timestamp [dict get $raw timestamp] \
                    -server_status [dict get $raw server_status] \
                    -fail_reason [dict getdef $raw fail_reason ""] \
                    -error $why
                return
            }
        }
        # An album whose announcement went and whose sources failed
        # (SourceFailed): the sources go again, not the announcement.
        if {!$opts(-plaintext)} {
            set raw [$messagestore rowByOwnId $chatJid $oid]
            if {$raw ne "" && [dict get $raw server_status] eq "failed"
                    && [dict get $raw fail_reason] in {encrypt not_encrypted resource-constraint policy-violation}
                    && [dict getdef [dict get $raw attach] state ""] eq "sent"
                    && [llength [dict getdef [dict get $raw attach] src_pending {}]]} {
                $self ResendSources $chatJid $raw
                return
            }
        }
        if {$opts(-plaintext)} {
            set enc ""
            if {$raw ne ""} { $sealedonly lift $chatJid $raw }
            $sealing stamp $chatJid $ts "" "" -down user
            set stamp [list -encryption ""]
        }

        # Fresh attempt: drop any in-flight marker (RetrySend re-adds it on
        # write; a still-parked OMEMO retry must stay eligible for
        # <SessionReady>), flip back to pending and clear the prior failure
        # so the GUI shows it in flight; MarkOutgoingFailed re-stamps
        # fail_reason if it fails again.
        $self ClearWired $oid
        dict unset ParkedPasses $oid
        dict unset RoomHolds $oid
        $messagestore retryPending $chatJid $ts
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status pending -fail_reason "" {*}$stamp

        $self RetrySend [dict create \
            chat_jid $chatJid body $body own_id $oid encryption $enc \
            reply_id $replyId reply_to $replyTo user 1 plaintext $opts(-plaintext)]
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
        # As resend has it: no error here, where nobody would hear it.
        if {[string is true -strict [dict getdef $args -require_encryption 0]]} {
            $sealedonly hold $chatJid [$messagestore rowAt $chatJid $ts]
        }
        if {[dict exists $row content] && [dict get $row content type] eq "media"
            && [dict get $row server_status] eq "failed"
            && [dict get $row content attachments] ne ""
            && [dict get [lindex [dict get $row content attachments] 0] url] eq ""} {
            $self retry_upload -chat $chatJid -id [dict get $row id]
            return
        }
        $self resend -chat $chatJid -id [dict get $row id]
    }

    # The message $oid, whose $stanza may not go as it was built, is made again
    # from its row: the row has its words and what it answers. The stanza's
    # own body is no source for them: beside a ciphertext it is the text for
    # readers without OMEMO, before a reply's words it has the quote. It is
    # taken only where there is no row.
    method MadeAgain {chatJid oid stanza encMode} {
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row eq ""} {
            set row [dict create chat_jid $chatJid own_id $oid encryption $encMode reply_id "" reply_to "" \
                body [xsearch $stanza body -get body]]
        }
        # Never lower than what was built.
        if {$encMode ne ""} { dict set row encryption $encMode }
        $self RetrySend $row
    }

    # Write an outgoing message's stanza. One over the server's stanza limit
    # (XEP-0478; the session refuses it with TOO_LARGE, nothing written)
    # would be refused again on every retry and every reconnect, so the row
    # fails with fail_reason too-large instead of staying pending.
    variable ClearTried {}
    method WriteOrFail {chatJid oid stanza} {
        $self NoteSendTry $oid
        if {[$self SealGate $chatJid $oid $stanza]} return
        # Built in the clear before its MUX channel was known as encrypted
        # (it waited for the join): made again.
        # Once: what comes back in the clear all the same fails with a word.
        if {[$sealing clearInto $chatJid $stanza $oid]} {
            dict unset PmWaiting $oid
            $self ClearWired $oid
            if {[dict exists $ClearTried $oid]} {
                dict unset ClearTried $oid
                jlog error "message: $chatJid oid=$oid: made again for an encrypted chat, and still not encrypted; not sent"
                $self MarkOutgoingFailed $chatJid $oid encrypt 0 "not sent: the chat is encrypted, and this could not be"
                return
            }
            dict set ClearTried $oid 1
            $self MadeAgain $chatJid $oid $stanza ""
            return
        }
        dict unset ClearTried $oid
        # To go encrypted or not at all, whatever path built it in the clear.
        if {[ClearContent $stanza] && [$sealedonly held $oid]} {
            dict unset PmWaiting $oid
            $sealedonly over $oid $chatJid
            return
        }
        # A room's private message, and since 1.3.0 a groupchat line, waits
        # until this client is in the room (PmHeld).
        if {[$self PmHeld $chatJid $oid $stanza]} return
        # Sealed for our own devices alone, for a room where others read
        # or whose members are not known: not written (AloneGate).
        if {[$self AloneGate $chatJid $oid $stanza]} return
        # Built while the room took it (an upload, a join): it waits its turn.
        if {[$roompace holds $chatJid] && [set row [$messagestore rowByOwnId $chatJid $oid]] ne ""} {
            $self ClearWired $oid
            $self Hold $chatJid $oid [dict get $row timestamp]
            return
        }
        # A silent row's every stanza carries the marker (SilentEl): the
        # first send's, a retry's, an upload's.
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row ne "" && [string is true -strict [dict getdef $row silent 0]]} {
            set stanza [WithSilent $stanza]
        }
        # A row sent under a XEP-0466 timer carries it (ephemeral.tcl): an
        # OMEMO 2 or an OpenPGP message inside its envelope alone (compose
        # wire), any other beside its body or ciphertext, where a reader of the clear or
        # of OMEMO 0.3 (alone or in a double envelope) finds it.
        if {$row ne "" && [dict getdef $row eph_ttl 0] > 0 && [StanzaProfiles $stanza] ne "v2"
                && ![llength [xsearch $stanza openpgp -ns urn:xmpp:openpgp:0]]} {
            set stanza [ephemeral::with $stanza [dict get $row eph_ttl]]
        }
        if {[IsRoomChatJid $chatJid]} { $self RoomCopyOut $chatJid $oid }
        try {
            $client write $stanza
        } trap {TACKY tacky::core 1 ARG TOO_LARGE} {emsg} {
            jlog warn "message to $chatJid not sent: too large for the server ($emsg)"
            $self MarkOutgoingFailed $chatJid $oid too-large 0 $emsg
        }
    }

    # A line in the clear for a chat of another network's that is encrypted
    # there, which this client cannot write or could not when the line was
    # made: failed, 1. The same while that network has yet to say what the
    # chat is (writers asks): the line is held, and goes or fails by the
    # answer (SealSaid).
    variable SealWaits {}
    method SealGate {chatJid oid stanza} {
        dict unset SealWaits $oid
        if {[llength [xsearch $stanza encrypted]] || [llength [xsearch $stanza openpgp]]} { return 0 }
        set why [$writers closed $chatJid]
        if {$why ne ""} {
            $self ClearWired $oid
            $self MarkOutgoingFailed $chatJid $oid matrix 0 $why
            return 1
        }
        if {![$writers asks $chatJid]} { return 0 }
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row eq ""} { return 1 }
        $self ClearWired $oid
        $messagestore setRawXml $chatJid $oid ""
        $self Hold $chatJid $oid [dict get $row timestamp]
        dict set SealWaits $oid $chatJid
        return 1
    }

    # Whether the pending row OID is of such a chat: failed then. One sealed
    # some other way goes on where Megolm is on; where it is not, nothing
    # leaves this chat and no wait of the row's would end.
    method Closed {chatJid oid encMode} {
        set row [$messagestore rowByOwnId $chatJid $oid]
        if {$row eq "" || [dict get $row server_status] ne "pending" || [$self IsWired $oid]
                || (([Encrypts $encMode] || [Encrypts [dict get $row encryption]]) && ![$writers Shut $chatJid])} {
            return 0
        }
        set why [$writers closed $chatJid]
        if {$why eq ""} { return 0 }
        jlog inform "message: $chatJid oid=$oid: not sent in the clear: $why"
        $self MarkOutgoingFailed $chatJid $oid matrix 0 $why
        return 1
    }

    # The network of the bare JID $bare said whether the chat is encrypted:
    # what waited goes, or fails where it is. $why: it could not be heard,
    # and what waited fails with these words.
    method SealSaid {bare {why ""}} {
        set chats [list $bare $bare?join]
        dict for {oid chat} $SealWaits {
            if {$chat ni $chats && ![catch {jid norm [jid bare [regsub {\?join$} $chat {}]]} b] && $b eq $bare} {
                lappend chats $chat
            }
        }
        foreach chat $chats {
            if {$why ne ""} {
                $lobby over $chat $why
                $changes fails $chat $why
                foreach oid [dict keys $SealWaits] {
                    if {![dict exists $SealWaits $oid] || [dict get $SealWaits $oid] ne $chat} continue
                    dict unset SealWaits $oid
                    $self MarkOutgoingFailed $chat $oid matrix 0 $why
                }
            } else {
                foreach oid [dict keys $SealWaits] {
                    if {[dict get $SealWaits $oid] eq $chat} { dict unset SealWaits $oid }
                }
                $lobby wake $chat
            }
            $changes pump $chat
            $self FlushHeld $chat
        }
    }

    # The last gate before a room's line is written (since 1.5.0-rc1): one
    # whose OMEMO carries keys for our own devices alone goes only into a
    # room known to have no other member. Built while the room's members
    # were not known, or taken as nobody (a list refused before the room
    # had us), nobody else could ever read it. It is made again by what
    # the room's list says now, which waits while the list is not in; made
    # so twice, it fails with a word rather than go. 1 when it was kept
    # off the wire.
    variable AloneTried {}
    method AloneGate {chatJid oid stanza} {
        if {![IsRoomChatJid $chatJid]} { return 0 }
        if {[catch {$client omemo SealedForUsAlone $stanza} alone] || !$alone
                || ([catch {$client omemo RoomOthers $chatJid} who] ? 0 : $who eq "alone")} {
            dict unset AloneTried $oid
            return 0
        }
        dict unset PmWaiting $oid
        $self ClearWired $oid
        if {[dict exists $AloneTried $oid]} {
            dict unset AloneTried $oid
            jlog warn "message: $chatJid oid=$oid: sealed for this account's devices alone again; not sent"
            $self MarkOutgoingFailed $chatJid $oid encrypt 0 \
                "not sent: it could be encrypted for this account's own devices alone, and the room has other members"
            return 1
        }
        dict set AloneTried $oid 1
        jlog inform "message: $chatJid oid=$oid: sealed for this account's devices alone while the room's\
            members were not known; made again"
        $self MadeAgain $chatJid $oid $stanza omemo
        return 1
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
        # Behind a line that waits for the room already.
        if {$line && [$self RoomQueue [RoomOfChat $chatJid] $oid]} {
            $self AwaitRoom $chatJid $oid
            catch {$client muc HeldForJoin [RoomOfChat $chatJid]}
            return 1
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
            hold {
                dict unset PmWaiting $oid
                $self AwaitRoom $chatJid $oid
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
        if {[IsRoomChatJid $chatJid] && [$self RoomQueue [RoomOfChat $chatJid] $oid]} {
            $self AwaitRoom $chatJid $oid
            return
        }
        $self MarkWired $oid
        dict set PmPass $oid 1
        try {
            $self WriteOrFail $chatJid $oid $stanza
        } finally {
            dict unset PmPass $oid
        }
        $changes pumpAll -jid $chatJid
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
        set room [RoomOfChat $chatJid]
        $self NoteSendTry $oid
        if {[$sealing clearInto $chatJid $node $oid]} {
            # A room that has not said its mode yet: the row waits for it
            # (RetrySend), the old session's copy never written. One
            # where OMEMO is on by the room's own rule now: made again
            # under it.
            if {[$lobby pending $chatJid] || ![$sealing mustEncrypt $chatJid]} {
                $self ClearWired $oid
                $self MadeAgain $chatJid $oid $node ""
                return 1
            }
            $self MarkOutgoingFailed $chatJid $oid encrypt 0 "the channel is encrypted now"
            return 1
        }
        # A line the room may have taken, its echo lost with the session: the
        # room's catch-up says so before it goes again (FlushRoomRetry).
        if {[IsRoomChatJid $chatJid] && ![catch {$client muc MeantOrIn $room} in] && $in} {
            $self AwaitRoom $chatJid $oid
            return 1
        }
        if {[$self PmHeld $chatJid $oid $node 1]} { return 1 }
        $self MarkWired $oid
        if {[IsRoomChatJid $chatJid]} { $self RoomCopyOut $chatJid $oid }
        $client write $node
        return 1
    }

    # The old session's private message muc held for a room that will not
    # have us (muc FailHeldPms: the rejoin refused): its pending row fails
    # not-in-room with the room's words, as one typed then would (PmOut).
    # One a send of this session waits for (PmWaiting) is the gate's to
    # answer. 1 when the message has a row here.
    method PmDropped {node text} {
        set oid [xsearch $node -get @id]
        if {$oid eq ""} { return 0 }
        if {[dict exists $PmWaiting $oid]} { return 1 }
        set chats [$messagestore pendingChatsOf $oid]
        if {[llength $chats] != 1} { return 0 }
        set chatJid [lindex $chats 0]
        if {[string first / $chatJid] < 0 && ![IsRoomChatJid $chatJid]} { return 0 }
        $self NotInRoom $chatJid $oid $text
        return 1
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
        # A press of ours to an occupant (select_action): no row to fail, told.
        if {[$self ActionPmBounced $roomJid $fromNick $stanza]} { return 1 }
        # A correction or a retraction of one: undone, whoever the error is
        # from, the room or the occupant.
        set chat [$changes sentChat $id]
        if {$chat ne "" && [IsMucChatJid $chat] && ![IsRoomChatJid $chat]
                && [jid norm [jid bare $chat]] eq $roomJid
                && ($fromNick eq "" || [jid resource $chat] eq $fromNick)} {
            set serr [stanza_error $stanza]
            set condition [dict get $serr condition]
            if {$condition eq "unknown"} { set condition delivery }
            if {[$changes refused $chat $id $condition [dict get $serr text]]} { return 1 }
        }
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
        if {[$self PmAgain $roomJid $chat $id $condition [dict get $serr text]]} { return 1 }
        jlog debug "$roomJid: our private message $id refused ([dict get $serr condition])"
        dict unset PmWaiting $id
        $self MarkOutgoingFailed $chat $id $condition 1 [dict get $serr text]
        return 1
    }

    # A private message refused because we are not in the room, one we mean to
    # be in: it waits for that, as the room's lines do. 1 when it does.
    method PmAgain {roomJid chat oid condition text} {
        if {$condition ni {not-in-room remote-server-not-found remote-server-timeout}
                || [$client muc InRoomNow $roomJid]
                || [catch {$client muc MeantOrIn $roomJid} meant] || !$meant} { return 0 }
        set row [$messagestore rowByOwnId $chat $oid]
        if {$row eq "" || [dict get $row server_status] ni {pending ""}} { return 0 }
        if {[dict getdef $WiredNow $oid 0]} { dict set RefusedUnacked $oid 1 }
        dict unset PmWaiting $oid
        $self RowWaits $chat $row
        $self AwaitRoom $chat $oid $text
        $client bookmarks JoinSoon $roomJid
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
        $self NotInRoom $chatJid $oid $text
    }

    # A join refused under a message that waited for it: a room we mean to be
    # in is asked again (bookmarks), and the message waits on until it has us
    # or <JoinOver> says it will not; for any other this is the last word.
    method NotInRoom {chatJid oid text} {
        if {![catch {$client muc Meant [RoomOfChat $chatJid]} meant] && $meant} {
            $self AwaitRoom $chatJid $oid $text
            return
        }
        $self MarkOutgoingFailed $chatJid $oid not-in-room 0 $text
    }

    # Flip a pending row to failed with a fail_reason category and notify
    # the GUI. `reason` is a category ('encrypt' = OMEMO couldn't produce
    # ciphertext, 'delivery' = the archive says it never landed, 'too-large'
    # = over the stanza size the server takes, WriteOrFail); persisted
    # on the row and carried in the <Status> so the GUI picks the right
    # affordance (e.g. resend-as-plaintext); `encrypt` of a row to go encrypted
    # or not at all, in a chat that is in the clear, is `not_encrypted`
    # (sealedonly.tcl). With `acked` a row our server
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
        if {$reason eq "encrypt"} { set reason [$sealedonly reason $oid $chatJid] }
        set ts [$messagestore markFailed $chatJid $oid $reason $acked $text]
        if {$ts eq ""} return
        $self ClearWired $oid
        set extra [expr {$text ne "" ? [list -error $text] : {}}]
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status failed -fail_reason $reason {*}$extra
        # A held one failed: what waited behind it goes now.
        if {[dict exists $Held $oid] || [llength [$changes waiting $chatJid]]} {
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
    # `-thread` names the scope of that newest message: a host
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
        set private [$writers private $opts(-chat)]
        if {$private ne "" && [$client ask of privately Displayed $private]} {
            return [$client $private Displayed $opts(-chat) $opts(-timestamp)]
        }
        if {$private ne ""} { return [$self SecretRead $opts(-chat) $opts(-timestamp)] }
        set row [$messagestore rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq "" || [dict get $row kind] ne "message"} return
        # A carrier's own word of the read, for what it brought.
        if {![catch {$writers carrier $opts(-chat)} carrier] && $carrier ne ""} {
            if {[catch {$client $carrier Displayed $opts(-chat) $opts(-timestamp)} err]} {
                jlog warn "mark_displayed: $carrier: $err"
            }
        }
        if {[IsRoomChatJid $opts(-chat)]} {
            $self RoomDisplayed $opts(-chat) $opts(-timestamp)
            $mds publishAt $opts(-chat) $opts(-timestamp)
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
                if {$at > [$markers MarkedUpTo $opts(-chat)]} {
                    set row [$messagestore rowAt $opts(-chat) $at]
                }
                break
            }
        }
        # XEP-0333 §4: a 1:1 marker names the message by its 'id' attribute
        # as it came, which is the origin-id only when the sender made them
        # one (RowStanzaId). A corrected row's raw_xml is the correction,
        # whose id only a client that saw it knows as the message's
        # (message_alias): it is named by the id it came with instead (its
        # wire_id, else its origin-id, which is the @id wherever the two
        # were one), as its sender knows it on every device and version.
        set markId ""
        if {[dict get $row edited_ts] != 0} {
            set markId [$messagestore wireIdAt $opts(-chat) [dict get $row timestamp]]
            if {$markId eq ""} { set markId [dict get $row origin_id] }
        }
        if {$markId eq ""} { set markId [RowStanzaId $row] }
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
        $mds publishAt $opts(-chat) $opts(-timestamp)
    }

    # How many messages a marker looks back over for one that asked for it.
    typevariable RoomMarkLookback 50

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
        $replies tidy
        $gwhistory forget $chatJid
        $roomwalks cleared $chatJid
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
        set leaving {}
        set known {}
        foreach id $ids {
            set ts [$messagestore stampOf $chatJid $id]
            set row [expr {$ts eq "" ? "" : [$self MessageRowAt $chatJid $ts]}]
            if {$row eq ""} continue
            lappend known $id
            $changes cancel $chatJid $row
            if {[dict get $row own_id] ne ""
                    && [dict get $row server_status] in {uploading pending}} {
                lappend leaving [list $ts [dict get $row own_id]]
            }
        }
        if {![llength $known]} { return 0 }
        set out [$messagestore deleteRows $chatJid $known]
        $replies tidy
        $self UncacheUrls [dict get $out urls]
        set gone [dict get $out ids]
        # A send of ours still on its way stops here: its upload or direct
        # transfer (the file module's transfer under the row's stamp) is
        # cancelled, and it holds no later send of the chat any more (Held).
        # What finishes anyway finds no row and sends nothing (OnUploaded,
        # directs Announce, RetrySend), so a message deleted before it left
        # never leaves.
        foreach s $leaving {
            lassign $s ts oid
            dict unset Held $oid
            catch {$client file cancel -id $ts}
        }
        if {[llength $leaving]} { $self FlushHeld $chatJid }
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
        set scope [ThreadScope $args]
        if {[llength $scope]} {
            $self ThreadRead $opts(-chat) [lindex $scope 0] $opts(-timestamp)
            $self ReadAgain $opts(-chat) $opts(-timestamp)
            return
        }
        set before [dict get [$messagestore ownRead $opts(-chat)] read_ts]
        if {[$self AdvanceOwnRead $opts(-chat) $opts(-timestamp)]
                && ![dict exists $LocalReadFrom $opts(-chat)]} {
            dict set LocalReadFrom $opts(-chat) $before
        }
        $self ReadAgain $opts(-chat) $opts(-timestamp)
        $client bus publish message:<ReadHere> -jid $opts(-chat)
    }

    # A row a correction made unread again is read by being named in
    # mark_own_read, in a thread's view too: its mark goes (the read point
    # is where it was), its row told again and the chat's counts with it.
    method ReadAgain {chatJid ts} {
        if {![$messagestore clearUnreadAgain $chatJid $ts]} return
        $self EmitMessagePatch $chatJid $ts
        $client emit message <OwnRead> -jid $chatJid \
            -timestamp [dict get [$messagestore ownRead $chatJid] read_ts]
    }

    # mark_own_read -chat $chatJid -id $id -thread T | -general 1 (since
    # 1.4.0): one thread of the chat read up to $ts (General: the messages in
    # no thread), its own read point moved here alone (messagestore
    # markThreadRead), which the unread counts leave out. The chat's read
    # point then goes as far as nothing unread is left behind it in any
    # thread (threadSafeRead): as mark_own_read moves it, synced to our
    # other devices, and the messages of others it passes marked read as
    # mark_displayed marks them, so a gateway reads that much on its
    # network too. A thread read past older unread of another thread moves
    # the chat's read point nowhere: no marker would leave the other unread.
    method ThreadRead {chatJid scope ts} {
        set thread [if {$scope eq $GENERAL} {string cat ""} else {string cat $scope}]
        set moved [$messagestore markThreadRead $chatJid $thread $ts]
        set safe [$messagestore threadSafeRead $chatJid]
        if {$safe ne ""} {
            set before [dict get [$messagestore ownRead $chatJid] read_ts]
            if {[$self AdvanceOwnRead $chatJid $safe]} {
                if {![dict exists $LocalReadFrom $chatJid]} { dict set LocalReadFrom $chatJid $before }
                set id [$messagestore idAt $chatJid $safe]
                if {$id ne "" && [$writers private $chatJid] eq ""} {
                    catch {$self mark_displayed -chat $chatJid -id $id}
                }
            }
        } elseif {$moved} {
            # The counts moved without the read point: the chat list's row
            # again (chatlist OnOwnRead), on the bus alone.
            $client bus publish message:<OwnRead> -jid $chatJid \
                -timestamp [dict get [$messagestore ownRead $chatJid] read_ts]
        }
        $client bus publish message:<ReadHere> -jid $chatJid
        if {$moved} { $self ThreadsTouched $chatJid }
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
        # The oldest row a correction made unread again, below the
        # watermark: where a view opens before the first unread past it.
        lassign [$messagestore firstUnreadAgain $opts(-chat)] againId againTs
        if {$againId ne ""} {
            dict set out unread_again_id $againId
            dict set out unread_again_ts $againTs
        }
        return $out
    }

    # react -chat $chatJid -id $id -emoji $emoji
    # Toggle one emoji in our XEP-0444 reaction set for a message. The set
    # is recomputed and sent whole (the protocol sends the complete set, not
    # a delta); toggling off the last emoji sends an empty <reactions/>.
    tackymethod react {args} {
        set args [$self RowArgs $args]
        array set opts $args
        $writers refuse $opts(-chat) "a reaction"
        $self RefuseRoomAddress react $opts(-chat)
        if {![reaction_is_one_emoji $opts(-emoji)]} {
            error "react: \"$opts(-emoji)\" is not one emoji"
        }
        set sealedOnly [string is true -strict [dict getdef $args -require_encryption 0]]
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
        $changes react $opts(-chat) $targetTs $current $sealedOnly
    }

    # Where the buttons $quick (QuickFromArgs) of a send or an edit to
    # $chatJid go: answers them to write, or "" for none. A room's chat is
    # refused (no reader of ours keeps a room's buttons, and select_action
    # presses none there), and so is a secret chat, whose OTR or MTProto
    # message carries the text alone; an encrypted Matrix chat, or a
    # carried one ("Carriers"), gets the
    # buttons' fallback lines in the body $optsVar(-body), neither having
    # buttons of XMPP's, and answers "".
    method QuickRoute {who chatJid quick optsVar} {
        if {$quick eq ""} { return "" }
        if {[IsRoomChatJid $chatJid]} {
            error "$who: no quick responses in a room"
        }
        switch -- [$writers private $chatJid] {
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
        if {[$writers routed $chatJid] || [$writers carried $chatJid]} {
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
        set row [$messagestore rowAt $chatJid $opts(-timestamp)]
        if {$row eq "" || [dict get $row kind] ne "message" || [dict get $row retracted]
                || [dict get $row own_id] ne ""} {
            error "select_action: no such message"
        }
        if {[dict getdef $row encryption ""] ne ""} {
            error "select_action: the message came encrypted; its action would go in the clear"
        }
        if {[$sealing openpgpChosen $chatJid]} {
            error "select_action: this chat is set to OpenPGP; the action would go in the clear"
        }
        set quick [dict get $row quick]
        if {[catch {dict size $quick}]} { set quick {} }
        set found 0
        foreach a [dict getdef $quick actions {}] {
            if {[dict getdef $a id ""] eq $opts(-id)} { set found 1; break }
        }
        if {!$found} { error "select_action: the message offers no action \"$opts(-id)\"" }
        # A room's message (since 1.4.0): the press goes to its sender, the
        # occupant, as a private message (XEP-0045 7.5, with the muc#user
        # <x/>), never to the room, where every member and the archive
        # would read it; under the nick the row came with. The room says
        # when nobody holds it now (a bounce: <ActionRefused>).
        set to $chatJid
        set room 0
        if {[IsRoomChatJid $chatJid]} {
            # A room's row keeps the nick in from_jid (room/nick).
            set nick [dict get $row from_resource]
            if {$nick eq "" && [catch {jid resource [dict get $row from_jid]} nick]} {
                set nick ""
            }
            if {$nick eq ""} { error "select_action: the message names no occupant" }
            set roomJid [regsub {\?join$} $chatJid {}]
            # The press goes to the occupant who sent the row, never to
            # whoever holds its nick now (the bot gone, a member renamed
            # to its name): by the row's occupant id where it has one,
            # else only while the nick's holder has been there since the
            # row came (PressHolder).
            set occ [dict getdef $row occupant_id ""]
            if {![$self PressHolder $roomJid $nick $occ [dict get $row timestamp]]} {
                error "select_action: the sender is no longer in the room"
            }
            set to $roomJid/$nick
            set room 1
        } else {
            set occ ""
        }
        set wid [new_wire_id]
        dict set ActionPresses $wid [dict create chat $chatJid to $to occ $occ message_id [dict get $row id] \
            id $opts(-id) at [tacky::clock microseconds]]
        if {[dict size $ActionPresses] > $ActionPressesMax} { DropOldestKey ActionPresses }
        $client write [j message -to $to -type chat -id $wid {
            j action-selected -ns urn:xmpp:tmp:quick-response -id $opts(-id)
            if {$room} { j x -ns http://jabber.org/protocol/muc#user }
        }]
        return
    }

    # Whether the occupant now under $nick in $roomJid is the one who sent
    # a row at $ts: with the row's occupant id $occ (XEP-0421), the
    # present holder's must be it; a room that gave the row none can tell
    # only by presence, so the holder must have been there since before
    # the row (muc HereSince, as XEP-0308 corrections by nick go: a nick
    # left and taken again is somebody else). Nobody under the nick: 0.
    method PressHolder {roomJid nick occ ts} {
        if {[catch {$client muc occupant -jid $roomJid -nick $nick} holder] || $holder eq ""} {
            return 0
        }
        if {$occ ne ""} {
            return [expr {[dict getdef $holder occupant_id ""] eq $occ}]
        }
        if {[catch {$client muc HereSince -jid $roomJid -nick $nick} since]
                || ![string is entier -strict $since]} { return 0 }
        expr {$since <= $ts}
    }

    # The press of ours a private message of a room refused (PmBounced:
    # an error from the room, or from $nick in it, naming the press's id):
    # told as message <ActionRefused>; 1 when it named one, else 0.
    method ActionPmBounced {roomJid nick stanza} {
        set id [xsearch $stanza -get @id]
        if {$id eq "" || ![dict exists $ActionPresses $id]} { return 0 }
        set p [dict get $ActionPresses $id]
        if {![IsRoomChatJid [dict get $p chat]]} { return 0 }
        set to [dict get $p to]
        if {[jid norm [jid bare $to]] ne $roomJid} { return 0 }
        if {$nick ne "" && [jid resource $to] ne $nick} { return 0 }
        set serr [stanza_error $stanza]
        set condition [dict get $serr condition]
        if {$condition eq "unknown"} { set condition delivery }
        dict unset ActionPresses $id
        $client emit message <ActionRefused> -chat [dict get $p chat] \
            -message_id [dict get $p message_id] -id [dict get $p id] \
            -condition $condition -text [dict get $serr text]
        return 1
    }

    # A bounce of a press of ours (select_action) from the chat it went to:
    # told as message <ActionRefused> with the sender's condition and words
    # (a gateway that could not do what the action asks); 1 when $id named
    # one, else 0.
    method ActionBounced {chatJid id condition text} {
        if {![dict exists $ActionPresses $id]} { return 0 }
        set p [dict get $ActionPresses $id]
        if {[string tolower [dict get $p chat]] ne [string tolower $chatJid]} { return 0 }
        dict unset ActionPresses $id
        $client emit message <ActionRefused> -chat [dict get $p chat] \
            -message_id [dict get $p message_id] -id [dict get $p id] \
            -condition $condition -text $text
        return 1
    }

    # clear_reactions -chat $chatJid -id $id — drop all our reactions.
    tackymethod clear_reactions {args} {
        set args [$self RowArgs $args]
        array set opts $args
        $writers refuse $opts(-chat) "a reaction"
        $changes react $opts(-chat) $opts(-timestamp) {}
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
        # XEP-0382: -spoiler given makes the corrected message a spoiler or
        # not (with -spoiler_hint); not given, it stays as it is, sent
        # again with the correction, which is the whole message again.
        set spoilerAsked [dict exists $args -spoiler]
        array set opts $args
        lassign [SpoilerArgs opts] spoilerFlag spoilerHint
        set args [array get opts]
        set sealedOnly [string is true -strict [dict getdef $args -require_encryption 0]]
        dict unset args -require_encryption
        set chatJid $opts(-chat)
        set private [$writers private $chatJid]
        if {$private ne "" && [$client ask of privately RefusesEdit $private]} { $client $private RefuseWrite edit }
        if {[dict size $qArgs]} {
            set asked [QuickFromArgs edit [dict getdef $qArgs -responses {}] \
                [dict getdef $qArgs -actions {}]]
            if {$private ne "" || [$writers routed $chatJid] || [$writers carried $chatJid]} {
                $self QuickRoute edit $chatJid $asked opts
                dict set args -body $opts(-body)
            }
        }
        if {$private ne ""} { return [$client $private Edit {*}$args] }
        set writer [$writers of $chatJid]
        if {$writer ne ""} { return [$client $writer Edit {*}$args -require_encryption $sealedOnly] }
        set carrier [$writers carrier $chatJid]
        if {$carrier ne ""} { return [$client $carrier Edit {*}$args] }
        $self RefuseRoomAddress edit $chatJid
        if {$sealedOnly} { $sealedonly need edit $chatJid }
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
        set encMode [$changes encMode $chatJid $msgType $targetId]
        # One of a message that is to go encrypted or not at all, and is not
        # the server's yet, is held to that too.
        if {[dict get $row server_status] ne "" && [$sealedonly held [dict get $row own_id]]} { set sealedOnly 1 }
        # So is one in place of an earlier one that was to go so.
        if {[$changes sealedOnly $chatJid [dict get $row own_id]]} { set sealedOnly 1 }
        if {$sealedOnly && ![Encrypts $encMode]} { $sealedonly refuse edit $chatJid }
        # A correction is the whole message again (XEP-0308): its thread,
        # the reply it is and its mentions (below) go with it.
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
        if {!$spoilerAsked} {
            set spoilerFlag [expr {[string is true -strict [dict getdef $rawRow spoiler 0]]
                && [dict getdef $rawRow spoiler 0] ? 1 : 0}]
            set spoilerHint [if {$spoilerFlag} {dict getdef $rawRow spoiler_hint ""}]
        }
        if {$spoilerFlag} { dict set cMore spoiler $spoilerHint }
        # The buttons, as a send writes them (QuickWire); the row's set
        # follows the correction. One changing the buttons alone keeps no
        # revision and leaves the row unedited, as a reader of it does
        # (QuickOnlyEdit).
        lassign [QuickWire $newBody $quick] wireBody qNodes
        lappend cExtra {*}$qNodes
        set quickOnly [expr {$quick ne $heldQuick && $contentOpt eq ""
            && $newBody eq [dict getdef $rawRow body ""]}]
        # Its mentions too, those whose words the new text still has
        # (KeptMentions), as a send marks them: a reader takes one the
        # correction does not carry for taken back. The row's follow.
        set heldMentions [dict getdef $rawRow mentions ""]
        if {[llength $heldMentions]} {
            set mentions [KeptMentions [dict get $rawRow body] $newBody $heldMentions]
            lappend cExtra {*}[MentionNodes $mentions 0]
            dict set contentOpt columns mentions $mentions
        }
        if {$quick ne "" || $heldQuick ne ""} {
            dict set contentOpt columns quick $quick
        }
        set op [dict create chat $chatJid kind edit target $targetId \
            at [tacky::clock microseconds] since "" own [dict get $row own_id] edit_ts 0 before {} \
            enc [if {![$lobby pending $chatJid] || ![dict exists [$lobby marks] $chatJid]} {string cat $encMode}] \
            quick $quickOnly args [list $wireBody $replyId $replyTo $cExtra $thread $threadParent $cMore]]
        if {$sealedOnly} { dict set op sealed_only 1 }
        # One that never left goes as it reads now, and needs no correction.
        set neverLeft [expr {[dict get $row server_status] eq "pending" && ![$self IsWired [dict get $row own_id]]
            && ([IsRoomChatJid $chatJid] ? [$self NeverIn $chatJid [dict get $row own_id]]
                : $contentOpt eq "" && [$self NeverBuilt $rawRow])}]
        # One that cannot go now waits ("Changes that wait"): with no keys
        # yet, behind a line that has not left, for a room to have us.
        set waits [expr {!$neverLeft && [$changes queues $chatJid]}]
        set keysOf ""
        set stamp [dict create encryption [dict get $rawRow encryption] sender_fp "" \
            omemo_profiles [dict get $rawRow omemo_profiles]]
        set readable [dict get $rawRow raw_xml]
        if {!$neverLeft && !$waits} {
            try {
                set built [$changes buildEdit $oid $op $encMode]
                set stanza [dict get $built stanza]
                $client write $stanza
                dict set stamp encryption $encMode
                dict set stamp omemo_profiles [dict get $built profiles]
                set readable [::tacky::core::xml::write [dict get $built record]]
            } trap TACKY_OMEMO_NOT_READY {emsg} {
                jlog debug "edit $chatJid: OMEMO not ready ($emsg), the correction waits"
                set waits 1
                set keysOf $encMode
            } trap TACKY_OMEMO_TERMINAL {emsg} {
                jlog debug "edit $chatJid: OMEMO terminal ($emsg), aborting edit"
                return -code error -errorcode {TACKY_MESSAGE EDIT ENCRYPTION} \
                    "The correction could not be encrypted: $emsg"
            }
        }
        # The new words are the line's own from here on, and it may go again with
        # them whatever became of the correction: not out yet, failed, refused
        # or lost later. So it is held to it too, before it has them.
        if {$sealedOnly} { $sealedonly hold $chatJid $rawRow }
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
                [dict merge $stamp [dict create \
                    columns [dict getdef $contentOpt columns {}] \
                    spoiler [list $spoilerFlag $spoilerHint] \
                    norevision [expr {[info exists opts(-content)] && $opts(-content) ne ""}]]] local]
        }
        # The correction's id names the message it corrected from now on.
        $messagestore addAlias $chatJid $oid $targetId
        if {$targetTs eq ""} return
        # An earlier correction of the message that has not left yet does not
        # go: this one says it all, and a refusal of it goes back past both.
        # One that has is not sent again.
        $changes supersede $chatJid [dict get $row own_id] before
        set op [dict replace $op edit_ts $editTs before $before]
        if {$neverLeft} {
            # It goes with its line, whose preview goes with its link.
            set own [dict get $row own_id]
            set lms [dict getdef $rawRow link_metadata ""]
            set keep [linkmeta::still_in $lms $newBody]
            if {[llength $keep] != [llength $lms]} { $messagestore setLinkMetadata $chatJid $targetTs $keep }
            set link [$sending linkOf $own]
            if {$link ne "" && ![llength [linkmeta::still_in [list [dict create url $link]] $newBody]]} {
                $sending linkGone $own
                set waits 1
            }
        } elseif {$waits} {
            $changes keep $oid $op $keysOf
        } else {
            $changes sent $oid $op $stanza
        }
        $self EmitMessagePatch $chatJid $targetTs
        if {$waits} { $self FlushHeld $chatJid }
        return
    }

    # Whether our pending row was never made a stanza of: it waits for keys,
    # a preview, or behind another line.
    method NeverBuilt {row} {
        expr {[$self OxParked $row] || [NeverLeft $row]
            || ([dict exists $Held [dict get $row own_id]] && [dict get $row raw_xml] eq "")}
    }

    # retract -chat $chatJid -id $id
    # XEP-0424 self-retraction of our own message, in a 1:1, a PM or a room
    # (a room's retraction of someone else's message is moderation - see
    # `moderate`). Sends a <retract> with a 0428 fallback body + 0334 store
    # hint, then tombstones locally.
    tackymethod retract {args} {
        set args [$self RowArgs $args]
        array set opts $args
        set chatJid $opts(-chat)
        set private [$writers private $chatJid]
        if {$private ne ""} { return [$client $private Retract {*}$args] }
        # A Matrix chat's message is redacted through its gateway, and the
        # row here retracted with its history kept (matrix.tcl).
        set holder [$client ask of holds $chatJid]
        if {$holder ne ""} { return [$client $holder Retract {*}$args] }
        set carrier [$writers carrier $chatJid]
        if {$carrier ne ""} { return [$client $carrier Retract {*}$args] }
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
        # Under OpenPGP it is sealed or nothing: one that nobody could read
        # is an error, and the message stays (a failed one never went).
        if {[$changes encMode $chatJid [lindex [$self DeriveAddressing $chatJid] 0] $targetId] eq "openpgp"
                && [dict get $row server_status] ne "failed"} {
            set why [{*}[$sealing sealer $chatJid] envelope_check $chatJid]
            if {$why ne "" && [lindex $why 0 0] ne "TACKY_OMEMO_NOT_READY"} {
                return -code error -errorcode {TACKY_MESSAGE RETRACT ENCRYPTION} \
                    "The retraction could not be encrypted: [lindex $why 1]"
            }
        }
        $changes cancel $chatJid $row
        # {id, its row's stamp ("" none), quiet} of each retraction to send.
        set targets {}
        # One that never left has nothing to take back, and never leaves.
        set mine [$self MessageRowAt $chatJid $opts(-timestamp)]
        if {[IsRoomChatJid $chatJid] && $mine ne "" && [dict get $mine own_id] ne ""
                && [dict get $mine server_status] eq "pending" && ![$self IsWired [dict get $mine own_id]]
                && ![dict exists [$lobby marks] $chatJid]
                && [$self NeverIn $chatJid [dict get $mine own_id]]} {
            $self ConfirmOwnIds [list [dict get $mine own_id]]
        } elseif {![IsRoomChatJid $chatJid] && [dict get $mine server_status] eq "pending"
                && ![$self IsWired [dict get $mine own_id]] && [$self NeverBuilt $mine]} {
            dict unset Held [dict get $mine own_id]
            $self ConfirmOwnIds [list [dict get $mine own_id]]
        } else {
            # One that failed is taken away here whatever becomes of this.
            lappend targets [list $targetId $opts(-timestamp) [expr {[dict get $row server_status] eq "failed"}]]
        }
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
                lappend targets [list $capId [dict get $cap timestamp] 1]
            }
            foreach src [dict getdef [dict get $row attach] src_ids {}] {
                lappend targets [list $src "" 1]
            }
        }
        # The rows first: a retraction that can never go puts its own back.
        set targets [lmap t $targets {
            lassign $t id ts quiet
            list $id [$self RetractedRow $chatJid $ts [expr {$quiet && $ts eq $opts(-timestamp)}]] $quiet
        }]
        set targetTs [$self Retract $chatJid $opts(-timestamp)]
        if {$targetTs ne ""} { $self EmitRetracted $chatJid $targetTs }
        foreach t $targets { $changes retract $chatJid {*}$t }
        $self FlushHeld $chatJid
    }

    # {own BEFORE} of the row at $ts, about to be retracted: its own id, and
    # what it says for RevertRetraction. {} with no row, or with $never (it
    # never went: a tombstone whatever comes).
    method RetractedRow {chatJid ts never} {
        if {$ts eq "" || $never || [set row [$self MessageRowAt $chatJid $ts]] eq ""} { return {} }
        list [dict get $row own_id] [$messagestore retractStateAt $chatJid $ts]
    }

    # The account setting retract_hint (WriteRetraction): 1 unless "0".
    method RetractHint {} {
        if {[catch {$client setting get -key retract_hint} v]} { return 1 }
        return [expr {$v ne "0"}]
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

    # `preserve_history` turned off (installation.tcl SettingChanged), or found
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
            store-failed            { return "The messages could not be saved on this device" }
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
    # SetReactions) and moderation fails. A reply (replies target) falls
    # back to the origin-id for a room's message that has no stanza-id once
    # it is filed, or in a room that vouches for none. Shared by reactions,
    # replies, and moderation; corrections/retractions use CorrectionAnchorId.
    method ReferenceId {chatJid targetTs} {
        set row [$self MessageRowAt $chatJid $targetTs]
        if {$row eq ""} { return "" }
        # One a carrier filed in a room's chat (messagestore RefTargetTs).
        set room [expr {[IsRoomChatJid $chatJid]
            && ([dict get $row server_id] ne "" || [dict get $row encryption] ne "openpgp")}]
        return [reply::pick_id $room \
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
            set myOcc [$senders myOccupant $roomJid]
            if {$myOcc ne ""} { return $myOcc }
            # Out of the room: as it last knew us (the store holds a set of
            # ours to one, whatever id of ours it went under).
            if {![$client muc InRoomNow $roomJid]} {
                lassign [$client muc LastIdentity $roomJid] nick occ
                if {$occ ne ""} { return $occ }
                if {[$senders myNick $roomJid] eq ""} { return $nick }
            }
            return [$senders myNick $roomJid]
        }
        return [jid bare [$client cget -jid]]
    }

    # Display label for our own reaction row: our nick in a MUC, bare jid in
    # 1:1. Separate from the sender key, which is the opaque occupant-id.
    method OwnReactionLabel {chatJid} {
        if {[IsMucChatJid $chatJid]} {
            regsub {\?join$} $chatJid {} roomJid
            return [$senders myNick [jid bare $roomJid]]
        }
        return [jid bare [$client cget -jid]]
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

    # A chat's page asked with no chat: refused, {TACKY MESSAGE ARGS}.
    proc NeedChat {verb chatJid} {
        if {$chatJid eq ""} {
            return -code error -errorcode {TACKY MESSAGE ARGS} "message $verb: -chat is required"
        }
    }

    # The scope a page is read by, from a caller's option dict: no -thread
    # means every row, which is what a host that knows nothing of threads
    # asked for and what it drew before.
    proc ThreadScope {opts} {
        if {[string is true -strict [dict getdef $opts -general 0]]} { return [list $GENERAL] }
        if {[dict exists $opts -thread]} {list [dict get $opts -thread]}
    }

    # The scope of a chat's messages in no thread alone, rooted threads'
    # or not (since 1.4.0, `-general 1`): messagestore ScopeSql's, an id no
    # <thread/> can carry (XML has no U+0001).
    typevariable GENERAL "\x01general"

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

    # Walk a single-chat MAM batch through Classify, firing patch events for each
    # envelope-confirmed send. Returns {parsed toStore}: `parsed` is every
    # verdict (so callers can reason about the true archive span when
    # placing/sweeping holes) and `toStore` the new message dicts to
    # persist in one store call.
    method IngestMamBatch {chatJid mamResult {gateway 0}} {
        set parsed {}
        set toStore {}
        $archivepage noEdits
        set HistoryBack 1
        try {
            foreach resultNode [dict get $mamResult messages] {
                # One that fails to be read is its own fault, as on a page of the
                # catch-up: its writes go back, a placeholder stands for it,
                # and the page goes on. The storage's error is the page's.
                set before [list $parsed $toStore]
                set code [catch {
                    $messagestore transaction { $self IngestResult $chatJid $resultNode $gateway parsed toStore }
                } err opts]
                if {$code == 0} continue
                if {$code != 1 || [$messagestore StorageError $err $opts]} { return -options $opts $err }
                lassign $before parsed toStore
                if {[catch {xsearch $resultNode -get @id} sid]} { set sid ? }
                $messagestore Fault "archive result $sid" $err $opts
                # (A gateway's ids are not our archive's.)
                if {!$gateway} { $archivepage FaultPlaceholder $resultNode $chatJid }
            }
        } finally {
            set HistoryBack 0
        }
        $self FlushRuns
        return [list $parsed $toStore]
    }

    # One result of it: read, applied, and added to what the caller stores.
    method IngestResult {chatJid resultNode gateway parsedVar storeVar} {
        upvar 1 $parsedVar parsed $storeVar toStore
        set r [$self ParseResultNode $resultNode $chatJid 0 $gateway]
        lappend parsed $r
        if {[$self ApplyPatchVerdict $chatJid $r]} return
        switch [dict get $r verdict] {
            confirmed {
                $self HandleConfirmation $chatJid \
                    [list [dict get $r reconciled]]
            }
            new {
                # (A direct file's announcement: onto its session's row, as live.)
                set msg [dict get $r msg]
                if {$gateway} { dict set msg contact_archive 1 }
                if {![$self MergeP2pAnnouncement $chatJid msg]} { lappend toStore $msg }
            }
            unreadable {
                if {![dict get $r seen]} { $self AbsorbRun $chatJid $r }
            }
            opened { $self ApplyOpened $chatJid $r }
        }
    }

    # Whether an archived message is read in its turn (`walk`: the walk's
    # pages, every page of a settled archive) or ahead of the messages
    # before it (`peek`): the account run's peek page or a room's at its
    # join (archivepage fileAhead), or a page paged back into while the run is in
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
        if {[$archivepage edited $chatJid $rowTs]} { return 1 }
        expr {![$accountwalk inFirstWalk] && !$HistoryBack}
    }

    method DecryptPhase {} {
        expr {[$archivepage ahead] || ($HistoryBack && [$self CatchupRun ""] ne "") ? "peek" : "walk"}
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
        # A live placeholder of a room's message from a sender the room did
        # not name (messagestore Reopenable) is opened by a copy that names
        # it, and else stays the placeholder it is: not counted in a run
        # beside itself, nor taken off the chat.
        # One a copy that named its sender could not read either becomes
        # the placeholder of that copy's reason, read no more.
        if {[dict get $inner verdict] ne "new" || [dict getdef $inner sealed 0]} {
            set row [$messagestore rowAt $chatJid $ts]
            if {$row ne "" && [dict get $row unreadable] eq "unknown_sender"} {
                if {[dict get $inner verdict] eq "unreadable" && [dict exists $inner msg]
                        && [$messagestore placeholderReason $chatJid $ts [dict get $inner reason] \
                            [dict get $inner msg body]] ne ""} {
                    $self EmitMessagePatch $chatJid $ts
                }
                return 0
            }
        }
        set hide 1
        set opened 0
        # One that waited unshown (Open) is told of as it comes to be a line.
        set unshown [expr {[dict getdef [$messagestore rowAt $chatJid $ts] attached_ts 0] == -1}]
        switch [dict get $inner verdict] {
            new {
                if {[dict getdef $inner sealed 0]} { return 0 }
                set msg [dict get $inner msg]
                if {[$messagestore sealedOpened $chatJid $ts $msg] ne ""} {
                    if {$unshown} { $self HandleInsertion $chatJid [list $ts] } else { $self EmitMessagePatch $chatJid $ts }
                    set opened 1
                }
                set hide 0
            }
            unreadable {
                if {![dict get $inner seen]} { $self AbsorbRun $chatJid $inner }
            }
            duplicate - confirmed {}
            default { $self ApplyPatchVerdict $chatJid $inner 1 }
        }
        if {$hide && [$messagestore sealedHide $chatJid $ts [expr {[dict get $inner verdict] eq "sources"}]] ne ""
                && !$unshown} {
            $client emit message <Removed> -jid $chatJid -timestamp $ts
        }
        return $opened
    }

    # -- OMEMO messages that wait for their sender's device (omemo.tcl KeyWait)
    # The first message a room brings from a device this one knows nothing
    # of: the row says that it waits, unalerted and uncounted, and opens in
    # place once the device's key is in; one alert then. When the wait is
    # over with no key it becomes the placeholder it would have been.

    method KeyWaitTable {} {
        if {$KeyWaits eq ""} {
            if {[catch {[$client store] module_prefix [$client account_id] $KEY_WAITS ""} rows]} { return {} }
            set KeyWaits [dict create]
            foreach {key value} $rows {
                set value [encoding convertfrom utf-8 $value]
                if {[catch {llength $key} n] || $n != 2 || [catch {dict get $value jid}]
                        || ![string is entier -strict [dict getdef $value since ""]]} continue
                # Lists are counted by this process (omemo ListReads).
                dict set KeyWaits $key [dict replace $value reads 0]
            }
        }
        return $KeyWaits
    }

    # Whether one more message of $jid's may wait, and could be found again.
    # An entry's `by` is who it is counted for where that is not its `jid`.
    # $pool: `unlisted` for one counted among those (KeyWaitUnlisted).
    method KeyWaitRoom {jid stanza {pool ""}} {
        if {[xsearch $stanza -get @id] eq "" && [dict getdef $stanza archive_id ""] eq ""
                && ![llength [xsearch $stanza stanza-id -ns urn:xmpp:sid:0]]} { return 0 }
        set n 0
        set all 0
        dict for {- w} [$self KeyWaitTable] {
            if {[dict getdef $w pool ""] ne $pool} continue
            incr all
            if {[dict getdef $w by [dict get $w jid]] eq $jid} { incr n }
        }
        if {$pool eq "unlisted"} { return [expr {$n < $KeyWaitPerUnlisted && $all < $KeyWaitUnlisted}] }
        expr {$n < $KeyWaitPerJid && $all < $KeyWaitMax}
    }

    # What opens the live message STANZA failed ($err, its options $opts): not
    # that it cannot be read here, which the opener says itself, but an error in
    # it. Nothing of a message may be lost for that: in a room with no archive
    # this copy is the only one. The node to file in its place: who sent it and
    # its ids, words that say it is not opened, and the stanza as it came, which
    # is read again as one that waits for a key is (ReadKeyWaits). Nothing else
    # that stood beside the ciphertext: an opener takes no content from there,
    # where anybody on the way may write. $jid: who wrote it, where the room
    # said; the places to wait are counted by the stanza's sender else. A
    # store that failed is no opener's fault: raised on, as nothing could be
    # filed either.
    method Unopened {stanza err opts {jid ""}} {
        if {[$messagestore StorageError $err $opts]} { return -options $opts $err }
        $messagestore Fault "opening a live message" $err $opts
        set by $jid
        if {$by eq "" && ![catch {jid norm [xsearch $stanza -get @from]} from] && $from ne ""} {
            set by [if {[$strangers knowsRoom [jid bare $from]]} {string cat $from} else {jid bare $from}]
        }
        set waits [$self KeyWaitRoom $by $stanza]
        set kids [list [j body -body [if {$waits} {string cat $UNOPENED_TEXT} else {string cat $NEVER_OPENED_TEXT}]]]
        foreach c [dict get $stanza children] {
            switch [list [dict get $c tag] [dict getdef $c ns ""]] {
                {origin-id urn:xmpp:sid:0} - {stanza-id urn:xmpp:sid:0} -
                {occupant-id urn:xmpp:occupant-id:0} - {delay urn:xmpp:delay} { lappend kids $c }
                {x http://jabber.org/protocol/muc#user} {
                    # Whose it is, by the room; never an invitation.
                    dict set c children [lmap n [dict get $c children] { if {[dict get $n tag] ne "item"} continue; set n }]
                    lappend kids $c
                }
            }
        }
        set out [dict replace $stanza children $kids]
        if {$waits} {
            dict set out omemo_waiting [dict create jid $jid reads 0 failed 1 by $by]
            dict set out omemo_wire [::tacky::core::xml::write $stanza]
        } else {
            dict set out omemo_unreadable crypto
        }
        dict set out unopened 1
        return $out
    }

    # Whether a carrier lets the live STANZA in could not be asked: its Admit
    # failed ($err, its options $opts). It is never read as admitted: what
    # Admit leaves out is what is not to be believed. Filed unopened where a
    # person would have seen something, and asked again with it (ReadKeyWaits);
    # else "", a bare receipt, marker, reaction or timer: dropped, the fault
    # logged. A store that failed is raised on (Unopened).
    method AdmitFailed {stanza err opts} {
        if {[$self ForAPerson $stanza] || [$messagestore StorageError $err $opts]} {
            return [$self Unopened $stanza $err $opts]
        }
        $messagestore Fault "admitting a live message" $err $opts
        return ""
    }
    # Whether a person would have seen something of STANZA: words, a mail, an
    # envelope. An event is a subscribed room's message, or none (PEP).
    method ForAPerson {stanza} {
        expr {[HasTag $stanza {body encrypted openpgp mail}] || [$self MucsubArchived $stanza] ne ""}
    }
    typevariable UNOPENED_TEXT "Message not opened yet: something went wrong here"
    typevariable NEVER_OPENED_TEXT "Message could not be opened"

    method KeepKeyWait {chatJid id waiting} {
        set key [list $chatJid $id]
        if {$id eq "" || [dict exists [$self KeyWaitTable] $key]} return
        dict set waiting since [tacky::clock seconds]
        if {[catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] $KEY_WAITS $key $waiting]]} err]} {
            jlog warn "message: a message waiting for a key not kept in the store: $err"
        }
        dict set KeyWaits $key $waiting
        $self KeyWaitLater 1
    }

    method DropKeyWait {key} {
        dict unset KeyWaits $key
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] $KEY_WAITS $key]]}
    }

    # The key in KeyWaits of the sealed row $row, "" when it is none's.
    method KeyWaitOf {chatJid row} {
        foreach col {server_id origin_id own_id} {
            if {[dict get $row $col] eq ""} continue
            set key [list $chatJid [dict get $row $col]]
            if {[dict exists [$self KeyWaitTable] $key]} { return $key }
        }
        return ""
    }

    # $again 1: from the first step (a connect, a new one).
    method KeyWaitLater {{again 0}} {
        if {$again} { set KeyWaitTry 0 }
        if {$KeyWaitTimer ne ""} { tacky::clock after cancel $KeyWaitTimer }
        set KeyWaitTimer ""
        if {![dict size [$self KeyWaitTable]]} return
        set ms [lindex $KeyWaitTriesMs [expr {min($KeyWaitTry, [llength $KeyWaitTriesMs] - 1)}]]
        if {![catch {$client conn connected_since} since] && $since > 0} {
            # (One whose time is over and which still waits: by the steps.)
            dict for {- w} $KeyWaits {
                set left [$self KeyWaitActs $w $since]
                if {$left > 0} { set ms [expr {min($ms, $left * 1000)}] }
            }
        }
        set KeyWaitTimer [tacky::clock after $ms [mymethod KeyWaitAgain]]
        incr KeyWaitTry
    }

    # How many seconds what waits as $w has left where it `acts`, the link up
    # since $connected (ms).
    method KeyWaitActs {w connected} {
        if {![dict getdef $w acts 0]} { return $KeyWaitS }
        expr {max([dict get $w since], $connected / 1000) + $KeyWaitActsS - [tacky::clock seconds]}
    }

    method KeyWaitAgain {} {
        set KeyWaitTimer ""
        $self ReadKeyWaits
        $self KeyWaitLater
    }

    # A burst's writes were undone: what waits is read from the store again.
    method OnRolledBack {args} { set KeyWaits "" }

    method OnDeviceKeyed {args} { $self ReadKeyWaits [dict get $args -jid] }

    # The room said who wrote what waits under the occupant's address $from
    # (omemo AskSender): $real, whose device it waits for from now on, or ""
    # for nobody it would name. One whose own item names another (`said`, an
    # archived one) is nobody's.
    method KeyWaitNamed {from real} {
        if {$real ne ""} {
            dict for {key w} [$self KeyWaitTable] {
                if {[dict get $w jid] ne $from || [dict getdef $w said $real] ne $real} continue
                $self DropKeyWait $key
                $self KeepKeyWait {*}$key [dict replace $w jid $real]
            }
            $self ReadKeyWaits $real
        }
        $self ReadKeyWaits $from
    }

    # What waits (of the sender $jid) read again, the oldest first: whatever
    # is still missing is asked for once more (omemo DoDecrypt). One that
    # waited KeyWaitS is read for the last time.
    method ReadKeyWaits {{jid ""}} {
        if {[catch {$client conn connected_since} since] || $since == 0} return
        set due {}
        dict for {key w} [$self KeyWaitTable] {
            if {$jid ne "" && [dict get $w jid] ne $jid} continue
            lassign $key chatJid id
            set row ""
            foreach r [$messagestore rowsByTarget $chatJid $id] {
                if {[dict get $r unreadable] eq "sealed"} { set row $r; break }
            }
            # Opened by a copy meanwhile, deleted, never stored.
            if {$row eq ""} { $self DropKeyWait $key; continue }
            lappend due [list [dict get $row timestamp] $key $w $row]
        }
        foreach d [lsort -integer -index 0 $due] {
            lassign $d ts key w row
            set chatJid [lindex $key 0]
            set node [RawNode [dict get $row raw_xml]]
            if {$node eq ""} { $self DropKeyWait $key; continue }
            # One whose sender the room was asked for and did not name in
            # time (a restart, a lost link) has none, and waits no longer.
            # One that waits for its opener names none: found as ever.
            set named [expr {[dict get $w jid] eq "" || [jid resource [dict get $w jid]] eq ""}]
            if {[dict get $w jid] ne ""} {
                dict set node omemo_sender [if {$named} {dict get $w jid}]
            }
            dict set node omemo_reads [dict getdef $w reads 0]
            set KeyWaitHow [expr {!$named || [tacky::clock seconds] - [dict get $w since] >= $KeyWaitS
                || [$self KeyWaitActs $w $since] <= 0 ? "end" : "wait"}]
            try {
                set r [$self Classify $chatJid $node $ts \
                    [list [dict get $row server_id] [dict get $row own_id] [dict get $row origin_id]]]
            } on error {err opts} {
                # What opens it still fails (Unopened): it waits on, and at the
                # end the row says so for good.
                if {[$messagestore StorageError $err $opts]} { return -options $opts $err }
                $messagestore Fault "opening a message that waited" $err $opts
                set r [dict create verdict [expr {$KeyWaitHow eq "end" ? "never" : "wait"}]]
            } finally {
                set KeyWaitHow ""
            }
            if {[dict get $r verdict] eq "wait"} continue
            # One whose opener failed once, and which reads as nothing now: what
            # was in it may be gone with that failure. Its row stays, and says so.
            if {[dict get $r verdict] eq "never" || ([dict getdef $w failed 0]
                    && [dict get $r verdict] in {drop opened}
                    && [dict get [dict getdef $r inner $r] verdict] eq "drop")} {
                # Unread from now on, without an alert: somebody wrote, and
                # nothing said so while it waited.
                if {[$messagestore placeholderReason $chatJid $ts crypto $NEVER_OPENED_TEXT 1] ne ""} {
                    $self EmitMessagePatch $chatJid $ts
                    $self EmitTail $chatJid
                }
                $self DropKeyWait $key
                continue
            }
            # Still not known: the row's own copy, or, for a row with no
            # stanza-id to know it by (a room's private message), one more.
            if {[dict get $r verdict] in {duplicate new} && [dict getdef $r sealed 0]} continue
            if {[dict get $r verdict] ni {opened duplicate}} {
                set r [dict create verdict opened stored_ts $ts inner $r]
            }
            if {[dict get $r verdict] eq "opened" && [$self ApplyOpened $chatJid $r]} {
                $self KeyWaitOpened $chatJid $ts
            }
            $self DropKeyWait $key
        }
        $self FlushRuns
        # What an app's update among them says to us.
        if {[llength $due] && [$client has notify]} {
            foreach chatJid [lsort -unique [lmap d $due { lindex $d 1 0 }]] { $client notify AppNotes $chatJid }
        }
    }

    # The row at $ts reads as a message now: the arrival it was not when it
    # came.
    method KeyWaitOpened {chatJid ts} {
        set msg [lindex [$messagestore get ids $chatJid [list $ts]] 0]
        if {$msg eq ""} return
        $self EmitTail $chatJid
        if {[$client has notify]} { $client notify OnNew -jid $chatJid -message $msg }
    }

    # A run settled ($complete 1: the archive read through to now): the
    # account's, every chat's rows, or a room's own ($settling), its rows.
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
    method SettleSealed {complete {settling ""}} {
        set opened [dict create]
        if {!$complete} { return $opened }
        foreach row [$messagestore sealedRows $settling] {
            set chatJid [dict get $row chat_jid]
            # One that waits for its sender's device is not the walk's.
            if {[$self KeyWaitOf $chatJid $row] ne ""} continue
            # A room's own settle is read while its sync still counts as
            # running (CatchupSettled closes it after): only the account's
            # passes over a syncing room.
            if {$settling eq "" && [string match {*\?join} $chatJid] && [$self RoomSyncing $chatJid]} continue
            # The stanza as it came (RowStanzaId reads raw_xml the same way).
            if {[catch {::tacky::core::xml::parse \
                    "<w xmlns='jabber:client'>[dict get $row raw_xml]</w>"} wrap]} continue
            set node [lindex [dict get $wrap children] 0]
            if {$node eq ""} continue
            set ids [list [dict get $row server_id] [dict get $row own_id] [dict get $row origin_id]]
            # One that fails to be read stays sealed for the next walk, and holds
            # up neither the others nor the end of this one.
            set shown 0
            set code [catch {
                $messagestore transaction {
                    set r [$self Classify $chatJid $node [dict get $row timestamp] $ids]
                    if {[dict get $r verdict] eq "opened"} { set shown [$self ApplyOpened $chatJid $r] }
                }
            } err opts]
            if {$code == 0} {
                if {$shown} { dict incr opened $chatJid }
                continue
            }
            if {$code != 1 || [$messagestore StorageError $err $opts]} { return -options $opts $err }
            $messagestore Fault "sealed row [dict get $row server_id]" $err $opts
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
    # $gateway 1: a page of the contact's own archive (contactarchive.tcl): its
    # result id is that archive's, no stanza-id of ours, so the message is
    # keyed by its own ids alone and never by the id.
    #
    # $behind: where the row stands that the archive has right before this
    # one. A line that came live stands at its arrival here, a moment after
    # the archive's stamp of it, so the next one by the archive's stamp may
    # fall above it: within ArrivalLagUs it goes right after that row.
    method ParseResultNode {resultNode chatJid {roomCopy 0} {gateway 0} {behind ""}} {
        set serverId [if {!$gateway} {xsearch $resultNode -get @id}]
        set fwdNode [lindex [xsearch $resultNode forwarded -ns urn:xmpp:forward:0] 0]
        # The archive's stamp, on the server's clock, becomes the row's
        # time on ours (stamps.tcl, "One clock").
        set ts [$self FromServerClock [ParseTimestamp \
            [xsearch $fwdNode delay -ns urn:xmpp:delay -get @stamp]]]
        if {$ts eq ""} {
            set ts [tacky::clock microseconds]
            set tsClock local
        } else {
            set tsClock server
            $messagestore noteArchiveTs $chatJid $ts
            if {$behind ne "" && $behind >= $ts && $behind - $ts < $ArrivalLagUs} {
                set ts [expr {$behind + 1}]
            }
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
        if {!$roomCopy && !$gateway && ![IsRoomChatJid $chatJid] && [HasTag $msgNode to-device]
                && [$client ask of takesArchived to-device $msgNode]} {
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
            set fromBare [if {[jid valid $from]} {jid norm [jid bare $from]}]
            set toBare [if {$rawTo ne "" && [jid valid $rawTo]} {jid norm [jid bare $rawTo]}]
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
                if {[IsRoomChatJid $chatJid]} { $senders archivedLater $chatJid $serverId $msgNode }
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
                set ownId [$senders subscribedOwnId [regsub {\?join$} $chatJid {}] $msgNode]
                if {$ownId ne ""} { set idArgs [list -own_id $ownId] }
            }
            set ids [$stanzaids envelope $msgNode $chatJid {*}$idArgs]
            $changes seen $ids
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
                set ownId [$senders pendingOwnId $chatJid $msgNode]
                if {$ownId eq ""} { set ownId [$senders archivedOwnId $chatJid $msgNode] }
                if {$ownId ne ""} {
                    lappend idArgs -own_id $ownId
                } else {
                    $senders archivedLater $chatJid $serverId $msgNode
                }
            }
            set ids [$stanzaids envelope $msgNode $chatJid {*}$idArgs]
            $changes seen $ids
            # A peer's 1:1 message whose row took another id by our account
            # from its live copy: the archive's id wins (adoptArchiveId),
            # and the copy then reconciles by it as any other does.
            if {!$gateway && $known eq "" && $serverId ne "" && [lindex $ids 1] eq ""
                    && ![IsMucChatJid $chatJid]} {
                set fromJid [NormalizeAuthorJid $chatJid [xsearch $msgNode -get @from]]
                set moved [$messagestore adoptArchiveId $chatJid $serverId [lindex $ids 2] $fromJid \
                    [xsearch $msgNode body -get body] $ts]
                if {$moved ne "" && [lindex $moved 1] eq ""} {
                    jlog debug "MAM: $chatJid's row from $fromJid, stored live with no stanza-id, takes the archive's '$serverId'"
                } elseif {$moved ne ""} {
                    jlog warn "MAM: $chatJid's row from $fromJid had stanza-id\
                        '[lindex $moved 1]', the archive's is '$serverId'; taking the archive's"
                }
            }
            # A copy with no id of the sender's: by the stanza itself.
            if {!$gateway && $known eq "" && $tomb eq "" && ![IsMucChatJid $chatJid]} {
                set at [$self IdlessCopy $chatJid $serverId $msgNode $ts $ids]
                if {$at ne ""} {
                    jlog debug "MAM: $chatJid's archive copy '$serverId', routed on by the server, is the row at $at"
                    return [dict create verdict duplicate timestamp $ts stored_ts $at \
                        clock $tsClock sid_filled 0 sealed 0]
                }
            }
        }
        # History, not live traffic (NickIsOurs).
        dict set msgNode archived 1
        dict set msgNode archived_at $ts
        # The archive's id of it, for a sealed signal opened live already
        # (omemo.tcl SignalSeen): not every archive repeats it inside.
        if {!$roomCopy && !$gateway && $serverId ne ""} { dict set msgNode archive_id $serverId }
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
        # A row read under OMEMO 2 goes only for its author's sealed
        # retraction (SealedRetractionOk), which the archive keeps beside
        # the tombstone; the tombstone is the server's word alone.
        if {![IsRoomChatJid $chatJid] && ![SealedRetractionOk {} $row]} {
            jlog inform "MAM: $chatJid's tombstone '$serverId' left: the row came sealed"
            return $dup
        }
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
        if {![SealedRetractionOk {} $row]} {
            jlog inform "MAM: $chatJid's tombstone of our '$ownId' left: the row came sealed"
            return $dup
        }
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
            occupant_id [$senders occupantOf $msgNode] server_status "" \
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
            if {[jid valid $by] && [jid matches-bare $by $me]} { set inner [xsearch $node -get @id] }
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
                    if {[xsearch $sid -get @id] eq $serverId && [jid valid [xsearch $sid -get @by]]
                            && [jid matches-bare [xsearch $sid -get @by] $me]} { set names 1 }
                }
                if {!$names} continue
            }
            if {[RearchivedSame $row $fromJid $originId $body]} { return [dict get $row timestamp] }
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
    #
    # A verdict that leaves no row by the message's own ids carries
    # `omemo_opened`, the keys OMEMO knows an opened message by
    # (omemo.tcl Opened): NoteOpened, once it was applied.
    method Classify {chatJid msgNode args} {
        set OpenedKeys [dict getdef $msgNode omemo_opened {}]
        try {
            set r [$self ClassifyNode $chatJid $msgNode {*}$args]
            if {[llength $OpenedKeys]} {
                if {[dict get $r verdict] eq "opened"} {
                    dict set r inner omemo_opened $OpenedKeys
                } else {
                    dict set r omemo_opened $OpenedKeys
                }
            }
            return $r
        } finally {
            set OpenedKeys {}
        }
    }

    # A verdict applied that made no row: its message's copies are not to be
    # read again (omemo.tcl SignalSeen).
    method NoteOpened {r} {
        if {![dict exists $r omemo_opened]} return
        if {[catch {$client omemo NoteOpened [dict get $r omemo_opened]} err]} {
            jlog warn "message: an opened message not noted: $err"
        }
    }

    method ClassifyNode {chatJid msgNode ts ids {clock server} {archivedOwn 0}} {
        # (Unopened's own words need no carrier's leave.)
        if {![dict exists $msgNode unopened]} { set msgNode [$self Admitted $chatJid $msgNode] }
        if {$msgNode eq ""} { return [dict create verdict drop timestamp $ts] }
        # Read off the stanza as it came, outside any encryption
        # (docs/protocol/hints-0.md).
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
        # path, and one beside the ciphertext still counts (outside.tcl
        # EITHER_SIDE).
        # (every kind of seal is an element of the message's own; a new one's
        # tag goes in here)
        set sealed [expr {[HasTag $msgNode {encrypted openpgp event to-device mail}]
            && ([$client omemo FindEncrypted $msgNode] ne ""
            || [$self CarrierSeals $msgNode])}]
        set eph [ephemeral::parse $msgNode]
        if {$eph ne "" && !$sealed && [$client has ephemeral]} {
            $self TimerCame $chatJid $msgNode $msgNode $ts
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
        if {!$sealed} { $self ObserveMeeting $chatJid $msgNode [lindex $ids 0] $LiveUndelayed $ts }
        # XEP-0482 answers to a call invite (ParseCallAnswer): read here
        # off a stanza that came in the clear, and off a sealed one once it
        # is opened (Open), never beside its ciphertext.
        if {!$sealed} {
            set call [$self ParseCallAnswer $chatJid $msgNode $ts]
            if {$call ne ""} { return $call }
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
        set occ [$senders occupantOf $msgNode]
        # A copy from the room itself (its reflection, its archive) may give
        # an acked send of ours the room's stanza-id (messagestore reconcile).
        set fromRoom [$senders copyIsOurs $chatJid $msgNode $occ]
        set v [$messagestore reconcile $chatJid $serverId $ownId $originId $ts $occ $archivedOwn $fromRoom]
        switch [dict get $v verdict] {
            confirmed {
                return [dict create verdict confirmed \
                    timestamp $ts reconciled $v]
            }
            duplicate {
                # (Or one opened on its way here: a live copy that was held for
                # its sender's device list while the archive's waited in a row
                # for the same. Its key is spent: no later copy opens.)
                if {[dict getdef $v sealed 0] && ($sealed || [dict exists $msgNode omemo_opened])} {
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
        return [$self Open $chatJid $msgNode $ts $ids $clock $silent $eph $sealed]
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
        # key exchange answered) had on the first. Save one counted because
        # the room did not name its sender (unknown_sender): that copy used
        # no key of this device (read.tcl RoomDecrypt), and this one -- the
        # room's archive after a MUC/Sub copy in ours, issue #78 -- may name
        # it. Opened, it leaves the count as its row is stored (messagestore
        # ReleaseCounted); still unreadable, it is counted already (below).
        if {$sealed && [$messagestore absorbedReason $chatJid $serverId] ni {"" unknown_sender}} {
            return [dict create verdict unreadable timestamp $ts seen 1]
        }
        # decryptForwarded yields a synthesised plaintext stanza, or the
        # original on failure / when already plaintext (the live path is
        # decrypted upstream, so this is a no-op there); ParseMessage returns
        # "" for a displayless one.
        set wireNode $msgNode
        # A Matrix event (matrix.tcl) opened first: a plaintext node, a
        # placeholder waiting for its key, or "" for what is no row.
        # A XEP-0374 message (openpgp.tcl): opened, or its notice.
        # Nothing left of it: its envelope came before, as another message
        # (openpgp.tcl Seen), or it is no row at all.
        if {$SomeoneOpens} {
            set msgNode [$client ask of opened $ts $msgNode]
            if {$msgNode eq ""} { return [dict create verdict drop timestamp $ts] }
        }
        if {$SomeoneOpens} {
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
        # A carrier's message ("Carriers"): opened, no row, or a placeholder
        # until it can be.
        foreach mod [if {$SomeoneOpens} {$writers carriers}] {
            set msgNode [$client $mod decryptForwarded $msgNode $ts [list $chatJid $ids $clock]]
            if {$msgNode eq ""} { return [dict create verdict drop timestamp $ts] }
        }
        if {[dict getdef $msgNode carrier_waits 0]} {
            set msg [$self ParseMessage $msgNode -chat_jid $chatJid -timestamp [$self CarrierAt $msgNode $ts] \
                -server_id $serverId -own_id $ownId -origin_id $originId]
            if {$msg eq ""} { return [dict create verdict drop timestamp $ts] }
            dict set msg unreadable waiting
            if {$silent} { dict set msg silent 1 }
            dict set msg eph_ttl 0
            return [dict create verdict new timestamp $ts msg $msg sealed 1]
        }
        set how $KeyWaitHow
        if {$how eq ""} {
            set how [expr {[$chatpeek filing] ? 1 : [$self DecryptPhase] eq "peek" ? "peek" : [$accountwalk inFirstWalk]}]
        }
        # A correction this device applied before it kept its keys: its ids
        # are its message's (message_alias).
        if {$sealed && [$messagestore correctionBy $chatJid $serverId \
                [NormalizeAuthorJid $chatJid [xsearch $msgNode -get @from]] [$senders occupantOf $msgNode]]} {
            return [dict create verdict drop timestamp $ts]
        }
        set msgNode [$client omemo decryptForwarded $msgNode $ts $how]
        if {$msgNode ne "" && [dict exists $msgNode omemo_opened]} {
            set OpenedKeys [dict get $msgNode omemo_opened]
        }
        if {$msgNode eq ""} {
            return [dict create verdict drop timestamp $ts]
        }
        # Its sender's device is not known yet: a placeholder with the
        # stanza as it came, read again when it is (ReadKeyWaits).
        if {[dict exists $msgNode omemo_waiting]} {
            set msg [$self ParseMessage $msgNode \
                -chat_jid $chatJid -timestamp $ts \
                -server_id $serverId -own_id $ownId -origin_id $originId]
            if {$msg eq ""} {
                return [dict create verdict drop timestamp $ts]
            }
            dict set msg unreadable sealed
            dict set msg raw_xml [dict get $msgNode omemo_wire]
            if {$silent} { dict set msg silent 1 }
            # (Folded away, as sealedHide leaves one.)
            if {[dict exists $msgNode omemo_unshown]} { dict set msg attached_ts -1 }
            dict set msg eph_ttl 0
            if {$KeyWaitHow eq ""} {
                $self KeepKeyWait $chatJid [if {$serverId ne ""} {string cat $serverId} else {string cat $originId}] \
                    [dict get $msgNode omemo_waiting]
            }
            return [dict create verdict new timestamp $ts msg $msg sealed 1]
        }
        # The sealed message's timer, as it was opened (above).
        if {$sealed} {
            set opened [ephemeral::parse $msgNode]
            set named [expr {$opened ne "" ? $msgNode : $wireNode}]
            if {$opened ne ""} { set eph $opened }
            if {$eph ne "" && [$client has ephemeral]} {
                $self TimerCame $chatJid $msgNode $named $ts
                if {[ephemeral::negotiation $named]} {
                    return [dict create verdict drop timestamp $ts]
                }
            }
        }
        if {$sealed} { $self ObserveMeeting $chatJid $msgNode $serverId $LiveUndelayed $ts }
        # XEP-0491 (webxdc.tcl): an app's state update or realtime data,
        # read as it was opened, is the instance's and never a row; one
        # that came in the clear is taken only where ours would go so.
        if {[$client has webxdc]
                && [$client webxdc Observe $chatJid $msgNode $ts $ids $LiveUndelayed \
                    [expr {[dict exists $msgNode omemo_profile]
                        || [dict exists $msgNode matrix_decrypted]
                        || [dict exists $msgNode openpgp_sealed]}] $Arriving]} {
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
                # Counted as unknown_sender and read again (above): a copy
                # that named its sender and still could not be read counts
                # for its own reason from now on, and is not read again.
                $messagestore recountAbsorbed $chatJid $serverId $why
                set seen 1
            } else {
                set seen 0
            }
            set msg [$self ParseMessage $msgNode \
                -chat_jid $chatJid -timestamp $ts \
                -server_id $serverId -own_id $ownId -origin_id $originId]
            if {$msg eq ""} {
                if {$seen} { return [dict create verdict unreadable timestamp $ts seen 1] }
                return [dict create verdict drop timestamp $ts]
            }
            dict set msg unreadable $why
            if {$silent} { dict set msg silent 1 }
            dict set msg eph_ttl [expr {$eph eq "" ? 0 : $eph}]
            return [dict create verdict unreadable timestamp $ts seen $seen reason $why msg $msg]
        }
        # A sealed receipt or marker that came live, and waited.
        if {$KeyWaitHow ne ""} {
            set marker [$self ParseMarker $chatJid $msgNode $ts]
            if {$marker ne ""} { return $marker }
        }
        if {$sealed} {
            # A sealed call answer, the archive's or a room's (issue #96):
            # read as it opened, before it could become an empty row.
            set call [$self ParseCallAnswer $chatJid $msgNode $ts]
            if {$call ne ""} { return $call }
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
        # Refused because its sender's identity key changed: a warning for
        # the user, so a row like a message's, live or archived (unread, the
        # chat's preview, alerted for, never counted in a day's run), that
        # says what it is (messagestore KEY_CHANGED).
        if {[dict exists $msgNode omemo_key_changed]} {
            dict set msg fail_reason $::tacky_messagestore::KEY_CHANGED
        }
        return [dict create verdict new timestamp $ts msg $msg]
    }

    method CarrierSeals {msgNode} {
        expr {$SomeoneOpens && [$client ask of opens $msgNode]}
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
    #
    # A signed OpenPGP message says itself when it was written (openpgp.tcl): that
    # is its LWW time, `order_ts` on the clock `signed`, so that an old
    # correction or reaction a server brings late, or again, does not undo
    # a newer one.
    method ParsePatch {chatJid msgNode ts {ids {}} {clock server}} {
        set v [$self ReadPatch $chatJid $msgNode $ts $ids $clock]
        if {![dict exists $msgNode openpgp_time]
                || [dict getdef $v verdict ""] ni {reaction edit sharedpin}} { return $v }
        # Whole seconds; within one, as they came (0 to a second, the
        # further from the signed time the slower).
        set at [expr {[dict get $msgNode openpgp_time] * 1000000}]
        set d [expr {double($ts - $at)}]
        dict set v order_ts [expr {$at + int(499999 * (1 + $d / (abs($d) + 1000000)))}]
        dict set v clock signed
        return $v
    }

    method ReadPatch {chatJid msgNode ts ids clock} {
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
            return [dict create verdict reaction timestamp $ts clock $clock ids $ids {*}$reaction]
        }
        set edit [$self ParseCorrection $chatJid $msgNode $ids $ts]
        if {[dict exists $edit drop]} {
            return [dict create verdict drop timestamp $ts]
        }
        if {$edit ne ""} {
            return [dict create verdict edit timestamp $ts clock $clock {*}$edit \
                archive [expr {[dict getdef $msgNode archived 0] ? 1 : 0}]]
        }
        set retract [$self ParseRetraction $chatJid $msgNode]
        if {[dict exists $retract drop]} {
            return [dict create verdict drop timestamp $ts]
        }
        if {$retract ne ""} {
            # Our own that was refused (RevertRetraction): the message stands.
            if {![IsRoomChatJid $chatJid] && [lindex $ids 1] ne ""
                    && [$messagestore aliasOf $chatJid [lindex $ids 1]] ne ""} {
                return [dict create verdict drop timestamp $ts]
            }
            # (The archive's copy of one still out says no more than we know.)
            if {[$changes sentRetraction [lindex $ids 1]]} { dict set retract ours [lindex $ids 1] }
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
    # reactor's full set ('' = retracted), `seal` who sealed it (SealedBy):
    # a clear one replaces no sealed one (messagestore applyReaction).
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
        set sender [$senders resolve $chatJid $msgNode]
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
            sender_label $senderLabel is_own $isOwn emojis $emojis seal [SealedBy $msgNode]]
    }

    # Who sealed what $node says, as messagestore applyReaction takes it: the
    # bare JID whose device did, where the node came out of its OMEMO 2
    # envelope or was signed under OpenPGP by a key of the sender's we use;
    # `-` for one in the clear, beside an OMEMO 0.3 ciphertext too, where the
    # server can write it (SealedPatchOk); "" for a Matrix event, or an
    # OpenPGP message nobody signed that we know.
    proc SealedBy {node} {
        switch -- [OpenedBy $node] {
            omemo { if {[dict getdef $node omemo_profile ""] ne "v2"} { return - } }
            openpgp { if {![dict exists $node openpgp_sealed]} { return "" } }
            matrix { return "" }
            default { return - }
        }
        if {[dict getdef $node omemo_from ""] ne ""} { return [dict get $node omemo_from] }
        jid norm [jid bare [xsearch $node -get @from]]
    }

    # Extract an XEP-0308 correction into {target_id new_body raw_xml ...},
    # or "" when the stanza carries none or the sender may not correct the
    # target; `pending 1` when the target is not stored yet (ParsePatch);
    # {drop 1} for a room correction from another occupant with no
    # occupant-id (XEP-0421) and no live nick to go by (resolveSender's
    # nickHeldSince), which nothing ties to the original's author:
    # stored as a message of its own it showed the corrected text twice. Both
    # the <replace> and the body are read off the decrypted node: under
    # OMEMO 2 the hint travels inside the SCE envelope and an outer one is not
    # the sender's word, so omemo.tcl's SynthesisePlain drops it (keeping it
    # only for the legacy profile, which has nowhere else to put it). Reading
    # the wire stanza here would take it back.
    method ParseCorrection {chatJid msgNode {ids {}} {ts ""}} {
        # Refused already, and filed as the message it is (FileRefusedEdit).
        if {[dict getdef $msgNode refused_edit 0]} { return "" }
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
        set quick [ParseQuick $plainNode [IsRoomChatJid $chatJid]]
        set quickFors [expr {$quick ne "" ? "urn:xmpp:tmp:quick-response" : ""}]
        dict set columns quick $quick
        # Files (XEP-0447, XEP-0385, XEP-0066): a correction that brings
        # them to a row holding none (a gateway's notice of a file it could
        # not bridge, corrected to the file once it could) makes the row
        # that file; a row's own files are never replaced (messagestore).
        # A body standing in for the shares whole is no words.
        set atts [ExtractAttachments $plainNode $body]
        if {[llength $atts]} {
            dict set columns attachments $atts
            if {[sfs_fallback_is_whole_body $plainNode]} { set body "" }
        }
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
                    [list {*}[expr {$replyId ne "" ? "urn:xmpp:reply:0" : ""}] {*}$quickFors]]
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
            set n [reply::echo_len $body [$replies text $chatJid $replyId $replyTo]]
            if {$n > 0} {
                set body [string range $body $n end]
                set replyFallback 1
            }
        }
        set sender [$senders resolve $chatJid $msgNode]
        set enc [OpenedBy $plainNode]
        set senderFp [dict getdef $plainNode sender_fp ""]
        set corr [dict create target_id $targetId new_body $body \
            columns $columns norevision $norevision reply_fallback $replyFallback \
            spoiler [ParseSpoiler $plainNode] \
            encryption $enc sender_fp $senderFp sender $sender \
            omemo_profiles [dict getdef $plainNode omemo_profile ""] \
            alias_ids [lsort -unique [lsearch -all -inline -not -exact $ids ""]] \
            ids $ids raw_xml [::tacky::core::xml::write $plainNode]]
        # A room whose disco#info has not answered on this stream yet
        # (a fresh stream's join, a subscription's first event) vouches
        # for no occupant id until it does, and a correction carrying one
        # read now went by its nick's tenure or by nothing: refused against
        # its author's row read with the id (a row of its own, issue #102)
        # or dropped. It waits for the answer (RetryAwaitingPatches), kept
        # as a pending patch with the stanza its author is read off.
        if {[IsRoomChatJid $chatJid] && ![dict get $sender is_own]
                && [stanza_occupant_id $msgNode] ne ""} {
            regsub {\?join$} $chatJid {} roomJid
            if {![catch {$client muc InfoAwaited [jid bare $roomJid]} awaited] && $awaited} {
                dict set corr sender from [xsearch $msgNode -get @from]
                dict set corr await_info 1
                dict set corr sender_xml [::tacky::core::xml::write $msgNode]
                dict set corr archived [expr {[dict getdef $msgNode archived 0] ? 1 : 0}]
                dict set corr pending 1
                return $corr
            }
        }
        # No stable identity to match any row by: a message of its own, but
        # for a copy (the join's history, the archive) of a correction that
        # was applied when it came live.
        if {[IsRoomChatJid $chatJid] && ![dict get $sender is_own]
                && [dict get $sender sender_id] eq ""} {
            return [if {[$self AppliedAlready $chatJid $corr]} {dict create drop 1}]
        }
        dict set sender from [xsearch $msgNode -get @from]
        dict set corr sender $sender
        lassign [$self PatchTarget $chatJid edit $corr] found row
        if {!$found} {
            dict set corr pending 1
            return $corr
        }
        if {$row eq ""} {
            # Not its author's to correct (XEP-0308 §5), as far as can be
            # proven. In a room it is shown as a message of its own, never
            # applied: its words are its sender's, and the room may only have
            # given its author a new occupant id (muc SameOccupant). In a 1:1
            # a peer's stays one too, but one from our own other device naming
            # a message we did not write (a peer's live share, say) would
            # become an outgoing row of words we never sent as a message, and
            # is dropped.
            if {[IsRoomChatJid $chatJid]} {
                lassign [$self RefusedEdit $chatJid $corr $ts] how at
                switch -- $how {
                    seen { return [dict create drop 1] }
                    onto { return [dict merge $corr $at] }
                }
            } elseif {[dict get $sender is_own]} {
                jlog inform "correction of '$targetId' in $chatJid from [dict get $sender from] dropped: not its author's"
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

    # Whether the correction $corr went onto a message before: its ids are
    # that message's aliases (ApplyEditVerdict).
    method AppliedAlready {chatJid corr} {
        foreach id [dict get $corr alias_ids] {
            if {[$messagestore aliasOf $chatJid $id] ne ""} { return 1 }
        }
        return 0
    }

    # A room's correction $corr, stamped $ts, that no message it names is
    # its sender's (ParseCorrection): what becomes of it, as {how at}.
    #   shown  it is a message of its own
    #   seen   a copy of one that corrected a message already
    #   onto   a correction of the message its sender's earlier correction of
    #          the same message is shown as: $at is what of $corr says so.
    #          One bubble for each author then, not one for each correction
    #          (issue #102). The usual rule (CorrectionAllowed) decides.
    method RefusedEdit {chatJid corr ts} {
        set mine [dict get $corr alias_ids]
        if {[$self AppliedAlready $chatJid $corr]} { return seen }
        set key [list $chatJid [dict get $corr target_id] [dict get $corr sender sender_id]]
        if {[dict exists $RefusedEdits $key]} {
            lassign [dict get $RefusedEdits $key] ids at
            foreach id $ids { if {$id in $mine} { return shown } }
            # An older one (an archive read backwards) does not replace it.
            if {$ts ne "" && $at ne "" && $ts < $at} { return shown }
            foreach id $ids {
                dict set corr target_id $id
                lassign [$self PatchTarget $chatJid edit $corr] found row
                if {$found && $row ne ""} {
                    return [list onto [dict create target_id $id target_ts [dict get $row timestamp]]]
                }
            }
        }
        if {[llength $mine]} {
            dict unset RefusedEdits $key
            # The room's stanza-id first: no sender chooses it.
            dict set RefusedEdits $key [list [lsort -unique -command [list apply {{sid a b} {
                expr {$a eq $b ? 0 : $a eq $sid ? -1 : $b eq $sid ? 1 : [string compare $a $b]}
            }} [lindex [dict getdef $corr ids {}] 0]] $mine] $ts]
            if {[dict size $RefusedEdits] > $MaxRefusedEdits} { DropOldestKey RefusedEdits }
        }
        return shown
    }

    # A room's correction that waited (for its message, or for the room's
    # disco#info) and turned out not to be of its author's message: filed as
    # the message of its own it would have been at once (RefusedEdit), its
    # stanza read as it was opened then.
    method FileRefusedEdit {chatJid ts patch} {
        set target [dict get $patch target_id]
        jlog inform "correction of '$target' in $chatJid is not its author's: shown as a message of its own"
        lassign [$self RefusedEdit $chatJid $patch $ts] how at
        if {$how eq "seen"} return
        if {$how eq "onto"} {
            $self ApplyEditVerdict $chatJid [dict merge $patch [list timestamp $ts] $at]
            return
        }
        set node [RawNode [dict getdef $patch raw_xml ""]]
        if {$node eq ""} return
        dict set node refused_edit 1
        set enc [dict getdef $patch encryption ""]
        if {$enc eq "matrix"} {
            dict set node matrix_decrypted 1
        } elseif {$enc ne ""} {
            dict set node decrypted 1
        }
        foreach {k v} {sender_fp sender_fp omemo_profile omemo_profiles} {
            if {[dict getdef $patch $v ""] ne ""} { dict set node $k [dict get $patch $v] }
        }
        set archived [dict getdef $patch archive 0]
        if {$archived} { dict set node archived 1; dict set node archived_at $ts }
        set ids [dict getdef $patch ids {}]
        if {[llength $ids] != 3} { set ids [$stanzaids envelope $node $chatJid] }
        set verdict [$self Classify $chatJid $node $ts $ids [dict getdef $patch clock server]]
        if {$archived && [dict get $verdict verdict] eq "new"
                && ([$self RoomSyncing $chatJid] || [$self CatchupRun ""] ne "")} {
            # As the page that brought it files its rows.
            $messagestore store [list [dict get $verdict msg]]
            return
        }
        dict set verdict delayed $archived
        $self DispatchLive $chatJid $verdict
    }

    # Whether what came under the sender_fp FP is by the key of a row that
    # reads ROWFP. A row marked `claimed:` (eventsin.tcl RowFp) takes that key's
    # too; the other way round not, but for an OMEMO key, which has the mark
    # for a device no list names (omemo strays.tcl) and is the same key.
    proc KeyOfRow {fp rowFp} {
        regexp {^claimed:([0-9a-f]{64})\+?$} $fp -> fp
        regexp {^claimed:([0-9a-f]{64})\+?$} $rowFp -> rowFp
        expr {$fp eq $rowFp || "claimed:$fp" eq $rowFp}
    }

    # Whether a correction (ParseCorrection's dict) may rewrite a stored row:
    # the same author (SameAuthor), and -- since authorship is
    # server-asserted -- the target's protection: no cleartext rewrite of an
    # encrypted row, the same sender identity when the target names one, and
    # for a row read under OMEMO 2 a correction opened under OMEMO 2
    # (SealedPatchOk). Otherwise the server could swap an e2ee body and
    # leave the padlock on it.
    method CorrectionAllowed {chatJid corr row} {
        if {![$senders mayChange $chatJid [dict get $corr sender] \
                [$senders rowOccupant $chatJid $row] [dict get $row from_jid] \
                [expr {[dict get $row own_id] ne ""}] [dict get $row timestamp]]} {
            return 0
        }
        # `mls`: a 1.3 beta's row (MLS is not in 1.3), corrected by nothing.
        if {[dict get $row encryption] in {omemo matrix openpgp mls}
                && [dict get $corr encryption] ne [dict get $row encryption]} { return 0 }
        # A Matrix row opened from the key backup (sender_fp `backup`)
        # names no identity.
        set targetFp [dict get $row sender_fp]
        if {$targetFp ni {"" backup} && ![KeyOfRow [dict get $corr sender_fp] $targetFp]} { return 0 }
        if {![SealedPatchOk $corr $row]} { return 0 }
        return 1
    }

    # Whether a correction or a caption $patch (a dict with the
    # omemo_profiles it was opened under) may change the stored row $row
    # (issue #98, the rule SealedRetractionOk keeps for retractions). A row
    # read under OMEMO 2 takes only a patch opened under OMEMO 2: its
    # <replace/> or <attach-to/> inside the envelope, where the sender's
    # device puts it. Under 0.3 only the body is sealed and the pointer lies
    # beside the ciphertext (outside.tcl LEGACY_OUTSIDE), where a server can
    # write one; and a device on both lists has one fingerprint under both
    # (codec.tcl pinOf), so sender_fp alone does not tell the two apart. A
    # row read under 0.3 keeps taking the 0.3 form, as Conversations, Dino,
    # Gajim and Monal send it; other rows are not held to it.
    proc SealedPatchOk {patch row} {
        if {[dict get $row encryption] ne "omemo"} { return 1 }
        if {"v2" ni [dict getdef $row omemo_profiles ""]} { return 1 }
        expr {"v2" in [dict getdef $patch omemo_profiles ""]}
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
        set moderated 0
        if {$ret ne ""} {
            set targetId [xsearch $ret -get @id]
            set moderated [llength [xsearch $ret moderated -ns urn:xmpp:message-moderate:1]]
            set by [xsearch $ret moderated -ns urn:xmpp:message-moderate:1 -get @by]
            set reason [xsearch $ret reason -get body]
            if {$moderated && $by eq "" && [IsRoomChatJid $chatJid]} {
                set by [LegacyModerator $chatJid $msgNode $targetId]
            }
        } elseif {[IsRoomChatJid $chatJid]} {
            set applyTo [lindex [xsearch $msgNode apply-to -ns urn:xmpp:fasten:0] 0]
            if {$applyTo eq ""} { return "" }
            set mod [lindex [xsearch $applyTo moderated -ns urn:xmpp:message-moderate:0] 0]
            if {$mod eq "" || [xsearch $mod retract -ns urn:xmpp:message-retract:0] eq ""} {
                return ""
            }
            set targetId [xsearch $applyTo -get @id]
            set moderated 1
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
            sender [$senders resolve $chatJid $msgNode] \
            moderated_by $by reason $reason moderated $moderated \
            encryption [OpenedBy $msgNode] \
            omemo_profile [dict getdef $msgNode omemo_profile ""] \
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

    # Who moderated $targetId by the legacy form beside the one of
    # message-retract:1: Prosody's mod_muc_moderation sends both in one
    # broadcast, and names the moderator in the legacy one alone. Only of the
    # same message, and only an occupant of this room; "" otherwise. The
    # <occupant-id/> such a broadcast carries at its top is the moderated
    # message's author's, no word on who moderated it.
    proc LegacyModerator {chatJid msgNode targetId} {
        set room [jid norm [jid bare [regsub {\?join$} $chatJid {}]]]
        foreach applyTo [xsearch $msgNode apply-to -ns urn:xmpp:fasten:0] {
            if {[xsearch $applyTo -get @id] ne $targetId} continue
            set mod [lindex [xsearch $applyTo moderated -ns urn:xmpp:message-moderate:0] 0]
            if {$mod eq "" || ![llength [xsearch $mod retract -ns urn:xmpp:message-retract:0]]} continue
            set by [xsearch $mod -get @by]
            if {$by ne "" && [jid valid $by] && [jid resource $by] ne ""
                    && [jid norm [jid bare $by]] eq $room} { return $by }
        }
        return ""
    }

    # Whether a retraction (ParseRetraction's dict) may tombstone a stored
    # row. In a room: the room's moderated broadcast (from its bare jid), or
    # an occupant retracting its own message (XEP-0424 in a groupchat), known
    # by its XEP-0421 occupant-id as a correction is -- a nick is not an
    # identity; in a room without occupant-ids by the nick of an occupant
    # live and present since the message came (SameAuthor), and its
    # history and archive leave only moderation. In a
    # PM the partner retracts its own row, known as a correction's author is,
    # and we ours; in 1:1 the sender.
    # The room's moderation lands only on the row the room's stanza-id
    # names, its own or a correction's of it (message_alias): an origin-id
    # equal to that id is an occupant's choice and names nothing of the
    # room's.
    method RetractionAllowed {chatJid r row} {
        # An OpenPGP row (openpgp.tcl, or a 1.3 beta's Delta Chat row; encryption
        # openpgp) is retracted only by a retraction that came encrypted
        # itself and, when the row was signed, signed by the same key: a
        # cleartext <retract/> or one from another key does not hide it. Our own
        # retraction is applied locally, never through here.
        if {[dict get $row encryption] eq "openpgp"} {
            if {[dict getdef $r encryption ""] ne "openpgp"} { return 0 }
            set fp [dict get $row sender_fp]
            if {$fp ne "" && [dict getdef $r sender_fp ""] ne $fp} { return 0 }
        }
        set rawFrom [dict get $r from]
        set targetFrom [dict get $row from_jid]
        set targetOwn [expr {[dict get $row own_id] ne ""}]
        if {[IsRoomChatJid $chatJid]} {
            if {[jid resource $rawFrom] eq ""} {
                # The room's moderation (XEP-0425): from its bare jid, and
                # saying so (<moderated/>); always in the clear, the room's
                # own word.
                if {![dict getdef $r moderated 0]} { return 0 }
                set targetId [dict get $r target_id]
                if {[dict get $row server_id] eq $targetId} { return 1 }
                set orig [$messagestore aliasOf $chatJid $targetId]
                return [expr {$orig ne "" && $orig in [list [dict get $row server_id] \
                    [dict get $row origin_id] [dict get $row own_id]]}]
            }
            return [expr {[$senders mayChange $chatJid [dict get $r sender] \
                [$senders rowOccupant $chatJid $row] $targetFrom $targetOwn \
                [dict get $row timestamp]] && [SealedRetractionOk $r $row]}]
        }
        if {![SealedRetractionOk $r $row]} { return 0 }
        if {[IsMucChatJid $chatJid]} {
            # A PM: the partner retracts its own row and we ours, by the rule
            # a correction goes by (mayChange): the occupant the room
            # vouches for, whoever holds the nick by now; the nick where it
            # vouches for nobody.
            return [$senders mayChange $chatJid [dict replace [dict get $r sender] from $rawFrom] \
                [$senders rowOccupant $chatJid $row] $targetFrom $targetOwn [dict get $row timestamp]]
        }
        return [expr {[jid norm [jid bare $rawFrom]] eq [jid norm [jid bare $targetFrom]]}]
    }

    # Whether an author's own retraction $r came as its sealed target $row
    # requires (since 1.4.0). A row opened under OMEMO 2 takes only a
    # retraction that opened under OMEMO 2 too: its <retract/> inside the
    # envelope, where the sender's device puts it (XEP-0420 section 9),
    # so a server cannot hide a sealed message with a <retract/> of its
    # own; the bare copy beside a sealed one (retract_hint) is the same
    # stanza, read from inside. A row opened under 0.3 takes the 0.3 form
    # (the fallback text sealed, the <retract/> beside an envelope that
    # opened to the sender's device: outside.tcl LEGACY_PATCHES) and, for
    # the 0.3 clients that send it with no ciphertext at all, the clear
    # form too: 0.3 seals no <retract/>, so it proves nothing there either
    # way. Other rows are not held to it: a clear row, a Matrix or
    # Telegram gateway's (its redactions come from the gateway), OTR and
    # MTProto (their own paths), and `mls`, a 1.3 beta's leftover that
    # nothing writes any more. A row once read under OMEMO 2 keeps that
    # profile through a later correction (messagestore applyEditAt). Rows
    # read under 0.3 stay retractable by a clear <retract/>, which the
    # server can write too, by design (Dino, Gajim and Monal send nothing
    # else); and a 0.3-only device's retraction of a message its sender's
    # OMEMO 2 device sent reaches no libtacky reader. The same rule holds
    # an XEP-0482 answer to a call invite (ApplyCallVerdict, issue #96).
    # A row read under OpenPGP takes only what came under OpenPGP, signed
    # when the row was: anyone can encrypt to our key.
    proc SealedRetractionOk {r row} {
        if {[dict get $row encryption] eq "openpgp"} {
            return [expr {[dict getdef $r encryption ""] eq "openpgp"
                && ([dict get $row sender_fp] eq "" || [dict getdef $r sender_fp ""] ne "")}]
        }
        if {[dict get $row encryption] ne "omemo"} { return 1 }
        if {"v2" ni [dict getdef $row omemo_profiles ""]} { return 1 }
        expr {[dict getdef $r encryption ""] eq "omemo" && [dict getdef $r omemo_profile ""] eq "v2"}
    }

    # Apply a `reaction` verdict to the store and, when the target
    # message is present locally, emit a <Reactions> refreshing its aggregated
    # reactions. Shared by the live and every MAM dispatch path.
    method ApplyReactionVerdict {chatJid verdict} {
        if {[dict get $verdict is_own] && [$changes outranks $chatJid $verdict]} return
        set targetTs [$messagestore applyReaction $chatJid \
            [dict get $verdict target_id] [dict get $verdict sender_id] \
            [dict get $verdict sender_label] [dict get $verdict is_own] \
            [dict get $verdict emojis] [dict getdef $verdict order_ts [dict get $verdict timestamp]] \
            [dict getdef $verdict clock server] [$self SameReactors $chatJid $verdict] \
            [dict getdef $verdict seal ""]]
        if {$targetTs eq ""} return
        $self EmitReactionPatch $chatJid $targetTs
    }

    # The other ids a room's reactor set reactions on the same message
    # under, by the real JID the room paired with each (muc SameOccupant):
    # the new set replaces those too.
    method SameReactors {chatJid verdict} {
        if {![IsRoomChatJid $chatJid] || [dict get $verdict is_own]} { return {} }
        set me [dict get $verdict sender_id]
        set room [jid bare [regsub {\?join$} $chatJid {}]]
        lmap id [$messagestore reactorsOf $chatJid [dict get $verdict target_id]] {
            if {$id eq $me || ![$client muc SameOccupant $room $me $id]} continue
            set id
        }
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
        set heldRow [$messagestore rowAt $chatJid $rowTs]
        # Older than a correction of ours the server has not yet: a revision
        # alone.
        if {[dict getdef $verdict clock server] eq "server" && [dict get $heldRow own_id] ne ""} {
            if {[$changes editAfter $chatJid [dict get $heldRow own_id] [dict get $verdict timestamp]]} {
                $messagestore editPassed $chatJid $rowTs [dict get $verdict timestamp]
            }
        }
        lassign [$self CorrectedMentions $chatJid $verdict $heldRow] mentions namesUs reply
        set quiet 1
        if {[$self QuickOnlyEdit $chatJid $rowTs $verdict $columns]} {
            # XEP-0439: a bot editing its keyboard, its words as they were,
            # is no revision of what was said and does not mark it edited.
            set targetTs [$messagestore applyQuickAt $chatJid $rowTs \
                [dict get $columns quick] [dict getdef $verdict order_ts [dict get $verdict timestamp]] \
                [dict getdef $verdict clock server]]
        } else {
            set targetTs [$messagestore applyEditAt $chatJid \
                $rowTs [dict get $verdict new_body] \
                [dict get $verdict raw_xml] [dict getdef $verdict order_ts [dict get $verdict timestamp]] \
                [dict create encryption [dict get $verdict encryption] \
                    sender_fp [dict get $verdict sender_fp] \
                    omemo_profiles [dict getdef $verdict omemo_profiles ""] \
                    columns [dict replace $columns mentions $mentions] \
                    norevision [dict getdef $verdict norevision 0] \
                    reply_fallback [dict getdef $verdict reply_fallback 1] reply $reply \
                    {*}[if {[dict exists $verdict spoiler]} {list spoiler [dict get $verdict spoiler]}] \
                    tie_wins [$self EditTieWins $chatJid $rowTs]] \
                [dict getdef $verdict clock server]]
            if {$targetTs ne ""} { $archivepage edit $chatJid $rowTs }
            set quiet [expr {$targetTs eq ""}]
        }
        # A room's correction says whether the message names us now: the
        # row follows it (a mention added or taken away counts or stops
        # counting among the unread mentions). A peer's correction that came
        # long after the message, or changed much of it, or names us where
        # it did not, makes a row already read unread again (UnreadAgain).
        if {!$quiet} {
            set newly [expr {$namesUs eq "1" && ![dict get $heldRow mentions_me]}]
            if {$namesUs ne "" && [$messagestore setMentionsMe $chatJid $rowTs $namesUs]} {
                $client emit message <OwnRead> -jid $chatJid \
                    -timestamp [dict get [$messagestore ownRead $chatJid] read_ts]
            }
            $self UnreadAgain $chatJid $heldRow $verdict $newly [expr {$namesUs eq "0"}]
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
            $self ApplyPendingPatches $chatJid $rowTs $aliases [dict getdef $verdict fresh 0]
        }
    }

    # The mentions of the row $heldRow (as it is before) once the correction
    # $verdict is applied, whether it names us then, and the reply it is by
    # the correction's word, as {mentions B {id to}}: {id to} empty when it
    # has no <reply/>, B by a message's rule (MentionsMe), "" where that is not asked (a 1:1
    # chat, our own message, an invitation) or cannot be told (a room we
    # have no nick in). Read off the correction's stanza when it is applied,
    # not when it came: one that waited for its room's disco#info
    # (RetryAwaitingPatch) or for its message is read as the room vouches
    # then, and against the message it changes.
    #
    # Many clients send a correction with the new text and <replace/> alone.
    # So one with no mention marked keeps the message's own whose words the
    # new text still has (KeptMentions), and one with no <reply/> is still
    # the reply the message was; one with a <reply/> is that reply from then
    # on, on the row too, so the next with none does not undo it.
    method CorrectedMentions {chatJid verdict heldRow} {
        set held [dict get $heldRow mentions]
        set invite [dict get $heldRow invite]
        if {$invite ne "" && [dict getdef $invite kind ""] ne "meeting"} { return [list $held "" {}] }
        set body [dict get $verdict new_body]
        set marked {}
        set mentions {}
        set replyId ""
        set replyTo ""
        set node [RawNode [dict getdef $verdict raw_xml ""]]
        if {$node ne ""} {
            lassign [reply::parse $node] replyId replyTo
            set wireBody [xsearch $node body -get body]
            # Onto the words kept: past the fallback spans, then to where
            # these begin in what is left (ParseCorrection also cuts a quote
            # its sender did not mark, and what stands after the words).
            foreach fors {{urn:xmpp:reply:0 https://ns.another.im/spans/0} urn:xmpp:reply:0 {}} {
                set fb [reply::fallback_ranges $node $wireBody $fors]
                set rest [reply::strip_ranges $wireBody $fb]
                set at [expr {[string length $rest] - [string length $body]}]
                if {$at < 0 || [string range $rest $at end] ne $body} {
                    set at [expr {[string equal -length [string length $body] $body $rest] ? 0 : -1}]
                }
                if {$body ne "" && $at >= 0} break
            }
            set marked [$self MessageMentions $chatJid $node $wireBody $fb]
            foreach m $marked {
                if {[dict get $m end] > 0} {
                    dict incr m begin -$at
                    dict incr m end -$at
                    if {$at < 0 || [dict get $m begin] < 0
                            || [dict get $m end] > [string length $body]} continue
                }
                lappend mentions $m
            }
        }
        if {![llength $marked]} {
            set mentions [KeptMentions [dict get $heldRow body] $body $held]
            set marked $mentions
        }
        set reply [if {$replyId ne ""} {list $replyId $replyTo}]
        if {$replyId eq ""} { set replyId [dict get $heldRow reply_id] }
        if {![IsRoomChatJid $chatJid] || [dict get $heldRow own_id] ne ""
                || [dict getdef [dict getdef $verdict sender {}] is_own 0]
                || [$senders myNick [regsub {\?join$} $chatJid {}]] eq ""} {
            return [list $mentions "" $reply]
        }
        list $mentions [$self MentionsMe $chatJid $body "" \
            [jid resource [dict getdef [dict getdef $verdict sender {}] from ""]] $marked $replyId] $reply
    }

    # Whether a correction of the row at $rowTs changes its XEP-0439
    # actions and responses alone: the same words, no content of another
    # kind, no spans where the row had none, and either side offering some.
    # --- Unread again (docs/corrections.md) -----------------
    # XEP-0308 sets no limit on what a correction changes or when. A peer's
    # correction is applied in place whenever it comes (ApplyEditVerdict),
    # and one that matters to a reader who has read the message already
    # makes the row unread again: counted among the chat's unread, opened
    # on as the first unread is, until it is read here (mark_own_read
    # naming it). It matters when it
    #   mention: names us where the message did not (a mention of us, a
    #            reply to ours; MentionsMe), a room's alone; such a row
    #            counts among the chat's unread mentions too, or
    #   late:    is stamped more than `edit_attention_minutes` (an
    #            installation setting, 60 by default, 0 for never) after the
    #            message, or
    #   changed: is a rewrite (ChangedMuch): more than
    #            `edit_attention_percent` (30 by default, 0 for never) of the
    #            longer text by edit distance, or other numbers, or a
    #            negation more or less.
    # Only `mention` is a mention: a late or changed row is no mention
    # however the message named us before (the app's issue #287: an old
    # message edited in a room on mentions only rang and showed "@").
    # Both times are the server's or ours, never the sender's (stamps.tcl,
    # the archive's stamp). Nothing of it leaves this device: the read
    # point (chat_own_read, XEP-0490) does not move and no marker is sent.
    # A row unread again as `mention` that a later correction names us in no
    # more is `late` or `changed` from then on, against what was read, or
    # read again when it is neither.
    # Never: our own message or correction; a row still unread (above the
    # read point: it is read as it is now; one a correction names us in now
    # is told, notify.tcl OnUnreadAgain, and counted by its mentions_me; not
    # one just stored, `fresh`, whose own alert is still to come); a
    # correction stamped at or before the read point (what a later read,
    # here or on another device of ours, has passed: an archive's old
    # corrections on a new device); one that is no revision (a live place's
    # move, a poll's tally, a keyboard) or lost to a newer one.

    # The installation settings above, as {windowUs percent}.
    method EditAttention {} {
        set min [tacky_setting_get $client edit_attention_minutes 60]
        if {![string is double -strict $min] || $min < 0} { set min 60 }
        set pct [tacky_setting_get $client edit_attention_percent 30]
        if {![string is double -strict $pct] || $pct < 0} { set pct 30 }
        list [expr {wide($min * 60000000)}] $pct
    }

    # $heldRow is the row as it was before the correction $verdict was
    # applied to it; $newly whether the correction names us where the row
    # did not, $names_none whether it is known to name us not (ApplyEditVerdict).
    method UnreadAgain {chatJid heldRow verdict newly names_none} {
        if {$heldRow eq "" || [dict get $heldRow own_id] ne ""} return
        if {[dict getdef [dict getdef $verdict sender {}] is_own 0]} return
        if {[string is true -strict [dict getdef $verdict norevision 0]]} return
        set rowTs [dict get $heldRow timestamp]
        set ts [dict get $verdict timestamp]
        set readTs [dict get [$messagestore ownRead $chatJid] read_ts]
        if {$ts <= $readTs} return
        if {$rowTs > $readTs} {
            # Unread still: no mark, but the message that told nothing (a
            # room on mentions only) names us now.
            if {$newly && ![dict getdef $verdict fresh 0]} {
                $client bus publish message:<UnreadAgain> -jid $chatJid -timestamp $rowTs \
                    -at $ts -reason mention -mention 1 -unread 1 \
                    -archive [dict getdef $verdict archive 0]
            }
            return
        }
        lassign [$self EditAttention] windowUs percent
        set reason ""
        if {$newly} {
            set reason mention
        } elseif {$windowUs > 0 && $ts - $rowTs > $windowUs} {
            set reason late
        } elseif {$percent > 0 && [ChangedMuch [dict get $heldRow body] \
                [dict get $verdict new_body] $percent]} {
            set reason changed
        }
        if {$names_none && [dict get $heldRow unread_again] eq "mention"} {
            # What was read is the form at the read point; not kept
            # (preserve_history off), the row stays unread again.
            if {$reason eq "" && $percent > 0} {
                set read [$messagestore bodyAsOf $chatJid $rowTs $readTs]
                if {![llength $read] || [ChangedMuch [lindex $read 0] \
                        [dict get $verdict new_body] $percent]} { set reason changed }
            }
            $messagestore lowerUnreadAgain $chatJid $rowTs $reason
            $client emit message <OwnRead> -jid $chatJid -timestamp $readTs
            return
        }
        if {$reason eq ""} return
        if {![$messagestore setUnreadAgain $chatJid $rowTs $reason]} return
        jlog debug "edit $chatJid: the row at $rowTs is unread again ($reason)"
        $client bus publish message:<UnreadAgain> -jid $chatJid -timestamp $rowTs \
            -at $ts -reason $reason -mention $newly
        $client emit message <OwnRead> -jid $chatJid -timestamp $readTs
    }

    # Whether $new is a rewrite of $old rather than a fix: other numbers in
    # it, a negation more or less, or an edit distance above $percent of
    # the longer text. Case and runs of white space do not count. Words
    # added at the end alone are no rewrite (an answer written as it
    # comes, a line added to a list).
    proc ChangedMuch {old new percent} {
        set a [string tolower [regsub -all {\s+} [string trim $old] " "]]
        set b [string tolower [regsub -all {\s+} [string trim $new] " "]]
        if {$a eq $b} { return 0 }
        if {$a ne "" && [string equal -length [string length $a] $a $b]} { return 0 }
        if {[lsort [regexp -all -inline {\d+(?:[.,:]\d+)*} $a]]
                ne [lsort [regexp -all -inline {\d+(?:[.,:]\d+)*} $b]]} { return 1 }
        if {[Negations $a] != [Negations $b]} { return 1 }
        set longer [expr {max([string length $a], [string length $b])}]
        expr {[EditDistance $a $b] * 100.0 / $longer > $percent}
    }

    # How many negations $text holds, by a short list of the words of the
    # languages the hosts are written in (en, ru, uk, et, es): enough to
    # see "can" become "cannot", not a parser.
    proc Negations {text} {
        set n [regexp -all {n't\M|n’t\M} $text]
        foreach w [regexp -all -inline {[[:alpha:]]+} $text] {
            if {$w in {not no never cannot neither nor не ни нет ні ані ei ära mitte nunca ni tampoco jamás}} {
                incr n
            }
        }
        return $n
    }

    # The Levenshtein distance of two strings, the common start and end
    # left out first (a fix changes a few characters in the middle; an
    # answer streamed as corrections only grows). Bounded: past 250,000
    # cells of characters (two middles of 500 each) it is an estimate, the
    # characters of the words one side holds and the other does not.
    proc EditDistance {a b} {
        set la [string length $a]
        set lb [string length $b]
        set p 0
        set m [expr {min($la, $lb)}]
        while {$p < $m && [string index $a $p] eq [string index $b $p]} { incr p }
        set q 0
        while {$q < $m - $p
                && [string index $a end-$q] eq [string index $b end-$q]} { incr q }
        set a [string range $a $p end-$q]
        set b [string range $b $p end-$q]
        set la [string length $a]
        set lb [string length $b]
        if {$la == 0 || $lb == 0} { return [expr {max($la, $lb)}] }
        if {$la * $lb <= 250000} { return [Levenshtein [split $a ""] [split $b ""]] }
        # The words one side has and the other has not, each as often as it
        # has it more: the longer of the two sides' share, in characters.
        set count {}
        foreach w [split $a " "] { dict incr count $w }
        foreach w [split $b " "] { dict incr count $w -1 }
        set gone 0
        set come 0
        dict for {w n} $count {
            if {$n > 0} {
                incr gone [expr {$n * ([string length $w] + 1)}]
            } elseif {$n < 0} {
                incr come [expr {-$n * ([string length $w] + 1)}]
            }
        }
        expr {min(max($la, $lb), max($gone, $come))}
    }

    proc Levenshtein {x y} {
        set prev {}
        set ny [llength $y]
        for {set j 0} {$j <= $ny} {incr j} { lappend prev $j }
        set i 0
        foreach cx $x {
            incr i
            set cur [list $i]
            set left $i
            set j 0
            foreach cy $y {
                set diag [lindex $prev $j]
                incr j
                set up [lindex $prev $j]
                set v [expr {$cx eq $cy ? $diag : 1 + min($diag, $up, $left)}]
                lappend cur $v
                set left $v
            }
            set prev $cur
        }
        lindex $prev end
    }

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
        # The same retraction again (an archive keeps a room's broadcast of
        # it beside the tombstone, and a page is read more than once): told
        # only when it brings who moderated, or why, to a row naming nobody
        # (messagestore applyRetractAt).
        set row [$messagestore rowAt $chatJid $rowTs]
        set known [expr {$row ne "" && [dict get $row retracted]
            && ([dict get $row moderated_by] ne "" || ($by eq "" && $reason eq [dict get $row retract_reason]))}]
        set targetTs [$self Retract $chatJid $rowTs [dict get $verdict timestamp] $by $reason]
        # Taken back by this one, whatever becomes of ours that waits.
        if {$row ne "" && [dict get $row own_id] ne ""} {
            $changes takenBack $chatJid [dict get $row own_id] [dict getdef $verdict ours ""]
        }
        if {$targetTs eq "" || $known} return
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
        dict remove $verdict verdict pending timestamp fresh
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
            # Our word to a stranger is the yes to theirs.
            if {[dict get $row own_id] ne "" && ![IsMucChatJid $chatJid] && [$strangers remembers $chatJid]} {
                tacky::clock after idle [list catch [list $strangers ask $chatJid]]
            }
            if {$caption} { set row [$messagestore rowAt $chatJid $ts] }
            if {$patches} {
                $self ApplyPendingPatches $chatJid $ts $ids 1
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
    # dict: own_id occupant_id from_jid encryption omemo_profiles
    # sender_fp) may attach to the stored row $target: ours to ours; in a
    # room the same XEP-0421 occupant id, and in a room that vouches for
    # none (neither carries one) the same nick (weaker, so only where there
    # is nothing better); in a room's private chat the same occupant; in a
    # 1:1 the same bare JID. An encrypted target (OMEMO or Matrix) takes
    # only an attachment in its own encryption, from the device that sent
    # it when known, and one read under OMEMO 2 only an attachment opened
    # under OMEMO 2 (SealedPatchOk).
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
                if {![$client muc SameOccupant [jid bare [regsub {\?join$} $chatJid {}]] $a $b]} { return 0 }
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
        if {$fp ni {"" backup} && ![KeyOfRow [dict get $cap sender_fp] $fp]} { return 0 }
        # Under OMEMO 2 the attachment's own: never a 0.3 pointer (issue #98).
        if {![SealedPatchOk $cap $target]} { return 0 }
        return 1
    }

    # The pending patches naming any of $ids, applied in arrival order to the
    # row at $ts (re-read for each: a correction changes what the next one
    # is checked against). One that fails its check is dropped, as it would
    # have been live. $fresh: the row was stored just now (OnInserted) and
    # its own alert is still to come (UnreadAgain).
    method ApplyPendingPatches {chatJid ts ids {fresh 0}} {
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
                    && ([dict exists $patch sender here_since] || ([dict exists $patch sender nick_since]
                        && [$senders rowOccupant $chatJid $row] eq ""))} {
                jlog debug "patch $chatJid: a waiting $kind by a nick's tenure does not reach a later message"
                if {$kind eq "edit"} { $self FileRefusedEdit $chatJid $pts $patch }
                continue
            }
            switch -- $kind {
                edit {
                    dict set patch fresh $fresh
                    # One waiting for its room's disco#info (ParseCorrection)
                    # waits on while the answer is out, and is read as its
                    # author's once it is in.
                    if {[dict getdef $patch await_info 0]} {
                        $self RetryAwaitingPatch $chatJid $pts $patch
                        continue
                    }
                    if {![$self CorrectionAllowed $chatJid $patch $row]} {
                        if {[IsRoomChatJid $chatJid]} { $self FileRefusedEdit $chatJid $pts $patch }
                        continue
                    }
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

    # The corrections of a room that waited for its disco#info
    # (ParseCorrection's await_info), read again once it answered (muc
    # <RoomInfo>, OnMucRoomInfo): their author off the stanza they came in
    # as the room vouches now (resolveSender), then as any correction --
    # applied to their author's row, waiting for a row not stored yet,
    # a message of its own when no author is to be had or the row is not
    # theirs.
    method RetryAwaitingPatches {chatJid} {
        if {![$messagestore hasPendingPatches $chatJid]} return
        foreach p [$messagestore takeAwaitingPatches $chatJid] {
            lassign $p pts patch
            $self RetryAwaitingPatch $chatJid $pts $patch
        }
    }

    method RetryAwaitingPatch {chatJid pts patch} {
        set targetId [dict get $patch target_id]
        regsub {\?join$} $chatJid {} roomJid
        if {![catch {$client muc InfoAwaited [jid bare $roomJid]} awaited] && $awaited} {
            $messagestore addPendingPatch $chatJid $targetId edit $pts [dict remove $patch fresh]
            return
        }
        set node [RawNode [dict getdef $patch sender_xml ""]]
        if {$node eq ""} return
        if {[dict getdef $patch archived 0]} { dict set node archived 1 }
        set sender [$senders resolve $chatJid $node]
        set patch [dict remove $patch await_info sender_xml archived sender_key]
        dict set patch timestamp $pts
        if {![dict get $sender is_own] && [dict get $sender sender_id] eq ""} {
            $self FileRefusedEdit $chatJid $pts $patch
            return
        }
        dict set sender from [xsearch $node -get @from]
        dict set patch sender $sender
        lassign [$self PatchTarget $chatJid edit $patch] found row
        if {!$found} {
            $messagestore addPendingPatch $chatJid $targetId edit $pts \
                [PendingPatch $chatJid [dict set patch verdict edit]]
            return
        }
        if {$row eq ""} {
            $self FileRefusedEdit $chatJid $pts $patch
            return
        }
        dict set patch target_ts [dict get $row timestamp]
        # One an archive's page brought is left to the catch-up's alerts
        # (UnreadAgain) while one that will tell it runs, else told now.
        if {![$self RoomSyncing $chatJid] && [$self CatchupRun ""] eq ""} {
            dict unset patch archive
        }
        $self ApplyEditVerdict $chatJid $patch
    }

    # <Edited> carries a message's whole enriched row so the GUI redraws it
    # in place (edited body, the "(edited)" marker). Reserved for genuine
    # content changes; send-status and upload transitions go through <Status>,
    # retractions through <Retracted>.

    # What ends the words of an upload refused because its room did not say
    # what it is (upload_slot, upload_file: -onerror).
    typevariable ROOM_UNKNOWN "{MESSAGE ROOM_UNKNOWN}"

    # Whether anybody answers `admits` and `opens` (client/ask.tcl): asked
    # of every stanza, so not asked at all while nobody does.
    variable SomeoneAdmits 0
    variable SomeoneOpens 0
    method OnEnrolled {args} {
        set SomeoneAdmits [$client ask asked admits]
        set SomeoneOpens [$client ask asked opens]
    }
    # $node as the carriers let it in ("Carriers" Admit).
    method Admitted {chatJid node} {
        if {!$SomeoneAdmits} { return $node }
        $client ask of admits $chatJid $node
    }
    # A placeholder (carrier_waits) whose message opened: $node, what its
    # carrier made of the row's stanza, or "" for what is no row. The row is
    # opened in place, as the peek's sealed ones are (ApplyOpened); one that
    # says something now is told as history is, its chat's <CatchupDone>.
    # It moves to the time its carrier gives the message (CarrierAt).
    # A node that waits still changes nothing. 1 when it was opened. With
    # $tell 0 its caller tells of a batch at once (OpenedSome): 2 for one that
    # says something now.
    method OpenWaiting {chatJid ts node {tell 1}} {
        set row [$messagestore rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row unreadable] ne "waiting"} { return 0 }
        if {$node ne "" && [dict getdef $node carrier_waits 0]} { return 0 }
        set ids [list [dict get $row server_id] [dict get $row own_id] [dict get $row origin_id]]
        if {$node eq ""} {
            set inner [dict create verdict drop timestamp $ts]
        } else {
            dict set node archived 1
            set inner [$self Open $chatJid $node $ts $ids server 0 "" 1]
        }
        set said [$self ApplyOpened $chatJid [dict create verdict opened timestamp $ts \
            stored_ts $ts clock server inner $inner]]
        $self FlushRuns
        if {!$tell} { return [expr {$said ? 2 : 1}] }
        if {$said} {
            # Not one that opened to nothing shown (its timer had run out).
            if {[dict getdef [$messagestore rowAt $chatJid $ts] attached_ts 0] == 0} {
                $self MoveRow $chatJid $ts [$self CarrierAt $node $ts] 1
            }
            $self EmitTail $chatJid
            $client emit message <CatchupDone> -jid $chatJid -count 1
        }
        return 1
    }

    # A page of the archive read again for a chat's carrier, which was not
    # there when the page was first read: what is there already stays as
    # it is, the rest is filed as history. How many rows it brought.
    method FileAgain {chatJid mamResult} {
        lassign [$self IngestMamBatch $chatJid $mamResult] parsed toStore
        if {![llength $toStore]} { return 0 }
        set stored [$messagestore store $toStore]
        $self FlushRuns
        llength [dict get $stored inserted]
    }

    # $n rows of the chat opened in place say something now: history, told
    # as a catch-up is.
    method OpenedSome {chatJid n} {
        $self EmitTail $chatJid
        $client emit message <CatchupDone> -jid $chatJid -count $n
    }

    # Where a carrier's $node belongs that stands, or would, at $ts: its
    # carrier_at when that is earlier by a second at least (the times it is
    # made of have no fractions) and by a week at most, else $ts. Never
    # later, so a row told of is not told of again, and none is buried.
    method CarrierAt {node ts} {
        set at [dict getdef $node carrier_at ""]
        if {![string is entier -strict $at] || $at > $ts - 1000000 || $at < $ts - 604800000000} { return $ts }
        return $at
    }

    method SecretArchived {msgNode} {
        # Nearly none is: asked of the modules only where one may be.
        if {[string first ?OTR [xsearch $msgNode body -get body]] < 0 && ![HasTag $msgNode notice]} { return 0 }
        $client ask of secret $msgNode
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
        # No reply of ours that waits quotes it any more.
        $replies tidy
        # A retracted caption takes its words off its media row, which stays.
        set at [dict getdef [$messagestore rowAt $chatJid $targetTs] attached_ts 0]
        if {$at ne "" && $at != 0} {
            $self EmitMessagePatch $chatJid $at
            return
        }
        $client emit message <Retracted> -jid $chatJid -timestamp $targetTs \
            -moderated_by $moderatedBy -reason $reason
    }

    # What opened a node, as its row's `encryption`: `matrix` (matrix.tcl),
    # `openpgp` (openpgp.tcl), `omemo`, or "" for one that came in the
    # clear. An OpenPGP one says nothing of who sealed it, which anybody
    # can: what asks for a sealed message asks for `openpgp_sealed`, signed
    # by a key of the sender's we use. Flags on the node dict alone, never serialised, so no peer can
    # set them.
    proc OpenedBy {node} {
        expr {[dict exists $node matrix_decrypted] ? "matrix"
            : [dict exists $node openpgp_decrypted] ? "openpgp"
            : [dict exists $node decrypted] ? "omemo" : ""}
    }

    # The hashes a share advertised for its file (XEP-0300 in its XEP-0446
    # or XEP-0385 metadata) go to the file module, which checks the bytes
    # against them when they are downloaded (hashes.tcl, ExpectHashes); the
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
    # check (base/bob.tcl's fetch). Only when the sender is one whose files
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
        foreach key {decrypted matrix_decrypted openpgp_decrypted omemo_sealed omemo_unreadable unreadable} {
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
                if {![$client ask asked thumbs]} { set targetId "" }
                if {$targetId ne ""} {
                    set att [lindex [$client ask of thumbs $chatJid [list $att] $rawFrom \
                        [$senders occupantOf $msgNode] $targetId [NormalizeAuthorJid $chatJid $rawFrom] $idx] 0]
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
        # A carrier's part of a message ("Carriers"): the file itself, at rest
        # already, and the words that belong to it.
        set files [dict create]
        set words ""
        if {[dict exists $msgNode carrier_files]} {
            foreach att [ExtractSfsAttachments $msgNode] {
                if {[dict getdef $att sfs_id ""] ne "" && [dict get $att url] ne ""} {
                    dict set files [dict get $att sfs_id] $att
                }
            }
            set words [xsearch $msgNode body -get body]
        }
        if {[llength $sources] == 0 && ![dict size $files] && $words eq ""} { return "" }
        set sender [$senders resolve $chatJid $msgNode]
        set rawFrom [xsearch $msgNode -get @from]
        set author [dict create own_id [expr {[dict get $sender is_own] ? "own" : ""}] \
            occupant_id [$senders occupantOf $msgNode] \
            from_jid [NormalizeAuthorJid $chatJid $rawFrom] \
            encryption [OpenedBy $plainNode] \
            omemo_profiles [dict getdef $plainNode omemo_profile ""] \
            sender_fp [dict getdef $plainNode sender_fp ""]]
        set v [dict create target_id $targetId sources $sources files $files words $words author $author \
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
            if {[dict getdef $att url ""] eq "" && $sfsId ne "" && [dict exists $verdict files $sfsId]
                    && ![dict get $row retracted]} {
                # The file's own name, type and size, not those announced.
                set att [dict get $verdict files $sfsId]
                set changed 1
            } elseif {[dict getdef $att url ""] eq "" && $sfsId ne "" && [dict exists $sources $sfsId]} {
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
        set words {}
        if {[dict getdef $verdict words ""] ne "" && [dict get $row body] eq "" && ![dict get $row retracted]} {
            set words [list -body [dict get $verdict words]]
            set changed 1
        }
        if {!$changed} return
        $messagestore setP2pRow $chatJid [dict get $row timestamp] -attachments $atts {*}$words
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
        if {[$sealing mustEncrypt $chatJid] || [$sealing encryptsNow $chatJid [dict get $row own_id]]} {
            error "late sources: the chat is encrypted now"
        }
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
        set nick [$senders myNick $room]
        if {$nick eq "" || $senderNick eq $nick} { return 0 }
        set myBare [jid norm [jid bare [$client cget -jid]]]
        set me [list $myBare [jid norm $room]/$nick]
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
                # (in a MUX channel not joined yet, its room's word on our id)
                if {[$senders isMine $room $occ] || ($occ ne "" && [$client ask of ownOccupant $room] eq $occ)} {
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
        $senders isMine $room [dict get $row occupant_id]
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

# The pure procs, by what they read and write: no state, and called by their
# bare names here and in the other modules. One XEP a file.
foreach part {
    bounded.tcl chatjid.tcl stanzas.tcl ids.tcl occupantid.tcl markers.tcl
    reactions.tcl retractions.tcl envelopes.tcl
    content/words.tcl content/fallback.tcl
    content/mentionuri.tcl content/references.tcl content/mentions.tcl content/mentionspans.tcl
    content/attachments.tcl content/sfs.tcl content/sims.tcl content/oob.tcl
    content/filemetadata.tcl content/thumbnails.tcl content/bobdata.tcl content/animation.tcl
    content/directfile.tcl content/captions.tcl content/forwards.tcl content/stickershare.tcl
    content/location.tcl content/spoilers.tcl content/silent.tcl
    content/quickresponses.tcl content/webappmarks.tcl
    content/invitations.tcl content/callinvites.tcl content/owncontent.tcl
} {
    source [file join [file dirname [info script]] message $part]
}
unset part

# The module's parts, each a type of its own that the constructor installs
# (the type's namespace is there by now, for a part's `namespace path`).
source [file join [file dirname [info script]] message kept.tcl]
source [file join [file dirname [info script]] message changes.tcl]
source [file join [file dirname [info script]] message writers.tcl]
source [file join [file dirname [info script]] message sealing.tcl]
source [file join [file dirname [info script]] message sealedonly.tcl]
source [file join [file dirname [info script]] message shares.tcl]
source [file join [file dirname [info script]] message replies.tcl]
source [file join [file dirname [info script]] message roompace.tcl]
source [file join [file dirname [info script]] message roomlost.tcl]
source [file join [file dirname [info script]] message compose.tcl]
source [file join [file dirname [info script]] message sending.tcl]
source [file join [file dirname [info script]] message lobby.tcl]
source [file join [file dirname [info script]] message sealedsignals.tcl]
source [file join [file dirname [info script]] message tickwait.tcl]
source [file join [file dirname [info script]] message files forwarding.tcl]
source [file join [file dirname [info script]] message files stickercopy.tcl]
source [file join [file dirname [info script]] message files followups.tcl]
source [file join [file dirname [info script]] message files albums.tcl]
source [file join [file dirname [info script]] message files directs.tcl]
source [file join [file dirname [info script]] message files httpupload.tcl]
source [file join [file dirname [info script]] message files hostupload.tcl]
source [file join [file dirname [info script]] message roominvites.tcl]
source [file join [file dirname [info script]] message callanswers.tcl]
source [file join [file dirname [info script]] message callrows.tcl]
source [file join [file dirname [info script]] message tidying.tcl]
source [file join [file dirname [info script]] message chatthreads.tcl]
source [file join [file dirname [info script]] message searches.tcl]
source [file join [file dirname [info script]] message pages.tcl]
source [file join [file dirname [info script]] message chatstates.tcl]
source [file join [file dirname [info script]] message content parse.tcl]
source [file join [file dirname [info script]] message sync syncs.tcl]
source [file join [file dirname [info script]] message sync walkstarts.tcl]
source [file join [file dirname [info script]] message sync unreadspans.tcl]
source [file join [file dirname [info script]] message sync accountwalk.tcl]
source [file join [file dirname [info script]] message sync roomwalks.tcl]
source [file join [file dirname [info script]] message sync chatpeek.tcl]
source [file join [file dirname [info script]] message sync archivepage.tcl]
source [file join [file dirname [info script]] message strangers.tcl]
source [file join [file dirname [info script]] message unlisted.tcl]
source [file join [file dirname [info script]] message pmchats.tcl]
source [file join [file dirname [info script]] message stamps.tcl]
source [file join [file dirname [info script]] message sender.tcl]
