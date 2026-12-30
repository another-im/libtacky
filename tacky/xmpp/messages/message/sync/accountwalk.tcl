if 0 {
    XEP-0313, Message Archive Management: the account's archive read after
    each connect, under one <CatchupStarted>. tacky_message_accountwalk, the
    message module's part `accountwalk`.

    With a message in the store it is two phases. The PEEK first (OnPeek):
    the archive's newest page, stored and told at once, so the newest
    messages draw within one round trip, with an `older` hole per chat below
    what it brought where the archive between is unknown, so paging back
    fills on demand. A page that brought no message of a peer (our other
    device's markers and own messages, its OMEMO rows kept sealed) draws
    nothing, so the page before it is asked, up to PeekPagesMax. When a page
    reaches the anchor, the newest row the store had, the archive is
    contiguous and the run is over. Else the WALK (OnCatchup): the archive
    forward from the anchor, page after page until the server says complete,
    with no cap: nothing between the last stored message and now is left to
    the server's queue. Where the walk comes up to the peek, the peek's results
    are read again from memory (PeekKept), in order, as the server would send
    them: what the peek kept sealed opens, a correction finds its message, and
    each page's sweep proves the holes false. Then the archive is asked for what
    came since the peek.

    Without a stored message, a new account, it is the FIRST WALK: the last
    30 days newest first, MaxCatchupPages of 50 at most, `older` holes
    bounding what it did not reach.

    A run that was asked before the server had our presence asks once more
    at its end (AskGap). Where a walk got to is kept in the store
    (WalkFrontier, FirstWalkCursor), in the page's own commit, so a drop or a
    restart goes on from there.

    The face:
      catchUp                a run, unless one is out
      fresh, down            the stream is a new one, is gone
      presence, presenceSeen     our own presence came back
      bookmarksIn            the bookmarks answered: the first walk's page is
                             filed
      archive, archiveSaid   whether the account has an archive; its features
                             came
      inFirstWalk, firstRun  the first walk is under way; its run
      windowUs               how far back a first walk and the peeks read
      walkComplete           the store holds every 1:1 message to its newest
      runStarts, runOver, tellCounts, afterRun     from syncs.tcl, for a run's
                             two ends

    Asked of the module: IsLive; stanzaids afterRooms, in front of every answer, so
    that the rooms whose copies it holds have said what they are;
    stanzaids askOwn, whether the account has an archive; and at a run's end
    SettleSealed (the rows still sealed), FlushSyncMarkers, RetryPending and
    FlushAttachTails (our sends the archive has judged), TidyRoomChats, the
    read points' walked.

    A run is carried through its callbacks as a dict, `acc`:
      run        its number (syncs.tcl)
      mode       peek, forward or backward (the first walk)
      counts     chat -> rows stored; peekCounts the peek's
      mins       chat -> its oldest row's stamp; firsts its archive id
      floor, top the oldest and the newest stamp of any result; peekFloor
                 the peek's floor
      left       how many results lie below the peek still (LeftBelow)
      peekHoles  chat -> the stamp the peek's hole was placed below
      peekIds    the archive ids the peek read; peekMet 1 once the walk has
                 met one of them, and so read all there is (MeetsPeek)
      gapUnread  the question for the gap was refused (OnGap)
      anchorJid, anchorSid, anchorTs     the anchor (CatchupAnchor)
      newest     chat -> its newest archived row before the run
      provenFrom the stamp from which the archive is proven
      safe       1 when no row's id was gone on from (IdsUnsaid)
      after, start, before     the cursor of the next page
      sweepFloor how far down a page's sweep may reach
      probes     what to try should the archive not know `after`
      reorder    {chat id stamp} to go on after instead (walkstarts.tcl)
      pendingTs, suspectTs     a pending send, a wake's rows, to start before
      seen       the cursors asked with, against an archive going round
}

tacky::type tacky_message_accountwalk {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes
    option -syncs -readonly yes
    option -walkstarts -readonly yes
    option -archivepage -readonly yes
    option -chatpeek -readonly yes
    option -unreadspans -readonly yes

    variable client
    variable message
    variable store
    variable syncs
    variable walkstarts
    variable archivepage
    variable chatpeek
    variable unreadspans

    # The account run in flight: chat -> the rows its pages stored so far.
    # A run that ends normally tells each chat its <CatchupDone>
    # (SettleCatchup); one a drop or a resume settles short tells them
    # from here (syncs.tcl settled), so what its early pages stored is still
    # alerted on, though the next run starts past it.
    variable RunCounts {}
    # The results of the run's peek, archive id -> result (archivepage.tcl
    # KeptOf), until the walk has read them in their turn.
    variable PeekKept {}
    # Whether the bookmarks fetch has answered this session
    # (bookmarks:<Fetched>, or a <Changed>).
    variable BookmarksSeen 0
    # The first walk's wait for the bookmarks, while it runs.
    variable FirstWalkTimer ""
    # The gap between the run's newest page and our initial presence (AskGap).
    # The run's queries go out at the <Ready>, ahead of the initial presence
    # (client.tcl InitialPresence), and the server reads one stream's stanzas
    # in order: the newest page is cut before the session is available, and
    # what the server archives between the two is delivered neither live (no
    # available resource) nor by the page (cut before it came); without an
    # offline store, nowhere at all. So a run whose newest page was asked
    # before our own presence came back from the server asks once more, after
    # the newest archive id it saw, once it has.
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
    # Whether the account run under way has already retried an errored
    # page: one retry, then the run settles and the next connect walks
    # again from the same anchor.
    variable CatchupRetried 0
    # The account walk last settled ended complete (SettleCatchup) and no
    # other has started since (syncs.tcl start): the store holds every 1:1
    # message up to its newest, live ones following on the stream. What
    # lets the client write the call tier's archive cursor (client.tcl
    # CallCursorNext, lockedinbox.tcl).
    variable WalkComplete 0
    # An account that does not say whose its stanza-ids are (IdsUnsaid):
    #   RunFrom   the stamp of the row whose id the run went on from, "" for
    #             a run that went on from no row's id
    #   RunLast   {id stamp past} of the newest result the run's pages
    #             brought, or of one a little before it with the ids of
    #             those after it (mam.tcl Edges)
    #   RunAgain  the run is made again once it is over
    variable RunFrom ""
    variable RunLast {}
    variable RunAgain 0
    # The newest archived row of each chat up to the last run's anchor, chat ->
    # stamp: older than all this stream's offline flush brings (storedBefore).
    # Those above the anchor, or any while a first walk that read a page is
    # unfinished, may be the newest page of a run cut short, and the offline
    # store may hold what lies below it: of those only what came live counts.
    variable StoredBefore {}
    # Where the last line that came live stands, chat -> stamp (readLive).
    variable LiveAt {}
    # 1 once TidyRoomChats ran for this client (SettleCatchup).
    variable RoomChatsTidied 0
    # Whether our account has an archive (XEP-0313): "" not known yet, 1
    # it answered a catch-up page or our account's disco#info (or the
    # server's) lists urn:xmpp:mam:2, 0 when the disco#info lists it
    # nowhere or a query was refused as a service it does not have
    # (archivepage.tcl noArchive). Kept across streams; each says again. Under 0 the
    # catch-up asks nothing and places no hole: one the archive can never
    # fill would cut the chat's view at it.
    variable AccountArchive ""
    variable ArchiveHolesDropped 0

    constructor {args} {
        $self configurelist $args
        foreach part {client message store syncs walkstarts archivepage chatpeek unreadspans} { set $part $options(-$part) }
    }

    destructor {
        if {$FirstWalkTimer ne ""} { tacky::clock after cancel $FirstWalkTimer }
        if {$GapTimer ne ""} { catch {tacky::clock after cancel $GapTimer} }
    }

    # ---- the stream, and a run's two ends ----------------------------------

    # A fresh stream: the bookmarks are asked for again, and we are not
    # available at our bare JID until the initial presence, written after
    # this <Ready>, is the server's (AskGap).
    method fresh {} {
        set BookmarksSeen 0
        $self gapReset
        # A stream kept across a lock is available all along: no initial
        # presence goes out, and none comes back to wait for.
        set PresenceSeen [expr {[$client readyAdopted] && [$client presenceSaid]}]
    }

    # The stream is gone: a settle waiting for the gap is the drop's to settle
    # (syncs.tcl settleStale), and so is a first page held for the bookmarks
    # (OnCatchup would drop it too).
    method down {} {
        $self gapReset
        if {$FirstWalkTimer ne ""} {
            tacky::clock after cancel $FirstWalkTimer
            set FirstWalkTimer ""
        }
        set FirstWalkHeld ""
        set FirstWalkLive 0
    }

    # Whether the account has an archive: 1, 0, or "" while not known.
    method archive {} { return $AccountArchive }

    # Our account's own features came, $feats: whether it has an archive.
    method archiveSaid {feats} {
        set serverFeats {}
        catch {set serverFeats [$client caps server_features]}
        set was $AccountArchive
        if {"urn:xmpp:mam:2" in $feats || "urn:xmpp:mam:2" in $serverFeats} {
            set AccountArchive 1
            # Known to have none until now, so this stream's catch-up
            # asked nothing: it walks now.
            if {$was eq "0" && [$message IsLive] && [$syncs run ""] eq ""} { $self catchUp }
        } elseif {[llength $serverFeats] && $was ne "1"} {
            # Listed by neither our account nor our server (both answered),
            # and no page answered yet: none (a page that answers later
            # says otherwise).
            set AccountArchive 0
        }
        $self NoteIdsSaid
    }

    method walkComplete {} { return $WalkComplete }

    # A run of the account's begins (syncs.tcl start).
    method runStarts {} {
        set RunCounts {}
        set PeekKept {}
        set WalkComplete 0
        set RunLast {}
        set RunAgain 0
        set GapAfter ""
        set GapHeld ""
        set TopAskedSeen 1
    }

    # The account's run is over (syncs.tcl settled), first of all.
    method runOver {} {
        set PeekKept {}
        # The 1:1 read points naming ids no row holds after the walk
        # are asked of the archive (mds walked).
        if {[catch {$message mds walked} err]} { jlog error "XEP-0490: the archive lookups after the walk failed: $err" }
        set FirstWalkLive 0
        # A first page still held belongs to this run (a second
        # <Ready>'s syncs.tcl settleStale): the new stream asks for its own.
        set FirstWalkHeld ""
    }

    method tellCounts {} {
        # Settled short (SettleCatchup has emptied it otherwise): each
        # chat its pages stored rows in is told, as a whole run would.
        set counts $RunCounts
        set RunCounts {}
        dict for {chat n} $counts {
            $client emit message <CatchupDone> -jid $chat -count $n
        }
    }

    # The account's run $settledRun has settled, last of all.
    method afterRun {settledRun} {
        if {$RunAgain && [$message IsLive] && ![$syncs restarting]} {
            set RunAgain 0
            tacky::clock after idle [mymethod WalkAgain]
        }
        # A run on a live stream that was not the first walk's
        # own: a first walk a drop cut short walks on now (one that failed
        # on its own waits for the next connect, never loops).
        set wasFirst [expr {$settledRun eq $FirstWalkRun}]
        if {$wasFirst} { set FirstWalkRun "" }
        if {!$wasFirst && [$message IsLive] && ![$syncs restarting]
                && [llength [$self FirstWalkCursor get]]} {
            tacky::clock after idle [mymethod ContinueFirstWalk]
        }
        # A store the chats' peeks have not been through (a new
        # account whose first walk has just ended, a store from before
        # them, a pass a drop cut): now, beside whatever walks on. Not
        # earlier: the first walk and its <CatchupDone> are as they
        # were, the peeks' queries and their filing come after (on a
        # server that scans the whole archive for each `with`,
        # Prosody's internal store, a busy account's pass takes
        # seconds, and beside the walk it slowed the sign-in the rigs
        # time).
        if {[$message IsLive] && ![$syncs restarting] && $::tacky_message::ChatPeekChatsMax > 0} {
            $chatpeek startSoon
        }
    }

    # ---- where a run starts ------------------------------------------------

    # A run of the account's: from the anchor, or a new account's first walk.
    method catchUp {} {
        if {![$syncs start ""]} return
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
            $message stanzaids askOwn
        }
        if {$AccountArchive eq "0"} {
            $self SettleNoArchive [dict create counts {} mins {} floor "" mode forward \
                run [$syncs run ""]]
            return
        }
        # What the call tier dropped came to nobody: until this run has read the
        # archive through, a note of what the session heard holds for no later
        # client either, whose own call tier may have dropped nothing.
        if {[$client adoptDropped]} {
            $self Keep read_to ""
            $message mds doubt
            $client adoptLooked
        }
        lassign [$self CatchupAnchor] anchorJid anchorSid anchorTs newest provenFrom
        set StoredBefore {}
        if {[lindex [$self FirstWalkCursor get] 0] eq ""} {
            dict for {jid ts} $newest {
                if {$ts > $anchorTs} { set ts [lindex [$walkstarts storedBelow [list $jid] $anchorTs] 2] }
                if {$ts ne ""} { dict set StoredBefore $jid $ts }
            }
        }
        dict for {jid ts} $LiveAt {
            if {$ts > [dict getdef $StoredBefore $jid 0]} { dict set StoredBefore $jid $ts }
        }
        set safe [$self IdsUnsaid]
        set RunFrom [expr {$safe ? "" : $anchorTs}]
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
        if {$anchorSid eq ""} { $self WalkFrom set $anchorTs }
        # The walk proves the archive contiguous from the anchor up for
        # every chat it covers, so the sweep of each page reaches down to
        # the anchor, not only to the page's own oldest (a reconnect hole
        # sits right after the anchor, below the new arrivals). The peek
        # goes first with the walk's cursor already decided (OnPeek).
        set acc [dict create counts {} mins {} floor "" top "" mode peek \
            anchorJid $anchorJid anchorSid $anchorSid anchorTs $anchorTs \
            sweepFloor $anchorTs newest $newest provenFrom $provenFrom safe $safe \
            run [$syncs run ""] lost [lindex [$walkstarts lostStart ""] 4]]
        # A send of ours still pending (written to the last run's stream,
        # never acked) may sit in the archive before the anchor: the peer's
        # answer to it can be the newest row. The walk then starts before
        # it, so its archive copy confirms it before RetryPending judges
        # it, and only what the archive lacks is sent again.
        set pendingTs [$walkstarts oldestPending]
        if {$pendingTs ne "" && $pendingTs - $::tacky_message::PendingMarginUs < $anchorTs} {
            dict set acc pendingTs $pendingTs
        }
        # Rows read at a wake and stamped there (SuspectFromUs) may be the
        # newest, the anchor among them: the walk starts from before the
        # sleep instead, and their archive copies move them (Relocate).
        set suspectTs [$walkstarts suspect "" $anchorTs]
        if {$suspectTs ne ""} { dict set acc suspectTs $suspectTs }
        if {$anchorSid ne "" && ![dict exists $acc pendingTs] && ![dict exists $acc suspectTs]} {
            dict set acc after $anchorSid
            # What to try should the archive not know the anchor, read
            # now: the peek's rows and the offline flush's land below the
            # anchor's stamp when the server's clock is behind, and a
            # walk after one of those would skip what lies between.
            dict set acc probes [$walkstarts probeIds [$self AnchorChat $acc] $anchorTs]
            # The archive's order is not the order the messages reached us:
            # RFC 6120 orders one sender's stanzas only, and a server of
            # several processes (ejabberd, MongooseIM) can archive Bob's
            # message before Alice's and deliver Alice's first. Had the link
            # dropped between the two, Bob's lay before the anchor in the
            # archive and after it in time: the peek brings it while the
            # absence fits its page, and a walk after the anchor never (the
            # MAM fuzzer's r_out_of_order_then_drop_busy). The peek still
            # closes the run on the anchor's id; a walk after it goes on after
            # an older stored row instead (StartWalk), the newest at least
            # ReorderMarginUs below the anchor, re-reading what lies between.
            # Not from a walk's frontier (CatchupAnchor): that is where a walk
            # read to, not a message that came in. Nor when the stream before
            # was heard alive more than the margin after the anchor came
            # (walkstarts.tcl reorderSettled): such a message was delivered on it
            # then.
            set newestTs [tcl::mathfunc::max 0 {*}[dict values $newest]]
            if {!$safe && $anchorTs == $newestTs && ![$walkstarts reorderSettled $anchorTs]} {
                lassign [$walkstarts storedBelow [dict keys $newest] \
                    [expr {$anchorTs - $::tacky_message::ReorderMarginUs}] $newest] rChat rSid rTs
                if {$rSid ne ""} {
                    dict set acc reorder [list $rChat $rSid $rTs]
                }
            }
        } else {
            set acc [$self CatchupFromStart $acc]
        }
        set from [if {![dict exists $acc suspectTs] && $pendingTs eq "" && [dict get $acc lost] eq "" && !$safe} {
            $self OnwardFrom $anchorSid }]
        if {$from ne ""} {
            $client mam query -after $from -max $::tacky_message::OnwardPageMax \
                -command [list $message stanzaids afterRooms [mymethod OnOnward $acc]]
            return
        }
        $self CatchupQuery $acc 1 [mymethod OnPeek $acc 1]
    }

    # An unlock's client on the session the archive was read through on
    # before the lock (module_state message/read_to: {SESSION ROW ID}, ID the
    # newest result as that run ended, ROW the newest stored row's id then):
    # what it stored since came live on that same session, so all it can lack
    # lies after the anchor, or after ID while the anchor is still ROW, past
    # the receipts that made no row. One page of that in place of the peek and
    # its margin; a page that is not all of it is left and the peek asked.
    # Not where the call tier had to drop a message (its inbox full, a
    # stranger's): the archive alone has that one, and may have it before the
    # anchor.
    method OnwardFrom {anchorSid} {
        if {$anchorSid eq "" || ![$client readyAdopted] || [$client adoptDropped]} { return "" }
        lassign [tacky::kept::get $client message read_to] since row id
        if {$since eq "" || $since ne [$client sessionSince]} { return "" }
        return [if {$anchorSid eq $row && $id ne ""} {string cat $id} else {string cat $anchorSid}]
    }

    method OnOnward {acc mamResult} {
        if {![$syncs current "" [dict get $acc run]]} return
        if {[dict exists $mamResult error] || ![dict get $mamResult complete]} {
            $self CatchupQuery $acc 1 [mymethod OnPeek $acc 1]
            return
        }
        $self OnPeek $acc 1 $mamResult 1
    }

    # The archive is read through (SettleCatchup).
    method ReadTo {} {
        set since [$client sessionSince]
        if {!$since || [$self IdsUnsaid]} return
        set row [lindex [$self StoredAnchor] 1]
        if {$row eq ""} return
        set at [tacky::kept::get $client message read_to]
        set id [lindex $RunLast 0]
        if {$id eq ""} {
            if {[lindex $at 0] eq $since && [lindex $at 1] eq $row} return
            set id $row
        }
        $self Keep read_to [list $since $row $id]
    }

    # A line of $chatJid came live, to stand at $ts.
    method readLive {chatJid ts} { dict set LiveAt $chatJid $ts }

    # Where the newest archived row of $chatJid stood as this stream's run
    # began, or "".
    method storedBefore {chatJid} { dict getdef $StoredBefore $chatJid "" }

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
        set anchor [$self StoredAnchor]
        # What was lost lies above this (walkstarts.tcl lostStart).
        lassign [$walkstarts lostStart ""] jid sid ts from
        if {$ts eq "" || [lindex $anchor 2] eq "" || $ts > [lindex $anchor 2]} { return $anchor }
        if {[$self IdsUnsaid]} { set jid ""; set sid "" }
        return [list $jid $sid $ts [lindex $anchor 3] [expr {min($from, [lindex $anchor 4])}]]
    }

    method StoredAnchor {} {
        set bestJid ""
        set bestTs ""
        set newest [dict create]
        foreach {jid ts} [$store newestArchived] {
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
        if {[$self IdsUnsaid]} {
            # Not from a row's id, which no page of the archive gave: from
            # where the archive's own pages came to, or by the stamp.
            set from [$self WalkFrom get]
            if {$from ne ""} { return [list "" "" $from $newest $from] }
            if {$fSid ne ""} { return [list $fJid $fSid $fTs $newest $fFrom] }
            return [list "" "" $bestTs $newest $bestTs]
        }
        if {$fSid ne "" && $fTs ne "" && $fTs <= $bestTs} {
            return [list $fJid $fSid $fTs $newest $fFrom]
        }
        # A frontier refused (stamped above every stored row) keeps its
        # origin: the walks since the last complete one proved the archive
        # from there to its stamp, above the newest row, so the complete
        # end still takes back the brackets they left.
        set from $bestTs
        if {$fFrom ne "" && $fFrom < $bestTs} { set from $fFrom }
        return [list $bestJid [$store cursorServerId $bestJid after $bestTs] $bestTs $newest $from]
    }

    # ---- an archive that does not say whose its stanza-ids are ----------
    #
    # An account that says urn:xmpp:mam:2 and not urn:xmpp:sid:0 stamps what
    # it archives (its ids are believed, ids.tcl), and does not say whose
    # every id under its name is. So there a walk goes on only from what the
    # archive's own pages named: WalkFrontier stays when a run ends,
    # set to the last of them (KeepPlace), and with none there it goes by the
    # stamp of the newest row (WalkFrom), which is ours. A room that says so
    # has its RoomFrontier kept the same (roomwalks.tcl RoomPlace).
    #
    # What the account says is kept (module_state message/archive_ids), as a
    # run starts before this stream's answer is in. Learnt while a run is out
    # or over that went on from a row's id: that run is made again, by the
    # stamp it began at (RunFrom).

    method IdsUnsaid {} {
        set said [$message stanzaids unsaid ""]
        if {$said ne ""} { return $said }
        expr {[tacky::kept::get $client message archive_ids] eq "unsaid"}
    }

    # The stamp a run by time starts from, kept (message/walk_from) until a
    # page of such a run has given it an id to go on from.
    method WalkFrom {op {ts ""}} {
        switch $op {
            get {
                set ts [tacky::kept::get $client message walk_from]
                return [if {[string is wide -strict $ts]} {string cat $ts}]
            }
            set { $self Keep walk_from $ts }
        }
    }

    method Keep {key text} {
        if {$text eq [tacky::kept::get $client message $key]} return
        if {$text ne ""} { tacky::kept::put $client message $key $text } else { tacky::kept::drop $client message $key }
    }

    # What the account says is in (archiveSaid).
    method NoteIdsSaid {} {
        set unsaid [$self IdsUnsaid]
        if {$unsaid == ([tacky::kept::get $client message archive_ids] eq "unsaid")} return
        $self Keep archive_ids [if {$unsaid} {string cat unsaid}]
        if {!$unsaid} {
            $self WalkFrom set ""
            $self Keep walk_past ""
            return
        }
        jlog inform "catch-up: the account does not say whose its stanza-ids are; its walks go on from the archive's own pages alone"
        if {$RunFrom ne ""} {
            $self WalkFrom set $RunFrom
            if {[$syncs run ""] ne ""} { set RunAgain 1 } elseif {[$message IsLive]} {
                tacky::clock after idle [mymethod WalkAgain]
            }
        } elseif {[$syncs run ""] eq ""} {
            $self KeepPlace {safe 1}
        }
    }

    method WalkAgain {} { if {[$message IsLive]} { $self catchUp } }

    # A run ended with the archive read: the walk's place goes, or, where a
    # row's id is not the archive's word, stays at the end of what it read.
    method KeepPlace {acc} {
        if {![$self IdsUnsaid]} { $self WalkFrontier clear; return }
        if {![dict getdef $acc safe 0] || ![llength $RunLast]} return
        lassign $RunLast sid ts past
        $self WalkFrontier set "" $sid $ts $ts
        $self Keep walk_past $past
        $self WalkFrom set ""
    }

    # The newest result of a page, by the id the next one goes on from.
    method NoteRunLast {mamResult last} {
        if {[dict exists $mamResult place]} {
            lassign [dict get $mamResult place] id us past
            # (one message alone tells the next page nothing to know it by)
            if {![llength $past] && [llength [lindex $RunLast 2]]} return
            set RunLast [list $id [$message FromServerClock $us] $past]
            return
        }
        set messages [dict get $mamResult messages]
        set at [lindex $messages end]
        foreach m $messages { if {[xsearch $m -get @id] eq $last} { set at $m; break } }
        if {$at eq ""} return
        set ts [$message FromServerClock [ParseTimestamp [xsearch $at forwarded -ns urn:xmpp:forward:0 \
            delay -ns urn:xmpp:delay -get @stamp]]]
        if {$ts ne ""} { set RunLast [list $last $ts] }
    }

    # Where the account walk has read the archive to, kept in the store
    # (module_state message/walk_frontier) from the run's start (`catchUp`,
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
        switch $op {
            get {
                set text [tacky::kept::get $client message walk_frontier]
                if {[llength $text] ni {3 4}} { return {} }
                lassign $text jid sid ts from
                if {$sid eq "" || ![string is wide -strict $ts]} { return {} }
                if {![string is wide -strict $from]} { set from $ts }
                return [list $jid $sid $ts $from]
            }
            set {
                lassign $args jid sid ts from
                if {![string is wide -strict $from]} { set from $ts }
                tacky::kept::put $client message walk_frontier [list $jid $sid $ts $from]
            }
            clear {
                # A write only when there is one to forget: the usual run
                # (the peek closed the gap) has none.
                if {[llength [$self WalkFrontier get]]} {
                    tacky::kept::drop $client message walk_frontier
                }
            }
        }
    }

    # The chat an account walk's probes come from (walkstarts.tcl probeIds): the
    # anchor's, or, for a frontier a page moved (its chat ""), the chat whose
    # newest stored row is the newest at or under the frontier's stamp.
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

    # The forward walk from before the anchor: a little before the newest 1:1
    # timestamp, before the oldest pending send (pendingTs) or before a wake's
    # rows (suspectTs) when that is earlier. That stamp is our clock's, and
    # the archive filters a `start` on its own: from a server further behind
    # than the margin it would leave the rows it stamped below the bound off
    # every page, the walk would end complete, its settle would sweep the
    # holes above the bound and nothing would fetch them again. So the walk
    # continues after a stored row instead, the newest 1:1 row with an archive
    # id at or below the stamp (walkstarts.tcl storedBelow): the archive answers
    # what it archived after that row, whatever either clock says. Its probes
    # (walkstarts.tcl probeIds) answer an item-not-found as the anchor's do. Only
    # a store with no such row -- nothing it holds with an archive id is that
    # old -- starts from the stamp, moved to the server's clock (walkstarts.tcl
    # serverBound), the archive's order from a start bound being oldest-first,
    # so `-after` paging carries on from the page's last id as it does from a
    # row.
    method CatchupFromStart {acc} {
        set from [expr {[dict get $acc anchorTs] - $::tacky_message::AnchorMarginUs}]
        if {[dict exists $acc pendingTs]} {
            set from [expr {min($from, [dict get $acc pendingTs] - $::tacky_message::PendingMarginUs)}]
        }
        if {[dict exists $acc suspectTs]} {
            set from [expr {min($from, [dict get $acc suspectTs] - $::tacky_message::AnchorMarginUs)}]
        }
        set from [expr {max($from, 0)}]
        # (by the stamp alone where the archive does not say whose ids are: IdsUnsaid)
        lassign [if {![dict getdef $acc safe 0]} {
            $walkstarts storedBelow [dict keys [dict getdef $acc newest {}]] $from [dict getdef $acc newest {}]
        }] chat sid ts
        if {$sid ne ""} {
            dict unset acc start
            dict set acc after $sid
            dict set acc sweepFloor $ts
            dict set acc probes [$walkstarts probeIds $chat $ts]
            return $acc
        }
        dict set acc start [FormatTimestampISO [$walkstarts serverBound $from]]
        dict set acc sweepFloor $from
        dict unset acc after
        return $acc
    }

    # ---- one page asked ----------------------------------------------------

    # `peek`, `forward` or `backward`; an accumulator without the key (a
    # test's) is the first walk's shape.
    method CatchupMode {acc} {
        if {[dict exists $acc mode]} { return [dict get $acc mode] }
        return backward
    }

    # One page of the account run, from the cursor $acc carries: `-after` for
    # a forward walk (none on its first page from a start bound), `-before`
    # for the first walk ("" is the newest page); the peek is the newest page,
    # PeekPageMax of it, from a little before the anchor (PeekStart), then the
    # pages before it (`before`, the page above's first id). Asked again with
    # the same $acc, it asks for the same page: the retry.
    method CatchupQuery {acc page {command ""}} {
        # A query that reaches up to now (a forward page, or a newest page
        # with no `before` cursor) asked before our presence is back
        # leaves a gap above it (AskGap).
        if {[$self CatchupMode $acc] eq "forward" || [dict getdef $acc before ""] eq ""} {
            set TopAskedSeen $PresenceSeen
        }
        if {[$self CatchupMode $acc] eq "peek"} {
            if {$command eq ""} { set command [mymethod OnPeek $acc $page] }
            set q [list -max $::tacky_message::PeekPageMax -before [dict getdef $acc before ""]]
            set from [$self PeekStart $acc]
            if {$from ne ""} { lappend q -start $from }
            $client mam query {*}$q -command [list $message stanzaids afterRooms $command]
            return
        }
        set max [$archivepage walkMax [expr {[$self CatchupMode $acc] eq "forward" ? $::tacky_message::ForwardPageMax : 50}]]
        if {[dict size $PeekKept] && [$self CatchupMode $acc] eq "forward" && [$client mam ordered ""]} {
            set max [UpToPeek $max [dict getdef $acc left -1] [$client mam again ""]]
        }
        dict set acc asked $max
        set q [list -max $max]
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
        $client mam query {*}$q -command [list $message stanzaids afterRooms $command]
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
        return [FormatTimestampISO [expr {max($anchorTs - $::tacky_message::AnchorMarginUs, 0)}]]
    }

    # ---- the peek ----------------------------------------------------------

    # A page of the peek: the archive's newest ($page 1), or the one before
    # the page above it. It is filed as a walk's page is (archivepage.tcl filePage;
    # the newest page told as a room's newest page is: it speaks for
    # everything above its newest row up to now) and the chats it stored rows
    # in are told their <CatchupDone> at once, since a host draws a chat's
    # archived rows at that and not before. Then one of three. The page
    # reached the anchor -- the anchor's own id is on it -- and the walk's
    # cursor is the anchor's id (no pending send or suspect stamp to start
    # from before it): the archive is contiguous from the anchor up, the run
    # settles as a complete walk would, and nothing more is asked. The page
    # put no message of a peer on screen (none stored, none already there and
    # readable) and the archive has more below it: the page before it is
    # asked, until one does or PeekPagesMax have been (a read-up on the phone
    # leaves our own markers and receipts as the archive's newest, and the
    # phone's OMEMO rows under them are sealed; a page of those draws
    # nothing). Else the walk starts from the anchor as it always did; its
    # pages bring the peek's rows again as duplicates and sweep the holes in
    # order. Under the pages an `older` hole per chat below its oldest row
    # where the archive between is unknown (PlacePeekHoles), kept current page
    # by page: the page below proves false the hole a chat got from the page
    # above when it brings the chat's rows or reaches down to its newest
    # stored citizen. The frontier is written with the first page
    # (WalkFrontier). An error is no evidence: the walk starts at once, with
    # its own retry; the pages before it stand. Nothing of the peek judges a
    # pending send (RetryPending runs at the run's settle, over the walk's
    # floor, or the peek's when it closed the gap).
    #
    # $onward 1: no peek but all that followed where the archive was read to
    # (OnOnward), which closes the run whatever is on it.
    method OnPeek {acc page mamResult {onward 0}} {
        if {![$syncs current "" [dict get $acc run]]} {
            jlog debug "catch-up: the peek of a settled run [dict get $acc run] dropped"
            return
        }
        if {[dict exists $mamResult error]} {
            if {[$archivepage noArchive $mamResult]} {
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
        foreach id [ProvenIds $mamResult] { dict set ids $id 1 }
        set anchorSid [dict get $acc anchorSid]
        set newest [dict get $acc newest]
        # The page, the holes under it and the frontier go to disk in one
        # commit: the page's rows are the newest citizens the moment they
        # are in, and a client killed between that and the frontier's
        # write would anchor its next walk above the archive still to
        # read, with no hole to say so.
        $store transaction {
            lassign [$archivepage fileAhead $mamResult "" "" [expr {$page == 1}] \
                [dict getdef $acc peekFloor ""] 0 "" [if {$page == 1} {set newest}]] \
                counts floor mins top peers
            # The anchor's id on the page closes the gap. The server's
            # `complete` alone does not: under the page's start
            # bound (PeekStart) it says only that nothing between the
            # bound and now was left out, and the bound is our clock's.
            # From a stored row below the anchor (CatchupFromStart) that
            # row's id on the page closes it the same way.
            set closed [expr {$onward || [dict exists $acc after] && [dict get $acc after] ne ""
                && [dict exists $ids [dict get $acc after]]}]
            if {!$closed} {
                set standing [dict getdef $acc peekHoles {}]
                dict for {jid aboveMin} $standing {
                    if {[dict exists $mins $jid] || [$self PeekReaches $jid $newest $floor $ids]} {
                        $store hole remove $jid older $aboveMin
                        dict unset standing $jid
                    }
                }
                dict set acc peekHoles [dict merge $standing [$self PlacePeekHoles $newest $floor $mins $ids]]
                if {$anchorSid ne ""} {
                    $self WalkFrontier set [dict get $acc anchorJid] $anchorSid [dict get $acc anchorTs] \
                        [dict getdef $acc provenFrom ""]
                }
            }
        }
        $message FlushSyncMarkers
        set RunCounts {}
        set peekCounts [dict getdef $acc peekCounts {}]
        dict for {jid n} $counts {
            $client emit message <CatchupDone> -jid $jid -count $n
            dict incr peekCounts $jid $n
        }
        dict set acc peekCounts $peekCounts
        if {$floor ne ""} { dict set acc peekFloor $floor }
        dict set acc peekIds [dict merge [dict getdef $acc peekIds {}] $ids]
        # (a page before one kept goes in front of it; one that is not whole
        # leaves the walk to the server)
        if {!$closed} {
            set kept [KeptOf $mamResult]
            if {![dict size $kept] || ($page > 1 && ![dict size $PeekKept])} {
                set PeekKept {}
            } else {
                set PeekKept [dict merge $kept $PeekKept]
            }
            dict set acc left [LeftBelow $mamResult $PeekKept]
        }
        if {$closed} {
            dict set acc mode forward
            dict set acc floor [dict getdef $acc peekFloor ""]
            $self SettleCatchup $acc 1
            return
        }
        set first [dict getdef $mamResult first ""]
        if {$peers == 0 && ![dict get $mamResult complete] && $first ne ""
                && $page < $::tacky_message::PeekPagesMax} {
            dict set acc before $first
            $self CatchupQuery $acc [expr {$page + 1}]
            return
        }
        $self StartWalk $acc
    }

    # An `older` hole below a chat's oldest row on the peek's page, for
    # each chat the page brought rows for whose archive below that row is
    # unknown: the page does not reach the chat's newest stored citizen
    # (the gap between them was not on the page), or the chat had none. A
    # chat the page reaches down to was proven contiguous by the page
    # itself, and its reconnect bracket swept with it. $newest is the
    # store's chat -> newest citizen stamp map read before the page was
    # filed (CatchupAnchor). Returns chat -> the stamp the hole was placed
    # below, for the walk's settle to take back (SettleCatchup).
    method PlacePeekHoles {newest floor mins ids} {
        set placed [dict create]
        dict for {jid minTs} $mins {
            if {[$self PeekReaches $jid $newest $floor $ids]} continue
            $store hole add $jid older $minTs
            dict set placed $jid $minTs
        }
        return $placed
    }

    # Whether the peek's page reaches $jid's newest citizen from before it
    # ($newest): its floor is below that row's stamp, or, where they are the
    # same, the row itself is on the page ($ids) -- a second may hold both it
    # and what the page left out.
    method PeekReaches {jid newest floor ids} {
        if {$floor eq "" || ![dict exists $newest $jid]} { return 0 }
        set ts [dict get $newest $jid]
        if {$floor != $ts} { return [expr {$floor < $ts}] }
        dict exists $ids [$store cursorServerId $jid after $ts]
    }

    # The walk after the peek: the cursor `catchUp` decided, from page 1.
    method StartWalk {acc} {
        dict set acc mode forward
        if {[dict getdef $acc safe 0] && [dict getdef $acc after ""] ne ""} {
            $client mam place "" newer [dict get $acc after] \
                [$walkstarts serverBound [expr {[dict get $acc anchorTs] - $::tacky_message::AnchorMarginUs}]] \
                [tacky::kept::get $client message walk_past]
        }
        # From a little below the anchor (`catchUp`'s `reorder`): what the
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
        # A chat's newest row at or below the one the walk goes on after is
        # older than all it brings. Not from a walk's frontier: rows of a peek
        # stand above that.
        set newest [dict getdef $acc newest {}]
        set newestTs [tcl::mathfunc::max 0 {*}[dict values $newest]]
        set anchorTs [dict get $acc anchorTs]
        if {[dict getdef $acc after ""] ne "" && $anchorTs == $newestTs} {
            dict set acc last [dict filter $newest script {jid ts} { expr {$ts <= [dict get $acc sweepFloor]} }]
        }
        $self CatchupQuery $acc 1
    }

    # An account walk's page to the call module (calls ObserveArchive): a call
    # that came while this device was off the stream, ended or still ringing.
    # $more: a forward walk's page with more pages to come (calls holds a
    # propose it leaves open for the next page's ends).
    method ArchivedCalls {mamResult {more 0}} {
        if {![$client has calls]} return
        if {[catch {$client calls ObserveArchive [dict get $mamResult messages] $more} err]} {
            jlog warn "catch-up: the page's calls not read: $err"
        }
    }

    # ---- the walk ----------------------------------------------------------

    # What of a page of 50 a page of the first walk was: all of one, but for
    # one asked shorter ($asked, walkMax) or whose edge the next page brings
    # again (mam.tcl PageEdge), each by the lines it went on.
    proc PageWorth {mamResult asked} {
        set messages [dict get $mamResult messages]
        set again 0
        set first [dict getdef $mamResult first ""]
        if {$first ne ""} {
            foreach m $messages {
                if {[xsearch $m -get @id] eq $first} break
                incr again
            }
            if {$again == [llength $messages]} { set again 0 }
        }
        if {!$again && $asked >= 50} { return 1 }
        expr {min(1.0, ([llength $messages] - $again) / 50.0)}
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
        if {[dict exists $acc run] && ![$syncs current "" [dict get $acc run]]} {
            jlog debug "catch-up: page $page of a settled run [dict get $acc run] dropped"
            return
        }
        set mode [$self CatchupMode $acc]
        if {[dict exists $mamResult error]} {
            $self OnRefusedPage $acc $page $mamResult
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
                set stop [$syncs forwardStop [dict getdef $acc seen {}] \
                    [dict getdef $acc after ""] $last $page [dict getdef $mamResult moved 0]]
                if {$stop eq "repeating-last" && [$client mam goByTime "" [dict getdef $acc after ""]]} {
                    dict unset acc seen
                    $self CatchupQuery $acc $page
                    return
                }
                if {$stop eq ""} {
                    dict set acc seen $last 1
                    dict incr acc left -[WentOn $mamResult [dict getdef $acc after ""]]
                    dict set acc after $last
                    set ahead 1
                    if {[dict exists $acc run]} {
                        $self NextPage $acc [expr {$page + 1}]
                    }
                }
            }
        }

        if {$mode eq "forward" && ![dict getdef $acc peekMet 0]} {
            dict set acc peekMet [MeetsPeek $mamResult [dict getdef $acc peekIds {}]]
        }

        set sweepFloor ""
        if {[dict exists $acc sweepFloor]} { set sweepFloor [dict get $acc sweepFloor] }
        # A page stored moves the frontier past it (WalkFrontier), in the
        # page's own commit.
        $store transaction {
            set acc [$self MergeCatchupPage $acc \
                [$archivepage filePage $mamResult "" $sweepFloor 0 \
                    [dict getdef $acc [expr {$mode eq "forward" ? "peekFloor" : "floor"}] ""] \
                    0 "" [if {$mode eq "forward"} {dict getdef $acc last {}}]]]
            if {$mode eq "forward" && [dict getdef $acc anchorTs ""] ne "" && $last ne ""
                    && [dict get $acc top] ne ""} {
                $self WalkFrontier set "" $last [dict get $acc top] [dict getdef $acc provenFrom ""]
                if {[dict getdef $acc safe 0]} {
                    $self WalkFrom set ""
                    $self Keep walk_past [lindex [dict getdef $mamResult place {}] 2]
                }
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
                $syncs leaveAhead "" [dict get $acc run] [expr {$page + 1}] $acc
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

        dict set acc slack [expr {[dict getdef $acc slack 0] + 1 - [PageWorth $mamResult [dict getdef $acc asked 50]]}]
        if {![$self CatchupIsLast $mamResult $page [expr {int([dict get $acc slack])}]]} {
            dict set acc before [dict get $mamResult first]
            if {[dict getdef $acc firstWalk 0]} {
                $self FirstWalkCursor set [dict get $acc before] [dict getdef $acc start ""] \
                    [expr {$page - int([dict get $acc slack])}]
            }
            $self CatchupQuery $acc [expr {$page + 1}]
            return
        }

        # The first walk has ended: complete, or at its page cap, whose
        # floor holes (SettleCatchup) leave the rest to pagination. One
        # that read its whole window brought every chat of it: no chat is
        # left to peek at.
        if {[dict getdef $acc firstWalk 0]} {
            $self FirstWalkCursor clear
            if {[dict get $mamResult complete] && $::tacky_message::ChatPeekChatsMax > 0 && ![$chatpeek running]} {
                $chatpeek done
            }
        }
        $self SettleCatchup $acc [dict get $mamResult complete]
    }

    # The archive answered page $page of the run with an error: another place
    # to go on from, the same page once more, or the run settled short.
    method OnRefusedPage {acc page mamResult} {
        set cond [dict getdef $mamResult error_condition ""]
        # The anchor is an id this archive does not know: trimmed, and
        # all before it with it, so the archive now starts after it;
        # or from another archive. From the archive's start then: the
        # anchor's stamp would do only were it the server's, and a
        # live row's is ours -- an hour off, the walk would start an
        # hour past what it missed and sweep the holes that marked it.
        if {[$self CatchupMode $acc] eq "forward" && $cond eq "item-not-found"
                && [dict exists $acc after]} {
            # The stored ids before the anchor first (walkstarts.tcl
            # probeIds), the archive's start once none of them is known.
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
        if {[$archivepage noArchive $mamResult]} {
            $self SettleNoArchive $acc
            return
        }
        # One more try at the same page: a timeout on a link that is
        # in fact up is the usual error here. A link that died has
        # settled this run already (<Interrupted>), and the next
        # connect walks again from the same anchor.
        if {!$CatchupRetried && [$syncs run ""] ne ""} {
            set CatchupRetried 1
            $self CatchupQuery $acc $page
            return
        }
        # Whatever earlier pages established still stands; only this
        # page's range is unknown. An error on the first page leaves no
        # evidence at all, so RetryPending judges nothing.
        $self SettleCatchup $acc 0
    }

    # A forward walk's page $page, asked ahead: from what the peek kept where
    # the walk has come up to it, else of the archive. The peek's is filed on
    # its own, once the page before it is.
    method NextPage {acc page} {
        set run [dict get $acc run]
        set kept {}
        if {[dict size $PeekKept] && [$client mam ordered ""]} {
            set kept [KeptAfter $PeekKept [dict get $acc after] [$archivepage walkMax $::tacky_message::ForwardPageMax]]
        }
        if {[dict size $kept]} {
            $client after 0 [list $client asKept [mymethod OnCatchupAhead $run $page $kept]]
            return
        }
        if {[dict exists $PeekKept [dict get $acc after]]} { set PeekKept {} }
        $self CatchupQuery $acc $page [mymethod OnCatchupAhead $run $page]
    }

    # The answer to a page a forward walk asked ahead (OnCatchup): the
    # accumulator is the one the page before left in AheadAcc once it was
    # processed.
    method OnCatchupAhead {run page mamResult} {
        if {![$syncs takeAhead "" $run $page acc]} return
        $self OnCatchup $acc $page $mamResult
    }

    # Whether a forward walk's page brought one of the peek's results
    # ($peekIds, archive id -> 1): the walk has read the archive up to the
    # peek then, and the peek read it from there to its end. By the ids, as
    # stamps say nothing certain of the archive's order: a second may hold
    # more messages than a page, and a server may archive one behind another
    # with an earlier stamp. Up to the page's `last` only: beside one past
    # it another may have been left out (mam.tcl PageEdge).
    proc MeetsPeek {mamResult peekIds} {
        if {![dict size $peekIds]} { return 0 }
        set last [dict getdef $mamResult last ""]
        foreach m [dict get $mamResult messages] {
            set id [xsearch $m -get @id]
            if {[dict exists $peekIds $id]} { return 1 }
            if {$id eq $last} break
        }
        return 0
    }

    method MergeCatchupPage {acc pageResult} {
        lassign $pageResult pageCounts pageFloor pageMin pageTop - pageFirst pageLast
        dict set acc last [dict merge [dict getdef $acc last {}] $pageLast]
        # (a walk back: the later page is the older)
        dict set acc firsts [dict merge [dict getdef $acc firsts {}] $pageFirst]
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

    # False while the archive says more history exists, we have a cursor to
    # ask from, and we haven't walked back far enough already.
    # The cap is one of lines, MaxCatchupPages of 50: $slack is how many of
    # the pages were none in all (PageWorth); three times the pages end it
    # whatever they brought.
    method CatchupIsLast {mamResult page {slack 0}} {
        if {[dict get $mamResult complete]} { return 1 }
        if {$page - $slack >= $::tacky_message::MaxCatchupPages || $page >= 3 * $::tacky_message::MaxCatchupPages} { return 1 }
        return [expr {![dict exists $mamResult first]
            || [dict get $mamResult first] eq ""}]
    }

    # ---- a new account's first walk ----------------------------------------

    # Whether the first walk is under way, and the run that is its, "".
    method inFirstWalk {} { return $FirstWalkLive }

    method firstRun {} { return $FirstWalkRun }

    # How far back a new account's first walk and the chats' peeks read:
    # the installation setting `first_sync_days` (a whole number of days,
    # 1 to 3650), 30 unless set.
    method windowUs {} {
        set days [tacky_setting_get $client first_sync_days ""]
        if {![string is integer -strict $days] || $days < 1 || $days > 3650} {
            return $::tacky_message::FirstWalkWindowUs
        }
        expr {$days * 86400 * 1000000}
    }

    # A new account's first walk: the last 30 days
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
        if {$BookmarksSeen || $::tacky_message::FirstWalkWaitMs <= 0} {
            $self StartFirstWalk
            return
        }
        # A second <Ready> inside the wait (a rebind after a resource
        # conflict) re-arms; the old timer would release a page of its own
        # under the same bracket.
        if {$FirstWalkTimer ne ""} { tacky::clock after cancel $FirstWalkTimer }
        set FirstWalkTimer [tacky::clock after $::tacky_message::FirstWalkWaitMs [mymethod FirstWalkWaitOver]]
        $self StartFirstWalk
    }

    # The bookmarks fetch answered (bookmarks.tcl Fetched), whatever it
    # said: an account with no bookmarks gets item-not-found and never a
    # <Changed>, so a walk waiting for that would wait out the whole
    # FirstWalkWaitMs.
    method bookmarksIn {args} {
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
        if {[$syncs run ""] eq ""} return
        set FirstWalkLive 1
        set FirstWalkRun [$syncs run ""]
        set from [expr {[tacky::clock microseconds] - [$self windowUs]}]
        set acc [dict create counts {} mins {} floor "" mode backward \
            start [FormatTimestampISO $from] run [$syncs run ""] firstWalk 1 safe 1]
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
        switch $op {
            get {
                set text [tacky::kept::get $client message first_walk]
                if {[llength $text] != 3 || ![string is integer -strict [lindex $text 2]]} { return {} }
                return $text
            }
            set { tacky::kept::put $client message first_walk $args }
            clear {
                if {[llength [$self FirstWalkCursor get]]} { tacky::kept::drop $client message first_walk }
            }
        }
    }

    # An unfinished first walk, walked on from its cursor: once the run
    # that follows a connect has settled (syncs.tcl settled), so what came
    # since the walk stopped is read first, as any connect reads it. The
    # same shape as the first walk, its page count carried on, so the two
    # together read no more pages than one first walk would.
    method ContinueFirstWalk {} {
        if {![$message IsLive] || [$syncs run ""] ne ""} return
        set cursor [$self FirstWalkCursor get]
        if {![llength $cursor]} return
        lassign $cursor before start page
        if {$page >= $::tacky_message::MaxCatchupPages} {
            $self FirstWalkCursor clear
            return
        }
        if {![$syncs start ""]} return
        set CatchupRetried 0
        set FirstWalkLive 1
        set FirstWalkRun [$syncs run ""]
        jlog debug "catch-up: the first walk stopped short; walking on before '$before' from page [expr {$page + 1}]"
        set acc [dict create counts {} mins {} floor "" mode backward \
            start $start before $before run $FirstWalkRun firstWalk 1]
        $self CatchupQuery $acc [expr {$page + 1}]
    }

    # ---- the gap before our presence ---------------------------------------

    method gapReset {} {
        set PresenceSeen 1
        set GapHeld ""
        if {$GapTimer ne ""} {
            tacky::clock after cancel $GapTimer
            set GapTimer ""
        }
    }

    method presence {} {
        set PresenceSeen 1
        if {$GapTimer ne ""} {
            tacky::clock after cancel $GapTimer
            set GapTimer ""
        }
        if {$GapHeld ne ""} { $self AskGap }
    }

    method presenceSeen {} { return $PresenceSeen }

    # Whether the settle of the account run waits for the gap query
    # (GapHeld): the run's newest page was asked before the server had our
    # presence. It is asked once the presence is back (`presence`), or
    # after GapWaitMs without it (a server that does not reflect it), and
    # its rows are filed as a walk's page, inside the same bracket: one
    # <CatchupDone> per chat counts them with the run's.
    method HoldForGap {acc complete reason} {
        if {!$::tacky_message::GapCheck || $TopAskedSeen || $reason ne "" || ![dict exists $acc run]
                || ![$syncs current "" [dict get $acc run]]
                || [dict getdef $acc noArchive 0]} { return 0 }
        set GapHeld [list $acc $complete $reason]
        set GapPages 0
        if {$PresenceSeen} {
            $self AskGap
        } elseif {$GapTimer eq ""} {
            set GapTimer [tacky::clock after $::tacky_message::GapWaitMs [mymethod presence]]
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
            $self NoteRunLast $mamResult $last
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
        set q [list -max $::tacky_message::ForwardPageMax]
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
        $client mam query {*}$q -command [list $message stanzaids afterRooms \
            [mymethod OnGap [dict get $acc run] $after]]
    }

    method OnGap {run after mamResult} {
        if {![$syncs current "" $run] || $GapHeld eq ""} return
        lassign $GapHeld acc complete reason
        if {[dict exists $mamResult error]} {
            # What the gap holds is unknown: a forward run is settled as
            # one that stopped short (a `newer` hole above its top, the
            # frontier kept), so the next connect walks it.
            jlog warn "catch-up: the gap query after '$after' failed; settling short"
            set GapHeld ""
            if {[$self CatchupMode $acc] eq "forward"} {
                dict set acc gapUnread [expr {$complete ? "read" : "short"}]
                set complete 0
            }
            $self SettleCatchup $acc $complete $reason
            return
        }
        $self ArchivedCalls $mamResult
        $store transaction {
            lassign [$archivepage filePage $mamResult "" "" 0 ""] pageCounts - - pageTop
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
        if {$last ne ""} { $self NoteRunLast $mamResult $last }
        incr GapPages
        if {![dict get $mamResult complete] && $last ne "" && $last ne $after
                && $GapPages < $::tacky_message::MaxForwardPages} {
            set GapAfter $last
            set GapHeld [list $acc $complete $reason]
            $self AskGap
            return
        }
        set GapHeld ""
        $self SettleCatchup $acc $complete $reason
    }

    # ---- a run settled, and the holes around it ----------------------------

    # Close the whole run at once: one <CatchupDone> per chat carrying every
    # page's share, so notify doesn't alert per page and re-alert on the next.
    method SettleCatchup {acc complete {reason ""}} {
        if {[$self HoldForGap $acc $complete $reason]} return
        set forward [expr {[$self CatchupMode $acc] eq "forward"}]
        set peekHoles [dict getdef $acc peekHoles {}]
        # A walk that met the peek is complete whatever the server said: the
        # peek read the archive from there to its end (MeetsPeek). Not where
        # what followed the peek went unread (OnGap).
        set gapUnread [dict getdef $acc gapUnread ""]
        set met [dict getdef $acc peekMet 0]
        if {$forward && !$complete && $met && $gapUnread eq ""} {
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
                set top [dict getdef $acc top ""]
                set peekFloor [dict getdef $acc peekFloor ""]
                if {$gapUnread ne ""} {
                    # Read up to the gap, which lies above every chat.
                    if {$met || $gapUnread eq "read"} { $self SweepProvenHoles $acc }
                    $self PlaceReconnectHoles {} $top
                } elseif {$top ne "" && $peekFloor ne "" && $top >= $peekFloor} {
                    # Its rows stand among the peek's by their stamps, and it
                    # has not met the peek: its pages' sweeps may have taken
                    # the peek's holes, and no stamp says which chat is
                    # proven.
                    $unreadspans keepPeek $peekHoles
                    $self PlaceReconnectHoles [dict keys $peekHoles] $top
                } else {
                    $self PlaceReconnectHoles [dict keys $peekHoles] $top $peekFloor
                }
            } else {
                $unreadspans floors [dict get $acc mins] [dict getdef $acc firsts {}] [dict get $acc floor]
                $self BracketBelowFloor [dict get $acc mins] [dict get $acc floor]
            }
        } elseif {$forward} {
            $self SweepProvenHoles $acc
            if {[dict getdef $acc anchorTs ""] ne ""} { $self KeepPlace $acc }
            # A fault of ours in the new start is no reason to leave the walk
            # without its end: the old start stays then, for the next walk.
            if {[catch {
                $store transaction {
                    $walkstarts lostRead "" [dict getdef $acc lost ""]
                    $message HeldStill
                }
            } err opts]} {
                if {[$store StorageError $err $opts]} { return -options $opts $err }
                $store Fault "the start of what is held" $err $opts
            }
        }
        # A first walk went on from no row's id: its newest result is a place.
        if {!$forward && [dict getdef $acc safe 0]} { $self KeepPlace $acc }
        if {$complete && [dict exists $acc run]
                && [$syncs current "" [dict get $acc run]]} {
            set WalkComplete 1
            $self ReadTo
        }
        # The rows still sealed, opened now, are this run's arrivals too.
        set counts [dict get $acc counts]
        dict for {jid n} [$message SettleSealed $complete] { dict incr counts $jid $n }
        # Before the chats' <CatchupDone>: a front end reconciling on that
        # finds the rows' ticks already told.
        $message FlushSyncMarkers
        set RunCounts {}
        set totalCount 0
        dict for {jid n} [dict getdef $acc peekCounts {}] { incr totalCount $n }
        dict for {jid n} $counts {
            $client emit message <CatchupDone> -jid $jid -count $n
            incr totalCount $n
        }
        set ended [expr {[dict exists $acc run] && [$syncs current "" [dict get $acc run]]}]
        $syncs settled "" $totalCount $reason
        if {$ended} { catch {$client CallInboxWalked} }
        # Anything still pending after the archive has had its say either
        # never reached the server or predates what the archive covered.
        $message RetryPending [dict get $acc floor] $complete
        # Captions and album sources of ours whose message the server took
        # while none could follow (FlushAttachTails); a room's go once it is
        # joined (OnMucJoined's walk, FlushRoomRetry).
        $message FlushAttachTails
        # Once per client: a 1:1 chat with a room's own JID back as the
        # room's (TidyRoomChats), with the archive read and the
        # session up for a room's disco#info.
        if {!$RoomChatsTidied} {
            set RoomChatsTidied 1
            if {[catch {$message TidyRoomChats} err]} {
                jlog warn "1:1 chats with rooms not tidied: $err"
            }
        }
    }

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
    method SweepProvenHoles {acc} {
        set from [dict getdef $acc sweepFloor ""]
        if {$from eq ""} { set from [dict get $acc floor] }
        set origin [dict getdef $acc provenFrom ""]
        if {$origin ne "" && ($from eq "" || $origin < $from)} { set from $origin }
        if {$from ne ""} { $store hole removeAboveArchived $from }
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
        set newest [$store newestArchived]
        foreach {jid newestTs} $newest {
            if {[string match {*\?join} $jid]} continue
            if {$jid in $except} continue
            if {$provenFrom ne "" && $newestTs >= $provenFrom} continue
            $store hole remove $jid newer $newestTs
            if {$top ne "" && $top > $newestTs} { set newestTs $top }
            $store hole add $jid newer $newestTs
        }
    }

    # A walk back that stopped short brought nothing of some chats that have
    # rows below where it stopped: the offline store's messages, say, which
    # came in while it ran, or live ones of a server that names no archive
    # id. What the archive holds between the newest of those rows and the
    # walk's floor is unknown, and nothing else says so -- the next run
    # anchors above it. A `newer` hole above it in each such chat; and an
    # `older` one below it, for the rows under it are no archive's page
    # either: the offline store holds what came while no device of ours was
    # on, and what came between is the archive's alone. A page back from
    # there goes on in the archive to its start.
    method BracketBelowFloor {mins floor} {
        if {$floor eq ""} return
        foreach {jid ts} [$store newestUnder $floor] {
            if {[string match {*\?join} $jid] || [dict exists $mins $jid]} continue
            if {[$chatpeek peeked $jid] || [$message writers private $jid] ne ""} continue
            $unreadspans mark $jid newer $ts
            $unreadspans mark $jid older $ts
        }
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
        $walkstarts lostNowhere ""
        $self SettleCatchup $acc 0 no-archive
    }

    # The holes of the 1:1 chats, gone: on an account with no archive
    # they mark nothing that can be fetched, and the chat's view stopped
    # at each (messagestore get latest). Once per client, at the first
    # run that finds the archive missing.
    method DropArchiveHoles {} {
        if {$ArchiveHolesDropped} return
        set ArchiveHolesDropped 1
        foreach {jid _} [$store newestArchived] {
            if {[string match {*\?join} $jid]} continue
            $store hole removeBetween $jid 0 9223372036854775807
        }
    }
}

namespace eval ::tacky_message_accountwalk { namespace path [list ::tacky_message {*}[namespace path]] }
