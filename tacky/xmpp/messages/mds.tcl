if 0 {
    tacky_mds - the account's read points shared with its other devices
    (XEP-0490, Message Displayed Synchronization), the message module's
    component `mds`.

    One PEP node of the account's, urn:xmpp:mds:displayed:0, holds an item
    per chat, its id the chat's JID, naming the stanza-id of the newest
    message displayed there. This component:

    - reads the whole node at every fresh stream (ready), watched: asked
      again when it goes unanswered and given up on after FETCH_TRIES
      asks (FetchOverdue), and again when the session becomes active
      (refetch: the server thinned the events it held while inactive),
      and hears the node's events (OnEvent);
    - moves our read point forward to each item's message (ApplyItems,
      the message module's AdvanceOwnRead), or keeps the item while its
      message is not stored yet (Pending), resolved again as catch-up
      pages and live messages land (resolve), and a 1:1 item still
      naming nothing once the walk is done is looked up in the account
      archive, its live row taking the archive's id (Lookup);
    - once the node's answer is in, seeds the read point of a chat the
      node holds nothing for from the newest message of ours a catch-up
      page brought (noteOwn, seed);
    - publishes this device's read point when the user reads a chat
      (publishAt, from the message module's mark_displayed and
      mark_own_read), never twice for one stanza-id, never backwards, and
      then has the server let it out to our inactive devices (ReleaseHeld);
    - tells notify whether this stream's fetch is still out (pending:
      catch-up alerts wait for it) and the call tier what it knows of the
      node (known).

    Memory only: everything is asked again at the next stream, but for
    what the archive has said of an item (Missed).
}

