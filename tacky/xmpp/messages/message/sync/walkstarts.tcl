if 0 {
    XEP-0313, Message Archive Management: where a walk of an archive may go
    on from. tacky_message_walkstarts, the message module's part `walkstarts`,
    asked by the account's walk and the rooms'.

    A walk goes on after a stored row's archive id whenever there is one:
    an id means the same to both clocks. A stamp of ours is the last resort,
    for the archive filters on its own clock.

    The face:
      storedBelow CHATS TS ?NEWEST?   {chat id stamp} of the newest row with
                             an archive id at or below TS
      probeIds CHAT TS       ids to try when the archive has dropped the one
                             asked after
      serverBound US         a stamp of ours as a bound on the server's clock
      oldestPending ?ROOM?   the oldest send no server has answered for
      reorderSettled TS      whether nothing older than the row at TS can
                             still be on its way
      noteLinkHeard, heardFloor     when the link was last heard, kept over a
                             restart, and the floor it sets under stamps
      dropped HEARD SLEPT, suspect KEY TS, inSuspect TS     the rows stamped
                             at a wake, hours after they came
      lostStarts FROMS AT ?LATE?, keepLost STARTS     where the walks start
                             for what the store failed (client.tcl NoteLost),
                             read and kept
      lostStart CHAT         what is kept
      lostRead CHAT SERIAL   a walk from it is through
      lostNowhere CHAT       no archive has it
      lostAsked CHAT, historyIn CHAT     nor has the room's, whose join asked
                             the history from it; that is in

    Asked of the module: PendingSends and IsWired, our sends no server has
    answered for; ServerOffset and the clock's learn.
}

