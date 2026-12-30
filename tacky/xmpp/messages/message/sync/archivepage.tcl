if 0 {
    XEP-0313, Message Archive Management: one page of an archive filed.
    tacky_message_archivepage, the message module's part `archivepage`.

    Each result goes to the chat it belongs to or is dropped (Route), what
    it says is applied and stored (Take), and the span of time the page
    proves is swept of holes (Sweep). All of it is one commit, made within
    the stanza that ended the page, so it is on disk before that stanza is
    acked. Nothing is told as <New>: what an archive brings is no arrival.

    The face:
      filePage MAMRESULT CHAT ?SWEEPFLOOR? ?TAIL? ?PEEKFLOOR? ?REPLAY? ?AFTER? ?BEFORE?
                       {counts floor mins top peers firsts last} of the page
      fileAhead ...    the same for a page read before the older ones (a peek)
      fileSealed RESULTS   a page the call tier sealed; the new rows per chat
      fileUnsaved STANZA   the row in place of a live message let go of
      ahead            whether a peek's page is being filed
      holds CHAT       whether a send the row being filed sets off waits
      walkMax BASE     how many lines a walk's next page asks for

    Asked of the module, for a result
      where it goes      PeerChat, InviteChat, MucsubArchived, unlisted hold
      whether it may     strangers archivedBlocked, hold and dropped,
                         CarrierAdmitted, BeforeFirstUp
      what it says       ParseResultNode, ApplyPatchVerdict, ApplyOpened,
                         HandleConfirmation, AbsorbRun, TellServerId,
                         Relocate, MergeP2pAnnouncement, CarriedNick
    and for the page strangers weWroteTo and takeHeld (whom it shows we
    wrote to), strangers memo (what is asked once a page), FlushRuns, EmitTail, the
    read points' resolve, noteOwn and seed; FromServerClock.

    While a page is filed one dict goes with it, the page's own (a page may
    be filed within another, muc's answer on an invite), in filePage's
    `page`:
      floor, top   the oldest and the newest stamp of any result: the span
                   the archive just spoke for. Of every result, what is
                   dropped and what is no row included: a minimum of rows
                   alone would sit above the true floor and over-report
                   non-delivery
      mins, maxs   chat -> the same of its rows alone
      firsts       chat -> the archive id of its first row
      copies       chat -> 1: a subscribed room's (MUC/Sub) the page
                   brought messages for; told its tail, never swept
      nicks        {jid nick ts ...}: the nicks new 1:1 messages carried
      counts       chat -> how many rows the page stored
      peers        how many rows of a peer's it put on screen: stored now,
                   or found stored and readable; not our own, not one kept
                   sealed. What the account's peek goes on for
}

