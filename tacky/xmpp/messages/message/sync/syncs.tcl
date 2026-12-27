if 0 {
    XEP-0313, Message Archive Management: the syncs in flight.
    tacky_message_syncs, the message module's part `syncs`. A sync of an
    archive, the account's (its key ""), a room's or a contact's own
    (gwhistory; its chat), opens with <CatchupStarted> and closes with one
    <CatchupDone>. This part has the brackets, answers whether a chat is
    still being read, and at a sync's end lets go of what waited for it.

    The face:
      start KEY            a sync begins; 0 when one of KEY is out already
      settled KEY N ?WHY?  it ends, N rows stored
      settleStale          every one ends, as the stream went or is new
      restart METHOD ...   one of these while the stream is taken up again
      run KEY, current KEY RUN    its number; whether RUN is still the one
      keys, busy           those in flight; whether there is any
      syncing CHAT         whether a sync that covers CHAT is out
      quiet CHAT           whether what an archived row sets off waits
      flushQuiet           message:<Settled>, and what is held goes
      forwardStop SEEN AFTER LAST PAGE    why a walk forward may not go on
      leaveAhead, takeAhead       a walk's word to its page asked ahead

    Asked of the module: IsLive, whether there is a stream; and at a sync's
    end FlushSyncMarkers and FlushThumbs, the markers and small pictures held
    for it, FlushRoomRetry and FlushAttachTails, what a room's lines waited
    for, strangers askAll,
    what the stranger rule let go of; the clock's
    applyPending, the contacts' own archives' afterCatchup.
}

