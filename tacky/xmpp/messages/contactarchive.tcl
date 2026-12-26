if 0 {
    tacky_gwhistory - a 1:1 chat's history from the contact's own archive.

    A contact whose JID answers XEP-0313 itself -- typically a gateway's
    user (XEP-0100), the gateway keeping the far network's history as the
    archive -- holds what the account's own archive cannot: the chat from
    before the account was linked, and what reached the server while this
    client dropped it (the stranger rule, before the gateway was
    subscribed). The live messages the gateway delivers are in both
    archives under the same message ids, so the two are deduplicated by id
    and sender (messagestore IsDuplicate: origin-id or @id from the same
    sender, our own id for ours) and the user sees one history.

    Which chats: a bare 1:1 JID (no room, no PM, not our own) that the
    stranger rule admits, one of whose online resources has caps naming
    urn:xmpp:mam:2 (caps peerHas: a client does not advertise MAM, a
    gateway's contact does) or that has answered a query before. A refusal
    that says the archive is not ours to read (forbidden,
    feature-not-implemented, not-allowed, registration-required) turns the
    chat off for a day; any other error falls back quietly to what is
    stored, as an own-archive error does.

    Two walks, both through message.tcl's ingestion (IngestMamBatch in
    gateway mode: the archive's result id is not a stanza-id of ours, so it
    never reaches server_id, a cursor or the hole bookkeeping):

    - Backward (`back`), from `message history`: when a page back finds
      nothing stored below its cursor and our own archive has said it has
      nothing older (`ownFloor`, recorded from message/pages.tcl OnPage), the
      page comes from the contact's archive instead -- `<before/>` with
      `end` just under the cursor the first time, then `<before>` the
      oldest of its ids we hold -- up to MaxBackPages pages while they
      bring nothing new, until it says complete.
    - Forward (`fill`), when a chat is opened (a cursorless `history`) and
      again after each account catch-up for the chats opened this run: from
      the newest stored message on (`start` a second under its stamp, RSM
      `<after>` the newest id of the contact's archive we hold), at most
      MaxFillPages pages, once per chat per connection. The first fill of
      a chat (no `filled` in its state) reads backwards instead, from the
      archive's newest (`<before/>`, then `<before>` each page's first id),
      MaxFillPages pages of FillPageMax at most, until it says complete or
      a page reaches the oldest stored row's stamp: an incoming message a
      client dropped between stored rows (the stranger rule, before the
      gateway was subscribed) is recovered there, where a forward fill
      from the newest row would never look. It runs in a
      message <CatchupStarted>/<CatchupDone> bracket for the chat, -count
      the rows it stored, so a host reconciles exactly as it does after a
      catch-up. A chat opened while the account catch-up runs waits for it,
      so the own archive's copies, which carry stanza-ids, land first.

    Neither walk places or sweeps holes: those bound what our own archive
    has proven, and the contact's archive proves nothing about it.

    Per chat, in module_state (module `gwhistory`, key the chat JID, a Tcl
    dict): oldest_id / newest_id, the contact archive's ids at the edges
    of what the walks brought (the first fill sets oldest_id only once it
    reached below what is stored); back_done 1 once it said complete
    backwards; filled 1 once a first fill settled; floor, the stamp below which our own archive has nothing
    for the chat; has 1 once it answered; off_until (unix seconds) after
    a refusal. Forgotten with the chat's history (message clear_history).
}

