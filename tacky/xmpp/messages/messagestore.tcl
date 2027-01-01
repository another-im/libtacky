# Overview
#
# The local sparse cache, and we track which spans are
# known-contiguous and which are gaps (holes).  Server doesn't tell us
# what ids are assigned to outgoing messages and keeps us guessing, so
# the outgoing messages don't participate in contiguity logic until we
# happen to get them back in a mam page.

# Why the cache can have holes: if the user was away for a long time,
# they re-open the app, and instead of fetching all history ever we
# fetch it starting from latest, and we'll stop at a threshold to
# not fetch everything ever. Therefore there's a disconnect there - a
# hole, which we mark with a special message table entry with
# kind=hole. Also - we may jump to date in the past (the user may
# intentionally fetch a disconnected region). Also - we can do server
# search - and all results in it are sparse.

# === The three server-relationship fields ===
#
# Distinct, not redundant - each answers a different question:
#
#   kind           is this row a real message or a gap-marker?
#                  'message' | 'hole'. A hole carries only timestamp +
#                  chat_jid; see Holes.
#   server_id      XEP-0359 stanza-id - empty until the server
#                  hands us one.
#   server_status  does the server have this exact message?
#                  '' = yes (incoming, MAM, carbon, or a confirmed send);
#                  'pending'/'uploading'/'failed' = our outgoing message,
#                  server state not yet known.
#
# server_id != '' implies server_status == '', but not the reverse: a send
# confirmed by SM ack is on the server ('') with no archive id yet, until
# the archive's copy of it comes back (reconcile's $archivedOwn).
#
#   An outgoing message's server_status flips to "" by:
#     A. live echo / carbon
#     B. SM ack <a h='N'/>
#     C. MAM re-delivery

# === Contiguity ===
#
# Citizen predicate: kind='message' AND server_id != ''. Only citizens anchor
# holes and cursors; holes and pending sends (server_id='') are skipped by
# neighbour lookups, cursor selection, and dedup. A pending send still shows
# in `get` results; it joins contiguity once MAM gives it a server_id.
#
# === Holes ===
#
# A hole marks "unfetched history may exist here" - e.g. we page back from the
# newest message and stop at a threshold, leaving a gap below.
#   place:   `hole add $jid $direction $anchorTs`
#   remove:  `hole remove` (RSM-complete), `hole removeBetween` (post-MAM
#            sweep), `hole removeAboveArchived` (the same sweep for every
#            1:1 chat with an archived row, one statement), or implicitly
#            when `store` proves overlap with cache.
# Older/newer sense is positional, from where the hole's timestamp falls.
#
# === Pagination ===
#
# `get before`/`after`/`latest` return {messages bounded}; bounded=1 means a
# hole truncated the queried side, so fall through to MAM. `get around`
# returns {messages anchor bounded_before bounded_after}. `get newest` is
# the chat's newest page whatever holes lie among its rows (bounded=1 when
# any does): what a chat opened while a catch-up covers it draws, the run
# filling the gaps behind it.
#

# === Storage ===
#
# Every operation below is SQL against the account's store, run through the
# sqlite3 command `tacky_store` hands out (`$store db`). The
# store is one connection per process, so a read here always sees the write
# before it; a call that reads and then writes on what it read (dedup then
# insert, compare then update) runs in one `transaction`, so a failure half
# way leaves nothing behind. What stays above the SQL is the shape of the
# results and the one enrichment step, RowToDict.
#
# `own_id=+$x`, with the plus: compared bare, a bound value stands against the
# '' of the partial index on own_id='' (chat_message_no_ids), and SQLite
# prepares the statement anew at every run, five times the cost of the lookup.
#
# Binding: a `$name` in a statement is the Tcl variable of the method running
# it (tclsqlite's rule); one that is unset binds NULL, which is how an
# optional filter is left out. Every timestamp and count goes through Int so
# it binds as an INTEGER rather than the text of a number.