tacky::type tacky_message_syncs {
    option -client -readonly yes
    option -message -readonly yes
    option -accountwalk -readonly yes
    option -roomwalks -readonly yes
    option -unreadspans -readonly yes

    variable client
    variable message
    variable accountwalk
    variable roomwalks
    variable unreadspans

    # Syncs that have emitted <CatchupStarted> and still owe a
    # <CatchupDone>, keyed by room chat jid or "" for the account archive;
    # the value is the run's number (CatchupSeq), which every callback of
    # the run carries. mam.tcl keeps a query alive across a drop, so a run
    # settled by a drop or a resume can still be answered after the next
    # run of the same key has started: `current` tells its callbacks
    # apart, and they stop there rather than walk on beside the new run.
    variable CatchupInFlight {}
    variable CatchupSeq 0
    # A forward walk asks for its next page as soon as a page's <fin/> names
    # the cursor, before that page is processed, so the round trip runs
    # while this side stores and decrypts (OnCatchup, OnMucCatchupForward).
    # The asked page's answer is handled only after the processing that
    # follows it returns -- one thread, and the processing never enters the
    # event loop -- and picks up what that processing left here: key ""
    # (the account) or the room chat jid -> {run page acc}, the walk's
    # accumulator with the page it was left for.
    variable AheadAcc {}
    # 1 while OnReady or OnResumed closes the old run and opens the next:
    # a settle in between is not the sync's end, and flushes nothing.
    variable Restarting 0

    constructor {args} {
        $self configurelist $args
        foreach part {client message accountwalk roomwalks unreadspans} { set $part $options(-$part) }
    }

    # ---- the brackets ------------------------------------------------------

    # False when a sync is already running for this key, so a rejoin can't
    # double-query a room.
    method start {jid} {
        if {[dict exists $CatchupInFlight $jid]} { return 0 }
        dict set CatchupInFlight $jid [incr CatchupSeq]
        if {$jid eq ""} {
            $accountwalk runStarts
        }
        $client emit message <CatchupStarted> -jid $jid
        return 1
    }

    # Settled twice when a drop closes the bracket and the query it was
    # waiting on answers later; whichever gets here first wins.
    # $reason, when given, says why a walk ended short of the server's
    # `complete` (`repeating-last`, `page-cap`); a normal end carries none.
    method settled {jid count {reason ""}} {
        if {![dict exists $CatchupInFlight $jid]} return
        set settledRun [dict get $CatchupInFlight $jid]
        dict unset CatchupInFlight $jid
        dict unset AheadAcc $jid
        if {![dict size $CatchupInFlight]} { $message serverclock applyPending }
        if {$jid eq ""} {
            $accountwalk runOver
        }
        $message FlushSyncMarkers
        if {!$Restarting} { $self flushQuiet }
        if {$jid eq ""} {
            $accountwalk tellCounts
        }
        if {$reason ne ""} {
            $client emit message <CatchupDone> -jid $jid -count $count -reason $reason
        } else {
            $client emit message <CatchupDone> -jid $jid -count $count
        }
        if {[string match {*\?join} $jid]} {
            $message FlushRoomRetry $jid
            if {$reason ne "no-archive"} { $message roomlost settled $jid }
            $message FlushAttachTails $jid
        }
        # The chats opened this run fill from their contacts' archives now
        # that ours has landed (contactarchive.tcl); not on a drop's settling.
        if {$jid eq "" && [$message IsLive]} {
            $message gwhistory afterCatchup
            $message strangers askAll
        }
        if {[$message IsLive] && !$Restarting} { $unreadspans soon $jid }
        $roomwalks walkOver $jid
        if {$jid eq ""} { $accountwalk afterRun $settledRun }
    }

    # Every bracket still open from before this connection, settled with no
    # count: the query behind it was the old stream's.
    method settleStale {} {
        set open $CatchupInFlight
        dict for {jid _} $open {
            $self settled $jid 0
        }
    }

    # One of the methods above as the stream is taken up again: what it
    # settles is no sync's end, and nothing held for one is let go.
    method restart {args} {
        set Restarting 1
        try { $self {*}$args } finally { set Restarting 0 }
    }

    method restarting {} { return $Restarting }

    # The number of the sync for $jid in flight, "" for none.
    method run {jid} {
        expr {[dict exists $CatchupInFlight $jid] ? [dict get $CatchupInFlight $jid] : ""}
    }

    # Whether run $run of the sync for $jid is still the one in flight.
    method current {jid run} {
        expr {[dict exists $CatchupInFlight $jid]
            && [dict get $CatchupInFlight $jid] == $run}
    }

    # The keys of the syncs in flight.
    method keys {} { dict keys $CatchupInFlight }

    # Whether an archive run is out, the account's or a room's
    # (serverclock: one run files every page by one offset).
    method busy {} { expr {[dict size $CatchupInFlight] > 0} }

    # ---- whether a chat is still being read --------------------------------

    # Whether a sync that covers this chat is running: the account's, or
    # the room's own.
    method syncing {chatJid} {
        expr {[dict exists $CatchupInFlight ""]
            || ($chatJid ne "" && [dict exists $CatchupInFlight $chatJid])}
    }

    # Whether what an archived row would have this client say about
    # $chatJid waits: a sync covering the chat runs (a room in line for its
    # walk counts, its peek's page being part of the same sync), or there
    # is no stream to say it on. A module holding such a send flushes it
    # at message:<Settled>, asking again then.
    method quiet {chatJid} {
        expr {![$message IsLive] || [$self syncing $chatJid] || [$roomwalks syncing $chatJid]}
    }

    # A sync has settled on a live stream: the held thumbnails are asked,
    # and the modules holding sends of their own are told
    # (message:<Settled>, the bus's alone). What a sync a drop settles
    # held waits for the next stream's to end.
    method flushQuiet {} {
        if {![$message IsLive]} return
        $message FlushThumbs
        $client bus publish message:<Settled>
    }

    # ---- a walk forward ----------------------------------------------------

    # Whether the forward walk may ask the page after $last, or must stop:
    # "" to go on, else the reason. A `last` equal to the cursor just asked
    # with, or one seen earlier in this walk, is an archive going round in
    # circles, unless the page is known to have $moved on (mam.tcl Moved);
    # $page past MaxForwardPages is one that will not end.
    method forwardStop {seen after last page {moved 0}} {
        if {!$moved && ($last eq $after || [dict exists $seen $last])} { return repeating-last }
        if {$page >= $::tacky_message::MaxForwardPages} { return page-cap }
        return ""
    }

    # What page $page of run $run of $key is to go on from, left for
    # `takeAhead`: $acc.
    method leaveAhead {key run page acc} {
        dict set AheadAcc $key [list $run $page $acc]
    }

    # The accumulator a walk's page $page left for the next (AheadAcc) into
    # $accVar, and 1; 0 when there is none for this run and page: the run
    # was settled meanwhile, or the page before it never finished (an error
    # in its processing, which leaves the run open as it always did, until
    # the next connect settles it and walks again).
    method takeAhead {key run page accVar} {
        upvar 1 $accVar acc
        if {![$self current $key $run]} { return 0 }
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
}

namespace eval ::tacky_message_syncs { namespace path [list ::tacky_message {*}[namespace path]] }