tacky::type tacky_gwhistory {
    option -client -readonly yes
    option -message -readonly yes

    variable client
    variable message
    # Chats opened this run, oldest first, at most MaxOpened: filled again
    # after each account catch-up.
    variable Opened {}
    # Chats filled (or being filled) since the last connect.
    variable Filled {}

    typevariable NS urn:xmpp:mam:2
    typevariable MODULE gwhistory
    typevariable MaxOpened 8
    # Pages a backward page walks while they bring nothing new to show.
    typevariable MaxBackPages 3
    # Pages one forward fill reads at most, and their size.
    typevariable MaxFillPages 4
    typevariable FillPageMax 50
    # The most a page asks of the contact archive (XEP-0313 leaves the cap to it).
    typevariable MaxPage 100
    typevariable OffSeconds 86400
    # Conditions that say the archive is not ours to read.
    typevariable REFUSALS {forbidden feature-not-implemented not-allowed registration-required}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
    }

    # --- state -------------------------------------------------------------

    method State {chat} {
        set acc [$client account_id]
        if {[catch {[$client store] module_get_text $acc $MODULE $chat} raw] || $raw eq ""} {
            return {}
        }
        if {[catch {dict size $raw}]} { return {} }
        return $raw
    }

    method Put {chat args} {
        set st [dict merge [$self State $chat] $args]
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $MODULE $chat $st]]
    }

    # message clear_history: the chat's state goes with its rows ("" all).
    method forget {chat} {
        set store [$client store]
        set acc [$client account_id]
        if {$chat ne ""} {
            set keys [list $chat]
        } else {
            set keys [dict keys [$store module_prefix $acc $MODULE]]
        }
        set ops [lmap k $keys { ::tacky::core::storage::op_module_delete $acc $MODULE $k }]
        if {[llength $ops]} { $store commit $ops }
        set Filled {}
    }

    # A connection went: the chats are filled again on the next one.
    method reset {} { set Filled {} }

    # --- which chats -------------------------------------------------------

    # Whether $chat's contact keeps an archive of the chat we may read.
    method capable {chat} {
        if {$chat eq "" || [string match {*\?join} $chat] || [string first / $chat] >= 0
                || [string first @ $chat] < 0} {
            return 0
        }
        if {[catch {jid bare [$client cget -jid]} me] || [string equal -nocase $chat $me]} {
            return 0
        }
        # A room's bare JID is no contact (since 1.2.20): its archive is
        # the room's, read by the room's own walk into room?join.
        if {![catch {$message KnownRoom [jid norm $chat]} room] && $room} { return 0 }
        set st [$self State $chat]
        if {[dict getdef $st off_until 0] > [tacky::clock seconds]} { return 0 }
        if {[$message StrangerBlocked $chat [j message -type chat -from $chat]]} { return 0 }
        # Only a user of a transport we are subscribed to (XEP-0100): its
        # archive is the gateway's, which relays the chat anyway. Any other
        # contact advertising MAM would be writing our history -- our own
        # messages at its dates, edits and retractions of ours (the audit
        # of 2026-10-23).
        if {[catch {$client roster transportUser [jid bare $chat]} tu] || !$tu} { return 0 }
        if {[dict getdef $st has 0]} { return 1 }
        if {[catch {$client caps peerHas $chat [list $NS]} has]} { return 0 }
        return $has
    }

    # message/pages.tcl OnPage: our own archive answered complete going back from
    # $before ("" for its newest page): it holds nothing older for $chat.
    # Kept for a chat whose contact keeps an archive; answers whether it
    # does.
    method ownFloor {chat before} {
        if {![$self capable $chat]} { return 0 }
        set floor $before
        if {$floor eq ""} {
            set floor [$message messagestore minTimestamp $chat]
            if {$floor eq ""} { set floor [tacky::clock microseconds] }
        }
        set st [$self State $chat]
        if {[dict getdef $st floor ""] eq "" || $floor > [dict get $st floor]} {
            $self Put $chat floor $floor
        }
        return 1
    }

    # message history: a page back from $before that found nothing stored
    # goes straight to the contact's archive when ours is known to end
    # above it.
    method beyondFloor {chat before} {
        set floor [dict getdef [$self State $chat] floor ""]
        if {$floor eq "" || $before > $floor} { return 0 }
        $self capable $chat
    }

    # --- backward ------------------------------------------------------------

    # One page of `message history` from the contact's archive: what it
    # brings is stored as history, and $callback hears the stored rows
    # before $before, as a page from our own archive would answer. $live is
    # a command answering whether the caller still waits (a tag cancelled).
    method back {chat before limit scope live callback onerror} {
        set st [$self State $chat]
        if {[dict getdef $st back_done 0]} {
            $self Answer $chat $before $limit $scope $live $callback
            return
        }
        set callback [$client mam telling $callback]
        set onerror [$client mam telling $onerror]
        set max [expr {min(max($limit, 1), $MaxPage)}]
        set q [list -to $chat -max $max]
        set oldest [dict getdef $st oldest_id ""]
        if {$oldest ne ""} {
            lappend q -before $oldest
        } else {
            set endTs [expr {$before ne "" ? $before : [$message messagestore minTimestamp $chat]}]
            # A row's stamp is on our clock, the archive's bound on its own
            # (message.tcl ToServerClock, "One clock").
            if {$endTs ne ""} { lappend q -end [FormatTimestampISO [expr {[$message ToServerClock $endTs] - 1}]] }
            lappend q -before ""
        }
        $client mam query {*}$q -command [$client mam answering \
            [mymethod OnBack $chat $before $limit $scope $live $callback $onerror 1] $onerror]
    }

    method OnBack {chat before limit scope live callback onerror page res} {
        if {[dict exists $res error]} {
            # An id the archive no longer knows: the time bound next time.
            if {[dict getdef $res error_condition ""] eq "item-not-found"} {
                $self Put $chat oldest_id ""
            }
            $self Refused $chat $res
            # A page not saved is not the start of the chat.
            if {[dict getdef $res error_condition ""] eq "store-failed" && $onerror ne "" && [{*}$live]
                    && ![llength [dict get [$message pages stored $chat $before "" $limit $scope] messages]]} {
                {*}$onerror [$message ArchiveErrorText store-failed]
                return
            }
            $self Answer $chat $before $limit $scope $live $callback
            return
        }
        set msgs [dict get $res messages]
        set inserted [$self Ingest $chat $res]
        set complete [dict get $res complete]
        set first [dict get $res first]
        set upd [list has 1]
        if {[llength $msgs] && $first ne ""} { lappend upd oldest_id $first }
        if {$complete} { lappend upd back_done 1 }
        $self Put $chat {*}$upd
        if {$inserted} { $message EmitTail $chat }
        if {![{*}$live]} return
        set local [$message pages stored $chat $before "" $limit $scope]
        if {[llength [dict get $local messages]] == 0 && !$complete && [llength $msgs]
                && $first ne "" && $page < $MaxBackPages} {
            $client mam query -to $chat -max [expr {min(max($limit, 1), $MaxPage)}] \
                -before $first \
                -command [$client mam answering [mymethod OnBack $chat $before $limit $scope $live $callback \
                    $onerror [expr {$page + 1}]] $onerror]
            return
        }
        {*}$callback [dict get $local messages]
    }

    method Answer {chat before limit scope live callback} {
        if {![{*}$live]} return
        {*}$callback [dict get [$message pages stored $chat $before "" $limit $scope] messages]
    }

    # --- forward -------------------------------------------------------------

    # message history: $chat was opened.
    method opened {chat} {
        if {![$self capable $chat]} return
        set i [lsearch -exact $Opened $chat]
        if {$i >= 0} { set Opened [lreplace $Opened $i $i] }
        lappend Opened $chat
        if {[llength $Opened] > $MaxOpened} { set Opened [lrange $Opened end-[expr {$MaxOpened - 1}] end] }
        # The account's walk lands our archive's copies first (afterCatchup).
        if {[$message Syncing ""]} return
        $self fill $chat
    }

    # The account catch-up settled: the chats opened this run fill now.
    method afterCatchup {} {
        foreach chat $Opened {
            if {[$self capable $chat]} { $self fill $chat }
        }
    }

    # Fill $chat forward from its newest stored message, once a connection.
    method fill {chat} {
        if {[dict exists $Filled $chat]} return
        set newest [$message messagestore maxTimestamp $chat]
        # Nothing stored: the chat's first page (message history) is the
        # place to read it, backwards.
        if {$newest eq ""} return
        if {![$message CatchupStart $chat]} return
        dict set Filled $chat 1
        set run [$message CatchupRun $chat]
        # The first fill of a chat reads back from the contact archive's
        # newest instead: what a client dropped between stored rows (the
        # stranger rule, before the gateway was subscribed) is there.
        if {![dict getdef [$self State $chat] filled 0]} {
            set oldest [$message messagestore minTimestamp $chat]
            $client mam query -to $chat -max $FillPageMax -before "" \
                -command [mymethod OnFirst $chat $run $oldest 1 0]
            return
        }
        set q [list -to $chat -max $FillPageMax \
            -start [FormatTimestampISO [expr {max(0, [$message ToServerClock $newest] - 1000000)}]]]
        set after [dict getdef [$self State $chat] newest_id ""]
        if {$after ne ""} { lappend q -after $after }
        $client mam query {*}$q -command [mymethod OnFill $chat $run 1 0]
    }

    method OnFill {chat run page count res} {
        if {![$message CatchupCurrent $chat $run]} return
        if {[dict exists $res error]} {
            # An id the archive no longer knows: the time bound alone next time.
            if {[dict getdef $res error_condition ""] eq "item-not-found"} {
                $self Put $chat newest_id ""
            }
            $self Refused $chat $res
            $message CatchupSettled $chat $count
            return
        }
        set msgs [dict get $res messages]
        incr count [$self Ingest $chat $res]
        set last [dict get $res last]
        set upd [list has 1]
        if {[llength $msgs] && $last ne ""} { lappend upd newest_id $last }
        $self Put $chat {*}$upd
        if {![dict get $res complete] && [llength $msgs] && $last ne "" && $page < $MaxFillPages} {
            $client mam query -to $chat -max $FillPageMax -after $last \
                -command [mymethod OnFill $chat $run [expr {$page + 1}] $count]
            return
        }
        if {$count} { $message EmitTail $chat }
        $message CatchupSettled $chat $count
    }

    # A page of the first fill, newest first: on back with <before> the
    # page's first id while it neither says complete nor reaches below
    # $oldest (the oldest stored row's stamp when the fill began), at most
    # MaxFillPages pages. The first page's last id is the archive's newest,
    # where later fills go on forwards; the walk's oldest id becomes
    # oldest_id (when none is held) only once it reached below what is
    # stored, so a backward page goes on from there without a gap, and
    # complete means the archive is read through (back_done).
    method OnFirst {chat run oldest page count res} {
        if {![$message CatchupCurrent $chat $run]} return
        if {[dict exists $res error]} {
            $self Refused $chat $res
            $message CatchupSettled $chat $count
            return
        }
        set msgs [dict get $res messages]
        incr count [$self Ingest $chat $res]
        set first [dict get $res first]
        set last [dict get $res last]
        set complete [dict get $res complete]
        set upd [list has 1]
        if {$page == 1 && [llength $msgs] && $last ne ""} { lappend upd newest_id $last }
        # The page's stamps on our clock, as the stored rows' (message.tcl
        # FromServerClock, "One clock").
        set pageOldest [$message FromServerClock [PageOldest $msgs]]
        set below [expr {$oldest ne "" && $pageOldest ne "" && $pageOldest <= $oldest}]
        if {!$complete && !$below && [llength $msgs] && $first ne ""
                && $page < $MaxFillPages} {
            $self Put $chat {*}$upd
            $client mam query -to $chat -max $FillPageMax -before $first \
                -command [mymethod OnFirst $chat $run $oldest [expr {$page + 1}] $count]
            return
        }
        lappend upd filled 1
        if {($complete || $below) && [llength $msgs] && $first ne ""
                && [dict getdef [$self State $chat] oldest_id ""] eq ""} {
            lappend upd oldest_id $first
        }
        if {$complete} { lappend upd back_done 1 }
        $self Put $chat {*}$upd
        if {$count} { $message EmitTail $chat }
        $message CatchupSettled $chat $count
    }

    # The oldest delay stamp of a page's <result/>s (microseconds), "" when
    # none carries one.
    proc PageOldest {msgs} {
        set min ""
        foreach r $msgs {
            set stamp [xsearch $r forwarded -ns urn:xmpp:forward:0 delay -ns urn:xmpp:delay -get @stamp]
            if {$stamp eq "" || [catch {ParseTimestamp $stamp} ts] || $ts eq ""} continue
            if {$min eq "" || $ts < $min} { set min $ts }
        }
        return $min
    }

    # --- shared --------------------------------------------------------------

    # Store a page of the contact's archive; answers how many rows are new.
    method Ingest {chat res} {
        lassign [$message IngestMamBatch $chat $res 1] parsed toStore
        if {![llength $toStore]} { return 0 }
        set stored [$message messagestore store $toStore]
        llength [dict getdef $stored inserted {}]
    }

    method Refused {chat res} {
        set cond [dict getdef $res error_condition ""]
        if {$cond in $REFUSALS} {
            jlog inform "gateway history: $chat refused its archive ($cond); not asked again for a day"
            $self Put $chat off_until [expr {[tacky::clock seconds] + $OffSeconds}] has 0
        } else {
            jlog debug "gateway history: $chat's archive answered $cond; using what is stored"
        }
    }
}
