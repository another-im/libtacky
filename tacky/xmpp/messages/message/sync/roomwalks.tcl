if 0 {
    XEP-0313, Message Archive Management: the joined rooms' own archives.
    tacky_message_roomwalks, the message module's part `roomwalks`. The
    account's archive holds no groupchat, so nothing else brings a room level.

    At the join a room's newest page comes first (the peek, OnMucPeek), so
    it draws within one round trip; with nothing of the room stored that
    page is all it gets. A room joined again after a lock (an unlock's client,
    on the session the room was read on before) is read on from there instead
    (OnwardFrom). With a stored row the peek did not reach, the span
    between is unknown, a hole stands under the peek, and the room's walk
    fills it forward from that row (OnMucCatchupForward), in line behind the
    account's walk and at most MaxRoomWalks at once, the room with the
    newest message first (PumpRoomWalks). Where a walk got to is kept in the
    store (RoomFrontier) until it ends complete.

    The face:
      catchUp CHAT        a room was joined: its peek is asked
      left ROOM INVOLUNTARY   it was left; put out, it is bracketed
      syncing CHAT        whether its archive is still to be read
      inLine CHAT         whether its walk waits in line
      walkOver KEY        a sync settled: the next in line walk
      hold ON             no walk starts meanwhile
      idsSaid ROOM        it has said what it does
      fresh, resumed, down    the stream is a new one, resumed, is gone
      pinStart CHAT ?TS?  where its walk is to start is kept before a copy
                          the account's archive had becomes its newest row
      joining ROOM        our join of it is on its way
      historyEdge CHAT    the stamp of its newest line from before we came
      askAgain CHAT ?ON?  a room we are in is asked on the resumed stream, as
                          one whose walk the drop cut

    Asked of the module: IsLive, stanzaids afterRooms, SettleSealed, as the
    account's walk asks them.

    Where a walk starts is a dict:
      mode, value   `after` an archive id, or `start` from a stamp
      sweepFloor    the stamp of it: how far down a page's sweep may reach
      probes        what to try should the archive not know the id
      peeked        1 when a peek is above the gap; peekFloor its floor
      left          how many results lie below that peek still (LeftBelow)
}