tacky::type tacky_message_walkstarts {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    # How far back a walk from a stamp of ours with no stored row to
    # continue after starts when our server's clock offset was never
    # learnt (`serverBound`): the skew it forgives.
    typevariable ServerSkewWidenUs [expr {2 * 3600 * 1000000}]
    # How many stored ids a walk tries, newest first, when the archive no
    # longer knows the one it continues after (`probeIds`), before it reads
    # from the archive's start.
    typevariable RewalkProbesMax 20
    # When the link was last heard alive before the latest drop (liveness
    # heard_wall, conn status last_heard_ms), in microseconds, as last
    # written to the store (module_state message/link_heard, `noteLinkHeard`);
    # 0 for none written by this process.
    variable LinkHeardStoredUs 0
    # Rows stored at their arrival time while the process slept -- the
    # kernel's buffer, read at the wake -- carry a stamp hours late; the
    # archive has the right one. From the drop that followed a sleep, the
    # moment the link was last heard and the moment of the drop, the span the
    # wake's rows are stamped in (Relocate; the walks start before it), ""
    # after a drop with no sleep; and which walks have started from it since
    # (the account's, "", once, each room once), as a resumed stream walks
    # again.
    variable SuspectFromUs ""
    variable SuspectUntilUs ""
    variable SuspectDone {}

    constructor {args} {
        $self configurelist $args
        foreach part {client message store} { set $part $options(-$part) }
    }

    # ---- below what was lost -----------------------------------------------

    # Stanzas that came and were not stored, the store having failed (client.tcl
    # BurstLost, StoreFailed), come again on the resumed stream; else only the
    # archive has them, below what was stored after them. Where a walk has to
    # start for them is kept in the store (module_state message/lost_from, a
    # room's lost_from/CHAT) as {jid id stamp from serial}: the archive id to
    # go on after, or none, by the stamp then. Apart from the walks' own
    # frontiers, which a walk under way moves on past a page of its own that
    # was lost. It stands until a walk that began from it ends complete, which
    # it knows by the serial: a later loss keeps the place and takes a new
    # one. CatchupAnchor answers it, so the call tier's cursor goes by it too.

    # How far before a loss the stamp of a lost history line is believed.
    typevariable LostLineFloorUs [expr {7 * 86400 * 1000000}]

    # Where the walks start now, for stanzas from FROMS that came at AT or
    # later and are not stored: {chat start ...}, "" the account. LATE: the
    # store could not be read when they were lost, and has taken rows since. A
    # row that came near AT or after it says nothing then, and the start is
    # the time before AT. A line of a room's history is as old as its stamp
    # (client.tcl CameFrom): the start is before that, whatever is stored, though
    # not more than a week before AT unless the room's newest row is older.
    method lostStarts {froms at {late 0}} {
        set serial [tacky::clock microseconds]
        set out {}
        foreach came [lsort -index 0 [concat [list {{}}] $froms]] {
            lassign $came from stamp
            set chat ""
            if {$from ne ""} {
                if {[catch {jid norm [jid bare $from]} room] || ![$message strangers knowsRoom $room]} continue
                set chat $room?join
            }
            set old [expr {$stamp ne "" && ![catch {ParseTimestamp $stamp} us] && $us ne "" && $us < $at}]
            if {[dict exists $out $chat] && !$old} continue
            if {$old} {
                # Not from years ago for one stamp's sake.
                set floor [expr {$at - $LostLineFloorUs}]
                set top [$store maxTimestamp $chat]
                if {[string is wide -strict $top] && $top < $floor} { set floor $top }
                if {$us < $floor} { set us $floor }
            }
            set before [expr {max(0, ($old ? $us : $at) - $::tacky_message::AnchorMarginUs)}]
            lassign [if {[dict exists $out $chat]} {dict get $out $chat} else {$self lostStart $chat}] jid sid ts was
            if {$ts eq "" && $chat eq ""} {
                lassign [$message CatchupAnchor] jid sid ts _ was
            } elseif {$ts eq ""} {
                set jid $chat
                lassign [$self RoomRead $chat] sid ts
            }
            # Nothing stored: from when it came.
            if {$ts eq "" || ($late || $old) && $ts > $before} {
                set ts $before
                set sid ""
            }
            if {$was eq "" || $was > $ts} { set was $ts }
            dict set out $chat [list $jid $sid $ts $was $serial]
        }
        return $out
    }

    # {id stamp} of where the room's archive is read to, {} for nothing stored.
    method RoomRead {chat} {
        set start [$message RoomFrontier $chat get]
        if {$start ne ""} {
            set id ""
            if {[dict get $start mode] eq "after"} { set id [dict get $start value] }
            return [list $id [dict get $start sweepFloor]]
        }
        set top [lindex [$store newestArchived $chat] 1]
        if {$top eq ""} return
        lassign [$self storedBelow [list $chat] $top] _ sid ts
        if {$ts eq ""} { set ts $top }
        list $sid $ts
    }

    # STARTS written; raises when the store does not take them. A room we are
    # in is asked again on the resumed stream, as the account is.
    method keepLost {starts} {
        set acc [$client account_id]
        set ops {}
        dict for {chat start} $starts {
            lappend ops [::tacky::core::storage::op_module_put_text $acc message [LostKey $chat] $start]
        }
        if {[llength $ops]} { [$client store] commit $ops }
        dict for {chat _} $starts { if {$chat ne ""} { $message roomwalks askAgain $chat } }
    }

    proc LostKey {chat} {
        if {$chat eq ""} { return lost_from }
        return lost_from/$chat
    }

    # What is kept of $chat ("" the account): {jid id stamp from serial} or {}.
    method lostStart {chat} {
        if {[catch {[$client store] module_get_text [$client account_id] message [LostKey $chat]} text]
                || [catch {llength $text} n] || $n != 5} { return {} }
        lassign $text - - ts from serial
        if {![string is wide -strict $ts] || ![string is wide -strict $from]
                || ![string is wide -strict $serial]} { return {} }
        return $text
    }

    # No archive has it: nothing is read from the start any more.
    method lostNowhere {chat} { $self lostRead $chat [lindex [$self lostStart $chat] 4] }

    # A join of the room asks its history from the start (muc join): that is in
    # with the room's subject (historyIn). Until then the start stays, its
    # serial below 0, and what is lost meanwhile gives it a new one; a room
    # that sends no subject is asked so at one join more. (A walk of the room
    # touches none of it but by its own end.)
    method lostAsked {chat} {
        set start [$self lostStart $chat]
        if {![llength $start]} return
        if {[lindex $start 4] < 0} { $self lostNowhere $chat; return }
        catch {$self keepLost [dict create $chat [lreplace $start 4 4 [expr {-[lindex $start 4]}]]]}
        $message roomwalks askAgain $chat 0
    }
    method historyIn {chat} {
        set asked [lindex [$self lostStart $chat] 4]
        if {$asked ne "" && $asked < 0} { $self lostNowhere $chat }
    }

    # A walk that began from the start of $serial read the archive through.
    method lostRead {chat serial} {
        if {$serial eq "" || [lindex [$self lostStart $chat] 4] ne $serial} return
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] message [LostKey $chat]]]}
    }

    # ---- the row a walk goes on after --------------------------------------

    # Of the chats $chats, the stored row with an archive id at or below
    # $ts whose stamp is the newest, as {chatJid serverId timestamp}, {}
    # for none: where a walk from a stamp of ours continues instead
    # (CatchupFromStart, MucWalkStart). A row held as retracted is left
    # out, as `probeIds` leaves it (a moderated row's id is the one the
    # archive dropped).
    #
    # $newest, when given, is the chat -> newest archived stamp map the
    # chats came from (messagestore newestArchived, read just before): no
    # row archivedIdsBelow finds in a chat is newer than its entry there,
    # so the chats are asked newest first and the asking stops at the
    # first whose entry is below the best row found, rather than asking
    # every chat of the store. The answer is the one asking all of them in
    # $chats' order gives: of rows with one stamp, the chat first there.
    method storedBelow {chats ts {newest ""}} {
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
            lassign [$store archivedIdsBelow $jid [expr {$ts + 1}] 1] sid sts
            if {$sid eq ""} continue
            if {$bestTs eq "" || $sts > $bestTs || ($sts == $bestTs && $at < $bestAt)} {
                set best [list $jid $sid $sts]
                set bestTs $sts
                set bestAt $at
            }
        }
        return $best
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
    method probeIds {chatJid ts} {
        if {$chatJid eq "" || ![string is wide -strict $ts]} { return {} }
        set ts [expr {$ts - $::tacky_message::ProbeMarginUs}]
        set out [$store archivedIdsBelow $chatJid $ts 10]
        # Then the newest row a minute below the tenth, four minutes below
        # that, and so on: one indexed read each, a burst of any length
        # crossed in a few.
        set step 60000000
        while {[llength $out] >= 20 && [llength $out] < 2 * ($RewalkProbesMax - 1)} {
            set next [$store archivedIdsBelow $chatJid \
                [expr {[lindex $out end] - $step}] 1]
            if {![llength $next]} break
            lappend out {*}$next
            set step [expr {$step * 4}]
        }
        set oldest [$store archivedIdOldest $chatJid $ts]
        if {[llength $oldest] && [lindex $oldest 0] ne [lindex $out end-1]} {
            lappend out {*}$oldest
        }
        return $out
    }

    # A `start` bound for the archive from $us, a stamp of ours: the
    # server's clock is the one the archive filters on, so a server behind
    # ours by its offset (XEP-0202, serverclock learn) has the bound moved
    # back by that much; one ahead leaves it (the bound only widens), and
    # with no offset ever learnt it moves back ServerSkewWidenUs. Asks the
    # offset for the next time when this session has not.
    method serverBound {us} {
        $message serverclock learn
        set off [$message ServerOffset]
        if {$off eq ""} {
            set us [expr {$us - $ServerSkewWidenUs}]
        } elseif {$off < 0} {
            set us [expr {$us + $off}]
        }
        expr {max($us, 0)}
    }

    # The oldest stamp of a send still pending and not on this stream
    # (SM answers for those), or "": for $roomChatJid, that room's; for
    # none, what the account archive holds a copy of -- the 1:1 chats and
    # the rooms we are subscribed to (MUC/Sub), which it archives too.
    # An OMEMO send parked for keys (NeverLeft) has no archive copy to
    # find: walking from before it would read the whole archive since it
    # again at every connect.
    method oldestPending {{roomChatJid ""}} {
        set oldest ""
        foreach msg [$message PendingSends all] {
            set chatJid [dict get $msg chat_jid]
            if {[$message IsWired [dict get $msg own_id]]} continue
            if {[NeverLeft $msg]} continue
            # One whose module keeps it out of every archive (ask.tcl
            # offArchive): nothing to look for.
            if {[$client ask of offArchive [dict getdef $msg encryption ""]]} continue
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

    # ---- when the link was last heard --------------------------------------

    # At a drop: when the link was last heard alive (the session's
    # last_heard_ms, liveness heard_wall), kept in the store for the next
    # catch-up's `reorderSettled`, across a restart too. A connection that
    # says nothing of it writes nothing.
    method noteLinkHeard {} {
        set st {}
        catch {set st [$client conn status]}
        set ms [dict getdef $st last_heard_ms 0]
        if {![string is wide -strict $ms] || $ms <= 0} return
        set us [expr {$ms * 1000}]
        if {$us == $LinkHeardStoredUs} return
        set LinkHeardStoredUs $us
        tacky::kept::put $client message link_heard $us
    }

    # The moment `noteLinkHeard` last stored, in microseconds, or "".
    method StoredLinkHeard {} {
        set at [tacky::kept::get $client message link_heard]
        expr {[string is wide -strict $at] && $at > 0 ? $at : ""}
    }

    # Whether the reorder re-read below the anchor (accountwalk.tcl catchUp's
    # `reorder`) is needed no more: a stream was heard alive (StoredLinkHeard)
    # more than ReorderMarginUs after the anchor, stamped $anchorTs, came.
    # What the server archived before the anchor and delivered after it came
    # within the margin, on that stream, then. The anchor's stamp is ours for
    # a live row and the server's for an archived or delayed one: a server
    # behind ours by its offset (ServerOffset) has it moved on by that much,
    # and with no offset learnt it is not judged (the margin stays; the offset
    # is asked for the next time). No stored moment (a first connect, or an
    # install from before it was kept) keeps it too.
    method reorderSettled {anchorTs} {
        set heard [$self StoredLinkHeard]
        if {$heard eq ""} { return 0 }
        set off [$message ServerOffset]
        if {$off eq ""} {
            $message serverclock learn
            return 0
        }
        set came [expr {$anchorTs + max(0, -$off)}]
        expr {$heard - $came > $::tacky_message::ReorderMarginUs}
    }

    # The floor of the windows a <Ready> or a <Resumed> opens: the
    # stored last-heard moment, on our clock, less the margin. A believed
    # stamp is moved onto our clock by the server offset before the floor
    # weighs it (trusted_stamp, "One clock"); with no offset learnt it
    # cannot be, so the floor allows the five minutes' skew instead.
    method heardFloor {} {
        set heard [$self StoredLinkHeard]
        if {$heard eq ""} { return "" }
        if {[$message ServerOffset] eq ""} { return [expr {$heard - $::tacky_message::ResumeSkewUs}] }
        expr {$heard - $::tacky_message::BackdateMarginUs}
    }

    # ---- a wake's rows -----------------------------------------------------

    # At a drop: the link was last heard at $heard; $slept, 1 where the
    # process slept meanwhile.
    method dropped {heard slept} {
        set SuspectFromUs [expr {$slept ? $heard : ""}]
        set SuspectUntilUs [expr {$slept ? [tacky::clock microseconds] : ""}]
        set SuspectDone {}
    }

    # Where the walk of $key ("" the account's, a room chat's) looks under
    # a wake's rows from, the first time it is asked after a drop when that
    # is below $anchorTs; else "".
    method suspect {key anchorTs} {
        set from ""
        if {$SuspectFromUs ne "" && ![dict exists $SuspectDone $key]
                && $anchorTs ne "" && $SuspectFromUs < $anchorTs} {
            set from $SuspectFromUs
        }
        dict set SuspectDone $key 1
        return $from
    }

    # Whether a row stamped $ts was stamped at the wake.
    method inSuspect {ts} {
        expr {$SuspectFromUs ne "" && $ts >= $SuspectFromUs && $ts <= $SuspectUntilUs}
    }
}

namespace eval ::tacky_message_walkstarts { namespace path [list ::tacky_message {*}[namespace path]] }
