if 0 {
    XEP-0313, Message Archive Management: where an archive is known to be
    unread. tacky_message_unreadspans, the message module's part `unreadspans`.

    A HOLE is a place among a chat's rows (messagestore `hole`): a page
    asked for from there brings what is missing, and a page that proves the
    span takes it away. That says it as long as the rows stand in the
    archive's order. Rows of one stamp stand in the order they were stored
    (an archive of whole seconds, a message the offline store brought in the
    same second), and a place among them says nothing of what the archive
    holds between them, or there is no room for one at all. There a SEAM is
    kept instead: the archive's id of the last row read. It is read as soon
    as the chat's sync is over, on from that id, until a hole has its place
    or the archive ends; what is refused or cut off is asked again after the
    next sync. So nothing is missing in silence, and nothing is asked for
    ever: a seam ends when it is read, when its chat is deleted or cleared,
    with the archive itself, and after SeamRefusedMax refusals as a hole in
    the nearest free place. An id the archive dropped is asked by its stamp.
    A room's waits, unasked, while we are not in it.

    Where a walk's own place is kept (WalkFrontier, RoomFrontier) the next
    connect reads on from there whatever the holes say, and a plain hole is
    enough (accountwalk.tcl, roomwalks.tcl). The account's place is always
    there to keep: its anchor is a row the archive named, and with none there
    is no walk but the first, whose end marks what it did not reach
    (`floors`).

    The face:
      mark CHAT older|newer TS ?ID?   unread on that side of the row at TS
      floors MINS FIRSTS ?FLOOR?   the same below the oldest row of each chat
                             of a run that stopped short, or where the run
                             itself stopped, FLOOR
      keepPeek HOLES         the peek's holes in their places again
      add CHAT older|newer ID TS      a seam
      soon CHAT              that chat's seams are read once the event loop
                             is idle; every chat's for ""
      down                   the stream is gone
    and of a page of one chat paged for, not walked:
      storedEdge CHAT older|newer TS LIMIT ID    the id it goes on from
      olderThanStored CHAT PAGE ROWS BEFORE      ROWS, marked to go under
                             the rows of their stamps that are newer
      storedSpan CHAT VERDICTS    the stamps its rows stand at in the store
      sweepRange CHAT SPAN older|newer BEFORE AFTER, sweepSpan CHAT SPAN
                             no hole within what it proved
      farEdge CHAT SPAN older|newer    unread beyond it
      clearBounding CHAT older|newer BEFORE AFTER BOUNDED
                             nothing beyond the place it was asked from

    Asked of the module: IsLive, stanzaids afterRooms; to file a page as one paged
    back into: strangers withheld, IngestMamBatch, FlushRuns, EmitTail,
    the read points' resolve; FromServerClock and ToServerClock.

    A seam is {direction id stamp ?refused?}, kept in the store under its
    chat (module message_seam), each chat a list of them.
}