tacky::type tacky_message_archivepage {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes
    option -syncs -readonly yes
    option -roomwalks -readonly yes

    variable client
    variable message
    variable store
    variable syncs
    variable roomwalks

    # 1 while a page is filed.
    variable InPage 0
    # 1 while a peek's page is: its rows come before the older ones the
    # walk brings, so an OMEMO row may be opened out of order within the
    # ratchet's skip, or is kept sealed for the walk to open in order
    # (DecryptPhase, omemo.tcl).
    variable Ahead 0
    # What a line of the last page of five or more took to file, us.
    variable LineUs 0
    # The rows a correction landed on while the archive page being filed
    # was read (filePage, the module's IngestMamBatch): {chat,rowTs 1 ..}. A page's
    # results come oldest first, so a later correction on it with the same
    # stamp as one applied before it on the page is the newer (EditTieWins).
    variable PageEdits {}
    typevariable PageLeast 10
    # How far apart one server's stamps of one message may lie.
    typevariable StampsApartUs 1000000

    constructor {args} {
        $self configurelist $args
        foreach part {client message store syncs roomwalks} { set $part $options(-$part) }
    }

    # Whether a send an archived row sets off now waits for the settle: the
    # row is a sync's page's and its chat quiet. A live message during a
    # sync is answered as it comes.
    method holds {chatJid} {
        expr {$InPage && [$syncs quiet $chatJid]}
    }

    method ahead {} { return $Ahead }

    # How many lines a walk's next page asks for: $base, or fewer where the
    # last page took so long to file that one of $base would stand over
    # PageBudgetUs, a slow device's or a busy one's. A page is filed in one
    # commit and in one go, and the stream is not read meanwhile, nor its
    # <r/> answered; between two pages it is.
    method walkMax {base} {
        if {$LineUs * $base <= $::tacky_message::PageBudgetUs} { return $base }
        expr {min($base, max($PageLeast, $::tacky_message::PageBudgetUs / $LineUs))}
    }

    # ---- a page ---------------------------------------------------------

    # $fixedChatJid keys every result to one chat, for a room's page, whose
    # stanzas carry the room in `from`; "" routes each off its envelope.
    #
    # One archive answered this page, so RSM makes it contiguous from its
    # floor to its top for every chat it covers, not only for those that
    # met a row stored already. A hole a covered chat holds in that span is
    # a proven false positive and is swept.
    #
    # $sweepFloor, when given, is a lower bound the caller has already
    # proven contiguous up to the page (a forward walk's anchor): the sweep
    # reaches down to it rather than to the page's own oldest.
    #
    # $tail is 1 for a room's newest page (an empty <before/>): nothing
    # newer was archived when it answered, so the page speaks for
    # everything above its newest message too, up to now.
    #
    # $peekFloor, a forward walk's after a peek, and a page's of a walk back:
    # the stamp from which pages read before this one stored newer rows than
    # its own (NewerAt).
    #
    # $replay is 1 for results held back earlier and filed now (the
    # stranger rule's, HoldStranger; an invite muc has asked about): they
    # bound and sweep nothing, their own page did, and are not held again.
    #
    # $after is the archive id the page was asked after, of $fixedChatJid.
    #
    # $before is where the newest row of a chat stands that the archive has
    # before all the page brings of it, chat -> stamp (Behind). The page's own
    # `last` is that map for the page after it.
    method filePage {mamResult fixedChatJid {sweepFloor ""} {tail 0} {peekFloor ""} {replay 0} {after ""} {before {}}} {
        set began [tacky::clock microseconds]
        set results [dict get $mamResult messages]
        set myBareJid [jid bare [$client cget -jid]]
        # Who the page shows we wrote to, judged before any of its results
        # is filed: the stranger rule asks the store at each row, and a
        # newest-first page puts a reply ahead of our own older message to
        # its sender.
        set wrote [if {$fixedChatJid eq ""} { $message strangers weWroteTo $results $myBareJid }]
        set how [dict create chat $fixedChatJid me $myBareJid wrote $wrote \
            peekFloor $peekFloor replay $replay before $before ids [dict create]]
        foreach m $results {
            if {![catch {xsearch $m -get @id} sid] && $sid ne ""} { dict set how ids $sid 1 }
        }
        set page [dict create floor "" top "" mins {} maxs {} firsts {} copies {} nicks {} counts {} peers 0 last {} ours {}]
        if {$after ne "" && [set at [$store serverIdTs $fixedChatJid $after]] ne ""} {
            dict set page last $fixedChatJid $at
        }
        # The archive ids the page has brought so far, in its order. Beside
        # `page`: in it, it would be copied whole at each result.
        set sids {}

        set InPage 1
        $self Memo 1
        try {
            $store transaction {
                foreach resultNode $results { $self FileResult $how page sids $resultNode }
                if {!$replay} { $self Sweep $page $sweepFloor $tail }
                dict for {jid at} [dict get $page ours] { $message ReadByOwn $jid $at }
                $self ReadPoints [if {!$replay} { dict keys [dict get $page maxs] }]
            }
        } finally {
            set InPage 0
            $self Memo 0
        }

        # What the stranger rule held earlier in the run from someone this
        # page shows we wrote to: filed now, as its page would have filed it
        # with our row stored first.
        if {!$replay && [dict size $wrote]} {
            set again [$message strangers takeHeld [dict keys $wrote]]
            if {[llength $again]} {
                lassign [$self filePage [dict create messages $again complete 0] \
                    "" "" 0 "" 1] counts - - - peers
                dict for {jid n} $counts { Count page $jid $n }
                dict incr page peers $peers
            }
        }

        foreach {from nick ts} [dict get $page nicks] {
            if {[catch {$client nick Heard $from $nick $ts} err]} {
                jlog warn "nick: the nick $from carried was not kept: $err"
            }
        }
        $message FlushRuns
        dict for {jid _} [dict merge [dict get $page maxs] [dict get $page copies]] {
            $message EmitTail $jid
        }
        set n [llength $results]
        if {!$replay && $n >= 5} { set LineUs [expr {max(0, [tacky::clock microseconds] - $began) / $n}] }
        lmap key {counts floor mins top peers firsts last} { dict get $page $key }
    }

    # The page memos on ($on 1, emptied) or off: IsKnownRoom's
    # (message/strangers.tcl) and omemo's IsRoom (RoomMemo).
    method Memo {on} {
        if {$on} { set PageEdits {} }
        $message strangers memo $on
        catch {$client omemo RoomMemo $on}
    }

    # Of the page being filed or read: no correction yet; one landed on the
    # row of CHAT at TS; whether one had.
    method noEdits {} { set PageEdits {} }
    method edit {chatJid rowTs} { dict set PageEdits $chatJid,$rowTs 1 }
    method edited {chatJid rowTs} { dict exists $PageEdits $chatJid,$rowTs }

    # Whether a MAM error says the archive is not there at all: a service
    # the server does not have (RFC 6120 §8.3.3.19 service-unavailable, as
    # a server answers a namespace it does not serve, or
    # feature-not-implemented), rather than one that failed this once: an
    # error of type `wait` says to try again later, and is not this.
    method noArchive {mamResult} {
        expr {[dict getdef $mamResult error_condition ""]
                in {service-unavailable feature-not-implemented}
            && [dict getdef $mamResult error_type ""] ne "wait"}
    }

    method fileAhead {args} {
        set Ahead 1
        try { $self filePage {*}$args } finally { set Ahead 0 }
    }

    # A page of the account's archive the call tier walked and sealed
    # (client.tcl CallInboxWalk, lockedinbox.tcl), its <result/> nodes as they
    # came, filed by CallInboxReplay as a page of our own walk is: what is
    # here already is a duplicate, and so is what the full walk brings
    # again. It proves nothing of the span around it. Returns the new rows
    # per chat, which the replay tells as <CatchupDone>.
    method fileSealed {results} {
        lindex [$self filePage [dict create messages $results complete 0 first "" last ""] "" ""] 0
    }

    # ---- one result -----------------------------------------------------

    # One savepoint a result (transactions nest). One that fails to be
    # filed is a fault of the filing: it takes back its own writes only, is
    # logged (messagestore Fault), leaves a placeholder, and bounds and
    # counts nothing, so the holes around it stay for paging to ask again.
    # An error of the storage itself (a busy or full file, a disk error)
    # takes the whole page back: raised, the page is not committed, its
    # frontier not moved, and the next connect walks it again.
    method FileResult {how pageVar sidsVar resultNode} {
        upvar 1 $pageVar page $sidsVar sids
        set before $page
        set newSid ""
        # Where the filing had come to, for the placeholder.
        set chatJid ""
        set code [catch {
            $store transaction {
                set sid [xsearch $resultNode -get @id]
                if {$sid ne "" && ![dict exists $sids $sid]} {
                    dict set sids $sid 1
                    set newSid $sid
                }
                set route [$self Route $how page chatJid $resultNode]
                if {[dict size $route]} { $self Take $how page $sids $resultNode $chatJid $route }
            }
        } err opts]
        if {$code == 0} return
        # A `return` of what was called that is to leave the page does; there
        # is no loop here for a break or a continue to end.
        if {$code == 2} { dict incr opts -level }
        if {$code != 1 || [$store StorageError $err $opts]} { return -options $opts $err }
        if {$newSid ne ""} { dict unset sids $newSid }
        set page $before
        if {[catch {xsearch $resultNode -get @id} sid]} { set sid ? }
        $store Fault "archive result $sid" $err $opts
        $self FaultPlaceholder $resultNode $chatJid
    }

    # A stamp the page's span takes in.
    proc Bound {pageVar ts} {
        upvar 1 $pageVar page
        if {$ts eq ""} return
        if {[dict get $page floor] eq "" || $ts < [dict get $page floor]} { dict set page floor $ts }
        if {[dict get $page top] eq "" || $ts > [dict get $page top]} { dict set page top $ts }
    }

    # $n rows more stored in $jid.
    proc Count {pageVar jid n} {
        upvar 1 $pageVar page
        dict set page counts $jid [expr {[dict getdef $page counts $jid 0] + $n}]
    }

    # When the archive stamped a result's forwarded stanza, on our clock.
    method ArchivedAt {fwdNode} {
        $message FromServerClock [ParseTimestamp [xsearch $fwdNode delay -ns urn:xmpp:delay -get @stamp]]
    }

    # The chat a result belongs to, into $chatVar, and {own copy}: own 1
    # for a message of ours, copy 1 for a subscribed room's kept by our own
    # archive. {} for one that is not to be stored; it bounds the page all
    # the same, but for one with no address and an invite.
    method Route {how pageVar chatVar resultNode} {
        upvar 1 $pageVar page $chatVar chatJid
        if {[dict get $how chat] ne ""} {
            set chatJid [dict get $how chat]
            return {own 0 copy 0}
        }
        set fwdNode [lindex [xsearch $resultNode forwarded -ns urn:xmpp:forward:0] 0]
        set msgNode [$client ingressAddresses [lindex [xsearch $fwdNode message] 0]]
        if {$msgNode eq ""} {
            jlog warn "MAM: skipping result with unroutable address" -stanza $resultNode
            return {}
        }
        set fromBare [jid norm [jid bare [xsearch $msgNode -get @from]]]
        set replay [dict get $how replay]
        set own [string equal -nocase $fromBare [dict get $how me]]
        set copy 0
        # A PM in the account archive goes to its room/nick chat, as it does
        # live (PeerChat).
        set chatJid [$message PeerChat [xsearch $msgNode -get [expr {$own ? "@to" : "@from"}]] $msgNode]
        if {!$own && ![$self RouteInvite $msgNode $resultNode $replay chatJid]} { return {} }

        # MUC/Sub: the service archives a subscribed room's messages under
        # our JID too, so this archive holds them beside the 1:1 ones
        # (https://docs.ejabberd.im/developer/xmpp-clients-bots/extensions/muc-sub/).
        # A groupchat from such a room (or ours to it) is filed in the
        # room's chat, as the room's own archive would file it. ejabberd
        # keeps the event itself there: the room's pubsub#event wrapper,
        # from its bare JID, round the groupchat, filed as the groupchat is.
        set event [HasTag $msgNode event]
        if {$event && [$message MucsubArchived $msgNode] ne ""} {
            set chatJid [jid norm [xsearch $msgNode -get @from]]?join
            set copy 1
        } elseif {$event && !$replay && [$message unlisted hold $resultNode $msgNode]} {
            Bound page [$self ArchivedAt $fwdNode]
            return {}
        } elseif {[xsearch $msgNode -get @type] eq "groupchat"} {
            set peer [xsearch $msgNode -get [expr {$own ? "@to" : "@from"}]]
            if {[jid valid $peer]} {
                set room [jid norm [jid bare $peer]]
                if {[catch {$client muc Subscribed $room} sub] == 0 && $sub} {
                    set chatJid ${room}?join
                    set copy 1
                }
            }
        }
        if {!$copy && [$self TakenElsewhere $how $msgNode $fwdNode $resultNode $fromBare $own $chatJid]} {
            Bound page [$self ArchivedAt $fwdNode]
            return {}
        }
        dict create own $own copy $copy
    }

    # A room-relayed invite goes to the room's chat, as live, and only where
    # live would have taken it: from a room we know or the stranger rule
    # admits (muc RoomKnownOrAdmitted). One live would have asked the room
    # about (VetInvite) is asked too, and filed once the room answers as a
    # conference (muc ArchivedInvite, FileVettedInvites). 0 for one that is
    # not filed now; 1 for any other message.
    method RouteInvite {msgNode resultNode replay chatVar} {
        upvar 1 $chatVar chatJid
        set inviteChat [$message InviteChat $msgNode]
        if {$inviteChat eq ""} { return 1 }
        set from [xsearch $msgNode -get @from]
        if {![$client muc RoomKnownOrAdmitted $from $msgNode] && ![$client muc ArchiveVetted $from]} {
            if {!$replay && [$client muc ArchivedInvite $from $msgNode $resultNode]} {
                jlog debug "MAM: relayed invite from $from waits on the room's answer"
            } else {
                jlog debug "MAM: relayed invite from $from dropped by the stranger rule"
            }
            return 0
        }
        set chatJid $inviteChat
        return 1
    }

    # Whether a result of the account's archive, no subscribed room's copy,
    # is not to be stored in its chat.
    method TakenElsewhere {how msgNode fwdNode resultNode fromBare own chatJid} {
        # A JID the account blocks (XEP-0191): live, the server keeps its
        # messages from us (section 3.6), but the archive may hold some,
        # kept before the block or archived ahead of the check.
        if {!$own && ![catch {$client blocking covers [xsearch $msgNode -get @from]} blocked] && $blocked} {
            jlog debug "MAM: message from $fromBare dropped: the account blocks it"
            return 1
        }
        # A to-device message is no message of a chat: the archive's copy is
        # how a device that was away gets a room key, from a contact or a
        # room's member alike. Taken there and never a row, ahead of the
        # stranger rule, which is about what is stored and shown.
        if {[HasTag $msgNode to-device] && [$client ask of takesArchived to-device $msgNode]} { return 1 }
        if {$own} { return 0 }
        # A mention's copy, which a room's service had the archive keep for
        # whoever was away: its owner files the message itself in its chat
        # once the page is.
        if {[HasTag $msgNode mentions]
                && [$client ask of takesArchived mention $msgNode $fromBare \
                    [$message BeforeFirstUp [xsearch $fwdNode delay -ns urn:xmpp:delay -get @stamp]]]} { return 1 }
        # The stranger rule (OnMessage) holds for what the archive kept while
        # we were away as much as for what arrives live: a stranger's message
        # is not stored, not alerted on and, sealed, never opened (no pre-key
        # spent, no heartbeat or heal sent back, which would tell the
        # stranger this account reads). Our own copies, a subscribed room's,
        # an invite the rule already judged and a PM from a room we know
        # pass, as they do live.
        if {[dict exists $how wrote $fromBare]
                || ![$message strangers archivedBlocked $fromBare $chatJid $msgNode]} { return 0 }
        # A carrier may know it for one of a group of ours.
        set admitted [$message CarrierAdmitted $chatJid $resultNode $msgNode]
        if {$admitted == 2} { return 0 }
        if {!$admitted} {
            jlog debug "MAM: message from $fromBare dropped: no subscription and messages_from_strangers is off"
            # A page further down this run may hold our message to them (a
            # walk newest-first): kept until the run ends.
            if {![dict get $how replay]} {
                $message strangers hold $fromBare $resultNode
                $message strangers dropped $fromBare [$self ArchivedAt $fwdNode]
            }
        }
        return 1
    }

    # What a result says, applied: a change to its message, a row to the
    # store. What is no row (a reaction, a correction, a retraction, a
    # stanza with nothing to show) bounds the page and no chat's span.
    method Take {how pageVar sids resultNode chatJid route} {
        upvar 1 $pageVar page
        set own [dict get $route own]
        set copy [dict get $route copy]
        set r [$message ParseResultNode $resultNode $chatJid $copy 0 [$self Behind $how $page $chatJid]]
        switch [dict get $r verdict] {
            confirmed { dict set page last $chatJid [dict get $r reconciled newtimestamp] }
            duplicate { dict set page last $chatJid [dict getdef $r stored_ts ""] }
        }
        if {[dict exists $r timestamp]} { Bound page [dict get $r timestamp] }
        if {[$message ApplyPatchVerdict $chatJid $r 1]} return
        set verdict [dict get $r verdict]
        if {$verdict eq "drop"} return
        $self NoteRow page $chatJid $r $copy [xsearch $resultNode -get @id]
        switch $verdict {
            confirmed {
                # Our send's echo; no proof of an overlap.
                $message HandleConfirmation $chatJid [list [dict get $r reconciled]]
            }
            new { $self TakeNew $how page $sids $resultNode $chatJid $r $own $copy }
            unreadable {
                # Counted in its day's run, not in the chat's catch-up
                # count: nothing to alert about.
                if {![dict get $r seen]} { $message AbsorbRun $chatJid $r }
            }
            duplicate {
                if {!$own && ![dict getdef $r sealed 0]} { dict incr page peers }
                # Told at the stamp the row has before a relocation moves it.
                if {[dict getdef $r sid_filled 0]} { $message TellServerId $chatJid [dict get $r stored_ts] }
                if {[dict getdef $r clock server] eq "server"} { $message Relocate $chatJid $r }
            }
            opened {
                # The walk's copy of a row the peek kept sealed, opened in
                # order: patched in place, and an arrival of this page when
                # it reads as a message (the peek counted the placeholder
                # for nothing).
                if {[$message ApplyOpened $chatJid $r]} {
                    Count page $chatJid 1
                    if {!$own} { dict incr page peers }
                }
            }
        }
    }

    # A row's place in the span its chat has on the page. Our archive holds
    # a subscribed room's messages only while we were not joined to it, so
    # it speaks for no span of the room's chat: a copy neither sweeps the
    # chat's holes nor places one, and one about to become the chat's row
    # has the room's walk start kept first.
    method NoteRow {pageVar chatJid r copy sid} {
        upvar 1 $pageVar page
        set ts [dict get $r timestamp]
        set verdict [dict get $r verdict]
        if {$copy} {
            dict set page copies $chatJid 1
            if {$verdict in {new unreadable}} { $roomwalks pinStart $chatJid $ts }
            return
        }
        if {![dict exists $page firsts $chatJid]} { dict set page firsts $chatJid $sid }
        set lo $ts
        set hi $ts
        # A message here already bounds the page where its row stands too,
        # when that is about the same time: a server may stamp its offline
        # copy and its archive's a millisecond apart (Openfire), and the
        # hole beside the row, just outside the archive's stamps, would
        # hide it.
        if {$verdict eq "duplicate"} {
            set at [dict getdef $r stored_ts ""]
            if {$at ne "" && abs($at - $ts) <= $StampsApartUs} {
                set lo [expr {min($at, $ts)}]
                set hi [expr {max($at, $ts)}]
            }
        }
        if {![dict exists $page mins $chatJid] || $lo < [dict get $page mins $chatJid]} {
            dict set page mins $chatJid $lo
        }
        if {![dict exists $page maxs $chatJid] || $hi > [dict get $page maxs $chatJid]} {
            dict set page maxs $chatJid $hi
        }
    }

    method TakeNew {how pageVar sids resultNode chatJid r own copy} {
        upvar 1 $pageVar page
        set ts [dict get $r timestamp]
        # XEP-0172 section 4.3, as live (OnMessage): the archive's copy of
        # the peer's own message names them too. Heard once the page is
        # committed.
        if {!$own && !$copy} {
            set msgNode [lindex [xsearch [lindex [xsearch $resultNode forwarded \
                -ns urn:xmpp:forward:0] 0] message] 0]
            if {$msgNode ne "" && ![catch {jid norm [jid bare [xsearch $msgNode -get @from]]} from]} {
                set nick [$message CarriedNick $chatJid $from $msgNode]
                if {$nick ne ""} { dict lappend page nicks $from $nick $ts }
            }
        }
        # A direct file's announcement read here rather than live goes onto
        # the row its session made, as live.
        set msg [dict get $r msg]
        if {[$message MergeP2pAnnouncement $chatJid msg]} return
        if {[$self NewerAt $how $sids $chatJid $ts]} { dict set msg before_stored 1 }
        set stored [$store store [list $msg]]
        # Where it stands, not where its stamp would have it: what follows it
        # on the page follows it here (ParseResultNode, `behind`).
        if {[llength [dict get $stored inserted]]} { dict set page last $chatJid [lindex [dict get $stored inserted] 0] }
        if {[dict getdef $msg own_id ""] ne ""} { dict lappend page ours $chatJid {*}[dict get $stored inserted] }
        # A row kept sealed for the walk to open in order is no arrival yet.
        if {[llength [dict get $stored inserted]] && ![dict getdef $r sealed 0]} {
            Count page $chatJid 1
            if {!$own} { dict incr page peers }
        }
    }

    # Where the row of $chatJid stands that the archive has right before the
    # page's next result of it: the page's last, else the newest from before the
    # page (filePage's $before), unless the page brings that one yet. The rows
    # of a peek leave room under them for what the walk puts between.
    method Behind {how page chatJid} {
        if {[dict exists $page last $chatJid]} { return [dict get $page last $chatJid] }
        set at [dict getdef $how before $chatJid ""]
        if {$at eq "" || [dict exists $how ids [$store cursorServerId $chatJid after $at]]} { return "" }
        expr {$Ahead ? $at + $::tacky_messagestore::BelowRunUs : $at}
    }

    # Whether the row of $chatJid at $ts is newer than one of that stamp this
    # page brings now: one the page itself brings later, or stored from a page
    # above this one (the peek's, or a walk back's), whose floor is `peekFloor`,
    # and not brought by this page so far.
    # Within a page the archive's order is the results' own.
    method NewerAt {how sids chatJid ts} {
        set at [$store rowAt $chatJid $ts]
        if {$at eq ""} { return 0 }
        set sid [dict getdef $at server_id ""]
        if {$sid eq "" || [dict exists $sids $sid]} { return 0 }
        if {[dict exists $how ids $sid]} { return 1 }
        set floor [dict get $how peekFloor]
        expr {$floor ne "" && $ts >= $floor}
    }

    # What the filing could not file leaves a row in its place in $chatJid
    # ("" when it failed before knowing the chat: then only the log has it):
    # its stamp, sender and archive id, the result as it came in raw_xml,
    # and a notice of type `fault`. Nothing vanishes without a trace, the
    # archive's copy is a duplicate of it at the next walk, and the version
    # that mends the filing has what it needs to file it. Like any notice
    # it is no chat's last message, unread or alert.
    method FaultPlaceholder {resultNode chatJid} {
        if {$chatJid eq ""} return
        set fwd [lindex [xsearch $resultNode forwarded -ns urn:xmpp:forward:0] 0]
        set ts [$self ArchivedAt $fwd]
        if {$ts eq ""} return
        set rawFrom [xsearch [lindex [xsearch $fwd message] 0] -get @from]
        set code [catch {
            $store store [list [dict create timestamp $ts chat_jid $chatJid \
                from_jid [NormalizeAuthorJid $chatJid $rawFrom] \
                from_resource [SplitFromResource $chatJid $rawFrom] \
                body "" server_id [xsearch $resultNode -get @id] own_id "" origin_id "" \
                raw_xml [::tacky::core::xml::write $resultNode] \
                notice [dict create type fault]]]
        } err opts]
        if {$code == 1} {
            if {[$store StorageError $err $opts]} { return -options $opts $err }
            $store Fault "placeholder of archive result [xsearch $resultNode -get @id]" $err $opts
        }
    }

    # The live message $stanza, let go of without having been stored
    # (client.tcl StoreFailed): the row in its place, as a result's that could
    # not be filed, where a person would have seen something. Raises when the
    # store fails that too. (Not asked here: the rules the chain might have
    # dropped it by. The row says only that something came.)
    method fileUnsaved {stanza} {
        if {$stanza eq "" || [xsearch $stanza -get @type] in {error headline}
                || ![$message ForAPerson $stanza]} return
        set from [xsearch $stanza -get @from]
        if {![jid valid $from]} return
        if {[$message MucsubArchived $stanza] ne ""} {
            set chat [jid norm $from]?join
        } elseif {[xsearch $stanza -get @type] eq "groupchat"} {
            if {![$message strangers knowsRoom [jid norm [jid bare $from]]]} return
            set chat [jid norm [jid bare $from]]?join
        } else {
            set peer [if {[jid fromMe $from [$client cget -jid]]} {xsearch $stanza -get @to} else {string cat $from}]
            if {$peer eq ""} return
            set chat [$message PeerChat $peer $stanza]
        }
        lassign [$message stanzaids envelope $stanza $chat] sid own origin
        if {[$store holdsAnyId $chat [list $sid $origin]]} return
        set at [ParseTimestamp [xsearch $stanza delay -ns urn:xmpp:delay -get @stamp]]
        if {$at eq ""} { set at [$message ToServerClock [tacky::clock microseconds]] }
        $self FaultPlaceholder [j result -ns urn:xmpp:mam:2 -id $sid {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [FormatTimestampISO $at]
                j #as-is $stanza
            }
        }] $chat
        $message EmitTail $chat
    }

    # ---- what the page proves --------------------------------------------

    # The page speaks for everything from its floor up, so each chat is
    # swept from there rather than from its own oldest message: a reconnect
    # hole sits below the new arrivals that displaced it. The newest page
    # speaks up to now: the hole a kick left sits just above the room's
    # newest message, and when that is the page's newest too (what followed
    # came in live, not archived yet) the page's own span is empty.
    method Sweep {page sweepFloor tail} {
        set now [tacky::clock microseconds]
        dict for {jid maxTs} [dict get $page maxs] {
            set minTs [dict get $page mins $jid]
            set from [expr {min($minTs, [$self SweepEdge $jid [dict get $page floor] $minTs])}]
            if {$sweepFloor ne "" && $sweepFloor < $from} { set from $sweepFloor }
            set to $maxTs
            if {$tail && $now > $maxTs} { set to [$self SweepEdge $jid $now $maxTs] }
            $store hole removeBetween $jid $from $to
        }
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
    method SweepEdge {jid far edge} {
        if {$far eq "" || $far == $edge} { return $edge }
        lassign [lsort -integer [list $far $edge]] lo hi
        if {[$store citizenBetween $jid $lo $hi]} { return $edge }
        return $far
    }

    # The page's new messages of ours have moved the read points (ReadByOwn).
    # The items kept from <Ready> get their chance now, the rows they name may
    # be here. A chat of $chats with no read point at all, for which the node
    # holds no item (a fresh device, a chat only older clients read), is
    # seeded by the newest message of ours (mds seed).
    method ReadPoints {chats} {
        $message mds resolve
        foreach jid $chats {
            if {![$message mds noPoint $jid]} continue
            # (of a room also what is from before we first came into it,
            # whoever wrote it: the later of the two)
            foreach ts [list [$store newestOwnTs $jid] \
                    [if {[string match {*\?join} $jid]} { $message RoomHistoryEdge $jid }]] {
                if {$ts ne ""} { $message mds noteOwn $jid $ts }
            }
        }
        $message mds seed
    }
}