tacky::type tacky_message_roomwalks {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes
    option -syncs -readonly yes
    option -walkstarts -readonly yes
    option -archivepage -readonly yes
    option -unreadspans -readonly yes

    variable client
    variable message
    variable store
    variable syncs
    variable walkstarts
    variable archivepage
    variable unreadspans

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
    # What the peeks of the rooms in line or walking brought, room chat jid ->
    # archive id -> result (archivepage.tcl KeptOf), at most KeptMax of them
    # in all: the walk reads them from here where it comes up to them, not from
    # the room once more.
    variable PeekKept {}
    typevariable KeptMax 500
    # Set while a resumed stream settles the account run it is about to
    # start again: no room walk starts in between.
    variable RoomWalksHeld 0
    # The rooms whose sync a drop cut (OnDisconnect): room chat -> 1. A
    # stream that resumes keeps the rooms, so no <Joined> asks them again;
    # OnResumed does. A fresh stream forgets them: its rooms join anew.
    variable RoomsCut {}
    # The room chats `pinStart` has looked at since their frontier was
    # last forgotten: room chat -> 1, so a page of MUC/Sub copies asks the
    # store once a room.
    variable RoomPinSeen {}

    # Rooms read on from a stored row's id before they said whose their ids
    # are (IdsUnsaid): room chat jid -> that row's stamp, until they say so.
    variable OnTrust {}

    # Rooms being joined: room chat jid -> when (our clock), until we are in.
    variable Coming {}
    # The rooms the store knows were looked at (RoomsBefore).
    variable BeforeSeen 0

    constructor {args} {
        $self configurelist $args
        foreach part {client message store syncs walkstarts archivepage unreadspans} { set $part $options(-$part) }
    }

    # ---- the stream, a room joined and left --------------------------------

    # A fresh stream: its rooms join anew.
    method fresh {} {
        $self RoomsBefore
        $self DropRoomWalks
        set RoomsCut {}
        set RoomPinSeen {}
        set ReadHere {}
    }

    method askAgain {roomChatJid {on 1}} {
        if {$on} { dict set RoomsCut $roomChatJid 1 } else { dict unset RoomsCut $roomChatJid }
    }

    # The rooms whose peek or walk the drop cut (RoomsCut) are asked again on
    # the resumed stream, as a join asks them: we are still in them, so
    # nothing else would until the next fresh stream, hours or days away under
    # a server that keeps a session that long, and a link that drops again and
    # again would walk the account at every resume and no room. Each goes on
    # from its frontier (MucWalkStart); its peek is asked now and its walk
    # waits in line behind the account's, as at a join. A room we are no
    # longer in is left to its next join.
    method resumed {} {
        set cut $RoomsCut
        set RoomsCut {}
        dict for {chatJid _} $cut {
            regsub {\?join$} $chatJid {} roomJid
            if {[catch {$client muc is_joined -jid $roomJid} joined] || !$joined} continue
            $self catchUp $chatJid
        }
    }

    # The stream is gone. The rooms rejoin on the next fresh one and line
    # up again from their peeks; on a resumed one, where they stay joined,
    # those cut here are asked again (`resumed`).
    method down {} {
        foreach chatJid [concat [dict keys $RoomWalkStart] [dict keys $RoomWalkQueue] \
                [dict keys $RoomWalking] [$syncs keys]] {
            if {[string match {*\?join} $chatJid]} { dict set RoomsCut $chatJid 1 }
        }
        $self DropRoomWalks
    }

    # Sync a joined room's own archive - the account archive holds no
    # groupchat, so nothing else syncs a room. Its newest page comes first
    # (the peek), so the room draws within one round trip; without a
    # stored id (the first join) that page is all it gets. With one, a peek
    # that did not reach back to it leaves the span between unknown, and
    # the room's forward walk from the id fills it, in line behind the
    # account's walk and the other rooms' (PumpRoomWalks).
    method catchUp {roomChatJid} {
        # In line for its walk already: its peek has been, the walk comes.
        if {[dict exists $RoomWalkQueue $roomChatJid]} return
        if {![$syncs start $roomChatJid]} return
        set run [$syncs run $roomChatJid]
        $self CameIn $roomChatJid
        # A room whose disco#info of this connection lists no archive is
        # not asked for one: its join asked for the history instead (muc
        # ReadRoomHistory), and nothing is bracketed that no walk could
        # fill.
        regsub {\?join$} $roomChatJid {} roomJid
        if {![catch {$client muc RoomInfoOf $roomJid} info] && [dict get $info fetched]
                && ![dict get $info archived]} {
            $syncs settled $roomChatJid 0 no-archive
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
        # What its walk tries should the archive not know the id, read before
        # the peek or the join's history stores anything (accountwalk.tcl
        # catchUp).
        if {[dict get $start mode] eq "after"} {
            dict set start probes [$walkstarts probeIds $roomChatJid [dict get $start sweepFloor]]
        }
        set lost [lindex [$walkstarts lostStart $roomChatJid] 4]
        if {$lost ne ""} { dict set start lost $lost }
        dict set RoomWalkStart $roomChatJid $start
        if {[dict get $start mode] eq "after" && [$message stanzaids unsaid $roomJid] eq ""
                && [$self RoomFrontier $roomChatJid get] eq ""} {
            dict set OnTrust $roomChatJid [dict get $start sweepFloor]
        }
        # Kept before anything lands: the join's history, or a peek a drop
        # cuts off, stores rows above the start, and the next stream's
        # MucWalkStart would read those as where the room was read to.
        set frontier [$self RoomFrontier $roomChatJid get]
        if {$frontier eq "" || [dict get $frontier sweepFloor] > [dict get $start sweepFloor]} {
            $self RoomFrontier $roomChatJid set $start
        }
        set from [$self OnwardFrom $roomChatJid $start]
        if {$from ne ""} { $self AskOnward $roomChatJid $run $from } else { $self AskPeek $roomChatJid $run $start }
    }

    method AskPeek {roomChatJid run start} {
        $client mam queryChat $roomChatJid -before {} -max 50 \
            -start [$self RoomPeekStart $start] \
            -command [list $message stanzaids afterRooms [mymethod OnMucPeek $roomChatJid $run]]
    }

    # ---- where a room was read to ------------------------------------------

    # THE RULE. The note of a room (module_state room_read/<room chat>:
    # {SESSION ID TS}) is a fact about its archive: all of it up to the result
    # ID was read ("" for an archive that was empty), TS the stamp of the
    # room's newest stored row then (0 for none: a room whose lines make no
    # row). A stored row, a pin or a frontier above it is none: a room is left
    # at every lock, and what came after a join, or as a MUC/Sub copy, stands
    # above lines nobody heard. So
    #   - a walk starts at the note or below it, never above: every place one
    #     could start from goes through Lower, and the lower of the two wins;
    #   - only a page asked from the note's own ID, on the session it is of,
    #     says "complete, so no gap" (OnwardFrom). From any other start the
    #     peek with its margin and the walk behind it run, as at any join:
    #     more traffic, nothing lost.
    # The note goes up as pages are read (ReadTo, ReadUp) and, for a room read
    # to its end in this join and heard ever since, over what came live, when
    # that ends (Settle: a lock, a link gone, a room that put us out). Where
    # nobody can say so, the note's place becomes the room's frontier then,
    # which holds whatever session comes next. It goes when the room is left
    # for good or its history cleared.
    #
    # On another session a row above the note may have come any way (the
    # process may have ended with no Settle), so there the note bounds only a
    # room with nothing stored, which has no other mark.

    # The rooms read to their end in this join: room chat -> 1.
    variable ReadHere {}
    # The session the notes are of, still known when the stream is gone.
    variable Session 0

    method SessionNow {} {
        set since [$client sessionSince]
        if {$since} { set Session $since }
        return $Session
    }

    # {SESSION ID TS}, {} for none.
    method Note {roomChatJid} {
        set note [tacky::kept::get $client room_read $roomChatJid]
        if {[llength $note] != 3 || ![string is wide -strict [lindex $note 2]]} return
        return $note
    }

    # The walk's start at a note, shaped as MucWalkStart's.
    proc NoteStart {note} {
        lassign $note _ id ts
        if {$id eq ""} { return {mode start value 0 sweepFloor 0} }
        dict create mode after value $id sweepFloor $ts
    }

    # The lower of $start ("" for nothing stored) and the room's note.
    method Lower {roomChatJid start} {
        set note [$self Note $roomChatJid]
        if {![llength $note] || [$self IdsUnsaid $roomChatJid]} { return $start }
        if {$start ne "" && ([dict exists $ReadHere $roomChatJid] || [lindex $note 0] ne [$self SessionNow]
                || [dict get $start sweepFloor] < [lindex $note 2])} { return $start }
        NoteStart $note
    }

    # The id one page is asked after in place of the peek (after a lock, whose
    # every unlock joins all rooms again), "" where the start is not the
    # note's own, the room does not say whose its ids are, or the store lost
    # something of it.
    method OnwardFrom {roomChatJid start} {
        if {![$client readyAdopted] || [dict getdef $start lost ""] ne ""
                || [$message stanzaids unsaid [regsub {\?join$} $roomChatJid {}]] ne "0"} { return "" }
        lassign [$self Note $roomChatJid] since id
        if {$since eq "" || $since ne [$self SessionNow] || $id eq ""
                || [dict get $start mode] ne "after" || [dict get $start value] ne $id} { return "" }
        return $id
    }

    # The room's archive is read to its end, $id its last result's, "" for
    # none that is new: up to the newest row.
    method ReadTo {roomChatJid id} {
        dict set ReadHere $roomChatJid 1
        set ts [lindex [$store newestArchived $roomChatJid] 1]
        if {$id eq "" && $ts ne ""} { set id [$store cursorServerId $roomChatJid after $ts] }
        $self WriteNote $roomChatJid $id [expr {$ts eq "" ? 0 : $ts}]
    }

    # A walk has read on to $id, stamped $ts: from the note or below it, as
    # every walk starts (Lower).
    method ReadUp {roomChatJid id ts} {
        set note [$self Note $roomChatJid]
        if {[lindex $note 0] ne [$self SessionNow]} return
        $self WriteNote $roomChatJid $id [expr {max([lindex $note 2], $ts)}]
    }

    method WriteNote {roomChatJid id ts} {
        set since [$self SessionNow]
        if {!$since} return
        set note [list $since $id $ts]
        if {$note ne [$self Note $roomChatJid]} { tacky::kept::put $client room_read $roomChatJid $note }
    }

    method DropNote {roomChatJid} {
        if {[tacky::kept::get $client room_read $roomChatJid] ne ""} { tacky::kept::drop $client room_read $roomChatJid }
    }

    # A room's history was cleared here, "" for every chat's.
    method cleared {roomChatJid} {
        if {$roomChatJid ne ""} { $self DropNote $roomChatJid; return }
        foreach {chat _} [tacky::kept::rows $client room_read] { $self DropNote $chat }
    }

    # The stream, or the stay in $chats (every room read to its end here), is
    # over: what came live since is vouched for or not (the rule). In one
    # commit.
    method Settle {{chats ""}} {
        if {$chats eq ""} { set chats [dict keys $ReadHere] }
        set acc [$client account_id]
        set ops {}
        foreach chat $chats {
            set note [$self Note $chat]
            if {![dict exists $ReadHere $chat] || [lindex $note 0] ne [$self SessionNow]} continue
            set ts [lindex [$store newestArchived $chat] 1]
            if {$ts eq "" || $ts <= [lindex $note 2] || [$self IdsUnsaid $chat]} continue
            regsub {\?join$} $chat {} room
            set frontier [$self RoomFrontier $chat get]
            # (A room that lost us unnoticed while its MUC/Sub copies went on
            # was last heard before them: `left`.)
            if {$frontier eq "" && ![$self syncing $chat]
                    && ![catch {$client muc HeardAt $room} heard] && [string is wide -strict $heard]
                    && $ts <= $heard + $::tacky_message::OutSlackUs} {
                set sid [$store cursorServerId $chat after $ts]
                lappend ops [::tacky::core::storage::op_module_put_text $acc room_read $chat [list [lindex $note 0] $sid $ts]]
            } elseif {$frontier eq "" || [dict get $frontier sweepFloor] > [lindex $note 2]} {
                lappend ops [::tacky::core::storage::op_module_put_text $acc message walk_frontier/$chat \
                    [dict values [NoteStart $note]]]
            }
        }
        if {[llength $ops] && [catch {[$client store] commit $ops} err]} {
            jlog warn "where the rooms were read to was not kept: $err"
        }
    }

    # A MUC/Sub copy came on the stream, not stored yet. The room sends one
    # only while we are not in it: a room we take ourselves to be in has put
    # us out unheard, and what came live ends here. The copy stands above the
    # note, so the note's place is the room's frontier from now on.
    method copyCame {roomChatJid} {
        $self Settle [list $roomChatJid]
        dict unset ReadHere $roomChatJid
        set note [$self Note $roomChatJid]
        if {![llength $note] || [lindex $note 0] ne [$self SessionNow] || [$self IdsUnsaid $roomChatJid]
                || [$self RoomFrontier $roomChatJid get] ne ""} return
        $self RoomFrontier $roomChatJid set [NoteStart $note]
    }

    method AskOnward {roomChatJid run from} {
        $client mam queryChat $roomChatJid -after $from -max 50 \
            -command [list $message stanzaids afterRooms [mymethod OnMucOnward $roomChatJid $run $from]]
    }

    method OnMucOnward {roomChatJid run from mamResult} {
        if {![$syncs current $roomChatJid $run]} return
        if {([dict exists $mamResult error] || ![dict get $mamResult complete])
                && [dict exists $RoomWalkStart $roomChatJid]} {
            $self AskPeek $roomChatJid $run [dict get $RoomWalkStart $roomChatJid]
            return
        }
        # (Left meanwhile: OnMucPeek closes it, whatever the answer.)
        if {[dict getdef $mamResult last ""] eq ""} { dict set mamResult last $from }
        $self OnMucPeek $roomChatJid $run $mamResult $from
    }

    # A room left (OnMucLeft): $roomJid as muc named it.
    method left {roomJid involuntary} {
        set chatJid $roomJid?join
        dict unset RoomWalkQueue $chatJid
        dict unset RoomWalkTs $chatJid
        dict unset PeekKept $chatJid
        if {$involuntary} { $self Settle [list $chatJid] } else { $self DropNote $chatJid }
        dict unset ReadHere $chatJid
        if {[dict exists $RoomWalkStart $chatJid]} {
            # Its peek is out and no longer holds the line (PumpRoomWalks).
            dict unset RoomWalkStart $chatJid
            $self PumpRoomWalks
        }
        if {!$involuntary} {
            # Left for good as far as this client knows: the walk's
            # frontier goes with the line; a kick keeps it for the rejoin.
            dict unset OnTrust $chatJid
            $self RoomFrontier $chatJid clear
            $walkstarts lostNowhere $chatJid
            return
        }
        set newestTs [lindex [$store newestArchived $chatJid] 1]
        if {$newestTs eq ""} return
        $store hole add $chatJid newer $newestTs
        # Out since before our newest rows: a room that did not have us
        # (unheard: a removal whose presence was lost, a room process that
        # came back from its database) while another device of the account
        # was in it sent us nothing, and once none was, its MUC/Sub events
        # stored rows above what we missed. A walk after the newest would
        # leave that span unread for good: the hole and
        # the next walk start where the room was last heard as an occupant
        # hears it (muc HeardAt).
        set heard ""
        catch {set heard [$client muc HeardAt [jid norm [jid bare $roomJid]]]}
        if {![string is wide -strict $heard] || $newestTs <= $heard + $::tacky_message::OutSlackUs} return
        dict set RoomOutFrom $chatJid $heard
        lassign [$walkstarts storedBelow [list $chatJid] [expr {$heard + $::tacky_message::OutSlackUs}]] - - below
        if {$below ne ""} { $store hole add $chatJid newer $below }
    }

    # Whether a room's archive is still to be read: its sync runs, or its
    # walk is in line.
    method syncing {chatJid} {
        expr {[$syncs run $chatJid] ne "" || [dict exists $RoomWalkQueue $chatJid]}
    }

    # Whether the room's walk is in line.
    method inLine {roomChatJid} { dict exists $RoomWalkQueue $roomChatJid }

    # ---- where a walk starts -----------------------------------------------

    # Where a room's forward walk would start, read from the store before
    # the room's peek stores anything (after it, the room's newest is the
    # peek's): {mode after value <id> sweepFloor <its stamp>} past the
    # room's newest stored id (or, from a pending send's or a wake's
    # stamp, past the stored row at or below it), {mode start value
    # <stamp> sweepFloor <stamp>} from a stamp the store holds nothing
    # of the room below, "" when the room has nothing stored.
    method MucWalkStart {roomChatJid} {
        set newestTs [lindex [$store newestArchived $roomChatJid] 1]
        set sid ""
        if {$newestTs ne ""} {
            set sid [$store cursorServerId $roomChatJid after $newestTs]
        }
        # A walk that did not end anchors where it got to (RoomFrontier):
        # the peek's rows are the room's newest now, above the archive the
        # walk has yet to read. One above the room's newest is stale (the
        # rows it stood on are gone) and forgotten.
        set frontier [$self RoomFrontier $roomChatJid get]
        set anchorTs $newestTs
        set unsaid [$self IdsUnsaid $roomChatJid]
        # What was lost of the room lies above this (walkstarts.tcl lostStart).
        lassign [$walkstarts lostStart $roomChatJid] _ lSid lTs
        if {$lTs ne "" && ($frontier eq "" || $lTs <= [dict get $frontier sweepFloor])} {
            if {$lSid ne "" && !$unsaid} {
                set frontier [dict create mode after value $lSid sweepFloor $lTs]
            } else {
                set frontier [dict create mode start value [$walkstarts serverBound $lTs] sweepFloor $lTs]
            }
        }
        if {$frontier ne ""} {
            if {$newestTs ne "" && ($unsaid || [dict get $frontier sweepFloor] <= $newestTs)} {
                set anchorTs [dict get $frontier sweepFloor]
            } else {
                $self RoomFrontier $roomChatJid clear
                set frontier ""
            }
        }
        # Never above the room's note (Lower).
        set at $frontier
        if {$at eq "" && $newestTs ne ""} { set at [dict create mode after value $sid sweepFloor $newestTs] }
        set low [$self Lower $roomChatJid $at]
        if {$low ne $at} {
            set frontier $low
            set anchorTs [dict get $low sweepFloor]
        }
        # A send of ours to the room still pending from the last run: the walk
        # starts before it, as the account's does (accountwalk.tcl catchUp),
        # so the room's copy confirms it before the retry, which waits for
        # this walk to settle (FlushRoomRetry), would send it again.
        set pendingTs [$walkstarts oldestPending $roomChatJid]
        # The room's rows read at a wake (SuspectFromUs, accountwalk.tcl
        # catchUp): the walk starts from before the sleep, once per room and
        # drop.
        set suspectTs [$walkstarts suspect $roomChatJid $anchorTs]
        # Out of the room unheard since before our newest rows (OnMucLeft):
        # from where it was last heard, once.
        set outTs [dict getdef $RoomOutFrom $roomChatJid ""]
        dict unset RoomOutFrom $roomChatJid
        if {$outTs ne "" && ($anchorTs eq "" || $outTs >= $anchorTs)} { set outTs "" }
        set from ""
        if {$pendingTs ne "" && ($anchorTs eq ""
                || $pendingTs - $::tacky_message::PendingMarginUs < $anchorTs)} {
            set from $pendingTs
            if {$anchorTs ne "" && $anchorTs < $from} { set from $anchorTs }
            set from [expr {$from - $::tacky_message::PendingMarginUs}]
        }
        if {$suspectTs ne "" && ($from eq "" || $suspectTs - $::tacky_message::AnchorMarginUs < $from)} {
            set from [expr {$suspectTs - $::tacky_message::AnchorMarginUs}]
        }
        # The rows up to where it was heard came as an occupant's: the walk
        # goes on after the last of them, by its id, which no clock skews.
        if {$outTs ne "" && ($from eq "" || $outTs + $::tacky_message::OutSlackUs < $from)} {
            set from [expr {$outTs + $::tacky_message::OutSlackUs}]
        }
        # By the stamp, where the room does not say whose its ids are and no
        # page of its archive has given one yet (accountwalk.tcl IdsUnsaid).
        if {$unsaid && $frontier eq "" && $newestTs ne "" && $from eq ""} {
            set from [expr {$newestTs - $::tacky_message::AnchorMarginUs}]
        }
        if {$frontier ne "" && [dict get $frontier mode] eq "start"
                && ($from eq "" || [dict get $frontier value] < $from)} {
            set from [dict get $frontier value]
        }
        if {$from ne ""} {
            set from [expr {max($from, 0)}]
            # After the room's stored row at or below the stamp rather than
            # from the stamp, which is our clock's: a room whose clock is
            # further behind would leave the rows it stamped below the bound
            # off the walk, and its peek, complete from the bound, would see
            # no gap (CatchupFromStart). From the stamp only when the store
            # holds nothing of the room that old.
            lassign [if {!$unsaid} { $walkstarts storedBelow [list $roomChatJid] $from }] _ csid cts
            if {$csid ne ""} {
                return [dict create mode after value $csid sweepFloor $cts]
            }
            # The bound on the server's clock (walkstarts.tcl serverBound); the
            # sweep floor stays the store's.
            return [dict create mode start value [$walkstarts serverBound $from] sweepFloor $from]
        }
        if {$frontier ne ""} { return $frontier }
        if {$sid eq ""} { return "" }
        return [dict create mode after value $sid sweepFloor $newestTs]
    }

    # Where a room's forward walk has read the room's archive to, kept in
    # the store (module_state message/walk_frontier/<room chat>) from the
    # room's catch-up start (`catchUp`, before its peek is asked) until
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
        set key walk_frontier/$roomChatJid
        switch $op {
            get {
                set text [tacky::kept::get $client message $key]
                if {[llength $text] != 3} { return "" }
                lassign $text mode value ts
                if {$mode ni {after start} || $value eq "" || ![string is wide -strict $ts]} { return "" }
                return [dict create mode $mode value $value sweepFloor $ts]
            }
            set {
                tacky::kept::put $client message $key [list [dict get $start mode] \
                    [dict get $start value] [dict get $start sweepFloor]]
            }
            clear {
                dict unset RoomPinSeen $roomChatJid
                if {[$self RoomFrontier $roomChatJid get] ne ""} {
                    tacky::kept::drop $client message $key
                    $self KeepPast $roomChatJid {}
                }
            }
        }
    }

    # Where a room's walk, read through, came to ($id its last result's,
    # stamped $ts): kept where the room does not say whose its ids are.
    method RoomPlace {roomChatJid id ts {place {}}} {
        if {![$self IdsUnsaid $roomChatJid]} {
            $self RoomFrontier $roomChatJid clear
        } elseif {$id ne "" && $ts ne ""} {
            $self KeepRoomPlace $roomChatJid $id $ts $place
        }
    }

    # The place, or one a little before it with the ids of the messages after
    # it ($place, mam.tcl Edges), by which the next walk's first page is known
    # to go on from there.
    method KeepRoomPlace {roomChatJid id ts place} {
        if {[llength $place]} { set id [lindex $place 0] }
        $self RoomFrontier $roomChatJid set [dict create mode after value $id sweepFloor $ts]
        if {[$self IdsUnsaid $roomChatJid]} { $self KeepPast $roomChatJid [lindex $place 2] }
    }

    method KeepPast {roomChatJid past} {
        set key walk_past/$roomChatJid
        if {$past eq [tacky::kept::get $client message $key]} return
        if {[llength $past]} { tacky::kept::put $client message $key $past } else { tacky::kept::drop $client message $key }
    }

    # Whether the room says that it archives and not whose its stanza-ids
    # are (accountwalk.tcl IdsUnsaid). One that has not answered: no.
    method IdsUnsaid {roomChatJid} {
        expr {[$message stanzaids unsaid [regsub {\?join$} $roomChatJid {}]] eq "1"}
    }

    # What a room does is in. One read on from a row's id, where it does not
    # say whose its ids are, is read again from a little before that row, as the account is
    # (accountwalk.tcl NoteIdsSaid): now, or when what runs has ended.
    method idsSaid {roomJid} {
        set chatJid $roomJid?join
        if {![dict exists $OnTrust $chatJid]} return
        if {![$self IdsUnsaid $chatJid]} {
            dict unset OnTrust $chatJid
        } elseif {![$self syncing $chatJid]} {
            $self ReadAgain $chatJid
        }
    }

    method ReadAgain {chatJid} {
        if {![dict exists $OnTrust $chatJid] || [$self syncing $chatJid]} return
        set from [expr {max([dict get $OnTrust $chatJid] - $::tacky_message::AnchorMarginUs, 0)}]
        dict unset OnTrust $chatJid
        $self RoomFrontier $chatJid set [dict create mode start value $from sweepFloor $from]
        if {[$message IsLive] && ![catch {$client muc is_joined -jid [regsub {\?join$} $chatJid {}]} joined] && $joined} {
            $self catchUp $chatJid
        }
    }

    # A MUC/Sub copy of a room's message is about to be stored in the room's
    # chat: one our own archive kept (archivepage.tcl filePage, stamped $ts) or a
    # live one of a room we are not in ($ts ""). The service sends and
    # archives those only while no device of the account is an occupant
    # (ejabberd mod_muc_room), so they are a few rows of an absence, not the
    # room's archive: what the room said while another device of ours was in
    # it lies between them, our other device's own messages first of all. The
    # room's walk starts after the room's newest stored row (MucWalkStart),
    # and that row would now be the copy: the walk would start above the
    # absence, with nothing to read it and nothing to mark it. So where the
    # room's walk would start is kept first (RoomFrontier), as a room's
    # catch-up keeps it before its peek: after the newest row stored below the
    # copy, or at the room's note, the lower of the two. An unfinished walk's
    # frontier stands; a room with neither has nothing to go on from, and its
    # first join reads the newest page as ever. The frontier goes when the room's walk ends complete, its
    # peek finds no gap or we leave.
    method pinStart {roomChatJid {ts ""}} {
        $self HeardOutside $roomChatJid $ts
        if {$ts eq ""} { $self copyCame $roomChatJid } else { dict unset ReadHere $roomChatJid }
        if {[dict exists $RoomPinSeen $roomChatJid]} return
        dict set RoomPinSeen $roomChatJid 1
        if {[$self RoomFrontier $roomChatJid get] ne ""} return
        set below [if {$ts eq ""} { lindex [$store newestArchived $roomChatJid] 1 } else { expr {$ts - 1} }]
        set start ""
        if {$below ne ""} {
            lassign [$walkstarts storedBelow [list $roomChatJid] $below] _ sid sts
            if {$sid ne ""} { set start [dict create mode after value $sid sweepFloor $sts] }
        }
        # The row below may be a copy itself (Lower).
        set start [$self Lower $roomChatJid $start]
        if {$start ne ""} { $self RoomFrontier $roomChatJid set $start }
    }

    # ---- the peek ----------------------------------------------------------

    # The `start` bound of a room's peek: the walk's own start from a stamp,
    # else AnchorMarginUs before the stamp of the room's newest stored row.
    # Unbounded, the peek would be the room's newest 50 rows at every join,
    # nearly always rows the store holds already. As the account's
    # (PeekStart), the margin bounds the cost and proves nothing: the id
    # decides (OnMucPeek).
    method RoomPeekStart {start} {
        if {[dict get $start mode] eq "start"} {
            return [FormatTimestampISO [dict get $start value]]
        }
        return [FormatTimestampISO [expr {max([dict get $start sweepFloor] - $::tacky_message::AnchorMarginUs, 0)}]]
    }

    # The newest page of a room with a stored id, stored and told at once
    # as a newest page is (archivepage.tcl filePage's tail), and the room's bracket
    # closed on it, so an open room draws it now rather than after the
    # walk. A page that reaches back to where the walk would start (its
    # id on the page; from a stamp, the archive complete from it) leaves
    # no gap and no walk. Else an `older` hole
    # below it marks the span between, which paging fills on demand until
    # the room's walk, put in line here, comes through it.
    #
    # $onward: no peek but all that followed this id, where the room was read
    # to (OnMucOnward). Its row, which the page does not bring, is what the
    # page's first line comes after: one that came live stands at its
    # arrival, above a line the archive stamps at the whole second.
    method OnMucPeek {roomChatJid run mamResult {onward ""}} {
        if {![$syncs current $roomChatJid $run]} return
        if {![dict exists $RoomWalkStart $roomChatJid]} {
            # Left while the page was in flight (OnMucLeft): nothing to
            # walk, and the bracket closes rather than waits for the next
            # stream. In again meanwhile (the <Joined> found this bracket
            # open and asked nothing): asked now.
            $syncs settled $roomChatJid 0
            regsub {\?join$} $roomChatJid {} roomJid
            if {[$message IsLive] && ![catch {$client muc is_joined -jid $roomJid} joined] && $joined} {
                $self catchUp $roomChatJid
            }
            return
        }
        set start [dict get $RoomWalkStart $roomChatJid]
        dict unset RoomWalkStart $roomChatJid
        if {[dict exists $mamResult error]} {
            # No archive at all: no walk, and no hole it could never fill.
            if {[$archivepage noArchive $mamResult]} {
                $self RoomFrontier $roomChatJid clear
                $syncs settled $roomChatJid 0 no-archive
                $self PumpRoomWalks
                return
            }
            # No peek: the walk is all the room gets.
            dict set start peeked 0
            dict set RoomWalkQueue $roomChatJid $start
            $syncs settled $roomChatJid 0
            $self PumpRoomWalks
            return
        }
        # Read ahead of its turn, as the account's peek is: an OMEMO row the
        # ratchet may not open out of order stays sealed for the room's walk
        # (DecryptPhase). The page, the hole under it and the walk's frontier
        # in one commit, as the account's peek (OnPeek): the page's rows are
        # the room's newest the moment they are in.
        $self PageComes $roomChatJid
        $store transaction {
            lassign [$archivepage fileAhead $mamResult $roomChatJid "" 1 "" 0 $onward] perChatCount floor mins top - firsts
            # From a stored id the page closes the gap by holding it: a
            # live row's stamp is our clock's, and the page's floor the
            # server's, so the two say nothing of order between them --
            # nor does the server's `complete` under the page's start
            # bound, our clock's too (RoomPeekStart).
            if {$onward ne ""} {
                set gap 0
            } elseif {[dict get $start mode] eq "after"} {
                set gap [expr {[dict get $start value] ni [ProvenIds $mamResult]}]
            } else {
                # From a stamp (a pending send's, a wake's, a stored
                # frontier's): that stamp is our clock's too, so the page
                # closes nothing short of the archive's start; the walk
                # reads on from it and decides.
                set gap [expr {![dict get $mamResult complete] && $floor ne ""}]
            }
            if {$gap} {
                $unreadspans floors $mins $firsts
                $self RoomFrontier $roomChatJid set $start
            } else {
                $self RoomPlace $roomChatJid [dict getdef $mamResult last ""] $top [dict getdef $mamResult place {}]
                $walkstarts lostRead $roomChatJid [dict getdef $start lost ""]
                $self ReadTo $roomChatJid [dict getdef $mamResult last ""]
            }
        }
        set n [dict getdef $perChatCount $roomChatJid 0]
        if {$gap} {
            dict set start peeked 1
            # The walk's pages store a row at a stamp the peek's rows hold
            # below the peek's (archivepage.tcl filePage's peekFloor); a walk resumed
            # from the store after a drop has no floor and lets the
            # stamp's order stand.
            dict set start peekFloor $floor
            # In line before the bracket closes: what RetryPending marked
            # for the room waits for the walk (FlushRoomRetry).
            set kept [KeptOf $mamResult]
            if {[tcl::mathop::+ [dict size $kept] {*}[lmap k [dict values $PeekKept] { dict size $k }]] <= $KeptMax} {
                dict set PeekKept $roomChatJid $kept
                dict set start left [LeftBelow $mamResult $kept]
            }
            dict set RoomWalkQueue $roomChatJid $start
        } elseif {[$syncs run ""] eq ""} {
            # No walk follows, and the account's archive -- where the
            # same devices' earlier messages are -- is read: what the page
            # kept sealed is read in its turn now. With the account's run
            # in flight its settle reads them (SettleSealed).
            incr n [dict getdef [$message SettleSealed 1 $roomChatJid] $roomChatJid 0]
        }
        $self HistoryRead $roomChatJid
        $syncs settled $roomChatJid $n
        # Its walk, or the walks in line that waited for this peek.
        $self PumpRoomWalks
    }

    # ---- the walks in line -------------------------------------------------

    # Start the room walks in line while there is room for them: none
    # beside the account's walk, whose new 1:1 messages come first; at most
    # MaxRoomWalks at once; the room with the newest message first -- the
    # chat list's order, so the rooms the user looks at fill first. Each
    # walk's settle starts the next (syncs.tcl settled). None either while a
    # room's peek is still out (RoomWalkStart): its room may hold the
    # newest message, and a join that waits for its disco#info (muc
    # JoinIfExists) peeks late, after the account's walk; the last
    # peek's answer starts the line.
    method PumpRoomWalks {} {
        if {![$message IsLive] || $RoomWalksHeld || [$syncs run ""] ne ""} return
        if {[dict size $RoomWalkStart]} return
        while {[dict size $RoomWalking] < $::tacky_message::MaxRoomWalks && [dict size $RoomWalkQueue]} {
            set next ""
            set nextTs ""
            # Each room's stamp read once (RoomWalkTs): the order is a
            # heuristic, and asking the store for every room in line at
            # every pick made a connect's picks quadratic in its rooms.
            dict for {chatJid _} $RoomWalkQueue {
                if {[dict exists $RoomWalkTs $chatJid]} {
                    set ts [dict get $RoomWalkTs $chatJid]
                } else {
                    set ts [$store maxTimestamp $chatJid]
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

    # A sync has settled, the account's ("") or a room's: when it was the
    # account's walk or a room's, the next rooms in line walk now.
    method walkOver {jid} {
        if {[dict exists $OnTrust $jid] && [$self IdsUnsaid $jid]} { tacky::clock after idle [mymethod ReadAgain $jid] }
        if {$jid ne "" && ![dict exists $RoomWalking $jid]} return
        dict unset RoomWalking $jid
        dict unset PeekKept $jid
        $self PumpRoomWalks
    }

    # No walk starts while $on: a resumed stream settles the account run
    # it is about to start again.
    method hold {on} { set RoomWalksHeld $on }

    # The stream the room walks were lined up on is gone, and the line with
    # it; the walks running settle with the rest (syncs.tcl settleStale).
    method DropRoomWalks {} {
        set RoomWalkStart {}
        set RoomWalkQueue {}
        set RoomWalkTs {}
        set PeekKept {}
    }

    # ---- a walk ------------------------------------------------------------

    # A room's forward walk, from past its stored id or from a stamp to
    # complete, as the account's is; under a bracket of its own, the
    # peek's having closed.
    method DoMucWalk {roomChatJid start} {
        if {![$syncs start $roomChatJid]} return
        dict set RoomWalking $roomChatJid $start
        set run [$syncs run $roomChatJid]
        if {[dict get $start mode] eq "start"} {
            $client mam queryChat $roomChatJid \
                -start [FormatTimestampISO [dict get $start value]] -max [$self WalkMax $roomChatJid] \
                -command [list $message stanzaids afterRooms [mymethod OnMucCatchupForward $roomChatJid $run 1 0 "" {}]]
            return
        }
        set sid [dict get $start value]
        $client mam place [regsub {\?join$} $roomChatJid {}] newer $sid \
            [$walkstarts serverBound [expr {[dict get $start sweepFloor] - $::tacky_message::AnchorMarginUs}]] \
            [tacky::kept::get $client message walk_past/$roomChatJid]
        $client mam queryChat $roomChatJid -after $sid -max [$self WalkMax $roomChatJid] \
            -command [list $message stanzaids afterRooms [mymethod OnMucCatchupForward $roomChatJid $run 1 0 $sid {}]]
    }

    # One page of a room's forward walk; $count is what the earlier pages
    # stored, $after the cursor this page was asked with, $seen the cursors
    # before it (syncs.tcl forwardStop). An id the room's archive does not know
    # (item-not-found) is answered with the newest page instead, as a first
    # join gets -- unless the peek was that page already.
    #
    # The walk is contiguous from its start, so each page sweeps down to
    # there (archivepage.tcl filePage's sweep floor): the hole the peek left below it
    # goes once a page reaches it. Stopped short after a peek, that hole
    # still brackets what is unknown; without one, a `newer` hole after the
    # room's newest does.
    method OnMucCatchupForward {roomChatJid run page count after seen mamResult} {
        if {![$syncs current $roomChatJid $run]} return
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
                    # The room's stored ids before it first (walkstarts.tcl
                    # probeIds): its newest row moderated, the one before it
                    # is still there.
                    set probes [dict getdef $start probes {}]
                    if {[llength $probes]} {
                        lassign $probes sid ts
                        jlog debug "catch-up $roomChatJid: the archive does not know [dict get $start value]; walking after the stored $sid"
                        dict set RoomWalking $roomChatJid [dict replace $start \
                            value $sid sweepFloor $ts probes [lrange $probes 2 end]]
                        $client mam queryChat $roomChatJid -after $sid -max [$self WalkMax $roomChatJid] \
                            -command [list $message stanzaids afterRooms [mymethod OnMucCatchupForward $roomChatJid $run 1 0 $sid {}]]
                        return
                    }
                    dict set RoomWalking $roomChatJid [dict replace $start \
                        mode start value 0 sweepFloor 0]
                    $client mam queryChat $roomChatJid -max [$self WalkMax $roomChatJid] \
                        -command [list $message stanzaids afterRooms [mymethod OnMucCatchupForward $roomChatJid $run 1 0 "" {}]]
                    return
                }
                $syncs settled $roomChatJid $count
                return
            }
            if {[$archivepage noArchive $mamResult]} {
                $syncs settled $roomChatJid $count no-archive
                return
            }
            if {!$peeked} { $self MucStoppedShortHole $roomChatJid }
            $syncs settled $roomChatJid $count
            return
        }
        # The next page is asked for before this one is processed, as the
        # account walk does (AheadAcc); the count it carries on is left
        # there once this page is stored.
        set last [dict getdef $mamResult last ""]
        set stop ""
        set ahead 0
        if {![dict get $mamResult complete] && $last ne ""} {
            set stop [$syncs forwardStop $seen $after $last $page [dict getdef $mamResult moved 0]]
            if {$stop eq "repeating-last" && [$client mam goByTime [regsub {\?join$} $roomChatJid {}] $after]} {
                $client mam queryChat $roomChatJid -after $after -max [$self WalkMax $roomChatJid] \
                    -command [list $message stanzaids afterRooms [mymethod OnMucCatchupForward $roomChatJid $run $page $count $after {}]]
                return
            }
            if {$stop eq ""} {
                dict set seen $after 1
                set ahead 1
                if {[dict exists $RoomWalking $roomChatJid left]} {
                    dict set RoomWalking $roomChatJid left [expr {[dict get $RoomWalking $roomChatJid left]
                        - [WentOn $mamResult $after]}]
                }
                $self NextPage $roomChatJid $last [mymethod OnMucCatchupAhead $roomChatJid $run [expr {$page + 1}] $last $seen]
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
        $self PageComes $roomChatJid
        $store transaction {
            lassign [$archivepage filePage $mamResult $roomChatJid $sweepFloor 0 $roomPeekFloor 0 $after] perChatCount _ _ top
            if {$last ne "" && $top ne ""} {
                $self KeepRoomPlace $roomChatJid $last $top [dict getdef $mamResult place {}]
                $self ReadUp $roomChatJid $last $top
            }
        }
        if {[dict exists $perChatCount $roomChatJid]} {
            incr count [dict get $perChatCount $roomChatJid]
        }
        if {$ahead} {
            $syncs leaveAhead $roomChatJid $run [expr {$page + 1}] $count
            return
        }
        if {$stop ne ""} {
            # The room's archive would not end: stopped short, as an
            # error leaves it.
            jlog warn "catch-up $roomChatJid: the archive would not end ($stop at page $page, last $last); stopping short"
            if {!$peeked} { $self MucStoppedShortHole $roomChatJid }
            $syncs settled $roomChatJid $count $stop
            return
        }
        # The room's archive read through: what its peek kept sealed and
        # the walk did not meet is read in its turn now, and the next join
        # anchors at the room's newest again.
        incr count [dict getdef [$message SettleSealed 1 $roomChatJid] $roomChatJid 0]
        $self HistoryRead $roomChatJid
        # Read through, the walk proved the room's archive from where it
        # started to now, as a complete account walk does its chats
        # (SettleCatchup): a hole above that start is a false positive.
        # The pages sweep only up to their own newest row, and a kick while
        # the walk ran (a room's restart, 332) left its bracket just above
        # started none, so without this the bracket would stay and the room's
        # page end there (the MAM fuzzer's r_muc_kicked_mid_catchup).
        set walkFloor [dict getdef [dict getdef $RoomWalking $roomChatJid {}] sweepFloor ""]
        if {$walkFloor ne ""} {
            $store hole removeBetween $roomChatJid $walkFloor 9223372036854775807
        }
        $self RoomPlace $roomChatJid $last $top [dict getdef $mamResult place {}]
        $walkstarts lostRead $roomChatJid [dict getdef [dict getdef $RoomWalking $roomChatJid {}] lost ""]
        $self ReadTo $roomChatJid [if {$last ne ""} {string cat $last} else {string cat $after}]
        $syncs settled $roomChatJid $count
    }

    # How many lines the walk's next page asks for.
    method WalkMax {roomChatJid} {
        set max [$archivepage walkMax $::tacky_message::ForwardPageMax]
        if {![dict exists $PeekKept $roomChatJid] || ![$client mam ordered [regsub {\?join$} $roomChatJid {}]]} { return $max }
        UpToPeek $max [dict getdef [dict getdef $RoomWalking $roomChatJid {}] left -1] \
            [$client mam again [regsub {\?join$} $roomChatJid {}]]
    }

    # The page after $last, for $command: from what the peek kept, else of the
    # room (accountwalk.tcl NextPage).
    method NextPage {roomChatJid last command} {
        set kept {}
        if {[dict exists $PeekKept $roomChatJid] && [$client mam ordered [regsub {\?join$} $roomChatJid {}]]} {
            set kept [KeptAfter [dict get $PeekKept $roomChatJid] $last [$archivepage walkMax $::tacky_message::ForwardPageMax]]
        }
        if {[dict size $kept]} {
            $client after 0 [list $client asKept [list {*}$command $kept]]
            return
        }
        if {[dict exists $PeekKept $roomChatJid $last]} { dict unset PeekKept $roomChatJid }
        $client mam queryChat $roomChatJid -after $last -max [$self WalkMax $roomChatJid] \
            -command [list $message stanzaids afterRooms $command]
    }

    # The answer to a page a room's forward walk asked ahead: the count is
    # what the page before left in AheadAcc once it was stored.
    method OnMucCatchupAhead {roomChatJid run page after seen mamResult} {
        if {![$syncs takeAhead $roomChatJid $run $page count]} return
        $self OnMucCatchupForward $roomChatJid $run $page $count $after $seen $mamResult
    }

    # Whether the room's walk running now follows a peek that reached
    # below where it started.
    method RoomWalkPeeked {roomChatJid} {
        expr {[dict exists $RoomWalking $roomChatJid]
            && [dict getdef [dict get $RoomWalking $roomChatJid] peeked 0]}
    }

    # A room walk with no peek above it stopped short: bracket what
    # follows the room's newest.
    method MucStoppedShortHole {roomChatJid} {
        set newestTs [lindex [$store newestArchived $roomChatJid] 1]
        if {$newestTs ne ""} {
            $store hole add $roomChatJid newer $newestTs
        }
    }

    # ---- a first join's page -----------------------------------------------

    # What a room said before we first came into it is history, not news; what
    # it says from then on, whether we are there to hear it or not, is news.
    # So when that was is kept per room, in the store (module_state
    # message/room_came/<room chat>), as {STAMP PAGE}: our clock's stamp, 0
    # for a room all of which is news, and 1 once a page of its archive has
    # come (PageComes). An empty store says nothing of it: a room we were in
    # already may have had no line yet, or had them cleared.
    method Came {roomChatJid {came ""}} {
        set key room_came/$roomChatJid
        if {$came ne ""} {
            tacky::kept::put $client message $key $came
            return
        }
        set came [tacky::kept::get $client message $key]
        if {[llength $came] != 2 || ![string is entier -strict [lindex $came 0]]} { return "" }
        return $came
    }

    # A store of before this was kept says of no room when we came: all of
    # what the ones it knows have is news. Once a store, at its first stream
    # and before anything of that is stored.
    method RoomsBefore {} {
        if {$BeforeSeen} return
        set BeforeSeen 1
        if {[tacky::kept::get $client message rooms_came] ne ""} return
        set acc [$client account_id]
        set rooms [$store roomChats]
        foreach {room _} [[$client store] pep_items $acc [$client bare] urn:xmpp:bookmarks:1] { lappend rooms $room?join }
        foreach {room _} [[$client store] module_prefix $acc mucsub] {
            if {[string first : $room] < 0} { lappend rooms $room?join }
        }
        set ops [lmap chat [lsort -unique $rooms] {
            ::tacky::core::storage::op_module_put_text $acc message room_came/$chat {0 1}
        }]
        lappend ops [::tacky::core::storage::op_module_put_text $acc message rooms_came 1]
        [$client store] commit $ops
    }

    # Our join of $roomJid goes out.
    method joining {roomJid} { dict set Coming $roomJid?join [tacky::clock microseconds] }

    # We are in the room: for the first time on this device, when nothing is
    # kept of it.
    method CameIn {roomChatJid} {
        set at [dict getdef $Coming $roomChatJid [tacky::clock microseconds]]
        dict unset Coming $roomChatJid
        if {[$self Came $roomChatJid] eq ""} { $self Came $roomChatJid [list $at 0] }
    }

    # A MUC/Sub copy of the room's, stamped $ts ("" for a live one): the
    # account was in the room then. One of since this device's first session
    # says that what the room said since is news, unless the device has been
    # in it, or came before the copy did. An older one says nothing: the
    # history a new device reads has them too.
    method HeardOutside {roomChatJid ts} {
        set up [$message FirstUp]
        if {$ts eq ""} {
            set ts [tacky::clock microseconds]
        } else {
            set ts [$message FromServerClock $ts]
        }
        if {$up ne "" && $ts < $up} return
        set came [$self Came $roomChatJid]
        if {$came eq "" || (![lindex $came 1] && $ts < [lindex $came 0])} {
            $self Came $roomChatJid [list [if {$up eq ""} {string cat 0} else {string cat $up}] 1]
        }
    }

    # A page of the room's archive has come, and is about to be stored.
    method PageComes {roomChatJid} {
        set came [$self Came $roomChatJid]
        if {[lindex $came 1] eq "0"} { $self Came $roomChatJid [lreplace $came 1 1 1] }
    }

    # The stamp of the newest line stored of the room from before we came into
    # it, "" for none.
    method historyEdge {roomChatJid} {
        set at [lindex [$self Came $roomChatJid] 0]
        if {$at in {"" 0}} { return "" }
        lindex [$walkstarts storedBelow [list $roomChatJid] [$message ToServerClock $at]] 2
    }

    # The room's page is stored: what is from before we came is read, unless
    # a read point of ours, or of another device's (mds seed), says how far.
    method HistoryRead {roomChatJid} {
        if {![$message mds noPoint $roomChatJid]} return
        set ts [$self historyEdge $roomChatJid]
        if {$ts eq ""} return
        $message mds noteOwn $roomChatJid $ts
        $message mds seed
    }

    method MucCatchupPage {roomChatJid run} {
        $client mam queryChat $roomChatJid -before {} -max 50 \
            -command [list $message stanzaids afterRooms [mymethod OnMucCatchup $roomChatJid $run]]
    }

    # $run is the room sync's number (CatchupInFlight): an answer to a run
    # a drop or a leave settled is dropped, as the account walk's is.
    method OnMucCatchup {roomChatJid run mamResult} {
        if {![$syncs current $roomChatJid $run]} return
        if {[dict exists $mamResult error]} {
            $syncs settled $roomChatJid 0 [expr {[$archivepage noArchive $mamResult] ? "no-archive" : ""}]
            return
        }
        $self PageComes $roomChatJid
        lassign [$archivepage filePage $mamResult $roomChatJid "" 1] perChatCount _ mins _ _ firsts
        if {![dict get $mamResult complete]} {
            $unreadspans floors $mins $firsts
        }
        set n [expr {[dict exists $perChatCount $roomChatJid]
            ? [dict get $perChatCount $roomChatJid] : 0}]
        # Nothing in it yet: whatever it will say is news, by any clock.
        if {[lindex [$store newestArchived $roomChatJid] 1] eq ""} { $self Came $roomChatJid {0 1} }
        $self HistoryRead $roomChatJid
        $self ReadTo $roomChatJid [dict getdef $mamResult last ""]
        $syncs settled $roomChatJid $n
    }
}

namespace eval ::tacky_message_roomwalks { namespace path [list ::tacky_message {*}[namespace path]] }