tacky::type tacky_messagestore {
    # The account's tacky_store and its storage account id.
    option -store -default "" -readonly yes
    option -account -default "" -readonly yes
    # Optional: the client whose bus hears messagestore:<Inserted> after every
    # `store` that added rows. The chats module keeps its recency order from it.
    option -client -default "" -readonly yes
    # Optional: the command prefix that turns an invite row into its content
    # ({*}$cmd $row -> the content dict), message.tcl's InviteContent: what
    # an invite's state reads (the room's bookmark, the call's liveness) is
    # the client's, not the store's. Unset, an invite reads as text.
    option -invitecmd -default ""
    # Optional: the command prefix that says whether an OMEMO row's sender
    # device is one the user does not trust now ({*}$cmd $fromJid $senderFp
    # -> 0|1, omemo.tcl's senderUntrusted; for an OpenPGP row its occupant
    # id is a third word): Message.untrusted_sender, read
    # when the row is served, so a trust decision made since counts.
    option -sendertrustcmd -default ""
    # CHAT TS -> 1 for a row of ours whose encryption is not decided yet
    # (message.tcl lobby undecided): RowToDict says so beside the stamp.
    option -undecidedcmd -default ""

    variable store ""
    variable account ""
    # The store's sqlite3 command.
    variable db ""
    # Server stamps noted (noteArchiveTs) and not yet written: chat -> the
    # newest. Written in the next transaction that writes anyway (store, a
    # correction, a reaction), so a catch-up costs no write a message.
    variable Marks {}
    # How far below the row at its stamp a row older than it may go
    # (`store`, before_stored): the room a run of such rows with the one
    # stamp has to keep its order in. A millisecond, against the clocks'
    # five minutes a later copy is forgiven (message.tcl ResumeSkewUs).
    typevariable BelowRunUs 1000
    # How far apart two messages under one id of the sender's may be stamped
    # and be one: twelve hours, the longest night offline a server keeps an
    # unacked stanza through, or a sender an unacked send.
    typevariable SameIdUs 43200000000
    # Message.unreadable of a message refused because its sender's identity
    # key changed. Kept in fail_reason, `unreadable` left empty: that column
    # takes a row out of the unread, the previews and the alerts, and this
    # one is a warning that belongs in all of them. RowToDict says it.
    typevariable KEY_CHANGED key_changed
    # A chat with fewer unread than this is counted each time it is asked
    # (store/unread.tcl unreadTally).
    typevariable TallyKeptFrom 100
    # The faults met (Fault), every store's, oldest first, each a dict
    # {what W error E trace T}, FaultsMax at most (the oldest go): what a
    # harness reads and clears (TakeFaults) -- tacky_env fails the test
    # that met one, the fuzzers report each. Nothing in the library reads it.
    typevariable Faults {}
    typevariable FaultsMax 64

    # The parts (store/README.md), and the names each answers here.
    foreach {part names} {
        holes {
            {hole add} {hole remove} {hole removeBetween} {hole removeAboveArchived}
            citizenBetween {hole above} {hole list} HolesMoved
        }
        insert {
            store EphemeralRow relocate moveChat copyOf
        }
        paging {
            {get before} {get after} {get latest} {get newest} Page {get around} {get ids}
        }
        threads {
            hasThreads threads threadUnread markThreadRead threadSafeRead setThreadTitle
            threadTitles ThreadTitle threadRoot
        }
        fulltext {
            search
        }
        idlookup {
            resolveReply ownTargetTs markerTargetTs addAlias aliasesRow resolveTargetTs
            refTargetTs holdsAnyId serverIdTs stampTaken rowFacts rowAt wireIdAt idAt stampOf
            rowByTarget rowsByTarget aliasesOf aliasOf rowByOwnId ownStates
        }
        sendstates {
            markUploaded markUploadFailed setP2pRow clearFailReason failStaleP2pOffers
            markUploading failStaleUploads adoptScheduled pendingUploads confirmByOwnIds
            pendingChatsOf markRemoteStatus newestOwnTs newestReadOwnTs pendingSends
            retryPending unsend ackedUnseen markRoomShown roomShown EarlierAttempt setFailText ownIdChats markFailed
        }
        readpoints {
            hasReader noteReader readers markReadUpTo ownRead markOwnRead markTransferredRead
            readPointTs ownMarkerTs readPointTsMany
        }
        expiry {
            ephemeralFromStamp ephemeralNext ephemeralDue expireRow expired
        }
        unread {
            unreadTail unreadTally CountUnread countedLive LiveUnread liveUnreadable
            liveUnreadables unreadAgainTally firstUnreadAgain setUnreadAgain lowerUnreadAgain
            setMentionsMe clearUnreadAgain unreadAgainCounts unreadCount unreadTallies unreadMore
            mentionAt notifyPolicy notifyChats
            setNotifyPolicy dropNotifyPolicy
        }
        reactionrows {
            newestTsBetween PatchAfter applyReaction reactionPassed editPassed ownReactionSeal
            ownReactionClear reactorsOf ownReactions OwnSet reactionSets reactionsForMessage
        }
        pollrows {
            setPoll pollRows isPoll
        }
        pendingpatches {
            addPendingPatch takePendingPatches takeAwaitingPatches hasPendingPatches
            pendingPatchCount hasPendingIn
        }
        copies {
            demote endMark demoteSince knownArchiveId markArchivedOwn serverIdAuthor adoptArchiveId
            adoptArchiveIdNear idlessRows nameRow ownBetween hasArchived rearchivedCandidates
            reconcile
        }
        revisions {
            applyEdit applyEditAt editStateAt revertEditAt applyQuickAt applyRetract
            applyRetractAt retractStateAt revertRetractAt purgeKept KeepRevision revisions
            bodyAsOf HasRevisions
        }
        rowmarks {
            setAttach setLinkMetadata setRawXml setEncryption setSenderFp unlistedLines
            setOmemoProfiles
            setOmemoLeftOut
        }
        runs {
            dayBounds runOf isAbsorbed absorbedReason absorbUnreadable ReleaseCounted
            correctionBy uncountCorrections recountAbsorbed ResettleRun placeholderReason
            takeReleased settleRuns unreadableList foldPlaceholder RunToDict
        }
        placeholders {
            matrixOpened matrixRemarked matrixUnread matrixWaits matrixWaiting
            matrixPlaceholderText matrixHide sealedOpened sealedHide waitingRows waitingOver
            foreignRows foreignWaits foreignStays sealedRows
        }
        handover {
            TransferShut transferQuery transferChats transferHeld adoptTransferred
            adoptAllTransferred transferLookup
        }
        captionrows {
            captionText captionOf captionsOf foldCaption looseCaptions attachWaiting
            attachSourcesPending
        }
        removal {
            DropRow AppGone InfoRowsOf UnshownUrls showsUrl clearChat ClearDelete Scrub deleteRows dropFiles
            isDeleted deletedId archiveForeign archived attachmentLists omemoAttachmentLists
        }
        inviterows {
            inviteAt setInvite setInviteState invitesToRoom invitesById meetingRows newestInvite
            pendingInvite onlyDeclinedInvites roomSpoke pendingRoomInvites roomInvites inviteRows redactInvite
            selfInviteChats onlySelfInvites onlyRoomChatRows selfChallengeChats
            plainChatsOfRooms selfInviteRowsOf
        }
        mediarows {
            callLogged callsSince callRows mediaRows mediaCounts
        }
        chatrows {
            hasChat roomChats newestOfOccupant cleared peerOccupantId newestOfOthers
            oldestPeerAfter pmChatsOf ownChats nicksIn
            receivedSince hasOwn wentOut hasSaid tailRow ownActionRow WebappSender peerAppRow OtrOnly
            lastMessage MessageAt lastSubscriptionNotice lastMessages lastUnreadable
            lastUnreadables activity maxTimestamp minTimestamp authors authorsSince rows
            hasEncryption wasEncrypted count
        }
        cursors {
            newestInboundServerId inboundRowsBetween inboundMarkIds unstampedIdTs newestArchived
            newestUnder cursorServerId cursorRows archivedIdsBelow archivedIdOldest
        }
        dress {
            Dressed PageFacts RowToDict StorageError Fault RowToDictFull
        }
    } {
        component $part
        foreach name $names { delegate method $name to $part }
    }
    # Its key came and it is no message of its own: folded away too.
    delegate method matrixHandled to placeholders as matrixHide
    # part -> the options it takes beside its three.
    typevariable Parts {
        holes {-client}
        insert {-client}
        paging {}
        threads {}
        fulltext {}
        idlookup {}
        sendstates {-client}
        readpoints {-client}
        expiry {}
        unread {}
        reactionrows {}
        pollrows {}
        pendingpatches {}
        copies {}
        revisions {-client}
        rowmarks {}
        runs {}
        placeholders {}
        handover {}
        captionrows {}
        removal {-store}
        inviterows {}
        mediarows {}
        chatrows {-client}
        cursors {}
        dress {-client -invitecmd -sendertrustcmd -undecidedcmd}
    }

    destructor {
        dict for {part -} $Parts { catch { [set $part] destroy } }
    }

    constructor args {
        $self configurelist $args
        set store $options(-store)
        if {$store eq "" || $options(-account) eq ""} {
            error "tacky_messagestore needs -store and -account"
        }
        set account [Int $options(-account)]
        set db [$store db]
        KeepTallies $db
        dict for {part more} $Parts {
            set $part [tacky_messagestore_$part create $self.$part -ms $self -db $db -account $account \
                {*}[concat {*}[lmap o $more { list $o $options($o) }]]]
        }
    }

    # A row is filed under a chat: one under the empty chat JID is in no
    # chat a host can open, never shown, and was a catch-up's to bracket
    # with a hole at every connect (accountwalk.tcl PlaceReconnectHoles over
    # newestArchived). What asked for one is a bug of its caller's
    # (message history with no chat asked the account's whole archive and
    # filed it there, through 1.3.0-rc10): refused, {TACKY MESSAGESTORE
    # NO_CHAT}; a catch-up's result that meets it is a fault of its own
    # (message.tcl CatchupPage). The rows an older build filed so are moved
    # out once (storage.tcl, empty_chat_archived).
    proc NeedChat {what chatJid} {
        if {$chatJid eq ""} {
            return -code error -errorcode {TACKY MESSAGESTORE NO_CHAT} \
                "messagestore $what: a row needs a chat JID"
        }
    }

    # Run $script in the caller's frame inside one transaction: every write
    # it makes -- this store's, and any module's on the same connection
    # (omemo's sessions), whose own transactions nest as savepoints -- is
    # committed once at the end, or not at all if it raises. The store runs
    # WAL with synchronous=FULL, so each commit is an fsync: a catch-up
    # page committed message by message would pay one per row, which on a
    # phone's flash is most of the page (CatchupPage). A `return` in
    # $script commits and returns from the caller, as one in a script given
    # to the sqlite3 command's own `transaction` does.
    method transaction {script} {
        set code [catch {$db transaction [list uplevel 1 $script]} r o]
        # Rows told by <Inserted> inside it are not there: who keeps what
        # it was told reads the store again.
        if {$code == 1 && $options(-client) ne ""} { $options(-client) bus publish messagestore:<TakenBack> }
        if {$code == 2} { dict incr o -level }
        return -options $o $r
    }

    # Note a server stamp seen in $chatJid (the chat's mark moves forward
    # only). Kept in memory until the next write (FlushMarks).
    method noteArchiveTs {chatJid ts} {
        if {![string is entier -strict $ts]} return
        if {![dict exists $Marks $chatJid] || $ts > [dict get $Marks $chatJid]} {
            dict set Marks $chatJid [Int $ts]
        }
    }

    # Write the marks noted since the last write; called inside a
    # transaction that writes anyway.
    method FlushMarks {} {
        dict for {chatJid ts} $Marks {
            $db eval {INSERT INTO chat_archive_mark(account_id, chat_jid, ts)
                VALUES ($account, $chatJid, $ts)
                ON CONFLICT(account_id, chat_jid) DO UPDATE SET ts=max(ts, excluded.ts)}
        }
        set Marks {}
    }

    # The marks not yet written of a chat whose rows go, of every one with "".
    method forgetMarks {{chatJid ""}} {
        set Marks [expr {$chatJid eq "" ? {} : [dict remove $Marks $chatJid]}]
    }

    # A reaction whose target is not stored is kept for when it is, as a
    # pending correction is (addPendingPatch), and capped the same way: at
    # most MaxOrphanReactionsPerSender of one reactor's in a chat and
    # MaxOrphanReactions in all, the oldest going first. A contact, or an
    # occupant with an occupant-id, naming fresh ids would otherwise add a
    # row each that only clearChat removes. Run only when an orphan is filed.
    typevariable MaxOrphanReactions 500
    typevariable MaxOrphanReactionsPerSender 100

    # A correction or retraction whose target is not stored, kept for when it
    # is (message.tcl ApplyPendingPatches). At most MaxPendingPatches per
    # chat: past it the oldest go, as a correction to a message no page ever
    # brings is not worth keeping forever. And at most MaxPendingPerSender
    # of one sender's (the patch's `sender_key`, which message.tcl sets: a
    # room occupant's stable id, else its JID), the oldest going first, so
    # one occupant sending patches for ids nobody has cannot push everyone
    # else's out of the chat's 500. A patch with no sender_key (the room's
    # own moderation) counts towards the chat's cap only.
    typevariable MaxPendingPatches 500
    # The ids of a chat's expired ephemeral rows kept (expireRow).
    typevariable MaxGoneIds 256
    typevariable MaxPendingPerSender 100

    # The installation setting `preserve_history` is the master switch
    # (since 1.1.3 on by default, unset is on). On, a message is never
    # deleted: a correction or retraction does not lose what the message
    # said before it, each form a row of message_revision (storage.tcl
    # REVISION_SQL), the first one the form the row had when the first patch
    # came, and clearChat archives rows (message_archive). Off (`0`), a
    # correction overwrites, a retraction leaves only the tombstone (and
    # message.tcl Retract drops its files), clearChat deletes, and turning
    # it off purges what was kept (purgeKept, from installation.tcl SettingChanged
    # for the clients that exist and message.tcl's constructor sweep for one
    # built later).

    # Whether `preserve_history` is on: anything but `0`; with no client
    # (a store opened on its own) always.
    method preserving {} {
        if {$options(-client) eq ""} { return 1 }
        expr {[tacky_setting_get $options(-client) preserve_history 1] ne "0"}
    }

    # The account's bare JID, "" for a store with no client (a fixture).
    method OwnBare {} {
        if {$options(-client) eq "" || [catch {jid bare [$options(-client) cget -jid]} b]} { return "" }
        return $b
    }

    # Past so many rows stored since, authorsSince reads the chat whole.
    typevariable AuthorsSinceMax 4096

    # The faults met since the last call (Faults), and forgotten.
    typemethod TakeFaults {} {
        set out $Faults
        set Faults {}
        return $out
    }

}