namespace eval ::tacky_message_archivepage { namespace path [list ::tacky_message {*}[namespace path]] }

# The archive ids a page asked backwards ($mamResult) proves nothing is
# missing above: all, but those outside the cursor it is followed from,
# where that is one inside the page (mam.tcl PageEdge): beside those one
# may have been left out.
proc ProvenIds {mamResult} {
    set ids [lmap r [dict get $mamResult messages] { xsearch $r -get @id }]
    lrange $ids [expr {max(0, [lsearch -exact $ids [dict getdef $mamResult first ""]])}] end
}

# A peek's page kept for the walk that comes up to it, archive id -> result in
# the archive's order: what the server would send again. {} for a page that
# does not hold all it speaks for, up to its `last`, or a result with no id.
proc KeptOf {mamResult} {
    set proven [ProvenIds $mamResult]
    set kept [dict create]
    foreach id $proven r [lrange [dict get $mamResult messages] end-[expr {[llength $proven] - 1}] end] {
        dict set kept $id $r
    }
    if {![llength $proven] || "" in $proven || [dict size $kept] != [llength $proven]
            || [lindex $proven end] ne [dict getdef $mamResult last ""]} { return {} }
    return $kept
}

# How many results lie between where a walk goes on from and what the peek kept
# of the archive ($kept), by the count the archive gave with the peek's page:
# -1 where it gave none. A guess: it counts from the peek's `start`.
proc LeftBelow {mamResult kept} {
    set count [dict getdef $mamResult count ""]
    if {![::tacky::xmpp::isint $count] || ![dict size $kept]} { return -1 }
    expr {max($count - [dict size $kept], -1)}
}