tacky::type tacky_mds {
    option -client -readonly yes
    option -message -readonly yes
    option -messagestore -readonly yes

    variable client
    variable message
    variable messagestore

    # Items naming a stanza-id this device does not hold yet, chat ->
    # stanza-id. The node is read at <Ready>, before the archive walk has
    # landed the rows the items point at, so on a fresh device every one
    # would resolve to nothing and every archived message count as unread
    # though another device displayed it. Kept, and resolved again as each
    # catch-up page stores its rows (resolve).
    variable Pending {}
    # Chat -> the stanza-id last published for it by this device, sent or
    # acknowledged (publishAt publishes no item twice), or as the node
    # holds it now; a refusal forgets it, and so does a fresh stream.
    variable Published {}
    # 1 once this stream's fetch of the node (ready) was answered: from
    # then on Published holds every chat's point the node had, as later
    # events and our own publishes moved them (known).
    variable Known 0
    # 1 once this stream's fetch of the node was answered: its items, or
    # no node (item-not-found and the like); and chat -> the stamp of the
    # newest message of ours a catch-up page holds in a chat with no read
    # point, waiting for that answer (seed). Both reset at <Ready>.
    variable Answered 0
    variable SeedOwn {}
    # chat -> the read point a row of ours gave it where it had none (noPoint).
    variable ByRow {}
    # The number of this stream's fetch of the node while it is out
    # (ready), 0 once it was answered in any way (a timeout too): notify
    # holds its catch-up alerts while it is out (pending), since ejabberd
    # answers the archive walk before the PEP fetch made beside it, and a
    # chat another device read through would alert as unread (the owner's
    # report, 2026-12-08: 62 messages answered on the laptop told on the
    # phone). message:<ReadPointsIn> says it was answered.
    variable Ask 0
    variable Asking 0
    # Every item the node's reads brought, applied or not, keyed as
    # callinbox read_points keys one ({jid norm} of the item's id): what
    # known hands the call tier beside Published, so an item ApplyItems
    # skipped (a `by` naming a third party, a secret chat's) is not new to
    # it at every lock.
    variable Seen {}
    # 1 from a drop of the stream (down) until the next one is up (ready,
    # resumed): a read made meanwhile is not published then. The session
    # keeps what it is handed for the next stream, so the item would go
    # out minutes later, past reads our other devices made since, and the
    # server would take it as a read made then (mod_apush's read push
    # withdrew a phone's notice of messages nobody had read).
    variable Down 0
    # When Down was set (tacky::clock milliseconds): a stream the conn
    # says became ready after it is up, whether or not its <Ready> or
    # <Resumed> reached us (StreamUp).
    variable DownAt 0
    # The chats whose read point was to be published while that could not
    # be judged (Down, or this stream's fetch of the node out): chat -> the
    # stamp read up to.
    # Each is weighed again once it can be (Flush), against the node as the
    # fetch read it.
    variable Deferred {}
    # The watch over this stream's fetch of the node (FetchOverdue) and the
    # asks it made: an answer that never comes, from a server that lost the
    # request or a handler never called, held every read of the stream back
    # without a word (#115: a desktop published nothing until restarted).
    # The first ask of this stream (an answer to it or a later one counts).
    variable FetchTimer ""
    variable FetchTries 0
    variable FirstAsk 0
    # Lookups in the account archive of 1:1 items naming a stanza-id no
    # row here holds (Lookup): chat -> stanza-id asked on this stream, and
    # 1 once this stream's account walk has settled (walked).
    variable Looked {}
    variable Walked 0
    # What a lookup found of an item no row here is: chat -> {stanza-id how},
    # `here` when the archive has the message and it made no row of ours (a
    # receipt, a reaction, one of another's), `gone` when the archive has
    # none under that id, with the session it said so on (`walked`). Kept in
    # the store (module_state mds_missed): asked anew by each client, at each
    # start and unlock, the same LOOKUP_MAX were asked every time and the
    # chats past them never.
    variable Missed {}

    typevariable NODE urn:xmpp:mds:displayed:0
    # How long a fetch of the node may go unanswered before it is asked
    # again, and how many asks a stream makes before its reads are weighed
    # against what is known without it (FetchOverdue).
    typevariable FETCH_WAIT_MS 20000
    typevariable FETCH_TRIES 3
    # The most archive lookups one stream makes (Lookup).
    typevariable LOOKUP_MAX 32
    # XEP-0490 §4.2's node configuration (Publish).
    typevariable Options {
        pubsub#persist_items true
        pubsub#max_items max
        pubsub#send_last_published_item never
        pubsub#access_model whitelist
    }

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set messagestore $options(-messagestore)
        set Missed [tacky::kept::rows $client mds_missed]
    }

    # The timer of the ping after a publish (ReleaseHeld).
    variable HeldTimer ""
    typevariable HELD_WAIT_MS 250
    # resource -> {when again}: our devices whose ping is not answered yet,
    # since when, and 1 once something was published after it. One that says
    # nothing for so long is pinged again.
    variable Pinged {}
    typevariable PING_AGAIN_MS 600000
    # A read with no stanza-id to publish (publishAt), whose marker to the
    # other side is all our devices hear of it, by its carbon: chat -> 1
    # until something is published for it; and chat -> when its last marker
    # was written, the two coming in either order (marked).
    variable NoId {}
    variable MarkedAt {}
    typevariable MARKED_MS 2000
    # The read of the node a ping of our other device asks for (pinged).
    # Since when it waits, how long the pings must be quiet for it, and when
    # the last ping came.
    variable RereadTimer ""
    variable RereadSince 0
    variable RereadQuiet 0
    variable PingedAt 0
    typevariable REREAD_MS 5000
    typevariable REREAD_MAX_MS 60000
    typevariable REREAD_OVER_MS 15000

    destructor {
        foreach t [list $FetchTimer $HeldTimer $RereadTimer] {
            if {$t ne ""} { catch {tacky::clock after cancel $t} }
        }
    }

    # --- reading the node ------------------------------------------------

    # A fresh stream (message.tcl OnReady), XEP-0490 §4.3: what our other
    # devices displayed while we were away. An anonymous account has no
    # other device to have read anything.
    method ready {} {
        set Down 0
        set Published {}
        set Pinged {}
        set NoId {}
        set MarkedAt {}
        set Seen {}
        set Known 0
        set Answered 0
        set SeedOwn {}
        set Asking 0
        set FetchTries 0
        set Looked {}
        set Walked 0
        if {$FetchTimer ne ""} { tacky::clock after cancel $FetchTimer; set FetchTimer "" }
        if {[catch {$client anonymous} anon] || !$anon} {
            set FirstAsk [expr {$Ask + 1}]
            $self Fetch
        }
        # No fetch (an anonymous account): nothing to wait for.
        $self Flush
    }

    # This stream's fetch of the whole node, watched (FetchOverdue). A
    # request that could not even be made is logged and left to the watch.
    method Fetch {} {
        set Asking [incr Ask]
        incr FetchTries
        if {$FetchTimer ne ""} { tacky::clock after cancel $FetchTimer }
        set FetchTimer [tacky::clock after $FETCH_WAIT_MS [mymethod FetchOverdue $Asking]]
        if {[catch {
            $client iq request -type get \
                -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node $NODE
                }] -command [mymethod OnItems $Asking]
        } err]} {
            jlog inform "XEP-0490: the read points' node could not be asked: $err"
        }
    }

    # The fetch $ask got no answer in FETCH_WAIT_MS: asked again, and after
    # FETCH_TRIES asks this stream's reads are weighed against what is known
    # without the node (Release): never a forever-wait. With the stream down
    # the watch waits on (the resume replays the request, a new stream asks
    # anew).
    method FetchOverdue {ask} {
        set FetchTimer ""
        if {$ask != $Asking || $Asking == 0} return
        if {$Down && ![$self StreamUp]} {
            set FetchTimer [tacky::clock after $FETCH_WAIT_MS [mymethod FetchOverdue $ask]]
            return
        }
        if {$FetchTries < $FETCH_TRIES} {
            jlog inform "XEP-0490: the read points' node did not answer in ${FETCH_WAIT_MS} ms; asking again"
            $self Fetch
            return
        }
        jlog inform "XEP-0490: the read points' node did not answer $FetchTries asks;\
            this device's reads go out against what is known here"
        $self Release
    }

    # This stream's fetch is over, answered or given up on: the catch-up
    # alerts notify held go (message:<ReadPointsIn>) and so do the reads
    # held for it (Flush).
    method Release {} {
        if {$FetchTimer ne ""} { tacky::clock after cancel $FetchTimer; set FetchTimer "" }
        set Asking 0
        $client bus publish message:<ReadPointsIn>
        $self Flush
    }

    # The stream dropped (message.tcl OnDisconnect).
    method down {} {
        set Down 1
        set DownAt [tacky::clock milliseconds]
    }

    # The stream resumed (message.tcl OnResumed): nothing was lost, the
    # node's events held for us come now, and the reads made while it was
    # down are weighed (Flush).
    method resumed {} {
        set Down 0
        $self Flush
    }

    # Whether the stream marked down is up after all: the conn has a stream
    # that became ready after the drop, whose <Ready> or <Resumed> never
    # reached this module. Logged, and taken as up, so a read is not held
    # for an event that already went by (#115).
    method StreamUp {} {
        if {[catch {$client conn connected_since} since] || ![string is entier -strict $since]
                || $since == 0 || $since <= $DownAt} { return 0 }
        jlog inform "XEP-0490: the stream is up since a drop though neither ready nor resumed was heard; its reads go out"
        set Down 0
        return 1
    }

    # The deferred reads published now where they still move the node
    # (publishAt), each no further back than this device's read point.
    method Flush {} {
        if {($Down && ![$self StreamUp]) || $Asking != 0} return
        set held $Deferred
        set Deferred {}
        dict for {chatJid ts} $held {
            if {[catch {$self publishAt $chatJid $ts} err]} {
                jlog inform "XEP-0490: $chatJid's deferred read point: $err"
            }
        }
    }

    # The session went active again (client <Active>): the node is read
    # once more. While a session is inactive ejabberd's mod_client_state
    # (queue_pep, on by default) keeps one PEP event per sender and node
    # (enqueue_stanza's key {From, {pep, Node}}), so of the items our
    # other devices published for several chats meanwhile only the last
    # reached us, and a chat read elsewhere stayed unread here (the
    # owner's report, 2026-12-12: two rooms read on one device, the first
    # still unread on the other). Items apply forward only
    # (AdvanceOwnRead), so the chats already in step move nothing. Not
    # while this stream's own fetch is out (ready's covers it), with no
    # stream (the next <Ready> fetches) or on an anonymous account.
    method refetch {args} {
        if {![$message IsLive] || $Asking != 0} return
        if {![catch {$client anonymous} anon] && $anon} return
        $client iq request -type get \
            -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $NODE
            }] -command [mymethod OnRefetched]
    }

    # Another device of ours pings this one, inactive: it read something, and
    # of several chats read at once the server may have kept the last alone.
    # The first ping has the node read at once, those after it once they are
    # quiet for REREAD_MS, a wait that doubles with each read up to
    # REREAD_MAX_MS, which is also the longest a read waits while they go on:
    # a chat read live over there, a ping a line, costs this device the whole
    # node once a minute. REREAD_OVER_MS with no ping starts it over.
    method pinged {args} {
        set from [dict getdef $args -from ""]
        if {[$client active]} return
        if {[catch {expr {[jid norm [jid bare $from]] eq [jid norm [jid bare [$client cget -jid]]]
                && [jid resource $from] ni [list "" [jid resource [$client cget -jid]]]}} ours] || !$ours} return
        set now [tacky::clock milliseconds]
        if {abs($now - $PingedAt) >= $REREAD_OVER_MS} { set RereadQuiet 0 }
        set PingedAt $now
        if {$RereadTimer eq ""} {
            set RereadSince $now
        } else {
            tacky::clock after cancel $RereadTimer
        }
        set left [expr {max(0, min($REREAD_MAX_MS, $RereadSince + $REREAD_MAX_MS - $now))}]
        set RereadTimer [tacky::clock after [expr {min($RereadQuiet, $left)}] [mymethod Reread]]
    }

    method Reread {} {
        set RereadTimer ""
        # Active meanwhile: read then (refetch). And nothing unread here is
        # nothing to learn: the one event that came was all, as with each
        # line read in an open chat over there.
        if {[$client active]} return
        set any 0
        dict for {_ t} [$messagestore unreadTallies] { if {[dict get $t unread] > 0} { set any 1; break } }
        if {!$any} return
        set RereadQuiet [expr {min($REREAD_MAX_MS, max($REREAD_MS, 2 * $RereadQuiet))}]
        $self refetch
    }

    method OnRefetched {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} return
        $self ApplyItems [xsearch $stanza pubsub -ns http://jabber.org/protocol/pubsub items item]
    }

    # A PEP event on the node: another device of ours displayed something.
    method OnEvent {stanza} {
        $self ApplyItems [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event items item]
    }

    # The answer to ready's fetch of the whole node, the fetch's number
    # $ask: once it is applied (or found to say nothing), the catch-up
    # alerts notify held for it go (message:<ReadPointsIn>). An answer to
    # an older stream's fetch releases nothing.
    #
    # Any ask of this stream counts, not only its last (FetchOverdue asks
    # again). A timeout (the iq module's remote-server-timeout) is asked
    # again while asks are left, as the watch would.
    method OnItems {ask stanza} {
        set current [expr {$Asking != 0 && $ask >= $FirstAsk && $ask <= $Asking}]
        if {$current && [xsearch $stanza -get @type] eq "error"
                && [xsearch $stanza error remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas] ne ""} {
            if {$ask != $Asking} return
            if {$FetchTries < $FETCH_TRIES && !$Down} {
                jlog inform "XEP-0490: the read points' node timed out; asking again"
                $self Fetch
                return
            }
            jlog inform "XEP-0490: the read points' node timed out $FetchTries times;\
                this device's reads go out against what is known here"
        }
        try {
            $self ApplyAnswer $stanza
        } finally {
            if {$current} { $self Release }
        }
    }

    # Whether this stream's fetch of the node is still out (notify.tcl).
    method pending {} { expr {$Asking != 0} }

    # The chats our other devices' read points name (the node's items as
    # last read), for the chats' peeks after a first walk.
    method chats {} { dict keys $Published }

    method ApplyAnswer {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            # No node yet (none of our devices ever published one), no PEP
            # to hold one, or a node the server will not show us (forbidden,
            # a fault of its own): the node names no chat we can know of.
            # A timeout (the iq module's remote-server-timeout) says nothing.
            if {[xsearch $stanza error remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas] eq ""} {
                set Answered 1
                $self seed
            }
            return
        }
        $self ApplyItems [xsearch $stanza pubsub -ns http://jabber.org/protocol/pubsub items item]
        set Known 1
        set Answered 1
        $self seed
    }

    # A message of ours a catch-up page brought in $chatJid, a chat with
    # no read point, stamped $ts, or the newest line of a room from before
    # we came into it (roomwalks.tcl HistoryRead): the seed for it once the
    # node's answer is in (seed), the later of the two.
    method noteOwn {chatJid ts} {
        dict set SeedOwn $chatJid [expr {max($ts, [dict getdef $SeedOwn $chatJid 0])}]
    }

    # Whether $chatJid has no read point but what a row of ours gave it where
    # there was none ($before 0; message.tcl ReadByOwn): a room's history from
    # before we came may still reach past that row.
    method noPoint {chatJid} {
        expr {[dict get [$messagestore ownRead $chatJid] read_ts] in [list 0 [dict getdef $ByRow $chatJid 0]]}
    }

    method readByRow {chatJid before ts} {
        if {$before in [list 0 [dict getdef $ByRow $chatJid 0]]} { dict set ByRow $chatJid $ts }
    }

    # A new row of ours moves the read point as it is stored (message.tcl
    # ReadByOwn). A chat with no read point whose rows of ours were here
    # before that, and a room's lines from before we came, would show their
    # whole history unread. Once the node's answer is in, each such chat
    # noteOwn named is read up to that message. A chat with
    # an item, resolved or still waiting for its row, or with a read point
    # since, is left to them.
    method seed {} {
        if {!$Answered} return
        dict for {chatJid ts} $SeedOwn {
            if {[dict exists $Published $chatJid] || [dict exists $Pending $chatJid]} continue
            regsub {\?join$} $chatJid {} item
            if {![catch {jid norm $item} item] && [dict exists $Seen $item]} continue
            if {![$self noPoint $chatJid]} continue
            $message AdvanceOwnRead $chatJid $ts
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
    method known {} {
        if {!$Known} { return [list 0 {}] }
        set points $Seen
        dict for {chatJid sid} $Published {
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
    # names it (Ts), and a secret chat takes no read point from PEP.
    method ApplyItems {items} {
        set myBare [jid norm [jid bare [$client cget -jid]]]
        foreach it $items {
            set itemId [xsearch $it -get @id]
            set sidNode [lindex [xsearch $it displayed -ns $NODE \
                stanza-id -ns urn:xmpp:sid:0] 0]
            if {$sidNode eq ""} continue
            set sid [xsearch $sidNode -get @id]
            set by [xsearch $sidNode -get @by]
            if {$itemId eq "" || $sid eq ""} continue
            if {[catch {jid norm $itemId} itemId]} continue
            dict set Seen $itemId $sid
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
                if {$full && [$message PrivateChat $chatJid] ne ""} continue
            } else {
                continue
            }
            # What the node holds for the chat now, resolved or not: a later
            # publish of ours compares with it (publishAt), so a point
            # another client set is not left standing for the same point we
            # published before.
            dict set Published $chatJid $sid
            set ts [$self Ts $chatJid $sid]
            if {$ts ne ""} {
                # A pending item of another id stays: it may be the newer
                # one, landing later, and AdvanceOwnRead moves forward only.
                if {[dict getdef $Pending $chatJid ""] eq $sid} { dict unset Pending $chatJid }
                $self Miss $chatJid $sid ""
                $message AdvanceOwnRead $chatJid $ts
            } else {
                dict set Pending $chatJid $sid
                # A 1:1 chat's id by our account's archive: asked of the
                # archive once the walk has had its say (Lookup).
                if {!$full && $by eq $myBare && $Walked} { $self Lookup $chatJid $sid }
            }
        }
    }

    # The session did not hear all that came (accountwalk.tcl catchUp): what
    # the archive had nothing for is asked again.
    method doubt {} {
        dict for {chatJid said} $Missed {
            lassign $said sid how since
            if {$how ne "gone" || $since eq "0"} continue
            dict set Missed $chatJid [list $sid gone 0]
            tacky::kept::put $client mds_missed $chatJid [list $sid gone 0]
        }
    }

    # This stream's account walk settled (message.tcl CatchupSettled): the
    # 1:1 items still naming a stanza-id no row here holds are asked of the
    # archive (Lookup); from now on so is each such item as it comes.
    method walked {} {
        set Walked 1
        # Those the archive had nothing for go last, after all the others.
        set last {}
        dict for {chatJid sid} $Pending {
            if {[IsMucChatJid $chatJid]} continue
            lassign [dict getdef $Missed $chatJid ""] was how since
            if {$was eq $sid && $how eq "gone"} {
                # Nor again on the session it was said on, after a lock: what
                # comes to the archive on it comes to us as well.
                if {[$client readyAdopted] && $since eq [$client sessionSince]} continue
                lappend last $chatJid $sid
                continue
            }
            $self Lookup $chatJid $sid
        }
        foreach {chatJid sid} $last { $self Lookup $chatJid $sid }
    }

    # What the archive said of $chatJid's item $sid (Missed); $how "" forgets.
    method Miss {chatJid sid how} {
        if {$how eq ""} {
            if {![dict exists $Missed $chatJid]} return
            dict unset Missed $chatJid
            tacky::kept::drop $client mds_missed $chatJid
            return
        }
        set said [list $sid $how]
        if {$how eq "gone"} { lappend said [$client sessionSince] }
        if {[dict getdef $Missed $chatJid ""] eq $said} return
        dict set Missed $chatJid $said
        tacky::kept::put $client mds_missed $chatJid $said
    }

    # An item of a 1:1 chat naming stanza-id $sid, which no row here holds
    # though the walk is done: Openfire stamps no stanza-id on a live 1:1
    # message, only its archive gives one, so a sibling that read the
    # message from the archive names an id the row this device stored live
    # never had (#104). The archive is asked for that one message: by the
    # XEP-0313 `ids` field where it lists urn:xmpp:mam:2#extended, else as
    # the message after the one before it (RSM, a page of one each); the
    # row it is (Match) takes the id, and the item resolves. Once per chat
    # and id a stream, LOOKUP_MAX a stream, and never again for a message
    # the archive has and that is no row here (Missed).
    method Lookup {chatJid sid} {
        if {[dict getdef $Looked $chatJid ""] eq $sid
                || [dict getdef $Missed $chatJid ""] eq [list $sid here]} return
        if {[dict size $Looked] >= $LOOKUP_MAX} {
            jlog inform "XEP-0490: $chatJid's read point names '$sid', held by no message here; not asked ($LOOKUP_MAX lookups this stream)"
            return
        }
        dict set Looked $chatJid $sid
        jlog inform "XEP-0490: $chatJid's read point names '$sid', held by no message here; asking the archive"
        $client mam query -ids [list $sid] -max 1 -command [mymethod OnLookup $chatJid $sid ids]
    }

    method OnLookup {chatJid sid how res} {
        if {[dict getdef $Pending $chatJid ""] ne $sid} return
        if {[dict getdef $res error 0]} {
            if {$how eq "ids"} {
                $client mam query -before $sid -max 1 -command [mymethod OnLookupBefore $chatJid $sid]
                return
            }
            jlog inform "XEP-0490: the archive did not answer for '$sid': [dict getdef $res error_condition {}]"
            return
        }
        foreach r [dict get $res messages] {
            if {[xsearch $r -get @id] eq $sid} {
                $self Match $chatJid $sid $r
                if {[dict getdef $Pending $chatJid ""] eq $sid} { $self Miss $chatJid $sid here }
                return
            }
        }
        $self Miss $chatJid $sid gone
        jlog inform "XEP-0490: the archive holds no message '$sid' ($chatJid's read point)"
    }

    # The message before $sid in the archive: the one after it is $sid's.
    # Nothing before it: $sid is the archive's first.
    method OnLookupBefore {chatJid sid res} {
        if {[dict getdef $Pending $chatJid ""] ne $sid} return
        if {[dict getdef $res error 0]} {
            jlog inform "XEP-0490: the archive did not answer for '$sid': [dict getdef $res error_condition {}]"
            return
        }
        set msgs [dict get $res messages]
        if {[llength $msgs]} {
            set prev [xsearch [lindex $msgs end] -get @id]
            $client mam query -after $prev -max 1 -command [mymethod OnLookup $chatJid $sid rsm]
        } else {
            $client mam query -max 1 -command [mymethod OnLookup $chatJid $sid rsm]
        }
    }

    # The archive's copy ($result, a <result/> of our own archive, id $sid)
    # of the message $chatJid's item names: the contact's, in that chat. The
    # row this device stored of it takes the id -- found by its sender's
    # origin-id (or id) and words (messagestore adoptArchiveId), or, where it
    # has none, by its words alone near the archive's stamp (adoptArchiveIdNear) -- and the
    # item resolves (resolve).
    method Match {chatJid sid result} {
        set msg [lindex [xsearch $result forwarded -ns urn:xmpp:forward:0 message] 0]
        if {$msg eq ""} return
        set from [xsearch $msg -get @from]
        if {[catch {jid norm [jid bare $from]} fromBare] || [catch {jid norm $chatJid} chat]
                || $fromBare ne $chat} {
            jlog inform "XEP-0490: '$sid' in the archive is no message of $chatJid's contact; $chatJid's read point stays"
            return
        }
        set author [jid bare $from]
        set originId [xsearch $msg origin-id -ns urn:xmpp:sid:0 -get @id]
        if {$originId eq ""} { set originId [xsearch $msg -get @id] }
        set body [xsearch $msg body -get body]
        set moved ""
        set stamp [xsearch $result forwarded -ns urn:xmpp:forward:0 delay -ns urn:xmpp:delay -get @stamp]
        if {$stamp ne "" && ![catch {ParseTimestamp $stamp} us] && [::tacky::xmpp::isint $us]} {
            catch {set us [$message FromServerClock $us]}
        } else {
            set us ""
        }
        if {$originId ne ""} {
            set moved [$messagestore adoptArchiveId $chatJid $sid $originId $author $body $us]
        }
        if {$originId eq "" && $body ne "" && $us ne ""} {
            set moved [$messagestore adoptArchiveIdNear $chatJid $sid $author $body $us]
        }
        if {$moved eq ""} {
            jlog inform "XEP-0490: no message here is '$sid' of the archive; $chatJid's read point stays"
            return
        }
        jlog inform "XEP-0490: $chatJid's message at [lindex $moved 0] is the archive's '$sid'"
        $self resolve $chatJid
    }

    # The row an XEP-0490 stanza-id names in $chatJid, by its server_id
    # alone: an origin-id is its sender's to choose (in a room, any
    # occupant's), so it could name another message than the one a
    # sibling read.
    method Ts {chatJid sid} {
        $messagestore readPointTs $chatJid $sid
    }

    # The kept items once more, after rows have landed -- every chat's after
    # a catch-up page, one chat's ($only) after a live message stored there:
    # each that resolves now moves the read point and is forgotten; one
    # that still does not waits for the next. A statement per 50 of them
    # (messagestore readPointTsMany, Ts's lookup), not a query per kept item
    # after every page. $noId 0: what landed in the chat has its archive id,
    # so an item it leaves unresolved does not name it; a row stored without
    # one may be the message, and the archive is asked again.
    method resolve {{only ""} {noId 1}} {
        if {$only ne ""} {
            if {![dict exists $Pending $only]} return
            set pending [dict create $only [dict get $Pending $only]]
        } else {
            set pending $Pending
        }
        foreach {chatJid sid} $pending ts [$messagestore readPointTsMany $pending] {
            if {$ts eq ""} {
                if {$only ne "" && $noId} { $self Miss $chatJid $sid "" }
                continue
            }
            dict unset Pending $chatJid
            $self Miss $chatJid $sid ""
            $message AdvanceOwnRead $chatJid $ts
        }
    }

    # --- publishing ours -------------------------------------------------

    # XEP-0490's read point for a chat read up to $ts: the stanza-id of the
    # newest message at or before it that is not ours (XEP-0490 1.1.0:
    # outgoing messages SHOULD NOT mark the chat as displayed), keyed by
    # the id the server gave it -- a message with none (not archived) has
    # nothing a sibling could resolve. Reading up to our own reply reads
    # the peer's message above it; nothing is published when no message
    # of the other side has an id.
    #
    # Never behind the read point we hold (XEP-0490's client rules: the
    # displayed state only moves forward): a mark_displayed naming an older
    # message still sends its marker, but the item stays where our devices
    # have read to, or a device fetching the node at sign-in would take the
    # older point. And an item already published (or on its way) for the
    # same stanza-id is not published again.
    #
    # Nor one that would not move the node forward (XEP-0490 §5: the
    # displayed state only moves forward), since the server takes any
    # publish as a read made now and withdraws the account's notices of
    # the chat elsewhere (mod_apush's read push): not while the node is
    # not known (the stream down, or this stream's fetch of it still out:
    # deferred, Flush), and not at or behind the message the node's item
    # names. An item naming a message not here (Pending) may be older or
    # newer: it is published over (the audit of 2026-10-27 N11).
    #
    # Every way out without a publish is logged (#115).
    method publishAt {chatJid ts} {
        if {($Down && ![$self StreamUp]) || $Asking != 0} {
            if {$ts > [dict getdef $Deferred $chatJid 0]} { dict set Deferred $chatJid $ts }
            jlog inform "XEP-0490: $chatJid's read point waits for\
                [expr {$Down ? {the next stream} : {the node's answer}}]"
            return
        }
        set readTs [dict get [$messagestore ownRead $chatJid] read_ts]
        if {[string is entier -strict $readTs] && $readTs > $ts} { set ts $readTs }
        set own ""
        if {![IsMucChatJid $chatJid]} { set own [jid bare [$client cget -jid]] }
        set serverId [$messagestore newestInboundServerId $chatJid $ts $own]
        if {$serverId eq ""} {
            jlog inform "XEP-0490: $chatJid's read point not published: no message of the other side up to it has a stanza-id"
            $self ByMarker $chatJid
            return
        }
        if {[dict exists $Published $chatJid]} {
            set held [dict get $Published $chatJid]
            # Read past the newest line with an id, to one that has none.
            set idTs [$self Ts $chatJid $serverId]
            if {$idTs ne "" && [llength [$messagestore inboundRowsBetween $chatJid $idTs $ts $own 1]]} {
                $self ByMarker $chatJid
            }
            if {$held eq $serverId} {
                jlog inform "XEP-0490: $chatJid's read point not published: the node holds it already"
                return
            }
            set heldTs [$self Ts $chatJid $held]
            if {$heldTs ne "" && $idTs ne "" && $heldTs >= $idTs} {
                jlog inform "XEP-0490: $chatJid's read point not published: the node's is as new or newer"
                return
            }
        }
        $self Publish $chatJid $serverId
    }

    # XEP-0490 §4.2: one item per chat, id the chat's JID, holding the
    # stanza-id of the newest message displayed there. Persistent, one item
    # per chat, private, and never pushed as last-published (a sibling that
    # comes online would otherwise be told every chat's read point at once
    # through presence rather than through the fetch ready makes). A
    # room's item is the room's bare JID and its stanza-id the room's own
    # (by the room); a 1:1 chat's is by our account's archive.
    #
    # Those options ride as XEP-0060 publish-options, which only a service
    # advertising pubsub#publish-options enforces: one known not to (our
    # account's disco, the message module's OwnFeatures) gets nothing,
    # since its default node would show every contact what we read. The
    # publish is pubsub publishPrivate's (XEP-0223): a node already
    # configured otherwise (precondition-not-met) is configured to the
    # options and the item published again, never without options before
    # the server took them; a refusal is only logged, as the next
    # displayed message publishes again.
    method Publish {chatJid serverId} {
        $message NeedOwnFeatures
        set features [$message OwnFeatureList]
        if {[llength $features] && "http://jabber.org/protocol/pubsub#publish-options" ni $features} {
            jlog inform "XEP-0490: $chatJid's read point not published: our PEP service has no publish-options"
            return
        }
        set item $chatJid
        if {[IsRoomChatJid $chatJid]} {
            regsub {\?join$} $chatJid {} item
            set by $item
        } else {
            set by [jid bare [$client cget -jid]]
        }
        dict set Published $chatJid $serverId
        dict unset NoId $chatJid
        $client pubsub publishPrivate $NODE [j item -id $item {
            j displayed -ns $NODE {
                j stanza-id -ns urn:xmpp:sid:0 -by $by -id $serverId
            }
        }] $Options [mymethod OnPublished $chatJid $serverId]
    }

    # A refusal forgets the item, so the next read publishes it again.
    method OnPublished {chatJid serverId stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            $self wakeOthers
            return
        }
        if {[dict exists $Published $chatJid]
                && [dict get $Published $chatJid] eq $serverId} {
            dict unset Published $chatJid
        }
        jlog inform "XEP-0490: publishing $chatJid's read point refused: [dict get [stanza_error $stanza] condition]"
    }

    # A read our devices hear of by the marker's carbon alone.
    method ByMarker {chatJid} {
        dict set NoId $chatJid 1
        if {[tacky::clock milliseconds] - [dict getdef $MarkedAt $chatJid 0] < $MARKED_MS} { $self wakeOthers }
    }

    # A displayed marker went out for a 1:1 chat. Where the read had no
    # stanza-id (Openfire gives a 1:1 message none), its carbon is what an
    # inactive device of ours is owed, and Openfire holds that back too.
    method marked {chatJid} {
        dict set MarkedAt $chatJid [tacky::clock milliseconds]
        if {[dict exists $NoId $chatJid]} { $self wakeOthers }
    }

    # The server took something our other devices are to hear of at once: a
    # read point, or a chat marked unread (devices/sync.tcl). They are pinged
    # a moment later.
    method wakeOthers {} {
        if {$HeldTimer eq ""} {
            set HeldTimer [tacky::clock after $HELD_WAIT_MS [mymethod ReleaseHeld]]
        }
    }

    # A device of ours that is inactive (XEP-0352) is not told what we just
    # published until something else reaches it: ejabberd (queue_pep) and
    # Openfire hold a PEP event back, and a room read sends nothing else. The
    # phone in the pocket went on counting, and showing, what was read on the
    # desktop. What no server holds is an iq, and what is held of ours goes
    # out before it: so our other devices online are pinged (XEP-0199), a
    # moment after the server took the item, once for all of that moment.
    # Openfire delays every message without a body too, so none of those
    # would do.
    #
    # Only this library's clients, told by their caps: to another's device
    # that sleeps, a plain mod_push makes a push of any stanza, and what its
    # app shows for one is not known. And one ping a device at a time: a
    # sleeping one's wait in its session's queue.
    #
    # ejabberd keeps one event a node: of two chats read before the ping,
    # an inactive device is told the later, so it reads the node (pinged).
    method ReleaseHeld {} {
        set HeldTimer ""
        if {$Down && ![$self StreamUp]} return
        set mine [jid resource [$client cget -jid]]
        if {[catch {$client presence resources -jid [jid bare [$client cget -jid]]} online]} return
        set now [tacky::clock milliseconds]
        dict for {res entry} $online {
            if {$res eq "" || $res eq $mine || ![OurKind $entry]} continue
            if {[dict exists $Pinged $res]
                    && $now - [lindex [dict get $Pinged $res] 0] < $PING_AGAIN_MS} {
                dict set Pinged $res [list [lindex [dict get $Pinged $res] 0] 1]
                continue
            }
            $self Ping $res
        }
    }

    method Ping {res} {
        set at [tacky::clock milliseconds]
        dict set Pinged $res [list $at 0]
        $client iq request -type get -to [jid bare [$client cget -jid]]/$res -timeout 0 \
            -payload [j ping -ns urn:xmpp:ping] -command [mymethod OnPong $res $at]
    }

    # A presence of our other device, gone or come: the ping it left
    # unanswered went with its old stream, and the next read pings it again.
    # (A phone keeps its resource when its link is lost.)
    # What was published after that ping is owed one still.
    method deviceCame {args} {
        set res [dict getdef $args -resource ""]
        if {![dict exists $Pinged $res]} return
        set again [lindex [dict get $Pinged $res] 1]
        dict unset Pinged $res
        if {$again} { $self wakeOthers }
    }

    # Answered, or refused, as by the server for a device that left.
    method OnPong {res at stanza} {
        lassign [dict getdef $Pinged $res {0 0}] since again
        if {$since != $at} return
        dict unset Pinged $res
        if {$again && [xsearch $stanza -get @type] eq "result"} { $self wakeOthers }
    }

    # Whether a resource's caps name anything of this library's own.
    proc OurKind {entry} {
        set features [dict getdef [dict getdef $entry client {}] features {}]
        expr {[lsearch -glob $features https://ns.another.im/*] >= 0}
    }
}
