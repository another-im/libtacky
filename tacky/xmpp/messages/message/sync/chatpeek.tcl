if 0 {
    XEP-0313, Message Archive Management: the chats' peeks, a contact's
    newest page from the account's archive. tacky_message_chatpeek, the
    message module's part `chatpeek`.

    The first walk reads the account's archive newest first and stops at its
    page cap, and every item counts: a busy chat with its markers, receipts
    and reactions can take the whole of it within hours, and a contact whose
    newest message lies below gets no row at all. So each chat we know of by
    other means and hold no row for (a roster contact, a chat our other
    devices' read points name, XEP-0490) is asked for its own newest page
    (`with` the contact), once per store: a new account once its first walk
    has ended, an older store after its first catch-up.

    The face:
      startSoon        a pass, once the event loop is idle after a catch-up
      known CHATS      another device of ours told which chats it holds
      status           {state idle|waiting|running|done chats N queries N stored N}
      running, filing  whether a pass is in flight, a peeked page is filed
      peeked CHAT      whether this stream's peeks stored rows for it
      done             nothing is left to ask: the first walk brought it all
      rosterIn, sourcesIn   the roster, the read points answered
      fresh, down      the stream is a new one, is gone

    Asked of the module: IsLive, stanzaids afterRooms; whom to ask: the read points'
    chats and pending, strangers knowsRoom, writers private; and to file a page as one
    paged back into: strangers withheld, IngestMamBatch, MarkOlderThanStored,
    StoredSpan, PlaceFarEdgeHole, FlushRuns, EmitTail, the read points.
}

tacky::type tacky_message_chatpeek {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes
    option -accountwalk -readonly yes

    variable client
    variable message
    variable store
    variable accountwalk

    # What a chat is asked for, and once more, the page before it, when that
    # brought nothing to show (markers and receipts alone).
    typevariable ChatPeekRows 10
    typevariable ChatPeekWideRows 50
    # The queries out at a time, so a send of the user's never waits behind
    # more than that.
    typevariable ChatPeekAtOnce 4
    # When the pass in flight began to ask, ms (ChatPeekBudgetMs).
    variable ChatPeekBegan 0
    # The pass in flight's number (0: none), its timer while it waits, the
    # chats still to ask, the queries out, its `start` bound, whether a query
    # of it failed (the pass is then run again at a later connect), and what
    # it asked and brought ({chats N queries N stored N}, kept after it ends).
    variable ChatPeekPass 0
    variable ChatPeekSeq 0
    variable ChatPeekTimer ""
    # The start of a pass waiting for the event loop to be idle after a
    # catch-up settled (syncs.tcl settled), cancelled when the client goes.
    variable ChatPeekIdle ""
    variable ChatPeekQueue {}
    variable ChatPeekOut 0
    variable ChatPeekStart ""
    variable ChatPeekMissed 0
    # Whether the pass in flight is the store's own (the roster's and the
    # read points' chats: it alone marks the store done), not one for the
    # chats another device of ours told (`known`).
    variable ChatPeekOwn 0
    variable ChatPeekStats {chats 0 queries 0 stored 0}
    # 1 while a peeked page is filed (FileChatPeek): its OMEMO messages are
    # read as a first walk's, with no repair asked for what will not open.
    variable ChatPeeking 0
    # The chats this stream's peeks stored rows for (chat -> 1): each one's
    # newest page, so nothing of the chat lies above its rows for a walk
    # that stops short to bracket (BracketBelowFloor).
    variable ChatPeeked {}
    # Whether this stream's roster fetch has answered (`rosterIn`).
    variable RosterIn 0

    constructor {args} {
        $self configurelist $args
        foreach part {client message store accountwalk} { set $part $options(-$part) }
    }

    destructor {
        catch {tacky::clock after cancel $ChatPeekIdle}
        if {$ChatPeekTimer ne ""} { catch {tacky::clock after cancel $ChatPeekTimer} }
    }

    # ---- the stream, and what the others ask -------------------------------

    method fresh {} {
        set RosterIn 0
        set ChatPeeked {}
    }

    # No pass in flight any more (it ended, or the link dropped): a later
    # connect starts one afresh unless this one was through.
    method down {} {
        if {$ChatPeekTimer ne ""} { tacky::clock after cancel $ChatPeekTimer }
        set ChatPeekTimer ""
        set ChatPeekPass 0
        set ChatPeekOwn 0
        set ChatPeekQueue {}
        set ChatPeekOut 0
    }

    # Whether the peeks have been through for this store (module_state
    # message/chat_peek), and that they have.
    method IsDone {} { expr {[tacky::kept::get $client message chat_peek] eq "done"} }

    method done {} { tacky::kept::put $client message chat_peek done }

    # {state idle|waiting|running|done chats N queries N stored N}: where
    # the chats' peeks are and what the last pass asked and brought.
    method status {} {
        set state [if {$ChatPeekPass} {
            expr {$ChatPeekTimer ne "" ? "waiting" : "running"}
        } elseif {[$self IsDone]} {string cat done} else {string cat idle}]
        dict merge [dict create state $state] $ChatPeekStats
    }

    method running {} { return $ChatPeekPass }

    method filing {} { return $ChatPeeking }

    method peeked {chat} { dict exists $ChatPeeked $chat }

    # ---- a pass ------------------------------------------------------------

    # A pass once the event loop is idle after a catch-up (accountwalk.tcl
    # afterRun).
    method startSoon {} {
        catch {tacky::clock after cancel $ChatPeekIdle}
        set ChatPeekIdle [tacky::clock after idle [mymethod StartChatPeeks]]
    }

    # Start a pass of the chats' peeks, unless one has been through for
    # this store, one is in flight, there is no live stream or no archive.
    # It begins once the roster and the read points are in, or ChatPeekWaitMs
    # later with what the store holds of them.
    method StartChatPeeks {} {
        # A pass for the chats another device told is in flight: it
        # becomes the store's own, the roster's and the read points' chats
        # asked behind those.
        if {$ChatPeekPass && !$ChatPeekOwn && [$message IsLive] && ![$self IsDone]} {
            set ChatPeekOwn 1
            foreach chat [$self ChatPeekChats] {
                if {$chat ni $ChatPeekQueue} {
                    lappend ChatPeekQueue $chat
                    dict incr ChatPeekStats chats
                }
            }
            $self PumpChatPeeks
            return
        }
        if {$ChatPeekPass || ![$message IsLive] || $::tacky_message::ChatPeekChatsMax <= 0 || [$accountwalk archive] eq "0"
                || [$self IsDone]} {
            return
        }
        set ChatPeekPass [incr ChatPeekSeq]
        set ChatPeekOwn 1
        set ChatPeekMissed 0
        set ChatPeekStats {chats 0 queries 0 stored 0}
        if {($RosterIn && ![$message mds pending]) || $::tacky_message::ChatPeekWaitMs <= 0} {
            $self BeginChatPeeks $ChatPeekPass
            return
        }
        set ChatPeekTimer [tacky::clock after $::tacky_message::ChatPeekWaitMs \
            [mymethod BeginChatPeeks $ChatPeekPass]]
    }

    # This stream's roster fetch has answered (the full roster, or that the
    # stored one is current), or failed for good: a pass waiting for it
    # goes on.
    method rosterIn {args} {
        if {[dict getdef $args -action clear] ne "clear"} return
        set RosterIn 1
        $self sourcesIn
    }

    method sourcesIn {args} {
        if {!$ChatPeekPass || $ChatPeekTimer eq "" || !$RosterIn || [$message mds pending]} return
        $self BeginChatPeeks $ChatPeekPass
    }

    method BeginChatPeeks {pass} {
        if {$pass != $ChatPeekPass} return
        if {$ChatPeekTimer ne ""} {
            tacky::clock after cancel $ChatPeekTimer
            set ChatPeekTimer ""
        }
        # What another device told while the pass waited goes first.
        foreach chat [$self ChatPeekChats] {
            if {$chat ni $ChatPeekQueue} { lappend ChatPeekQueue $chat }
        }
        dict set ChatPeekStats chats [llength $ChatPeekQueue]
        set ChatPeekStart [FormatTimestampISO \
            [expr {[tacky::clock microseconds] - [$accountwalk windowUs]}]]
        set ChatPeekBegan [tacky::clock milliseconds]
        jlog debug "chat peeks: [llength $ChatPeekQueue] chats with no row to ask from $ChatPeekStart"
        $self PumpChatPeeks
    }

    # The pass is over: through every chat with no query failed, it is
    # done for this store.
    method EndChatPeeks {} {
        if {!$ChatPeekMissed && $ChatPeekOwn} { $self done }
        # What a peeked page left closed (OMEMO from before this device
        # had a key) is asked of our other devices now (history/0): no
        # catch-up's end says so for a pass outside one.
        if {[dict get $ChatPeekStats stored] > 0 || [dict get $ChatPeekStats queries] > 0} {
            catch {$client history Kick}
        }
        jlog debug "chat peeks: over ($ChatPeekStats[expr {$ChatPeekMissed ? ", to be run again" : ""}])"
        $self down
    }

    # ---- which chats -------------------------------------------------------

    # The chats a pass asks: those our other devices' read points name (a
    # chat that was read is one that was used), then the roster's contacts;
    # one-to-one chats of a bare JID with a node alone (a room has its own
    # archive and its own catch-up, a secret chat none, a server or a
    # gateway itself no history worth a row), not blocked (XEP-0191),
    # holding no row, and not cleared by the user (messagestore cleared:
    # its rows would come back).
    method ChatPeekChats {} {
        set names [$message mds chats]
        if {![catch {$client roster get} items]} {
            foreach item $items { lappend names [dict get $item jid] }
        }
        $self ChatPeekable $names
    }

    # Those of $names a pass asks, each once, ChatPeekChatsMax at most.
    method ChatPeekable {names} {
        set myBare [jid norm [jid bare [$client cget -jid]]]
        set chats [dict create]
        foreach name $names {
            if {[dict size $chats] >= $::tacky_message::ChatPeekChatsMax} break
            if {[string match {*\?join} $name] || [catch {jid norm $name} chat]} continue
            if {[jid resource $chat] ne "" || [string first @ $chat] < 0 || $chat eq $myBare} continue
            if {[dict exists $chats $chat] || [$message strangers knowsRoom $chat]} continue
            if {[$message writers private $chat] ne ""} continue
            if {![catch {$client blocking covers $chat} blocked] && $blocked} continue
            if {[$store hasChat $chat] || [$store cleared $chat]} continue
            dict set chats $chat 1
        }
        dict keys $chats
    }

    # The chats another device of ours holds messages of, as it told them at
    # the start of a pull of its history (devicehistory.tcl OnChats,
    # history/0's <chats all='true'/>): $known is {chat stamp ...}, the stamp
    # its newest message's there. Those inside the window that this device has
    # no row of are asked for their newest page like the roster's: a sender no
    # roster item and no read point names -- whom the walk finds only within
    # its 1,000 items -- is listed too. They join the pass in flight, or are a
    # pass of their own, which says nothing of the store's.
    method known {known} {
        if {$::tacky_message::ChatPeekChatsMax <= 0 || ![$message IsLive] || [$accountwalk archive] eq "0"} return
        set floor [expr {[tacky::clock microseconds] - [$accountwalk windowUs]}]
        set names {}
        foreach {chat us} $known {
            if {[string is entier -strict $us] && $us >= $floor} { lappend names $chat }
        }
        set chats [$self ChatPeekable $names]
        if {![llength $chats]} return
        if {!$ChatPeekPass} {
            set ChatPeekPass [incr ChatPeekSeq]
            set ChatPeekOwn 0
            set ChatPeekMissed 0
            set ChatPeekStats {chats 0 queries 0 stored 0}
            set ChatPeekStart [FormatTimestampISO $floor]
            set ChatPeekBegan [tacky::clock milliseconds]
            set ChatPeekQueue {}
        }
        foreach chat $chats {
            if {$chat ni $ChatPeekQueue} {
                lappend ChatPeekQueue $chat
                dict incr ChatPeekStats chats
            }
        }
        # A pass still waiting for the roster asks these with the rest.
        if {$ChatPeekTimer eq ""} { $self PumpChatPeeks }
    }

    # ---- one chat ----------------------------------------------------------

    method PumpChatPeeks {} {
        if {[llength $ChatPeekQueue] && $::tacky_message::ChatPeekBudgetMs > 0
                && [tacky::clock milliseconds] - $ChatPeekBegan > $::tacky_message::ChatPeekBudgetMs} {
            jlog inform "chat peeks: [llength $ChatPeekQueue] chats not asked, the pass took over $::tacky_message::ChatPeekBudgetMs ms"
            set ChatPeekQueue {}
        }
        while {$ChatPeekOut < $ChatPeekAtOnce && [llength $ChatPeekQueue]} {
            set ChatPeekQueue [lassign $ChatPeekQueue chat]
            # The walk, a live message or the user got there first.
            if {[$store hasChat $chat]} continue
            incr ChatPeekOut
            $self PeekChat $ChatPeekPass $chat 1 ""
        }
        if {$ChatPeekPass && !$ChatPeekOut && ![llength $ChatPeekQueue]} { $self EndChatPeeks }
    }

    method PeekChat {pass chat page before} {
        dict incr ChatPeekStats queries
        $client mam queryChat $chat \
            -max [expr {$page == 1 ? $ChatPeekRows : $ChatPeekWideRows}] \
            -before $before -start $ChatPeekStart \
            -command [list $message stanzaids afterRooms [mymethod OnChatPeek $pass $chat $page]]
    }

    method OnChatPeek {pass chat page mamResult} {
        if {$pass != $ChatPeekPass} return
        set before ""
        if {[dict exists $mamResult error]} {
            # No answer in time, or no archive after all: nothing more is
            # asked, and the pass of a later connect asks again. Any other
            # refusal is this chat's answer for good (a JID the server
            # will not take), or every connect would ask the roster anew.
            if {[dict getdef $mamResult error_condition ""] eq "remote-server-timeout"
                    || [$message archivepage noArchive $mamResult]} {
                set ChatPeekMissed 1
                set ChatPeekQueue {}
            } else {
                jlog debug "chat peeks: $chat refused: [dict getdef $mamResult error_condition ""]"
            }
        } elseif {[catch {$self FileChatPeek $chat $page $mamResult} before]} {
            jlog warn "chat peeks: $chat: $before"
            set ChatPeekMissed 1
            set before ""
        }
        if {$before ne ""} {
            $self PeekChat $pass $chat [expr {$page + 1}] $before
            return
        }
        incr ChatPeekOut -1
        $self PumpChatPeeks
    }

    # File a chat's peeked page as a page the chat's first open brings
    # (pages.tcl OnPage): stored without a <New>, the chat's <Tail> told, the read
    # point taken from our other devices' item for the chat when its row is
    # on the page, else from the newest message of ours there, and an
    # `older` hole under the rows, whatever the server says of `complete`:
    # the query had a start bound, and what lies before it is the chat's
    # to page back into. Returns the cursor of the page to ask before this
    # one when this one left the chat with nothing to show and more is
    # there, else "".
    method FileChatPeek {chat page mamResult} {
        if {[$message strangers withheld $chat $mamResult]} { return "" }
        set ChatPeeking 1
        try {
            lassign [$message IngestMamBatch $chat $mamResult] parsed toStore
        } finally {
            set ChatPeeking 0
        }
        if {[llength $toStore]} {
            set toStore [$message MarkOlderThanStored $chat $mamResult $toStore ""]
            set stored [$store store $toStore]
            $message FlushRuns
            dict incr ChatPeekStats stored [llength [dict get $stored inserted]]
            $message ReadByOwn $chat [dict get $stored inserted]
            if {[llength [dict get $stored inserted]]} { $message EmitTail $chat }
        }
        if {![$store hasChat $chat]} {
            set first [dict getdef $mamResult first ""]
            if {![dict get $mamResult complete] && $first ne "" && $page == 1
                    && [llength [dict get $mamResult messages]]} {
                return $first
            }
            return ""
        }
        dict set ChatPeeked $chat 1
        $message PlaceFarEdgeHole $chat [$message StoredSpan $chat $parsed] older
        $message mds resolve $chat 0
        if {[$message mds noPoint $chat]} {
            set own [$store newestOwnTs $chat]
            if {$own ne ""} {
                $message mds noteOwn $chat $own
                $message mds seed
            }
        }
        return ""
    }
}

namespace eval ::tacky_message_chatpeek { namespace path [list ::tacky_message {*}[namespace path]] }