# A walk's page of $max, no longer than to where the peek begins, $left results
# on (LeftBelow; less than none: not known). Ten at the least, as it is a guess:
# one too short is followed by a whole page, one too long brings a few again.
# One more than are left for the peek's first, and one ($again 1) where the
# archive brings the cursor's own result again (mam.tcl again).
proc UpToPeek {max left again} { expr {$left < 0 ? $max : min($max, max($left + 1 + $again, 10))} }

# How many results a forward page asked after $after went on by: those up to
# its `last`, where the next is asked from (mam.tcl PageEdge may name one
# further inside), but for $after itself, brought again.
proc WentOn {mamResult after} {
    set last [dict getdef $mamResult last ""]
    set n 0
    foreach m [dict get $mamResult messages] {
        set id [xsearch $m -get @id]
        if {$id ne $after} { incr n }
        if {$id eq $last} break
    }
    return $n
}

# The page of at most $max results that follows $after in what a peek kept
# (KeptOf), as the archive answers one, never its last: what came since the
# peek is the archive's to say. {} where $after is not in it, or is its end.
proc KeptAfter {kept after max} {
    if {![dict exists $kept $after]} return
    set ids [dict keys $kept]
    set at [lsearch -exact $ids $after]
    set ids [lrange $ids $at+1 [expr {$at + $max}]]
    if {![llength $ids]} return
    dict create messages [lmap id $ids { dict get $kept $id }] complete 0 first [lindex $ids 0] last [lindex $ids end]
}