# Its parts (store/README.md). The type's namespace is there by now.
foreach part {
    sql.tcl holes.tcl insert.tcl paging.tcl threads.tcl fulltext.tcl idlookup.tcl
    sendstates.tcl readpoints.tcl expiry.tcl unread.tcl reactionrows.tcl pollrows.tcl
    pendingpatches.tcl copies.tcl revisions.tcl rowmarks.tcl runs.tcl placeholders.tcl
    handover.tcl captionrows.tcl removal.tcl inviterows.tcl mediarows.tcl chatrows.tcl
    cursors.tcl dress.tcl
} {
    source [file join [file dirname [info script]] store $part]
}
unset part

# The words of a search query. A word with nothing alphanumeric in it indexes
# to no token, so it can only make the query unparseable.
proc search_query_words {query} {
    lmap w [regexp -all -inline {\S+} $query] {
        if {![regexp {[[:alnum:]]} $w]} continue
        set w
    }
}

# FTS5 expression matching every query word by prefix. Quoting each word (and
# doubling any quote of its own) is what keeps `AND`, a stray bracket and the
# rest of the query syntax as text to match rather than operators to obey.
proc fts_match_expr {query} {
    join [lmap w [search_query_words $query] {
        format {"%s"*} [string map {\" \"\"} $w]
    }] " "
}

# A notice's line in English (RowToDict), for a host that words none.
proc NoticeBody {n} {
    switch -- [dict getdef $n type ""] {
        omemo_session {
            set who "[dict getdef $n jid ""]'s device [dict getdef $n device ""]"
            if {[dict getdef $n direction ""] eq "in"} {
                return "$who started an OMEMO 0.3 session"
            }
            return "OMEMO 0.3 session started with $who"
        }
        mtproto_ttl {
            set s [dict getdef $n seconds 0]
            set who [expr {[dict getdef $n by ""] eq "me" ? "You" : "The peer"}]
            if {$s == 0} { return "$who turned the self-destruct timer off" }
            return "$who set the self-destruct timer to $s s"
        }
        mtproto_screenshot {
            return "The peer took a screenshot"
        }
        subscription_request {
            # roster.tcl Notice: their contact request, with
            # the line it carried.
            set text [dict getdef $n status ""]
            if {$text eq ""} { return "Subscription request" }
            return "Subscription request: $text"
        }
        subscription_approved {
            return "Contact request accepted"
        }
        subscription_accepted {
            return "Added to contacts"
        }
        ephemeral_timer {
            # XEP-0466 (ephemeral.tcl): a chat's timer set or turned off.
            set s [dict getdef $n seconds 0]
            set who [if {[dict getdef $n own 0]} {string cat You} else {dict getdef $n by ""}]
            if {$who eq ""} { set who "The peer" }
            if {![string is entier -strict $s] || $s <= 0} {
                return "$who turned disappearing messages off"
            }
            return "$who set disappearing messages to [EphemeralSpan $s]"
        }
        schedule_cancelled {
            # A 1.3 beta's (MLS came on in a room or channel, and what
            # waited for its scheduler was cancelled); nothing writes it now.
            set k [dict getdef $n count 1]
            if {$k == 1} { return "A scheduled message was cancelled: it would have been sent unencrypted" }
            return "$k scheduled messages were cancelled: they would have been sent unencrypted"
        }
        webxdc_info {
            # What an app's update says in the chat (webxdc.tcl InfoRow).
            return [dict getdef $n body ""]
        }
        muc_membership {
            # A members-only room's change in who belongs (muc.tcl,
            # "membership notices"), named by their name there (the
            # roster's first), else by nick, else by JID.
            set who [dict getdef $n name ""]
            if {$who eq ""} { set who [dict getdef $n nick ""] }
            if {$who eq ""} { set who [dict getdef $n jid ""] }
            switch -- [dict getdef $n kind ""] {
                joined { return "$who joined" }
                left { return "$who left" }
                removed { return "$who was removed" }
                banned { return "$who was banned" }
                renamed {
                    # A nick change is told by the nicks.
                    set old [dict getdef $n nick ""]
                    if {$old eq ""} { set old $who }
                    return "$old is now [dict getdef $n new_nick ""]"
                }
            }
            return ""
        }
        service {
            # A network's service message (service-0.md): the gateway's
            # English words, which name who did it, else tacky's own.
            if {[dict getdef $n text ""] ne ""} { return [dict get $n text] }
            return [content::service_body $n]
        }
    }
    return ""
}

# A timer in words for a notice: the largest whole unit, "1 day", "2 weeks",
# "90 seconds" (one that divides it).
proc EphemeralSpan {s} {
    foreach {unit n} {week 604800 day 86400 hour 3600 minute 60} {
        if {$s >= $n && $s % $n == 0} {
            set k [expr {$s / $n}]
            return "$k $unit[expr {$k == 1 ? "" : "s"}]"
        }
    }
    return "$s second[expr {$s == 1 ? "" : "s"}]"
}

# A poll as a host gets it (MessageContent.poll; polls.tcl,
# poll-fluux-0.md): the stored poll of the row $row and the reactions on it
# ($sets, messagestore reactionSets: reactor -> {label own emojis ts seal}),
# tallied by poll-fluux-0.md §7: a reactor votes for each option whose
# emoji is in its set, on a single-answer poll for the last such option in
# option order alone. The counts are the creator's once it closed the poll
# (its <poll-closed/> tallies), else its <poll-results/> answer while no
# reaction is newer than it, else the reactions'. A <poll-closed/> row
# (`closes`) is the closed poll it reports, its tallies the counts.
proc poll_view {row sets} {
    set p [dict get $row poll]
    if {[dict exists $p closes]} {
        set options {}
        set total 0
        foreach t [dict getdef $p tallies {}] {
            lappend options [dict create emoji [dict get $t emoji] label [dict get $t label] \
                count [dict get $t count] voters [dict getdef $t voters {}]]
            incr total [dict get $t count]
        }
        set out [dict create id "" question [dict get $p question] options $options \
            allow_multiple 0 hide_results 0 closed 1 votes {} total $total results 1 \
            my_choices {} closes [dict get $p closes] \
            verified [string is true -strict [dict getdef $p verified 0]]]
        if {[dict getdef $p description ""] ne ""} { dict set out description [dict get $p description] }
        return $out
    }
    set labels [dict getdef $p options {}]
    set n [llength $labels]
    set emojis [::tacky_polls::OptionEmojis $p]
    set multiple [string is true -strict [dict getdef $p multiple 0]]
    set room [IsRoomChatJid [dict get $row chat_jid]]
    if {$room} {
        set id [dict get $row server_id]
    } else {
        set id [dict get $row origin_id]
        if {$id eq ""} { set id [dict get $row own_id] }
    }
    set counts [lrepeat $n 0]
    set voters [lrepeat $n {}]
    set votes [dict create]
    set mine {}
    set newest 0
    dict for {who s} $sets {
        lassign $s label own set rts
        set chosen {}
        for {set i 0} {$i < $n} {incr i} {
            if {[lindex $emojis $i] ne "" && [lindex $emojis $i] in $set} { lappend chosen $i }
        }
        # Any set newer than the creator's answer ends it, one that
        # withdraws a vote (no option emoji left) too.
        if {$rts > $newest} { set newest $rts }
        if {![llength $chosen]} continue
        if {!$multiple} { set chosen [list [lindex $chosen end]] }
        dict set votes $who $chosen
        if {$own} { set mine $chosen }
        foreach i $chosen {
            lset counts $i [expr {[lindex $counts $i] + 1}]
            lset voters $i [concat [lindex $voters $i] [list $label]]
        }
    }
    set total [dict size $votes]
    set results 0
    # The creator's word: its close's tallies, else, while the poll is
    # open, its answer to our <poll-results/> while no reaction came after
    # it (a closed poll whose close gave no tallies shows the votes read,
    # not an earlier answer: issue #95). A https://ns.another.im/poll/0
    # poll of 1.1.x kept results as {total N options {{id I voters V}}}.
    set tallies ""
    set old [dict getdef $p results ""]
    if {$old ne "" && [string is true -strict [dict getdef $p closed 0]]} {
        if {![catch {dict exists $old total} isOld] && $isOld} {
            set tallies [lmap o [dict getdef $old options {}] {
                dict create emoji [lindex $emojis [dict get $o id]] count [dict get $o voters]
            }]
        } else {
            set tallies $old
        }
    } elseif {![string is true -strict [dict getdef $p closed 0]]
            && [dict exists $p answer] && $newest <= [dict get $p answer at]} {
        set tallies [dict get $p answer tallies]
    }
    if {$tallies ne ""} {
        set results 1
        set given [lrepeat $n 0]
        set givenVoters [lrepeat $n {}]
        set taken {}
        foreach t $tallies {
            # A tally for the first option of its emoji not tallied yet.
            for {set i 0} {$i < $n} {incr i} {
                if {$i in $taken || [lindex $emojis $i] ne [dict get $t emoji]} continue
                lappend taken $i
                lset given $i [dict get $t count]
                lset givenVoters $i [dict getdef $t voters {}]
                break
            }
        }
        set counts $given
        set voters [lmap g $givenVoters v $voters { if {[llength $g]} {string cat $g} else {string cat $v} }]
        set sum [tcl::mathop::+ 0 {*}$counts]
        set total [expr {$multiple ? max($total, [tcl::mathfunc::max 0 {*}$counts]) : $sum}]
    }
    set options [lmap l $labels e $emojis c $counts v $voters {
        dict create emoji $e label $l count $c voters $v
    }]
    set out [dict create id $id question [dict getdef $p question ""] options $options \
        allow_multiple $multiple \
        hide_results [string is true -strict [dict getdef $p hide_results 0]] \
        closed [string is true -strict [dict getdef $p closed 0]] \
        votes $votes total $total results $results my_choices $mine]
    if {[dict getdef $p description ""] ne ""} { dict set out description [dict get $p description] }
    if {[dict getdef $p deadline ""] ne ""} { dict set out deadline [dict get $p deadline] }
    return $out
}

# What a reply's quote says of a target that is a file: its kind and the
# words to show beside it, or {"" ""} for a message of words. $caption, when
# not "", is the target's attached caption (messagestore captionText). The
# kind is `sticker` for a XEP-0449 sticker, `album` for two attachments or
# more that are all pictures or clips, else the first
# attachment's: `voice`
# and `video_note` for a recorded note, `image`, `video` or `audio` by its
# mime or type, `file` for anything else. The words are the caption, else
# a file's or a recording's name for `file` and `audio`, else "".
proc ReplyMedia {target {caption ""}} {
    if {$target eq "" || [dict getdef $target retracted 0]} { return {"" ""} }
    set atts [dict getdef $target attachments {}]
    if {![llength $atts]} { return {"" ""} }
    if {$caption eq ""} {
        set caption [string trim [attachment_caption [dict get $target body] $atts]]
    }
    if {[string is true -strict [dict getdef $target sticker 0]]} {
        return [list sticker $caption]
    }
    if {[llength $atts] > 1} {
        set visual 1
        foreach a $atts {
            set m [dict getdef $a mime ""]
            set t [dict getdef $a type ""]
            if {!([string match image/* $m] || [string match video/* $m] || $t in {image video})} {
                set visual 0
                break
            }
        }
        if {$visual} { return [list album $caption] }
    }
    set a [lindex $atts 0]
    set mime [dict getdef $a mime ""]
    set type [dict getdef $a type ""]
    set kind [dict getdef $a kind ""]
    if {$kind in {voice video_note}} {
    } elseif {[string match image/* $mime] || $type eq "image"} {
        set kind image
    } elseif {[string match video/* $mime] || $type eq "video"} {
        set kind video
    } elseif {[string match audio/* $mime] || $type eq "audio"} {
        set kind audio
    } else {
        set kind file
    }
    if {$caption eq "" && $kind in {file audio}} {
        set caption [dict getdef $a name ""]
    }
    return [list $kind $caption]
}

proc ReplyPreview {body} {
    set line [lindex [split $body \n] 0]
    if {[string length $line] > 80} {
        set line "[string range $line 0 79]…"
    }
    return $line
}