tacky::type tacky_message_unreadspans {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes
    option -syncs -readonly yes
    option -accountwalk -readonly yes
    option -archivepage -readonly yes

    variable client
    variable message
    variable store
    variable syncs
    variable accountwalk
    variable archivepage

    typevariable SEAMS message_seam
    # The pages one reading asks for, and the refusals a seam ends at.
    typevariable SeamPagesMax 40
    typevariable SeamRefusedMax 10
    # The chats read at a time, and those waiting their turn.
    typevariable SeamAtOnce 4
    variable SeamQueue {}
    # chat -> the number of the reading in flight.
    variable SeamOut {}
    variable SeamSeq 0
    # The idle call that will look at them, and the chats to look at ("" for
    # all).
    variable SeamIdle ""
    variable SeamWant {}

    constructor {args} {
        $self configurelist $args
        foreach part {client message store syncs accountwalk archivepage} { set $part $options(-$part) }
    }

    destructor {
        catch {tacky::clock after cancel $SeamIdle}
    }

    # ---- a hole, or a seam -------------------------------------------------

    # A hole $direction of the row of $jid at $ts, or, where the rows stand
    # too close for one, a seam there. $sid: the row's archive id, if known.
    method mark {jid direction ts {sid ""}} {
        if {[$store hole add $jid $direction $ts]} return
        if {$sid eq ""} { set sid [dict getdef [$store rowAt $jid $ts] server_id ""] }
        $self add $jid $direction $sid $ts
    }

    # Bound the older edge of what a run that stopped short actually fetched.
    # Belongs to the run, not a page: an intermediate page's oldest sits inside
    # the range the next page goes on to prove contiguous. $firsts: chat ->
    # the archive id of its oldest row there. Where another row stands at
    # that row's stamp (an archive of whole seconds, a copy of the offline
    # store in the same second), the row went elsewhere and a hole by the
    # stamp would lie on the wrong side of the other one: a seam then.
    # $floor: the oldest stamp of the whole run, where it spans several chats.
    # Down to there a chat is read, so its hole goes under that and not under
    # its own oldest row: a later page that holds the row and reaches a little
    # lower would take a hole between the two, and prove nothing of what lies
    # under the floor.
    method floors {mins {firsts {}} {floor ""}} {
        dict for {jid minTs} $mins {
            if {$floor ne "" && $floor < $minTs && ![$store citizenBetween $jid $floor $minTs]
                    && [$store hole add $jid older $floor]} continue
            set sid [dict getdef $firsts $jid ""]
            if {$sid ne "" && [$store stampTaken $jid $minTs $sid]} {
                $self add $jid older $sid $minTs
            } else {
                $self mark $jid older $minTs $sid
            }
        }
    }

    # The peek's holes ($holes: chat -> the stamp each was placed below) in
    # their places again. Where the rows stand too close for one (a second
    # with rows on either side of what is missing), above the peek's row
    # instead: a page asked from there back brings the span too.
    method keepPeek {holes} {
        dict for {jid above} $holes {
            if {![$store hole add $jid older $above]} { $store hole add $jid newer $above }
        }
    }

    # ---- a page fetched ----------------------------------------------------

    # The stored id a page of $limit goes on from $dir of $ts, whose row is
    # $sid's: in an archive that gives one millisecond's messages in any
    # order, one further inside what is stored, at most half a page, so what
    # an earlier page left out at that edge is brought (mam.tcl PageEdge).
    method storedEdge {chatJid dir ts limit sid} {
        if {$sid eq "" || ![string is integer -strict $limit] || $limit < 2} { return $sid }
        set rows [$store cursorRows $chatJid $dir $ts [expr {$limit / 2 + 1}]]
        if {[lindex $rows 0] ne $sid} { return [$self placed $chatJid $dir $sid] }
        $client mam edgeOf [ArchiveOf $chatJid] $rows $dir
    }

    proc ArchiveOf {chatJid} { if {[IsRoomChatJid $chatJid]} {regsub {\?join$} $chatJid {}} }

    # A stored id a page goes on from, its stamp told to the archive's module
    # where the archive does not vouch for its ids (mam.tcl place): $sid.
    method placed {chatJid dir sid {ts ""}} {
        if {$sid eq "" || ![$client mam unsaid [ArchiveOf $chatJid]]} { return $sid }
        if {$ts eq ""} { set ts [$store serverIdTs $chatJid $sid] }
        if {$ts ne ""} { $client mam place [ArchiveOf $chatJid] $dir $sid [$message ToServerClock $ts] }
        return $sid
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
    method olderThanStored {chatJid mamResult toStore before} {
        set order [dict create]
        set i 0
        foreach resultNode [dict get $mamResult messages] {
            set id [xsearch $resultNode -get @id]
            if {$id ne "" && ![dict exists $order $id]} { dict set order $id $i }
            incr i
        }
        lmap m $toStore {
            set at [$store rowAt $chatJid [dict get $m timestamp]]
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

    # A page's verdicts ($parsed, IngestMamBatch's) as {timestamp T} of the
    # rows they are stored as, after the page is stored: a duplicate's row
    # the one already there, a new one's the row it got, a confirmation's
    # the stamp it was moved to. Verdicts that are no row are left out.
    method storedSpan {chatJid parsed} {
        set out {}
        foreach r $parsed {
            set ts ""
            switch -- [dict get $r verdict] {
                duplicate - opened { set ts [dict getdef $r stored_ts ""] }
                confirmed { set ts [dict getdef [dict getdef $r reconciled {}] newtimestamp ""] }
                new {
                    set sid [dict getdef [dict get $r msg] server_id ""]
                    if {$sid ne ""} { set ts [$store serverIdTs $chatJid $sid] }
                    # A copy of a row stored with no archive id (a server
                    # that names none on what it delivers) was not stored.
                    if {$ts eq ""} { set ts [$store copyOf [dict get $r msg]] }
                }
            }
            if {$ts ne ""} { lappend out [dict create timestamp $ts] }
        }
        return $out
    }

    # Cursor timestamp on the queried side (older->before, newer->after);
    # empty on an initial open, where there's no anchor.
    proc FetchCursorTs {direction before after} {
        expr {$direction eq "older" ? $before : $after}
    }

    # Sweep holes between the cursor and the batch's far edge. RSM
    # guarantees that range is contiguous, so any hole there was a false
    # positive (paginated past, or stale). No-op without a cursor or batch.
    method sweepRange {chatJid messages direction before after} {
        set cursorTs [FetchCursorTs $direction $before $after]
        if {[llength $messages] == 0 || $cursorTs eq ""} return
        set tsList [lmap m $messages {dict get $m timestamp}]
        if {$direction eq "older"} {
            $store hole removeBetween $chatJid \
                [tcl::mathfunc::min {*}$tsList] $cursorTs
        } else {
            $store hole removeBetween $chatJid \
                $cursorTs [tcl::mathfunc::max {*}$tsList]
        }
    }

    # Cursorless sibling of sweepRange: an anchorless page still spans
    # a server-contiguous range, so holes inside it were false positives.
    method sweepSpan {chatJid messages} {
        if {[llength $messages] == 0} return
        set tsList [lmap m $messages {dict get $m timestamp}]
        $store hole removeBetween $chatJid \
            [tcl::mathfunc::min {*}$tsList] [tcl::mathfunc::max {*}$tsList]
    }

    # Mark "archive continues beyond here, not yet fetched" at the batch's far
    # edge. Only once the fill loop stops short (complete=false): on an
    # intermediate page it would truncate the next page on the cursorless path.
    method farEdge {chatJid messages direction} {
        if {[llength $messages] == 0} return
        set tsList [lmap m $messages {dict get $m timestamp}]
        if {$direction eq "older"} {
            $self mark $chatJid older [tcl::mathfunc::min {*}$tsList]
        } else {
            $self mark $chatJid newer [tcl::mathfunc::max {*}$tsList]
        }
    }

    # Remove the bounding hole proven false by complete=true: the server
    # confirms nothing exists past the cursor in this direction. Applies even
    # for an empty terminal page.
    method clearBounding {chatJid direction before after wasBounded} {
        set cursorTs [FetchCursorTs $direction $before $after]
        if {$wasBounded && $cursorTs ne ""} {
            $store hole remove $chatJid $direction $cursorTs
        }
    }

    # ---- seams kept --------------------------------------------------------

    method add {jid direction sid ts} {
        set seams [$self Seams $jid]
        foreach seam $seams { if {[lrange $seam 0 2] eq [list $direction $sid $ts]} return }
        $self PutSeams $jid [lappend seams [list $direction $sid $ts]]
        jlog debug "$jid: the archive is unread $direction of '$sid' and no hole fits there; asked for"
        $self soon $jid
    }

    method Seams {jid} {
        tacky::kept::get $client $SEAMS $jid
    }

    method PutSeams {jid seams} {
        if {[llength $seams]} { tacky::kept::put $client $SEAMS $jid $seams } else { tacky::kept::drop $client $SEAMS $jid }
    }

    # ---- seams read --------------------------------------------------------

    # Read the seams of $jid, or every chat's (""), once the event loop is
    # idle: a sync has settled (syncs.tcl settled), or one was added.
    method soon {jid} {
        dict set SeamWant $jid 1
        if {$SeamIdle eq ""} { set SeamIdle [tacky::clock after idle [mymethod ReadSeams]] }
    }

    method ReadSeams {} {
        set SeamIdle ""
        set want $SeamWant
        set SeamWant {}
        if {![$message IsLive] || [$accountwalk archive] eq "0"} return
        if {[dict exists $want ""]} {
            set want [tacky::kept::rows $client $SEAMS]
        }
        dict for {jid _} $want {
            if {![llength [$self Seams $jid]]} continue
            if {![dict exists $SeamOut $jid] && $jid ni $SeamQueue} { lappend SeamQueue $jid }
        }
        $self PumpSeams
    }

    method PumpSeams {} {
        while {[dict size $SeamOut] < $SeamAtOnce && [llength $SeamQueue]} {
            set SeamQueue [lassign $SeamQueue jid]
            # (one in the middle of a sync is asked at its end)
            if {[$syncs quiet $jid]} continue
            if {[IsRoomChatJid $jid] && ![$client muc InRoomNow [RoomOfChat $jid]]} continue
            # (a chat deleted or cleared since: what it held is not brought
            # back)
            if {![$store hasChat $jid] || [$store cleared $jid]} { $self PutSeams $jid {}; continue }
            dict set SeamOut $jid [incr SeamSeq]
            $self AskSeam $jid $SeamSeq 1 0
        }
    }

    method AskSeam {jid run page count} {
        lassign [lindex [$self Seams $jid] 0] direction sid ts
        set older [expr {$direction eq "older"}]
        set q [list -max [$archivepage walkMax $::tacky_message::ForwardPageMax]]
        if {$sid ne ""} {
            $self placed $jid $direction $sid $ts
            lappend q [expr {$older ? "-before" : "-after"}] $sid
        } elseif {$older} {
            lappend q -end [FormatTimestampISO [$message ToServerClock [expr {$ts + 1000000}]]] -before ""
        } else {
            lappend q -start [FormatTimestampISO [$message ToServerClock [expr {$ts - 1000000}]]]
        }
        $client mam queryChat $jid {*}$q \
            -command [list $message stanzaids afterRooms [mymethod OnSeam $jid $run $page $count]]
    }

    method OnSeam {jid run page count mamResult} {
        if {[dict getdef $SeamOut $jid ""] ne $run} return
        set seams [$self Seams $jid]
        if {![llength $seams]} { $self SeamDone $jid; return }
        lassign [lindex $seams 0] direction sid ts refused
        if {[dict exists $mamResult error]} {
            if {[dict getdef $mamResult error_condition ""] eq "item-not-found" && $sid ne ""} {
                # The archive dropped the row: by its stamp then.
                $self PutSeams $jid [lreplace $seams 0 0 [list $direction "" $ts]]
                $self AskSeam $jid $run $page $count
                return
            }
            if {[$archivepage noArchive $mamResult]} {
                set seams {}
            } else {
                set refused [expr {$refused eq "" ? 1 : $refused + 1}]
                if {$refused >= $SeamRefusedMax} {
                    $self HoleNear $jid $direction $sid $ts
                    set seams [lrange $seams 1 end]
                } else {
                    lset seams 0 [list $direction $sid $ts $refused]
                }
            }
            $self PutSeams $jid $seams
            $self SeamDone $jid
            return
        }
        if {[$message strangers withheld $jid $mamResult]} { dict set mamResult messages {} }
        lassign [$message IngestMamBatch $jid $mamResult] _ toStore
        if {[llength $toStore]} {
            set toStore [$self olderThanStored $jid $mamResult $toStore ""]
            set in [dict get [$store store $toStore] inserted]
            $message FlushRuns
            incr count [llength $in]
            $message ReadByOwn $jid $in
            if {[llength $in]} { $message EmitTail $jid }
        }
        set messages [dict get $mamResult messages]
        set edge [dict getdef $mamResult [expr {$direction eq "older" ? "first" : "last"}] ""]
        if {![dict get $mamResult complete] && [llength $messages] && $edge ne "" && $edge ne $sid
                && ![$self CloseSeam $jid $direction $ts $messages]} {
            # The same second still, or no room yet: on from this page's end.
            $self PutSeams $jid [lreplace $seams 0 0 [list $direction $edge $ts]]
            if {$page < $SeamPagesMax} {
                $self AskSeam $jid $run [expr {$page + 1}] $count
                return
            }
        } else {
            $self PutSeams $jid [lrange $seams 1 end]
            if {[llength $seams] > 1} {
                $self AskSeam $jid $run 1 $count
                return
            }
        }
        $self SeamDone $jid
        catch {$message mds resolve $jid 0}
        if {$count} { $client emit message <CatchupDone> -jid $jid -count $count }
    }

    # A hole at the far end of a seam's page, once that end lies in another
    # second than the seam ($ts) and has room for one: 1 then.
    method CloseSeam {jid direction ts messages} {
        if {$direction eq "newer"} { set messages [lreverse $messages] }
        foreach m $messages {
            set id [xsearch $m -get @id]
            set at [$store serverIdTs $jid $id]
            if {$at eq ""} continue
            set us [$message FromServerClock [ParseTimestamp [xsearch $m forwarded -ns urn:xmpp:forward:0 \
                delay -ns urn:xmpp:delay -get @stamp]]]
            if {$us eq "" || abs($us - $ts) < 1000000 || [$store stampTaken $jid $us $id]} { return 0 }
            return [$store hole add $jid $direction $at]
        }
        return 0
    }

    # A hole for a seam that cannot be read, in the first free place above
    # its row for an `older` one, below it for a `newer` one: the page asked
    # from there comes past what is missing.
    method HoleNear {jid direction sid ts} {
        lassign [expr {$direction eq "older" ? {1 newer} : {-1 older}}] step side
        set at [$store serverIdTs $jid $sid]
        if {$at eq ""} { set at $ts }
        while {[$store rowAt $jid [expr {$at + $step}]] ne ""} { incr at $step }
        $store hole add $jid $side $at
    }

    # The reading of $jid's seams is over for now.
    method SeamDone {jid} {
        dict unset SeamOut $jid
        $self PumpSeams
    }

    # The stream is gone, and what was asked on it.
    method down {} {
        set SeamOut {}
        set SeamQueue {}
    }
}

namespace eval ::tacky_message_unreadspans { namespace path [list ::tacky_message {*}[namespace path]] }
