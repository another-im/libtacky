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
# sqlite3 command `tacky_store` hands out (`$store db`, LOCALSTORE.md §7). The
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
    # -> 0|1, omemo.tcl's senderUntrusted): Message.untrusted_sender, read
    # when the row is served, so a trust decision made since counts.
    option -sendertrustcmd -default ""
    # CHAT TS -> 1 for a row of ours whose encryption is not decided yet
    # (message.tcl RowUndecided): RowToDict says so beside the stamp.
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
    # The placeholders a later copy of their message is read for
    # (reconcile's and knownArchiveId's `sealed`, sealedOpened): `sealed`,
    # the peek's, and `unknown_sender`, a room's message from a sender the
    # room did not name, which used no key of this device (omemo.tcl
    # RoomDecrypt) and which the room's own copy may name (issue #78).
    typevariable Reopenable {sealed unknown_sender waiting}
    # Message.unreadable of a message refused because its sender's identity
    # key changed. Kept in fail_reason, `unreadable` left empty: that column
    # takes a row out of the unread, the previews and the alerts, and this
    # one is a warning that belongs in all of them. RowToDict says it.
    typevariable KEY_CHANGED key_changed
    # How long after a message its second archive copy may come
    # (rearchivedCandidates): MongooseIM re-routes a dropped session's
    # queue when its resumption ends, 600 s by default.
    typevariable RearchiveWindowUs 900000000
    # How many of a chat's newest call rows callLogged looks through: a ring
    # (the archive's reach for a propose) holds a few calls at most.
    typevariable CALL_SID_REACH 20
    # The faults met (Fault), every store's, oldest first, each a dict
    # {what W error E trace T}, FaultsMax at most (the oldest go): what a
    # harness reads and clears (TakeFaults) -- tacky_env fails the test
    # that met one, the fuzzers report each. Nothing in the library reads it.
    typevariable Faults {}
    typevariable FaultsMax 64
    # The faults logged already, once each per store: a broken row is read
    # again by every page and chat-list update it is on.
    variable FaultsSaid {}
    # own_id -> when a failed row of ours was set going again (retryPending,
    # the user's Retry), microseconds. A copy of it the archive or a carbon
    # hands back stamped before that is of the attempt that failed -- a
    # server keeps the refused one in our archive (ejabberd and Prosody
    # store a room's refused private message) -- and confirms
    # nothing: the row waits for this attempt's own ack or copy. Memory
    # only, ResentMax at most (the oldest go).
    variable Resent {}
    typevariable ResentMax 256
    # The runs a readable row took a message out of (ReleaseCounted), or
    # whose counts changed reason (recountAbsorbed), not told yet: chat -> day -> {before B id I}, the run's stamp and id
    # before the first such change. message.tcl takes them (takeReleased)
    # and tells them with the runs it touched itself (FlushRuns).
    variable Released {}

    constructor args {
        $self configurelist $args
        set store $options(-store)
        if {$store eq "" || $options(-account) eq ""} {
            error "tacky_messagestore needs -store and -account"
        }
        set account [Int $options(-account)]
        set db [$store db]
        KeepTallies $db
    }

    # --- SQL helpers ------------------------------------------------------

    # The columns a row dict carries, in this order; `COLS` in a statement
    # is their list. A row's key in the table is (chat_jid, timestamp), and
    # the stamp may move (BumpTs, ConfirmPending, relocate); its identity is
    # `id`, given at insert and kept by every move, since each is an UPDATE.
    proc Cols {} {
        return {timestamp chat_jid from_jid from_resource body server_id own_id
                origin_id occupant_id edited_ts retracted reply_id reply_to raw_xml
                kind server_status remote_status encryption sender_fp fail_reason
                mentions_me attachments call forward thread thread_parent media mentions
                invite invite_room invite_id invite_state omemo_profiles omemo_left_out
                unreadable unreadable_run notice location sticker sticker_pack
                sticker_pack_uri fail_text silent attach_to attached_ts attach
                poll contact spans link_metadata quick eph_ttl eph_expires
                moderated_by retract_reason reply_fallback id transferred_from
                spoiler spoiler_hint unread_again}
    }
    # A statement's text with its words put in, made once: the texts are
    # the source's own, some hundreds.
    typevariable SqlMade {}
    proc Sql {text} {
        if {![dict exists $SqlMade $text]} {
            dict set SqlMade $text [string map [list COLS [join [Cols] ", "] IN_SCOPE [ScopeSql]] $text]
        }
        dict get $SqlMade $text
    }

    # `IN_SCOPE` in a statement: whether a row of chat_message is in the
    # XEP-0201 scope `$thread` (ThreadScope): every row when it is unset,
    # one thread's rows for an id, and for "" the chat's timeline -- the
    # rows in no thread and those in a thread that has no root here, whose
    # id names no message of the chat (Rooted). Such a thread has no row on
    # the timeline to open it from, so its rows would be drawn nowhere at
    # all: Cheogram puts every reply it sends in a room in a thread of a new
    # id (its quoteMessage), and those replies vanished from the timeline
    # while the chat list, which takes the chat's newest row, showed them.
    # The scope "\x01general" (message.tcl GENERAL; no XML can carry it
    # for a thread id) is the rows in no thread alone, rooted threads' or
    # not: a threaded view's General (since 1.4.0, `-general 1`).
    proc ScopeSql {} {
        return "(\$thread IS NULL OR thread = \$thread\
            OR (\$thread = '' AND NOT [Rooted chat_message])\
            OR (\$thread = (char(1) || 'general') AND thread = ''))"
    }

    # The SQL condition that the thread of the row `alias` is rooted in its
    # chat: its id is the stanza-id, origin-id or own id of a message there
    # (the root `threads` names). One EXISTS per id, each implying its
    # partial index's condition.
    proc Rooted {alias} {
        set terms {}
        foreach col {server_id origin_id own_id} {
            lappend terms "EXISTS (SELECT 1 FROM chat_message r\
                WHERE r.account_id = $alias.account_id AND r.chat_jid = $alias.chat_jid\
                AND r.kind = 'message' AND r.$col != '' AND r.$col = $alias.thread)"
        }
        return "($alias.thread != '' AND ([join $terms { OR }]))"
    }

    # A value history bound as an integer: the number, with an integer rep.
    proc Int {v} { expr {int($v)} }

    # The rows of a `SELECT COLS ...` as dicts in column order. The statement
    # binds the caller's variables, as every helper here does.
    proc Rows {db sql} {
        set vals [uplevel 1 [list $db eval [Sql $sql]]]
        RowDicts $vals
    }

    # Rows of a statement that names its index (Hinted).
    proc HintedRows {db sql} {
        RowDicts [uplevel 1 [list Hinted eval $db [Sql $sql]]]
    }

    # The dicts are made in one `dict create` that names every column,
    # written from Cols (the typeconstructor below): a set at a time cost a
    # third more, on every row of every page.
    typeconstructor {
        set body {set rows {}}
        append body "\nforeach [list [Cols]] \$vals {\n    lappend rows \[dict create"
        foreach c [Cols] { append body " $c \$$c" }
        append body "\]\n}\nreturn \$rows"
        proc ::tacky_messagestore::RowDicts {vals} $body
    }

    # The first column of the first row, or "" when there is none (or it is
    # NULL): what an aggregate over nothing and a missing row both answer.
    proc One {db sql} {
        uplevel 1 [list $db onecolumn [Sql $sql]]
    }

    # $db eval (or onecolumn, $how) of a statement naming its index (INDEXED
    # BY, for a count read off the index alone), in the caller's frame; a
    # store without that index (one an outside tool rebuilt: every open
    # makes them, storage.tcl SWEEP_INDEX) gets the statement without the
    # hint and the planner's choice rather than an error that took the whole
    # chat list with it. Likewise an index of that
    # name the statement cannot use ("no query solution"): one whose
    # partial WHERE another build wrote otherwise.
    proc Hinted {how db sql args} {
        set rc [catch {uplevel 1 [list $db $how $sql {*}$args]} out opts]
        if {$rc != 1 || !([string match "no such index:*" $out]
                          || [string match "no query solution*" $out])} {
            # catch's options say -level 0, which would not leave Hinted.
            dict incr opts -level
            return -options $opts $out
        }
        jlog warn "messagestore: $out; the statement runs without its index"
        regsub -all {\mINDEXED BY \w+} $sql {} sql
        uplevel 1 [list $db $how $sql {*}$args]
    }

    # Whether a statement has a row: it stops at the first.
    proc Exists {db sql} {
        uplevel 1 [list $db exists $sql]
    }

    # --- Holes ------------------------------------------------------
    # Bounds of the gap immediately $direction of $anchor, inclusive of the
    # anchor on its side; holes are found via timestamp > lo AND timestamp < hi.
    # A citizen (kind='message' with a server_id) bounds the far side; with
    # none, the gap runs to the end of time.
    proc GapBounds {db account jid direction anchor} {
        switch -- $direction {
            older {
                set bound [One $db {SELECT MAX(timestamp) FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid
                      AND kind='message' AND server_id != '' AND timestamp < $anchor}]
                if {$bound eq ""} { set bound -9223372036854775807 }
                return [list $bound $anchor]
            }
            newer {
                set bound [One $db {SELECT MIN(timestamp) FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid
                      AND kind='message' AND server_id != '' AND timestamp > $anchor}]
                if {$bound eq ""} { set bound 9223372036854775807 }
                return [list $anchor $bound]
            }
            default { error "direction must be older or newer, got: $direction" }
        }
    }

    # A row is filed under a chat: one under the empty chat JID is in no
    # chat a host can open, never shown, and was a catch-up's to bracket
    # with a hole at every connect (message.tcl PlaceReconnectHoles over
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

    # Walk from $ts in steps of $step until a free microsecond.
    proc BumpTs {db account jid ts step} {
        while {[Exists $db {SELECT 1 FROM chat_message
                WHERE account_id=$account AND chat_jid=$jid AND timestamp=$ts}]} {
            incr ts $step
        }
        return $ts
    }

    # Insert a hole in the gap immediately $direction of $anchorTs.
    # direction is `older` | `newer`. At most one per gap; landing outside the
    # gap (a packed run of stamps) means there is no gap to mark. 1 when the
    # gap is marked now, 0 when there was no room.
    method "hole add" {jid direction anchorTs} {
        # No chat, no gap in it (NeedChat).
        if {$jid eq ""} { return 0 }
        set anchor [Int $anchorTs]
        $db transaction {
            lassign [GapBounds $db $account $jid $direction $anchor] lo hi
            if {[Exists $db {SELECT 1 FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='hole'
                      AND timestamp > $lo AND timestamp < $hi LIMIT 1}]} {
                return 1
            }
            set step [expr {$direction eq "older" ? -1 : 1}]
            set ts [BumpTs $db $account $jid [expr {$anchor + $step}] $step]
            # Landing outside the gap would mark a gap that is not there;
            # nowhere to land means the two citizens came out of one
            # contiguous batch.
            if {$ts <= $lo || $ts >= $hi} { return 0 }
            $db eval {INSERT INTO chat_message(account_id, timestamp, chat_jid, kind)
                VALUES ($account, $ts, $jid, 'hole')}
        }
        return 1
    }

    # Remove any hole(s) in the gap immediately $direction of $anchorTs.
    method "hole remove" {jid direction anchorTs} {
        set anchor [Int $anchorTs]
        $db transaction {
            lassign [GapBounds $db $account $jid $direction $anchor] lo hi
            $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
                AND kind='hole' AND timestamp > $lo AND timestamp < $hi}
        }
        return
    }

    # Delete holes strictly between $loTs and $hiTs (post-MAM sweep).
    method "hole removeBetween" {jid loTs hiTs} {
        set lo [Int $loTs]
        set hi [Int $hiTs]
        $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
            AND kind='hole' AND timestamp > $lo AND timestamp < $hi}
        return
    }

    # `hole removeBetween $jid $loTs <the end of time>` for every 1:1 chat
    # (no `?join`) newestArchived names -- one with a row the archive gave,
    # or an unreadable one it counted -- in one statement over the holes'
    # own index (message.tcl SettleCatchup's sweep of a complete forward
    # run): the account's holes, each chat's archived row asked by the key.
    method "hole removeAboveArchived" {loTs} {
        set lo [Int $loTs]
        Hinted eval $db {DELETE FROM chat_message WHERE rowid IN (
            SELECT h.rowid FROM chat_message h INDEXED BY chat_message_hole
            WHERE h.account_id=$account AND h.kind='hole'
              AND h.timestamp > $lo AND h.timestamp < 9223372036854775807
              AND substr(h.chat_jid, -5) != '?join'
              AND (EXISTS (SELECT 1 FROM chat_message m WHERE m.account_id=$account
                        AND m.chat_jid=h.chat_jid AND m.kind='message' AND m.server_id != '')
                   OR EXISTS (SELECT 1 FROM chat_unreadable_msg u WHERE u.account_id=$account
                        AND u.chat_jid=h.chat_jid AND u.server_id != '')))}
        return
    }

    # Whether $jid holds a citizen strictly between $loTs and $hiTs.
    method citizenBetween {jid loTs hiTs} {
        set lo [Int $loTs]
        set hi [Int $hiTs]
        Exists $db {SELECT 1 FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message'
              AND server_id != '' AND timestamp > $lo AND timestamp < $hi LIMIT 1}
    }

    # The stamp of $jid's newest message under a hole that no archived one
    # stands above (the archive past it is unknown), else "". It may have no
    # archive id (a server that names none on what it delivers).
    # Read on every open of a chat, so from the chat's newest hole down
    # (the hole index) rather than over the chat's rows: none, or an
    # archived row above the newest, means no hole stands above them.
    method "hole above" {jid} {
        set hole [One $db {SELECT MAX(timestamp) FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='hole'}]
        if {$hole eq ""} { return "" }
        if {[Exists $db {SELECT 1 FROM chat_message
                WHERE account_id=$account AND chat_jid=$jid AND timestamp > $hole
                  AND kind='message' AND server_id != '' LIMIT 1}]} { return "" }
        set top [One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND timestamp < $hole
              AND kind='message'
            ORDER BY timestamp DESC LIMIT 1}]
        return $top
    }

    # Tests-only: ordered list of hole timestamps.
    method "hole list" {jid} {
        $db eval {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' ORDER BY timestamp ASC}
    }

    # Blank a server_id the server rejected as not-in-archive.
    method demote {jid serverId} {
        if {$serverId eq ""} return
        $db eval {UPDATE chat_message SET server_id='' WHERE account_id=$account
            AND chat_jid=$jid AND server_id != '' AND server_id=$serverId}
        $db eval {UPDATE chat_unreadable_msg SET server_id='' WHERE account_id=$account
            AND chat_jid=$jid AND server_id != '' AND server_id=$serverId}
        return
    }

    # Where the store ends now, for demoteSince: {rowid id stamp rowid2}: the
    # newest row and its message's id, the time, and the newest row of
    # chat_unreadable_msg. Each is a seek to the table's end.
    method endMark {} {
        set rowid [One $db {SELECT MAX(rowid) FROM chat_message}]
        set counted [One $db {SELECT MAX(rowid) FROM chat_unreadable_msg}]
        if {$rowid eq ""} { set rowid 0 }
        if {$counted eq ""} { set counted 0 }
        list $rowid [One $db {SELECT id FROM chat_message WHERE rowid=$rowid}] \
            [tacky::clock microseconds] $counted
    }

    # Blank the server_id of every row stored since $mark (endMark): of
    # $chatJid, or with "" of every chat that is no room. Only what was stored
    # since is read (rowid > ..). Once the marked row is gone its rowid may be
    # given again: then what is stamped since goes too, chat by chat.
    method demoteSince {mark chatJid} {
        lassign $mark since id at counted
        foreach v {since at counted} { set $v [Int [set $v]] }
        $db eval {UPDATE chat_message SET server_id='' WHERE rowid > $since
            AND +account_id=$account AND +server_id != ''
            AND CASE WHEN $chatJid = '' THEN substr(chat_jid, -5) != '?join' ELSE +chat_jid=$chatJid END}
        $db eval {UPDATE chat_unreadable_msg SET server_id='' WHERE rowid > $counted
            AND +account_id=$account AND +server_id != ''
            AND CASE WHEN $chatJid = '' THEN substr(chat_jid, -5) != '?join' ELSE +chat_jid=$chatJid END}
        if {$since == 0 || $id ne "" && [Exists $db {SELECT 1 FROM chat_message
                WHERE rowid=$since AND id=$id}]} return
        foreach {jid ts} [$self newestArchived $chatJid] {
            if {$ts < $at || $chatJid eq "" && [string match {*\?join} $jid]} continue
            $db eval {UPDATE chat_message SET server_id='' WHERE account_id=$account
                AND chat_jid=$jid AND timestamp >= $at AND +server_id != ''}
            $db eval {UPDATE chat_unreadable_msg SET server_id='' WHERE account_id=$account
                AND chat_jid=$jid AND timestamp >= $at AND +server_id != ''}
        }
        return
    }

    # --- Store ----------------------------------------------------------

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

    # Insert messages. Deduplicates by server_id/own_id (or content fallback).
    # Pending outgoings matched by own_id are confirmed (server_id captured,
    # timestamp moved to the server's). A batch that proves overlap with the
    # cache sweeps holes inside its bracket. Returns {confirmed L inserted L}.
    method store {messages} {
        if {[llength $messages] == 0} { return {} }
        set jid [dict get [lindex $messages 0] chat_jid]
        NeedChat store $jid
        # An OTR secret chat holds OTR's rows and nothing else: a row of any
        # other encryption for its full JID (an
        # archive page, a carbon, an OMEMO message from that device) is
        # not stored in it.
        if {[$self OtrOnly $jid]} {
            set messages [lmap m $messages {
                if {[dict getdef $m encryption ""] ne "otr"} continue
                set m
            }]
            if {![llength $messages]} { return {} }
        }
        set confirmed {}
        set inserted {}
        $db transaction {
            set batchMin ""
            set batchMax ""
            foreach m $messages {
                set t [Int [dict get $m timestamp]]
                if {$batchMin eq "" || $t < $batchMin} { set batchMin $t }
                if {$batchMax eq "" || $t > $batchMax} { set batchMax $t }
            }
            set hadRealOverlap 0
            set hadDeleted 0
            set prevTs -1
            set expiring 0
            set threaded 0
            foreach m $messages {
                # The caller's word that the row is older than any row
                # stored at its stamp (message.tcl CatchupPage: an archive
                # page's row below one the catch-up's newest page stored
                # first), read before MessageRow keeps the columns alone.
                set below [dict getdef $m before_stored 0]
                # The caller's word that this copy came live (message.tcl
                # ingestLive), which bounds what words alone may match.
                set live [dict getdef $m live 0]
                # Its word that the copy is a contact's own archive's.
                set foreign [dict getdef $m contact_archive 0]
                set m [MessageRow $m]
                lassign [IsDuplicate $db $account $jid $m $live $foreign] dupTs status
                # A copy of a message the user deleted here (deleteRows) is
                # known as a stored row is, and stored no more. Alone it
                # sweeps no hole: no row would say where the page ended.
                if {$dupTs eq "" && [IsDeleted $db $account $jid \
                        [dict get $m server_id] [dict get $m own_id] [dict get $m origin_id] \
                        [dict get $m from_jid] [dict get $m from_resource] [dict getdef $m body ""] \
                        [dict get $m timestamp]]} {
                    set hadDeleted 1
                    continue
                }
                if {$dupTs ne ""} {
                    if {$status eq "pending" && [$self EarlierAttempt [dict get $m own_id] \
                            [dict get $m timestamp]]} {
                        set hadRealOverlap 1
                    } elseif {$status eq "pending"} {
                        set newTs [ConfirmPending $db $account $jid $dupTs \
                            [dict get $m timestamp] [dict get $m server_id] \
                            [dict get $m occupant_id]]
                        lappend confirmed [dict create own_id [dict get $m own_id] \
                            timestamp $dupTs newtimestamp $newTs]
                    } else {
                        set hadRealOverlap 1
                        # The archive's copy of a row stored live with no id
                        # of its: it takes it, so paging has a place to go
                        # on from.
                        if {!$live && [dict get $m own_id] eq "" && [dict get $m server_id] ne ""} {
                            $self nameRow $jid $dupTs [dict get $m server_id]
                        }
                    }
                    continue
                }
                set ts [dict get $m timestamp]
                if {$ts <= $prevTs} { set ts [expr {$prevTs + 1}] }
                if {$below && [Exists $db {SELECT 1 FROM chat_message
                        WHERE account_id=$account AND chat_jid=$jid AND timestamp=$ts}]} {
                    # Older than the row at its stamp: under it, so it
                    # reads before it. The row
                    # there stays where it is -- its stamp is its key, the
                    # host's handle on it, what captions attach to and what
                    # holes stand beside -- and the newcomer's stamp, a
                    # millisecond at most under the archive's, is within any
                    # skew a later copy is judged by (message.tcl Relocate).
                    # Several such rows with the one stamp (an archive
                    # stamping milliseconds, Openfire's, where a burst
                    # shares one) come oldest first, so each goes just
                    # above the newest row below the stamp -- the one
                    # before it; a hole marker there is no row -- within
                    # BelowRunUs of it, and they read in their order; "the
                    # first free microsecond below it" for each stood them
                    # on their heads. Only with no room left there does a
                    # row take the first free one below.
                    set lo [One $db {SELECT MAX(timestamp) FROM chat_message
                        WHERE account_id=$account AND chat_jid=$jid
                          AND kind != 'hole' AND timestamp < $ts}]
                    set at [expr {$lo eq "" || $lo < $ts - $BelowRunUs
                        ? $ts - $BelowRunUs : $lo + 1}]
                    set at [BumpTs $db $account $jid $at 1]
                    if {$at < $ts} {
                        set ts $at
                    } else {
                        set ts [BumpTs $db $account $jid [expr {$ts - 1}] -1]
                    }
                } else {
                    set ts [BumpTs $db $account $jid $ts 1]
                }
                # XEP-0466: the row's timer, and when it ends where that is
                # known already; one whose end has passed (the archive's
                # copy of a message that expired here, or before this
                # device came) is not stored at all (EphemeralRow).
                set m [$self EphemeralRow $jid $m $ts]
                if {$m eq ""} continue
                if {[dict get $m eph_expires] != 0} { set expiring 1 }
                set id [::tacky::core::storage::new_message_id $db]
                dict with m {
                    $db eval {INSERT INTO chat_message(account_id, timestamp, chat_jid,
                            from_jid, from_resource, body, server_id, own_id, origin_id,
                            occupant_id, reply_id, reply_to, raw_xml, server_status,
                            encryption, sender_fp, fail_reason, mentions_me, attachments,
                            call, forward, thread, thread_parent, media, mentions,
                            invite, invite_room, invite_id, invite_state, omemo_profiles,
                            omemo_left_out, unreadable, notice, location, sticker, sticker_pack,
                            sticker_pack_uri, fail_text, silent, attach_to,
                            attached_ts, attach, poll, contact, spans, link_metadata, quick,
                            eph_ttl, eph_expires, id, wire_id, reply_fallback,
                            retracted, moderated_by, retract_reason, spoiler, spoiler_hint,
                            unreadable_live)
                        VALUES ($account, $ts, $jid, $from_jid, $from_resource, $body,
                            $server_id, $own_id, $origin_id, $occupant_id, $reply_id,
                            $reply_to, $raw_xml, $server_status, $encryption, $sender_fp,
                            $fail_reason, $mentions_me, $attachments, $call, $forward,
                            $thread, $thread_parent, $media, $mentions,
                            $invite, $invite_room, $invite_id, $invite_state,
                            $omemo_profiles, $omemo_left_out, $unreadable, $notice, $location,
                            $sticker, $sticker_pack, $sticker_pack_uri, $fail_text,
                            $silent, $attach_to, $attached_ts, $attach, $poll,
                            $contact, $spans, $link_metadata, $quick,
                            $eph_ttl, $eph_expires, $id, $wire_id, $reply_fallback,
                            $retracted, $moderated_by, $retract_reason, $spoiler, $spoiler_hint,
                            $unreadable_live)}
                }
                set prevTs $ts
                lappend inserted $ts
                if {[dict getdef $m thread ""] ne ""} { set threaded 1 }
                # A message a run counted as unreadable that another copy
                # of it opened after all (message.tcl Open): out of the
                # count, now that it is a row.
                if {[dict get $m unreadable] eq "" && [dict get $m encryption] ne ""} {
                    $self ReleaseCounted $jid [dict get $m server_id] [dict get $m origin_id] \
                        [dict get $m from_jid]
                }
            }
            if {$hadRealOverlap || ($hadDeleted && [llength $inserted])} {
                $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
                    AND kind='hole' AND timestamp > $batchMin AND timestamp < $batchMax}
            }
            $self FlushMarks
        }
        if {$options(-client) ne "" && [llength $inserted]} {
            # -expiring: whether a row stored has a countdown running, the
            # only rows ephemeral's timer (Arm) has to look again for;
            # -threaded: whether one is in a XEP-0201 thread (message
            # <Threads>).
            $options(-client) bus publish messagestore:<Inserted> \
                -jid $jid -timestamps $inserted -expiring $expiring -threaded $threaded
        }
        return [dict create confirmed $confirmed inserted $inserted]
    }

    # XEP-0466 (ephemeral.tcl): the message's eph_ttl and eph_expires as
    # the row at $ts keeps them, or "" when it has expired already and is
    # not to be stored. A row of ours that names no timer is a send being
    # made here (not a notice or a call): it takes the chat's (ephemeral
    # timerOf). Every received message, and our own from another device or
    # the archive, names the timer it came with (message.tcl Classify), 0
    # when it named none. A countdown runs
    # from the stamp for ours, for one received when our read point is
    # already past it (read on another device) and for one from a gateway's
    # contact (ephemeral fromSend); from the moment it is displayed for the
    # rest (markOwnRead).
    method EphemeralRow {jid m ts} {
        set ttl [dict get $m eph_ttl]
        set own [expr {[dict get $m own_id] ne ""}]
        if {![dict get $m eph_set] && $own
                && [dict get $m notice] eq "" && [dict get $m call] eq ""
                && $options(-client) ne ""
                && ![catch {$options(-client) ephemeral timerOf $jid} t]} {
            set ttl $t
        }
        dict unset m eph_set
        if {![string is entier -strict $ttl] || $ttl <= 0} {
            dict set m eph_ttl 0
            dict set m eph_expires 0
            return $m
        }
        set ttl [expr {$ttl}]
        dict set m eph_ttl $ttl
        set expires 0
        if {$own} {
            # Our own words count down at least MIN_TIMER when the chat's
            # timer is another party's (ephemeral ownCountdown); the row keeps the
            # timer it went with.
            set run $ttl
            if {$options(-client) ne ""
                    && ![catch {$options(-client) ephemeral ownCountdown $jid $ttl} r]} {
                set run $r
            }
            set expires [expr {$ts + $run * 1000000}]
        } else {
            set readTs [One $db {SELECT read_ts FROM chat_own_read
                WHERE account_id=$account AND chat_jid=$jid}]
            if {($readTs ne "" && $ts <= $readTs)
                    || ($options(-client) ne ""
                        && ![catch {$options(-client) ephemeral fromSend $jid} fs] && $fs)} {
                set expires [expr {$ts + $ttl * 1000000}]
            }
        }
        # One whose end passed before it was stored is not stored, unless
        # `preserve_history` is on (the default): then nothing is lost to
        # a timer, and the sweep retracts it at once, what it said kept as
        # its history.
        if {$expires > 0 && $expires <= [tacky::clock microseconds] && ![$self preserving]} { return "" }
        dict set m eph_expires $expires
        return $m
    }

    # The row form of a message dict: every text field present ("" for what
    # the stanza did not carry), the timestamp an integer, mentions_me 0|1.
    proc MessageRow {m} {
        set row [dict create timestamp [Int [dict get $m timestamp]] \
                     chat_jid [dict get $m chat_jid]]
        foreach k {from_jid from_resource body server_id own_id origin_id occupant_id
                   reply_id reply_to raw_xml server_status encryption sender_fp
                   fail_reason attachments call forward thread thread_parent media mentions
                   invite invite_state omemo_profiles omemo_left_out unreadable notice location
                   sticker_pack sticker_pack_uri fail_text attach_to attach poll
                   contact spans link_metadata quick wire_id spoiler_hint} {
            dict set row $k [dict getdef $m $k ""]
        }
        # A XEP-0382 spoiler (message.tcl ParseSpoiler, send -spoiler): 0 or 1,
        # its hint kept only on one.
        set sp [dict getdef $m spoiler 0]
        dict set row spoiler [expr {[string is true -strict $sp] ? 1 : 0}]
        if {![dict get $row spoiler]} { dict set row spoiler_hint "" }
        # A caption folded into the row it names (message.tcl FoldCaption):
        # that row's stamp, else 0.
        set at [dict getdef $m attached_ts 0]
        dict set row attached_ts [expr {[string is entier -strict $at] ? $at : 0}]
        # A XEP-0449 sticker (message.tcl, stickers.tcl): 0 or 1.
        set st [dict getdef $m sticker 0]
        dict set row sticker [expr {[string is true -strict $st] ? 1 : 0}]
        # A silent message (https://ns.another.im/hints/0, message.tcl IsSilent): 0 or 1.
        set si [dict getdef $m silent 0]
        dict set row silent [expr {[string is true -strict $si] ? 1 : 0}]
        # One this device cannot read that counts as unread (liveUnreadable).
        dict set row unreadable_live [expr {[dict getdef $m unreadable_live 0] eq "1"}]
        # XEP-0466's timer (EphemeralRow): eph_set 1 when the caller named
        # one (0 included), which a send of ours then keeps.
        dict set row eph_set [dict exists $m eph_ttl]
        set et [dict getdef $m eph_ttl 0]
        dict set row eph_ttl [expr {[string is entier -strict $et] && $et > 0 ? $et : 0}]
        dict set row eph_expires 0
        # An invite's room and id are the dict's, kept beside it as columns.
        set inv [dict get $row invite]
        dict set row invite_room [if {$inv ne ""} {dict getdef $inv room ""}]
        dict set row invite_id [if {$inv ne ""} {dict getdef $inv id ""}]
        # The media-kinds set (MEDIA.md §3) is derived here, once, from what
        # the row carries, so no caller that builds a message dict has to
        # know the column exists; a caller that computed it itself is
        # believed.
        if {![dict exists $m media]} {
            dict set row media [MediaKinds [dict getdef $m attachments {}] [dict getdef $m body ""]]
        }
        set mentions [dict getdef $m mentions_me ""]
        dict set row mentions_me [expr {$mentions ne "" && $mentions ? 1 : 0}]
        # A reply whose quote is not in the body (message.tcl ParseMessage,
        # a send of ours): 0 or 1.
        set rf [dict getdef $m reply_fallback 0]
        dict set row reply_fallback [expr {[string is true -strict $rf] ? 1 : 0}]
        # An archive's tombstone stored as one (message.tcl
        # ArchiveTombstone): retracted, with the moderator and reason the
        # archive gave.
        set rt [dict getdef $m retracted 0]
        dict set row retracted [expr {[string is true -strict $rt] ? 1 : 0}]
        foreach k {moderated_by retract_reason} {
            dict set row $k [if {[dict get $row retracted]} {dict getdef $m $k ""}]
        }
        return $row
    }

    # A stored row's {timestamp server_status}, found by id or by content, or
    # "" when the message is new. The ids: the sender's XEP-0359 origin-id
    # (or @id) from the same sender -- another sender may pick the same
    # @id -- then the server's stanza-id, then our own send id. A XEP-0198
    # replay from a server that adds no stanza-id is caught by the first.
    # In a 1:1 the same id and the same body from
    # another resource of the sender is the same message too: a send
    # replayed on a fresh session comes from that session's resource, and a
    # server may bind a new one every time (MongooseIM's Bind 2 does,
    # <tag>/<random>), so the replay would match nothing by the full JID
    # and be a second row (test_flaky_send.tcl's fresh-session cases there).
    # The body keeps two devices' counter ids ("1" and "1") two messages; in
    # a room the resource is the occupant's nick and stays part of the key.
    # So does one device's: an origin-id (or @id) that names a row with
    # other words is a second message
    # that reused the id -- a counter-based client after a restart, a bot
    # numbering its posts from 1 again -- and is no copy (the MAM
    # fuzzer's r_repeated_messages), whether or not the archive names
    # either: Openfire's live 1:1 has no stanza-id. So is one with the same
    # words more than SameIdUs from the row ("disk 80 %", again under 1, a day
    # later); within it, it is taken for the replay of a lost link, which a
    # server hands over with no <delay/>. The same words under
    # another stanza-id stay a copy: a sender's forged stanza-id on the
    # live one that the archive's then replaced (adoptArchiveId). A stored
    # encrypted row is matched without its words where it or the copy could
    # not be read (`unreadable`), its words then being ours: nothing but the
    # id and the bound tells the two apart, so another sealed message under
    # the id within the bound is taken for the copy. Two that were opened are
    # told apart by their words as any others are, but for an archive's copy
    # where both have an archive id: placeholders were once stored unmarked.
    # The row's body is what its decrypt gave and the copy's what the copy's
    # gave, a placeholder when the copy's key was spent live, and the copy
    # under another archive id would be a second, unreadable row. A row
    # corrected or taken back since is known by the words it had first
    # (message_revision `original`): an archive that holds a message twice
    # (Openfire archives again what met a closing session, "test tset" of
    # 2026-12-25) brought the first form back beside the corrected one. Where
    # none is kept (`preserve_history` off, a poll's tally) the id and the bound
    # alone tell, and another message under the id within the bound is taken
    # for the copy, as with a sealed row. Words changed here with no mark (one file of several deleted,
    # dropFiles) are read off the stanza the row keeps. A copy with
    # no words (a file) says nothing of them, and the row may have a caption
    # since, its files another url: the id and the bound alone.
    #
    # $foreign 1: a contact's own archive (a gateway's) gave the copy. It may
    # word a message otherwise than it did live, and gives its ids once: the
    # words are not asked for.
    #
    # $live 1: the copy came live and nothing says the server held it, or it
    # is a 1:1's, whose copies message.tcl has told apart already
    # (LiveCopyOf). A server hands a stream one stanza once, so such a copy
    # is another message however alike it is: a contact does write "ok"
    # twice within a second, and the second was lost. Its words then match
    # only a send of ours still pending, a room's row from the room's
    # archive, or a row that names the same id.
    proc IsDuplicate {db account jid m {live 0} {foreign 0}} {
        set server_id [dict get $m server_id]
        set own_id [dict get $m own_id]
        set origin_id [dict get $m origin_id]
        set from_jid [dict get $m from_jid]
        set from_resource [dict get $m from_resource]
        set anyResource [expr {![string match {*\?join} $jid]}]
        set body [dict get $m body]
        set unread [dict getdef $m unreadable ""]
        set said [Said $body]
        set from [expr {[dict get $m timestamp] - $::tacky_messagestore::SameIdUs}]
        set to [expr {[dict get $m timestamp] + $::tacky_messagestore::SameIdUs}]
        if {$server_id ne "" || $own_id ne "" || $origin_id ne ""} {
            # The earliest row matching any of the ids, one indexed lookup
            # per id (DirectTargetTs says why).
            set hit {}
            foreach {ts status} [concat \
                    [$db eval {SELECT timestamp, server_status FROM chat_message
                        WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                          AND server_id != '' AND server_id=$server_id
                        ORDER BY +timestamp LIMIT 1}] \
                    [$db eval {SELECT timestamp, server_status FROM chat_message
                        WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                          AND own_id != '' AND own_id=+$own_id
                        ORDER BY +timestamp LIMIT 1}] \
                    [$db eval {SELECT timestamp, server_status FROM chat_message
                        WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                          AND origin_id != '' AND origin_id=$origin_id
                          AND from_jid=$from_jid
                          AND (from_resource=$from_resource
                               OR ($anyResource AND (body=$body OR (edited_ts != 0 OR retracted != 0)
                                   AND EXISTS (SELECT 1 FROM message_revision r
                                       WHERE r.account_id=$account AND r.chat_jid=$jid
                                         AND r.target_ts=chat_message.timestamp
                                         AND r.kind='original' AND r.body=$body))))
                          AND (server_status='pending' OR timestamp BETWEEN $from AND $to)
                          AND ($foreign OR body=$body
                               OR $body=''
                               OR instr(raw_xml, $said) > 0
                               OR (edited_ts != 0 OR retracted != 0)
                                   AND NOT EXISTS (SELECT 1 FROM message_revision r
                                       WHERE r.account_id=$account AND r.chat_jid=$jid
                                         AND r.target_ts=chat_message.timestamp
                                         AND r.kind='original')
                               OR encryption != '' AND (unreadable != '' OR $unread != ''
                                   OR NOT $live AND server_id != '' AND $server_id != '')
                               OR (edited_ts != 0 OR retracted != 0)
                                   AND EXISTS (SELECT 1 FROM message_revision r
                                       WHERE r.account_id=$account AND r.chat_jid=$jid
                                         AND r.target_ts=chat_message.timestamp
                                         AND r.kind='original' AND (r.body=$body
                                             OR r.encryption != '' AND ($unread != ''
                                                 OR NOT $live AND server_id != '' AND $server_id != ''))))
                        ORDER BY +timestamp LIMIT 1}]] {
                if {$hit eq "" || $ts < [lindex $hit 0]} { set hit [list $ts $status] }
            }
            # An origin-id alone that matched nothing still gets the content
            # check below, as an id-less stanza always did.
            if {$hit ne "" || $server_id ne "" || $own_id ne ""} { return $hit }
        }
        # A Matrix event's id (matrix.tcl: the origin-id of every row a
        # Matrix gateway's event made) names it alone: two messages with one
        # text in one second are two.
        if {[string index $origin_id 0] eq "\$" || [dict getdef $m encryption ""] eq "matrix"} {
            return ""
        }
        if {[dict get $m call] ne "" || [dict get $m notice] ne ""} {
            # A notice has neither ids nor a body either, and two (two
            # devices' sessions started by one send) are two.
            # A call log has no ids and no body, and two calls with the same
            # peer in one second are two calls -- a decline and the retry
            # right after it, which the content fallback below would take for one.
            return ""
        }
        # Content fallback for id-less stanzas (bridges), within a second
        # either side of this one's stamp: BumpTs may have shifted the stored
        # stamp by a few microseconds, and two copies 15 ms apart that
        # straddle a second's edge are one message. Never against a call
        # log, whose empty body would match
        # any other, and only against a row with the same attachments: two
        # direct-file offers from one sender in one second (JINGLE-FT.md
        # §3.3) have no ids and no body, and are two files, told apart by
        # their attachment (its session id) alone. Nor against a row whose
        # ids differ from this one's: two stanzas that each name an id
        # (origin-id or @id, the row's origin_id and wire_id) and share none
        # are two messages, however alike -- two direct MUC invitations
        # with one body in one second. Either
        # without an id is still matched by content.
        set base [expr {[dict get $m timestamp] - 999999}]
        set end [expr {[dict get $m timestamp] + 999999}]
        set body [dict get $m body]
        set attachments [dict get $m attachments]
        set wire_id [dict get $m wire_id]
        set room [expr {!$anyResource}]
        $db eval {SELECT timestamp, server_status FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND call=''
              AND timestamp BETWEEN $base AND $end AND from_jid=$from_jid AND body=$body
              AND attachments=$attachments
              AND (origin_id='' OR $origin_id=''
                   OR origin_id=$origin_id OR wire_id=$origin_id
                   OR ($wire_id != '' AND origin_id=$wire_id))
              AND (NOT $live OR server_status='pending' OR ($room AND server_id != '')
                   OR ($origin_id != '' AND (origin_id=$origin_id OR wire_id=$origin_id))
                   OR ($wire_id != '' AND origin_id=$wire_id))
            LIMIT 1}
    }

    # A pending send the server echoed: it leaves the pending state, takes the
    # server's stamp (bumped past any row already there) and the ids the echo
    # carried. Answers the row's new stamp.
    proc ConfirmPending {db account jid dupTs incomingTs serverId occupantId} {
        set newTs [expr {$incomingTs == $dupTs ? $dupTs : [BumpTs $db $account $jid $incomingTs 1]}]
        $db eval {UPDATE chat_message
            SET timestamp=$newTs, server_status='',
                server_id = CASE WHEN $serverId != '' THEN $serverId ELSE server_id END,
                occupant_id = CASE WHEN $occupantId != '' THEN $occupantId ELSE occupant_id END
            WHERE account_id=$account AND chat_jid=$jid AND timestamp=$dupTs}
        if {$newTs != $dupTs} {
            $db eval {UPDATE message_revision SET target_ts=$newTs
                WHERE account_id=$account AND chat_jid=$jid AND target_ts=$dupTs}
            MoveCaptions $db $account $jid $dupTs $newTs
        }
        return $newTs
    }

    # The captions folded into the row that moved from $ts to $newTs
    # (foldCaption's attached_ts) follow it: a caption names its row by
    # stamp, and one left naming a stamp no row has is hidden from every
    # page and shown under nothing.
    proc MoveCaptions {db account jid ts newTs} {
        $db eval {UPDATE chat_message SET attached_ts=$newTs WHERE account_id=$account
            AND chat_jid=$jid AND attached_ts=$ts AND attached_ts != 0}
    }

    # Move the row at $ts to $newTs -- the server's stamp for a row stored
    # at its arrival time (message.tcl Relocate) -- with its revisions; the
    # reactions on it name it by id and follow. The stamp is bumped past
    # any row already at it. Answers the stamp the row is at now: $ts when
    # there is no such row or nothing moved.
    method relocate {jid ts newTs} {
        set ts [Int $ts]
        set newTs [Int $newTs]
        if {$newTs == $ts} { return $ts }
        $db transaction {
            if {![Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$jid AND kind='message' AND timestamp=$ts}]} {
                return $ts
            }
            set newTs [BumpTs $db $account $jid $newTs 1]
            $db eval {UPDATE chat_message SET timestamp=$newTs
                WHERE account_id=$account AND chat_jid=$jid AND timestamp=$ts}
            $db eval {UPDATE message_revision SET target_ts=$newTs
                WHERE account_id=$account AND chat_jid=$jid AND target_ts=$ts}
            MoveCaptions $db $account $jid $ts $newTs
        }
        return $newTs
    }

    # --- Get ------------------------------------------------------------

    # Every page call takes `?-thread $scope?`, the XEP-0201 scope: absent
    # pages every row of the chat, threads inline; "" the chat's timeline
    # alone; an id one thread. Holes bound a page whatever the scope. The
    # page procs take the scope as a variable name: unset is no scope (the
    # statement's `$thread IS NULL`), set is the timeline or one thread.
    proc ThreadScope {args} {
        if {[dict exists $args -thread]} {list [dict get $args -thread]}
    }

    # Messages older than cursor, truncated at the nearest older hole:
    # {rows bounded}, bounded=1 iff a hole exists older than the cursor and
    # the limit was not satisfied.
    proc PageBefore {db account jid cursor limit scope} {
        if {[llength $scope]} { set thread [lindex $scope 0] }
        set hole [One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' AND timestamp < $cursor}]
        if {$hole eq ""} {
            set rows [lreverse [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND timestamp < $cursor
                  AND IN_SCOPE
                ORDER BY timestamp DESC LIMIT $limit}]]
            return [list $rows 0]
        }
        set rows [lreverse [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0
              AND timestamp < $cursor AND timestamp > $hole AND IN_SCOPE
            ORDER BY timestamp DESC LIMIT $limit}]]
        return [list $rows [expr {[llength $rows] < $limit ? 1 : 0}]]
    }

    # Symmetric to PageBefore.
    proc PageAfter {db account jid cursor limit scope} {
        if {[llength $scope]} { set thread [lindex $scope 0] }
        set hole [One $db {SELECT MIN(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' AND timestamp > $cursor}]
        if {$hole eq ""} {
            set rows [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND timestamp > $cursor
                  AND IN_SCOPE
                ORDER BY timestamp ASC LIMIT $limit}]
            return [list $rows 0]
        }
        set rows [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0
              AND timestamp > $cursor AND timestamp < $hole AND IN_SCOPE
            ORDER BY timestamp ASC LIMIT $limit}]
        return [list $rows [expr {[llength $rows] < $limit ? 1 : 0}]]
    }

    # Messages older than cursor, truncated at the nearest older hole.
    # {messages $list bounded $b}: bounded=1 iff a hole exists older than the
    # cursor and the limit was not satisfied (fall through to MAM).
    method "get before" {jid cursor {limit 50} args} {
        $self Page [PageBefore $db $account $jid [Int $cursor] [Int $limit] [ThreadScope {*}$args]]
    }

    # Symmetric to `get before`.
    method "get after" {jid cursor {limit 50} args} {
        $self Page [PageAfter $db $account $jid [Int $cursor] [Int $limit] [ThreadScope {*}$args]]
    }

    # Most recent messages, never spanning a hole between clusters. A hole newer
    # than every message does not truncate but flips bounded=1.
    method "get latest" {jid {limit 50} args} {
        set limit [Int $limit]
        set scope [ThreadScope {*}$args]
        if {[llength $scope]} { set thread [lindex $scope 0] }
        set latest [One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND IN_SCOPE}]
        if {$latest eq ""} { return [dict create messages {} bounded 0] }
        # The truncating hole is the newest one strictly older than the newest
        # message; a hole newer than every message separates no clusters.
        set trunc [One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' AND timestamp < $latest}]
        set anyHole [Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole'}]
        if {$trunc eq ""} {
            set rows [lreverse [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0
                  AND IN_SCOPE
                ORDER BY timestamp DESC LIMIT $limit}]]
        } else {
            set rows [lreverse [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND timestamp > $trunc
                  AND IN_SCOPE
                ORDER BY timestamp DESC LIMIT $limit}]]
        }
        $self Page [list $rows [expr {$anyHole && [llength $rows] < $limit ? 1 : 0}]]
    }

    # The newest $limit messages whatever holes lie among or below them:
    # the page a chat draws while a catch-up covers it, whose run reads the
    # archive behind every hole it placed and sweeps them in order (the
    # host hears <CatchupDone> and reads the page again). bounded=1 iff a
    # hole stands below the newest row: a gap may sit among the rows or
    # under them. Not for a chat no run covers: there `get latest` ends the
    # page at the hole, and the page back fills it from the archive.
    method "get newest" {jid {limit 50} args} {
        set limit [Int $limit]
        set scope [ThreadScope {*}$args]
        if {[llength $scope]} { set thread [lindex $scope 0] }
        set rows [lreverse [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0
              AND IN_SCOPE
            ORDER BY timestamp DESC LIMIT $limit}]]
        if {![llength $rows]} { return [dict create messages {} bounded 0] }
        set latest [dict get [lindex $rows end] timestamp]
        set holed [Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' AND timestamp < $latest LIMIT 1}]
        $self Page [list $rows [expr {$holed ? 1 : 0}]]
    }

    # Whether any message of $jid is in a thread.
    method hasThreads {jid} {
        $db exists {SELECT 1 FROM chat_message
            WHERE account_id = $account AND chat_jid = $jid AND thread != ''}
    }

    # The chat's XEP-0201 threads, newest activity first: dicts {thread parent
    # count first_ts last_ts root_ts recent unread title}, root_ts "" when the
    # thread id names no stored message of the chat (message.tcl `threads`
    # adds the root row and the newest). The root is the message of this
    # chat whose stanza-id, origin-id or own id *is* the thread id: that is
    # how a thread opened from a message names it (THREADS.md §2), and a
    # thread another client started under an id of its own simply has none.
    # With $general 1 also the messages in no thread, as the row of thread
    # "" (since 1.4.0, a threaded view's General). `recent` counts the rows
    # of the last RecentDays days; `unread` what unreadTally counts, past the
    # thread's own read point too (markThreadRead); `title` threadTitles'.
    # Each a query over the chat, not one per thread: a forum's threads run
    # to thousands. With $light 1 the aggregate alone, as
    # ThreadEntry makes it (the caller leaves title and unread out).
    method threads {jid {general 0} {light 0}} {
        set out {}
        set since [expr {[tacky::clock microseconds] - $RecentDays * 86400 * 1000000}]
        # The threads on their partial index (thread != ''); the rows in no
        # thread, when asked for, in a second walk, placed by their activity.
        set sql {SELECT m.thread AS thread, MIN(m.thread_parent) AS parent, COUNT(*) AS count,
                    MIN(m.timestamp) AS first_ts, MAX(m.timestamp) AS last_ts,
                    SUM(m.timestamp > $since) AS recent
               FROM chat_message m
              WHERE m.account_id = $account AND m.chat_jid = $jid AND m.kind = 'message' AND m.attached_ts = 0
                AND SCOPE}
        $db eval [string map {SCOPE {m.thread != '' GROUP BY m.thread ORDER BY MAX(m.timestamp) DESC}} $sql] r {
            lappend out [ThreadEntry [array get r]]
        }
        if {$general} {
            $db eval [string map {SCOPE {m.thread = ''}} $sql] r {
                if {!$r(count)} break
                set g [ThreadEntry [array get r]]
                set at 0
                while {$at < [llength $out] && [dict get [lindex $out $at] last_ts] > $r(last_ts)} { incr at }
                set out [linsert $out $at $g]
            }
        }
        if {$light || ![llength $out]} { return $out }
        set unread [$self threadUnread $jid $general]
        set titles [$self threadTitles $jid]
        # Each thread's root by threadRoot's lookups, not a subquery OR-ing
        # the three ids: that one walked the chat for every thread, to its
        # end for a thread with no root here.
        lmap g $out {
            set t [dict get $g thread]
            if {$t ne ""} { dict set g root_ts [$self threadRoot $jid $t] }
            dict set g unread [dict getdef $unread $t 0]
            if {$t ne ""} {
                dict set g title [$self ThreadTitle $jid $g $titles]
            }
            set g
        }
    }

    # A `threads` row from one aggregate's columns.
    proc ThreadEntry {cols} {
        set recent [dict get $cols recent]
        dict create thread [dict get $cols thread] parent [dict get $cols parent] \
            count [dict get $cols count] first_ts [dict get $cols first_ts] \
            last_ts [dict get $cols last_ts] root_ts "" \
            recent [expr {$recent eq "" ? 0 : $recent}] unread 0 title ""
    }

    # The days a thread's `recent` count looks back over.
    typevariable RecentDays 30
    # The longest title `threads` gives, in characters.
    typevariable TitleMax 80

    # thread -> its unread count, for the threads of $jid with any: unreadTally's
    # rows by thread, the threads' on their partial index (a room's
    # unread rows in no thread are not walked for them), and with $general
    # also "" for the rows in no thread.
    method threadUnread {jid {general 0}} {
        set out {}
        set mark [dict get [$self ownRead $jid] read_ts]
        set sql [string map [list THREAD_READ [ThreadReadSql m]] {
            SELECT m.thread AS thread, COUNT(*) AS n FROM chat_message m HINT
            WHERE m.account_id=$account AND m.chat_jid=$jid AND m.kind='message' AND m.attached_ts=0
              AND m.call='' AND m.own_id='' AND m.retracted=0 AND m.unreadable='' AND m.notice=''
              AND m.transferred_from=0 AND m.timestamp > $mark AND THREAD_READ AND SCOPE}]
        Hinted eval $db [string map {HINT {INDEXED BY chat_message_thread}
                SCOPE {m.thread != '' GROUP BY m.thread}} $sql] r {
            dict set out $r(thread) $r(n)
        }
        if {$general} {
            set n [lindex [$db eval [string map {HINT {} SCOPE {m.thread = ''}} $sql]] 1]
            if {$n ne "" && $n > 0} { dict set out "" $n }
        }
        return $out
    }

    # The SQL condition that the row `alias` is not covered by its thread's
    # own read point (markThreadRead): module_state thread_read, keyed by
    # the chat and the thread ("" for the rows in no thread) on a newline,
    # the stamp read up to its value.
    proc ThreadReadSql {alias} {
        return "NOT EXISTS (SELECT 1 FROM module_state s\
            WHERE s.account_id = $alias.account_id AND s.module = 'thread_read'\
            AND s.key = $alias.chat_jid || char(10) || $alias.thread\
            AND $alias.timestamp <= CAST(CAST(s.value AS TEXT) AS INTEGER))"
    }

    # Since 1.4.0: the thread $thread of $jid ("" the rows in no thread)
    # read up to $ts, here only. Forward-only; 1 when it moved.
    method markThreadRead {jid thread ts} {
        if {![string is entier -strict $ts] || $ts <= 0} { return 0 }
        set ts [Int $ts]
        set key "$jid\n$thread"
        set prev [One $db {SELECT CAST(CAST(value AS TEXT) AS INTEGER) FROM module_state
            WHERE account_id=$account AND module='thread_read' AND key=$key}]
        if {$prev ne "" && $ts <= $prev} { return 0 }
        set value [encoding convertto utf-8 $ts]
        $db eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value)
            VALUES ($account, 'thread_read', $key, @value)}
        return 1
    }

    # The newest stamp up to which nothing of $jid is unread, every thread's
    # own read point taken into account: just below the oldest row still
    # unread past the chat's watermark, or the chat's newest row when none
    # is; "" when that is no further than the watermark. Where a thread's
    # read lets the chat's watermark go (message.tcl mark_own_read -thread).
    method threadSafeRead {jid} {
        set mark [dict get [$self ownRead $jid] read_ts]
        set oldest [One $db [string map [list THREAD_READ [ThreadReadSql chat_message]] {
            SELECT MIN(timestamp) FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND call=''
              AND own_id='' AND retracted=0 AND unreadable='' AND notice='' AND transferred_from=0
              AND timestamp > $mark AND THREAD_READ}]]
        set safe [if {$oldest eq ""} {
            $self maxTimestamp $jid
        } else {
            One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
                AND chat_jid=$jid AND kind='message' AND timestamp < $oldest}
        }]
        expr {$safe ne "" && $safe > $mark ? $safe : ""}
    }

    # Since 1.4.0: a <subject/> a message of the thread carried, at $ts:
    # the thread's title unless a newer one is kept. 1 when it changed.
    method setThreadTitle {jid thread ts title} {
        if {$thread eq ""} { return 0 }
        set title [string trim $title]
        set key "$jid\n$thread"
        set have [One $db {SELECT value FROM module_state
            WHERE account_id=$account AND module='thread_title' AND key=$key}]
        if {$have ne "" && ![catch {lassign [encoding convertfrom utf-8 $have] haveTs haveTitle}]
                && [string is entier -strict $haveTs]
                && ($haveTs > $ts || ($haveTs == $ts && $haveTitle eq $title))} {
            return 0
        }
        set value [encoding convertto utf-8 [list [Int $ts] $title]]
        $db eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value)
            VALUES ($account, 'thread_title', $key, @value)}
        return 1
    }

    # thread -> {subject text, oldest text} of $jid's threads: the newest
    # <subject/> kept for each (setThreadTitle) and the body of each one's
    # oldest message with words (SQLite's bare column beside MIN: the
    # row of the minimum).
    method threadTitles {jid} {
        set out {}
        set lo "$jid\n"
        set hi "$jid\x0b"
        $db eval {SELECT key, value FROM module_state WHERE account_id=$account
                AND module='thread_title' AND key >= $lo AND key < $hi} {
            if {[catch {lindex [encoding convertfrom utf-8 $value] 1} title]} continue
            dict set out [string range $key [string length $lo] end] subject $title
        }
        $db eval {SELECT thread, MIN(timestamp) AS ts, body FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0
              AND thread != '' AND retracted=0 AND unreadable='' AND body != ''
            GROUP BY thread} {
            dict set out $thread first $body
        }
        return $out
    }

    # One thread's title: its subject, else its root's words, else its
    # oldest message's (threadTitles), one line of at most TitleMax.
    method ThreadTitle {jid row titles} {
        set t [dict get $row thread]
        set have [dict getdef $titles $t {}]
        if {[dict getdef $have subject ""] ne ""} {
            return [TitleLine [dict get $have subject]]
        }
        set rootTs [dict get $row root_ts]
        if {$rootTs ne ""} {
            set body [One $db {SELECT body FROM chat_message WHERE account_id=$account
                AND chat_jid=$jid AND timestamp=$rootTs AND retracted=0 AND unreadable=''}]
            if {[TitleLine $body] ne ""} { return [TitleLine $body] }
        }
        TitleLine [dict getdef $have first ""]
    }

    # The first line of $text with words that is no quote ("> "), its
    # spaces folded, cut to TitleMax characters with an ellipsis.
    proc TitleLine {text} {
        foreach line [split $text \n] {
            set line [string trim [regsub -all {\s+} $line " "]]
            if {$line eq "" || [string index $line 0] eq ">"} continue
            if {[string length $line] > $TitleMax} {
                set line "[string trimright [string range $line 0 [expr {$TitleMax - 2}]]]\u2026"
            }
            return $line
        }
        return ""
    }

    # The timestamp of the message the thread `thread` of the chat was
    # opened from (the root `threads` names), or "" when the chat holds none:
    # the oldest message carrying the id as its stanza-id, origin-id or own
    # id. Each id looked up by its partial index (DirectTargetTs says why;
    # +timestamp, else MIN walks the chat in stamp order), the oldest of
    # the three: a statement OR-ing them, ordered by the stamp, walked the
    # chat's rows until it met a root -- all of them for a thread with
    # none, which every thread a foreign client names by an id of its own
    # is, once per threaded row of every page read (RowToDictFull).
    method threadRoot {jid thread} {
        if {$thread eq ""} { return "" }
        One $db {SELECT MIN(t) FROM (
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id = $account AND chat_jid = $jid AND kind = 'message'
                  AND server_id != '' AND server_id = $thread
            UNION ALL
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id = $account AND chat_jid = $jid AND kind = 'message'
                  AND origin_id != '' AND origin_id = $thread
            UNION ALL
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id = $account AND chat_jid = $jid AND kind = 'message'
                  AND own_id != '' AND own_id=+$thread)}
    }

    # {rows bounded} -> {messages $dicts bounded $b}.
    method Page {page} {
        lassign $page rows bounded
        dict create messages [$self Dressed $rows] \
            bounded [expr {$bounded ? 1 : 0}]
    }

    # Full-text search: each query word matches a body word by prefix, and a
    # body must match every word. Newest first, capped at -limit. An empty jid
    # searches every chat; -before is then the {timestamp chat_jid} pair.
    method search {jid query args} {
        array set opts {-limit 500 -before ""}
        array set opts $args
        set match [fts_match_expr $query]
        if {$match eq ""} { return {} }
        set limit [Int $opts(-limit)]
        if {$jid ne ""} {
            if {$opts(-before) ne ""} { set beforeTs [Int $opts(-before)] }
            set rows [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND kind='message' AND retracted=0
                  AND rowid IN (SELECT rowid FROM chat_fts WHERE chat_fts MATCH $match)
                  AND chat_jid=$jid AND ($beforeTs IS NULL OR timestamp < $beforeTs)
                ORDER BY timestamp DESC LIMIT $limit}]
        } else {
            if {$opts(-before) ne ""} {
                lassign $opts(-before) beforeTs beforeChat
                set beforeTs [Int $beforeTs]
            }
            # From the index's matches to their rows (CROSS JOIN keeps the
            # matches the outer loop; the subquery names the one column, so
            # COLS' `body` is the row's): `rowid IN (the matches)` had the
            # planner walk every row of the account and ask each whether
            # it matched.
            set rows [Rows $db {SELECT COLS
                FROM (SELECT rowid AS hit FROM chat_fts WHERE chat_fts MATCH $match) f
                    CROSS JOIN chat_message ON chat_message.rowid = f.hit
                WHERE account_id=$account AND kind='message' AND retracted=0
                  AND ($beforeTs IS NULL OR timestamp < $beforeTs
                       OR (timestamp = $beforeTs AND chat_jid < $beforeChat))
                ORDER BY timestamp DESC, chat_jid DESC LIMIT $limit}]
        }
        # An attached caption's words find the media row it is folded into.
        set out {}
        set seen [dict create]
        foreach row $rows {
            if {[dict get $row attached_ts] != 0} {
                set target [$self rowAt [dict get $row chat_jid] [dict get $row attached_ts]]
                if {$target eq ""} continue
                set row $target
            }
            set key [list [dict get $row chat_jid] [dict get $row timestamp]]
            if {[dict exists $seen $key]} continue
            dict set seen $key 1
            lappend out [$self RowToDict $row]
        }
        return $out
    }

    # Context around the message nearest to timestamp: limit/2 either side,
    # each side truncated at the nearest hole.
    method "get around" {jid timestamp limit args} {
        set ts [Int $timestamp]
        set scope [ThreadScope {*}$args]
        if {[llength $scope]} { set thread [lindex $scope 0] }
        # The nearest is the newest row at or below the stamp or the oldest
        # above it: two probes down and up the chat's key from there. Asked
        # in one statement ordered by the distance, every row of the chat
        # was read and sorted. Of two equally near the older wins, as it
        # did there (the sort kept the first it read, the chat's oldest).
        set below [One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND IN_SCOPE
            AND timestamp <= $ts ORDER BY timestamp DESC LIMIT 1}]
        set above [One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND IN_SCOPE
            AND timestamp > $ts ORDER BY timestamp ASC LIMIT 1}]
        if {$below eq "" || ($above ne "" && $above - $ts < $ts - $below)} {
            set anchor $above
        } else {
            set anchor $below
        }
        if {$anchor eq ""} {
            return [dict create messages {} anchor "" bounded_before 0 bounded_after 0]
        }
        set half [expr {[Int $limit] / 2}]
        lassign [PageBefore $db $account $jid $anchor $half $scope] before boundedBefore
        lassign [PageAfter $db $account $jid $anchor $half $scope] after boundedAfter
        set target [Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND timestamp=$anchor}]
        dict create \
            messages [$self Dressed [list {*}$before {*}$target {*}$after]] \
            anchor $anchor \
            bounded_before [expr {$boundedBefore ? 1 : 0}] \
            bounded_after  [expr {$boundedAfter ? 1 : 0}]
    }

    # Fetch rows by exact timestamps.
    method "get ids" {jid timestamps} {
        if {![llength $timestamps]} { return {} }
        set rows {}
        foreach t $timestamps {
            set ts [Int $t]
            lappend rows {*}[Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
                    AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND timestamp=$ts}]
        }
        $self Dressed $rows
    }

    # Resolve an XEP-0461 reply target to its stored timestamp, or "". A
    # stanza-id match wins; else the origin-id/own-id/wire_id candidates: a lone 1:1
    # candidate is trusted even if the peer names the wrong author, while in
    # a PM client ids are not unique across senders, so the author must
    # match. In a room the room's stanza-id names a message (RefTargetTs):
    # an origin-id is the sender's to choose, so it names only a message
    # the room gave no stanza-id (a room that keeps no archive, whatever
    # its disco#info lists; XEP-0461 §3 then has the reply name the
    # message's own id) and only one from the occupant the reply says it
    # answers (RoomSenderTargetTs). An id no
    # message carries may be a correction's (message_alias): it resolves as
    # the id of the message corrected, which an author-checked correction
    # named, by any of its ids.
    method resolveReply {jid replyId {replyTo ""}} {
        if {$replyId eq ""} { return "" }
        set room [IsRoomChatJid $jid]
        set ts [ReplyTargetTs $db $account $jid $replyId $replyTo $room]
        if {$ts eq "" && $room} {
            set ts [RoomSenderTargetTs $db $account $jid $replyId $replyTo]
        }
        if {$ts eq ""} {
            set orig [CanonicalId $db $account $jid $replyId]
            if {$orig eq $replyId} { return "" }
            set ts [ReplyTargetTs $db $account $jid $orig $replyTo 0]
        }
        # A reply to an attached caption answers the media row it is folded
        # into, which is what is shown.
        if {$ts ne ""} {
            set at [One $db {SELECT attached_ts FROM chat_message WHERE account_id=$account
                AND chat_jid=$jid AND timestamp=$ts}]
            if {$at ne "" && $at != 0} { return $at }
        }
        return $ts
    }

    # Whether $replyTo names us in a room's private chat $chat (room/nick):
    # the row's $from is our bare JID, the reply says room/ournick
    # (message.tcl OwnAddressIn), an address of the room's not the chat's.
    proc IsOwnInPm {chat from replyTo} {
        expr {![IsRoomChatJid $chat] && [string first / $from] < 0
            && $replyTo ne $chat && [Bare $replyTo] eq [Bare $chat]}
    }

    # resolveReply's lookup of one id, aliases aside; by the stanza-id
    # alone when $strict.
    proc ReplyTargetTs {db account jid replyId replyTo strict} {
        set isMuc [IsMucChatJid $jid]
        set ts [One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='message' AND server_id != '' AND server_id=$replyId LIMIT 1}]
        if {$ts ne "" || $strict} { return $ts }
        # The rows naming it by origin-id, own id or the id attribute a
        # one-to-one or private message came with beside a different
        # origin-id (wire_id, as DirectTargetTs: XEP-0461 has a 1:1 reply
        # name the message's id, slixmpp's differs from its origin-id),
        # oldest first, each looked up by its own index.
        set byTs [dict create]
        foreach {ts from} [concat \
                [$db eval {SELECT timestamp, from_jid FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND origin_id != '' AND origin_id=$replyId}] \
                [$db eval {SELECT timestamp, from_jid FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND own_id != '' AND own_id=+$replyId}] \
                [$db eval {SELECT timestamp, from_jid FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND wire_id != '' AND wire_id=$replyId}]] {
            dict set byTs $ts $from
        }
        set candidates {}
        foreach ts [lsort -integer [dict keys $byTs]] {
            lappend candidates $ts [dict get $byTs $ts]
        }
        if {[llength $candidates] == 2 && !$isMuc} { return [lindex $candidates 0] }
        foreach {ts from} $candidates {
            if {$replyTo eq "" || ($isMuc && $from eq $replyTo)
                || ($isMuc && [IsOwnInPm $jid $from $replyTo])
                || (!$isMuc && [Bare $from] eq [Bare $replyTo])} {
                return $ts
            }
        }
        return ""
    }

    # A room's message that has no stanza-id, named by the id its sender
    # gave it (origin-id, the id attribute, or ours for our own send),
    # from the occupant $replyTo alone: the oldest such row, or "". A
    # reply that names no author resolves nothing this way, since another
    # occupant may have chosen the same id.
    proc RoomSenderTargetTs {db account jid replyId replyTo} {
        if {$replyId eq "" || $replyTo eq ""} { return "" }
        set best ""
        foreach ts [concat \
                [$db eval {SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND origin_id != '' AND origin_id=$replyId
                      AND server_id='' AND from_jid=$replyTo}] \
                [$db eval {SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND own_id != '' AND own_id=+$replyId
                      AND server_id='' AND from_jid=$replyTo}] \
                [$db eval {SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND wire_id != '' AND wire_id=$replyId
                      AND server_id='' AND from_jid=$replyTo}]] {
            if {$best eq "" || $ts < $best} { set best $ts }
        }
        return $best
    }

    proc Bare {j} { lindex [split $j /] 0 }

    # --- Outgoing upload lifecycle -------------------------------------

    method markUploaded {jid ownId url rawXml attachments {encryption ""} {media __derive__}} {
        # The uploaded row's body becomes the url, which is the share's own
        # and so never a `link`; the kinds come from the attachments.
        if {$media eq "__derive__"} { set media [MediaKinds $attachments $url] }
        $db eval {UPDATE chat_message SET body=$url, raw_xml=$rawXml, attachments=$attachments,
                server_status='pending', encryption=$encryption, media=$media
            WHERE account_id=$account AND chat_jid=$jid AND own_id != '' AND own_id=+$ownId AND server_status='uploading'}
        return
    }

    # The message module's `media_kinds` (MEDIA.md §3) when it is loaded;
    # a store used on its own (the messagestore suite) classifies nothing.
    proc MediaKinds {attachments body} {
        if {[llength [info commands ::media_kinds]] == 0} { return "" }
        return [::media_kinds $attachments $body]
    }

    # The `media` of a row from elsewhere (a backup's document, another
    # device): what it says, or derived when it says nothing of the files it
    # has, "" when they cannot be read.
    proc MediaOf {media attachments body} {
        if {$media ne "" || $attachments eq "" || [catch {MediaKinds $attachments $body} kinds]} { return $media }
        return $kinds
    }

    # A failed upload names itself (fail_reason `upload`), and keeps the
    # words the transfer failed with ($text: the file module's, "file
    # exceeds server limit (N > M)", an HTTP status); one the user stopped
    # gives its $reason, `cancelled`, and a direct transfer's caller sets
    # its own over it (setP2pRow). Returns how many rows changed (0 or 1).
    method markUploadFailed {jid ownId {text ""} {reason upload}} {
        $db eval {UPDATE chat_message SET server_status='failed', fail_reason=$reason,
                fail_text=$text
            WHERE account_id=$account AND chat_jid=$jid AND own_id != '' AND own_id=+$ownId AND server_status='uploading'}
        return [$db changes]
    }

    # A direct transfer's row (JINGLE-FT.md §3.3, §3.7): the fields given
    # are set, the rest kept. -attachments is the whole list; -media is
    # derived from it unless given.
    method setP2pRow {chatJid ts args} {
        array set opts {-body "" -attachments "" -media "" -server_id "" \
            -origin_id "" -raw_xml "" -fail_reason "" -thread "" -thread_parent ""}
        array set opts $args
        set timestamp [Int $ts]
        if {$opts(-media) eq "" && $opts(-attachments) ne ""} {
            set opts(-media) [MediaKinds $opts(-attachments) $opts(-body)]
        }
        # A field left empty is not given: its variable stays unset and binds
        # NULL, which COALESCE resolves to the column's current value.
        foreach k {body attachments media server_id origin_id raw_xml fail_reason} {
            if {$opts(-$k) ne ""} { set $k $opts(-$k) }
        }
        $db eval {UPDATE chat_message SET body=COALESCE($body, body),
                attachments=COALESCE($attachments, attachments),
                media=COALESCE($media, media),
                server_id=COALESCE($server_id, server_id),
                origin_id=COALESCE($origin_id, origin_id),
                raw_xml=COALESCE($raw_xml, raw_xml),
                fail_reason=COALESCE($fail_reason, fail_reason)
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$timestamp}
        # The XEP-0201 thread the announcement names (-thread, -thread_parent):
        # taken by a row in none only, never moving a row from one thread
        # to another.
        if {$opts(-thread) ne ""} {
            set thread $opts(-thread)
            set threadParent $opts(-thread_parent)
            $db eval {UPDATE chat_message SET thread=$thread, thread_parent=$threadParent
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$timestamp
                  AND thread=''}
            # Told on the bus as a row stored is (webxdc.tcl: a widget that
            # joined an instance's thread late may be older than its pin).
            if {[$db changes] && $options(-client) ne ""} {
                catch {$options(-client) bus publish messagestore:<Threaded> \
                    -jid $chatJid -timestamp $timestamp}
            }
        }
        return
    }

    # A row's fail_reason cleared (a direct offer asked for again), which
    # setP2pRow cannot do: an empty value there means "unchanged".
    method clearFailReason {chatJid ts} {
        set timestamp [Int $ts]
        $db eval {UPDATE chat_message SET fail_reason='', fail_text=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$timestamp}
        return
    }

    # An incoming direct offer from a previous run that never completed
    # (JINGLE-FT.md §9, stream T): its row gets fail_reason `expired`, so
    # a host tells it from a file another device received.
    method failStaleP2pOffers {} {
        # An attachment dict with an empty url, mid-list or last. The second
        # pattern's braces do not balance, so they are escaped and the two
        # are bound rather than written into the statement.
        set urlMid "%url \{\} %"
        set urlLast "%url \{\}\}%"
        $db eval {UPDATE chat_message SET fail_reason='expired'
            WHERE account_id=$account AND kind='message' AND own_id='' AND server_id=''
              AND origin_id='' AND fail_reason='' AND attachments LIKE '%p2p 1%'
              AND (attachments LIKE $urlMid OR attachments LIKE $urlLast)}
        return
    }

    # Retry: a failed upload back to uploading, its reason gone with it.
    method markUploading {jid ownId} {
        $db eval {UPDATE chat_message SET server_status='uploading', fail_reason='', fail_text=''
            WHERE account_id=$account AND chat_jid=$jid AND own_id != '' AND own_id=+$ownId AND server_status='failed'}
        return
    }

    # An upload a restart cut off was never sent (an HTTP PUT does not
    # resume): failed, and named so, in words too. A declined file offered
    # again (message ReofferDeclined) keeps its `declined`: a retry of it
    # is an offer again, never an upload (#38).
    method failStaleUploads {} {
        $db eval {UPDATE chat_message SET server_status='failed',
                fail_reason=CASE WHEN fail_reason='declined' THEN 'declined' ELSE 'upload' END,
                fail_text='interrupted by a restart'
            WHERE account_id=$account AND kind='message' AND server_status='uploading'}
        return
    }

    # The scheduled messages an earlier version held (scheduled_message,
    # https://ns.another.im/schedule/0, 1.1.4 to 1.3; removed in 1.4.0),
    # moved into the history once, as the messages they were, and the
    # table dropped. One its scheduler had released already is sent (its
    # copy, should it still come, is the row's by origin-id). Any other
    # never left, and no scheduler will send it now: it fails, never sent
    # on its own -- `upload` with its files' paths when one is not up
    # (retry_upload), else `delivery` (resend) -- its fail_text saying
    # why. Answers how many rows moved.
    method adoptScheduled {} {
        if {![Exists $db {SELECT 1 FROM sqlite_master
                WHERE type = 'table' AND name = 'scheduled_message'}]} { return 0 }
        set n 0
        $db transaction {
            foreach {chatJid oid state atUs msg} [$db eval {SELECT chat_jid, origin_id,
                    state, at_us, msg FROM scheduled_message WHERE account_id = $account
                    ORDER BY at_us}] {
                if {[catch {dict size $msg}]} continue
                set paths [dict getdef $msg _paths {}]
                foreach k {_paths _wirekey} { dict unset msg $k }
                dict set msg chat_jid $chatJid
                dict set msg origin_id $oid
                if {[dict getdef $msg own_id ""] eq ""} { dict set msg own_id $oid }
                if {![dict exists $msg timestamp]} { dict set msg timestamp $atUs }
                if {$state eq "released"} {
                    dict set msg timestamp $atUs
                    dict set msg server_status ""
                } else {
                    set up 1; set i 0; set atts {}
                    foreach att [dict getdef $msg attachments {}] {
                        if {[dict getdef $att url ""] eq ""} {
                            set up 0
                            if {[dict getdef $att path ""] eq ""} {
                                dict set att path [lindex $paths $i]
                            }
                        }
                        lappend atts $att
                        incr i
                    }
                    if {[llength $atts]} { dict set msg attachments $atts }
                    dict set msg server_status failed
                    dict set msg fail_reason [expr {$up ? "delivery" : "upload"}]
                    dict set msg fail_text "not sent: scheduled sending was removed"
                }
                if {[catch {$self store [list $msg]} err]} {
                    jlog warn "messagestore: a scheduled row of $chatJid not moved: $err"
                    continue
                }
                incr n
            }
            $db eval {DELETE FROM scheduled_message WHERE account_id = $account}
            if {![Exists $db {SELECT 1 FROM scheduled_message LIMIT 1}]} {
                $db eval {DROP TABLE scheduled_message}
            }
        }
        return $n
    }

    # Our rows whose file has not reached the server: `uploading`, or `failed`
    # and waiting for retry_upload. What a host that keeps the files it sent
    # (its outbox) must not remove, whatever else it clears; oldest first.
    method pendingUploads {} {
        Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND kind='message' AND own_id<>''
              AND server_status IN ('uploading', 'failed')
            ORDER BY timestamp}
    }

    # Flip pending -> '' for each own_id (SM ack). Returns {chat_jid timestamp} dicts.
    method confirmByOwnIds {ownIds} {
        set rows {}
        $db transaction {
            foreach oid $ownIds {
                if {$oid eq ""} continue
                foreach {chatJid ts} [$db eval {SELECT chat_jid, timestamp FROM chat_message
                        WHERE account_id=$account AND own_id != '' AND own_id=+$oid AND server_status='pending'}] {
                    lappend rows [dict create chat_jid $chatJid timestamp $ts]
                }
                $db eval {UPDATE chat_message SET server_status=''
                    WHERE account_id=$account AND own_id != '' AND own_id=+$oid AND server_status='pending'}
            }
        }
        return $rows
    }

    # The chats holding a pending row of ours with this own id (a stanza
    # the session refused after it was queued names no chat of its own).
    # By chat_message_pending: for the DISTINCT the planner walked the
    # account's key in chat order instead, every row of the account.
    method pendingChatsOf {ownId} {
        if {$ownId eq ""} { return {} }
        Hinted eval $db {SELECT DISTINCT chat_jid FROM chat_message INDEXED BY chat_message_pending
            WHERE account_id=$account AND own_id != '' AND own_id=+$ownId
              AND kind='message' AND server_status='pending'}
    }

    # Advance outgoing rows' remote_status from a XEP-0184/0333 marker.
    # Returns {chat_jid timestamp remote_status} dicts for every row that moved.
    # A read marker covers everything up to the row it names; a receipt only
    # the row itself; neither moves a row backwards. The id of a correction
    # of ours names the row it corrected (markerTargetTs).
    #
    # A failed row is passed by a read walk: a message that never left
    # (encrypt, upload, too large) is not read because a later one was. The
    # row the receipt or marker names reached the peer whatever failed it
    # (a bounce our server sent although the peer had it): its failure is
    # cleared back to acked (server_status ''), and its dict carries
    # `cleared 1`. $from: no row stamped before it moves (message.tcl
    # PmReaderFrom).
    method markRemoteStatus {chatJid targetId status {from 0}} {
        if {$targetId eq ""} { return {} }
        set rows {}
        $db transaction {
            set targetTs [$self markerTargetTs $chatJid $targetId]
            if {$targetTs eq "" || $targetTs < $from} { return {} }
            set from [Int $from]
            set rank [RemoteRank $status]
            if {$status eq "read"} {
                # Every send of ours up to the target, through the index of
                # those not read yet (OWN_UNREAD_INDEX, whose condition the
                # statement has to spell for SQLite to take it).
                set moved [$db eval {SELECT timestamp, remote_status, server_status FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND own_id != ''
                      AND remote_status != 'read' AND timestamp BETWEEN $from AND $targetTs
                    ORDER BY timestamp}]
            } else {
                set moved [$db eval {SELECT timestamp, remote_status, server_status FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND own_id != ''
                      AND timestamp = $targetTs AND remote_status != $status}]
            }
            foreach {ts current server} $moved {
                set cleared [expr {$server eq "failed" && $ts == $targetTs}]
                if {$server eq "failed" && !$cleared} continue
                if {$rank > [RemoteRank $current]} {
                    $db eval {UPDATE chat_message SET remote_status=$status
                        WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
                    if {$cleared} {
                        $db eval {UPDATE chat_message SET server_status='', fail_reason='', fail_text=''
                            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
                    }
                    lappend rows [dict create chat_jid $chatJid timestamp $ts remote_status $status \
                        cleared $cleared]
                }
            }
        }
        return $rows
    }

    # The stamp of our own message $targetId names in $chatJid, or "": by
    # its own id, else by its origin-id (DirectTargetTs), as a peer's
    # receipt or marker names it.
    method ownTargetTs {chatJid targetId} {
        if {$targetId eq ""} { return "" }
        set ts [One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND own_id != '' AND own_id=+$targetId ORDER BY +timestamp LIMIT 1}]
        if {$ts eq ""} {
            set ts [One $db {SELECT timestamp FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND origin_id != '' AND origin_id=$targetId AND own_id != ''
                ORDER BY +timestamp LIMIT 1}]
        }
        return $ts
    }

    # The stamp of our own message a peer's receipt or marker names: as
    # ownTargetTs finds it, else, for the id of a correction of it
    # (message_alias, filed where the correction was sent or seen), by the
    # id it corrected. A peer marks the newest message it holds by the id
    # its stanza came with, which for a corrected one is the correction's.
    method markerTargetTs {chatJid targetId} {
        set ts [$self ownTargetTs $chatJid $targetId]
        if {$ts ne "" || $targetId eq ""} { return $ts }
        set orig [One $db {SELECT target_id FROM message_alias
            WHERE account_id=$account AND chat_jid=$chatJid AND alias_id=$targetId}]
        if {$orig eq ""} { return "" }
        $self ownTargetTs $chatJid $orig
    }

    # The stamp of the newest message of ours in $chatJid, "" for none.
    # A chat with none is told so by chat_message_own_id first: the walk
    # down the chat's key below stops at our newest message, but with none
    # it read the whole chat, and a chat with no read point and nothing of
    # ours (a room only read) is asked again for every archive page
    # (message.tcl's read-point seeding).
    method newestOwnTs {chatJid} {
        if {![llength [Hinted eval $db {SELECT 1 FROM chat_message INDEXED BY chat_message_own_id
                WHERE account_id=$account AND chat_jid=$chatJid AND own_id != ''
                  AND kind='message' LIMIT 1}]]} {
            return ""
        }
        One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND own_id != '' ORDER BY timestamp DESC LIMIT 1}
    }

    # The newest message of ours in $chatJid at or after $sinceTs whose
    # remote_status is `read`, or "": a 1:1 peer's read point as the rows
    # alone tell it, for a chat read before its reader was kept (1.2.22).
    method newestReadOwnTs {chatJid {sinceTs 0}} {
        if {![string is entier -strict $sinceTs]} { set sinceTs 0 }
        One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND own_id != '' AND remote_status='read' AND timestamp >= $sinceTs
            ORDER BY timestamp DESC LIMIT 1}
    }

    # Whether $chatJid has a reader kept.
    method hasReader {chatJid} {
        $db exists {SELECT 1 FROM chat_reader WHERE account_id=$account AND chat_jid=$chatJid}
    }

    proc RemoteRank {status} {
        switch -- $status { read { return 2 } delivered { return 1 } default { return 0 } }
    }

    # --- Readers (XEP-0333 displayed markers: a room's occupants, and
    # since 1.2.22 a 1:1 chat's peer) ---------------------------------

    # A chat's reader $reader read up to the message at $ts: kept when it
    # moves the reader forward (a marker only moves forward, XEP-0333 §3),
    # the nick and real JID refreshed with it, and $readAt (the marker's
    # own time, microseconds; never later than now) as when it
    # moved. Answers the reader's row {reader nick real_jid timestamp
    # read_at} when it moved, else "".
    method noteReader {chatJid reader nick realJid ts {readAt 0}} {
        if {$reader eq "" || ![string is entier -strict $ts] || $ts <= 0} { return "" }
        set ts [Int $ts]
        set now [tacky::clock microseconds]
        set readAt [expr {[string is entier -strict $readAt] && $readAt > 0
            ? min([Int $readAt], $now) : $now}]
        set prev [One $db {SELECT read_ts FROM chat_reader
            WHERE account_id=$account AND chat_jid=$chatJid AND reader=$reader}]
        if {$prev ne "" && $ts <= $prev} { return "" }
        $db eval {INSERT OR REPLACE INTO chat_reader
            (account_id, chat_jid, reader, nick, real_jid, read_ts, read_at)
            VALUES ($account, $chatJid, $reader, $nick, $realJid, $ts, $readAt)}
        dict create reader $reader nick $nick real_jid $realJid timestamp $ts read_at $readAt
    }

    # The readers of a room, newest read first, as {reader nick real_jid
    # timestamp read_at}: every one with $sinceTs 0, else those whose read
    # point is at or past it (who read the message at $sinceTs). read_at is
    # 0 for an older reader row.
    method readers {chatJid {sinceTs 0}} {
        if {![string is entier -strict $sinceTs]} { set sinceTs 0 }
        set out {}
        $db eval {SELECT reader, nick, real_jid, read_ts, read_at FROM chat_reader
            WHERE account_id=$account AND chat_jid=$chatJid AND read_ts >= $sinceTs
            ORDER BY read_ts DESC, nick} {
            lappend out [dict create reader $reader nick $nick real_jid $real_jid \
                timestamp $read_ts read_at $read_at]
        }
        return $out
    }

    # Every send of ours in $chatJid up to the message at $ts read: a
    # room's `displayed` marker names the room's stanza-id of any message,
    # ours or not, and covers each of ours before it (markRemoteStatus
    # finds the target by our own ids, which a room's marker does not use).
    # Returns the rows that moved, as markRemoteStatus does.
    method markReadUpTo {chatJid ts} {
        if {![string is entier -strict $ts] || $ts <= 0} { return {} }
        set ts [Int $ts]
        set rows {}
        $db transaction {
            # A failed row of ours never reached the room (markRemoteStatus).
            set moved [$db eval {SELECT timestamp FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND own_id != ''
                  AND remote_status != 'read' AND timestamp BETWEEN 0 AND $ts
                  AND server_status != 'failed'
                ORDER BY timestamp}]
            foreach t $moved {
                $db eval {UPDATE chat_message SET remote_status='read'
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$t}
                lappend rows [dict create chat_jid $chatJid timestamp $t remote_status read]
            }
        }
        return $rows
    }

    # --- Own read watermark ----------------------------------------

    method ownRead {chatJid} {
        lassign [$db eval {SELECT read_ts, read_id FROM chat_own_read
            WHERE account_id=$account AND chat_jid=$chatJid}] readTs readId
        if {$readTs eq ""} { set readTs 0 }
        dict create read_ts $readTs read_id $readId
    }

    method markOwnRead {chatJid ts} {
        if {![string is entier -strict $ts] || $ts <= 0} { return 0 }
        set ts [Int $ts]
        set moved 0
        set started {}
        $db transaction {
            set prev [One $db {SELECT read_ts FROM chat_own_read
                WHERE account_id=$account AND chat_jid=$chatJid}]
            if {$prev ne "" && $ts <= $prev} { return 0 }
            set refId [One $db {SELECT CASE WHEN server_id != '' THEN server_id ELSE origin_id END
                FROM chat_message WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}]
            $db eval {INSERT OR REPLACE INTO chat_own_read(account_id, chat_jid, read_ts, read_id)
                VALUES ($account, $chatJid, $ts, $refId)}
            set moved 1
            # XEP-0466: a received message's countdown starts once it is
            # displayed (here, or on another device of ours).
            set now [tacky::clock microseconds]
            set started [$db eval {SELECT timestamp FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND eph_ttl != 0
                  AND eph_expires = 0 AND timestamp <= $ts AND own_id = ''}]
            if {[llength $started]} {
                $db eval {UPDATE chat_message SET eph_expires = $now + eph_ttl * 1000000
                    WHERE account_id=$account AND chat_jid=$chatJid AND eph_ttl != 0
                      AND eph_expires = 0 AND timestamp <= $ts AND own_id = ''}
            }
        }
        if {[llength $started] && $options(-client) ne ""} {
            $options(-client) bus publish messagestore:<EphemeralStarted> \
                -jid $chatJid -timestamps $started
        }
        return $moved
    }

    # What another device of ours handed over was read there: the read
    # mark moves up to $ts, the newest row kept, but never past a message
    # that reached this device itself and is unread -- that one was not
    # handed over, and neither it nor what follows it is read by this
    # (history.tcl Tell, review L1). A row that is never unread
    # (a notice, a call, a retraction, a caption's attached row; unreadTally's
    # filter) does not stop it (review r13p2 L4). Answers markOwnRead's.
    method markTransferredRead {chatJid ts} {
        if {![string is entier -strict $ts] || $ts <= 0} { return 0 }
        set ts [Int $ts]
        set prev [dict get [$self ownRead $chatJid] read_ts]
        set first [One $db {SELECT MIN(timestamp) FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND attached_ts=0 AND call='' AND own_id='' AND retracted=0
              AND unreadable='' AND notice='' AND transferred_from=0 AND timestamp > $prev}]
        # A live one this device cannot read, and was not handed, stops it too.
        set live [lindex [lsort -integer [$self LiveUnread $chatJid $prev]] 0]
        if {$live ne "" && ($first eq "" || $live < $first)} { set first $live }
        if {$first ne "" && $first <= $ts} {
            set ts [One $db {SELECT MAX(timestamp) FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp < $first}]
            if {$ts eq ""} { return 0 }
        }
        $self markOwnRead $chatJid $ts
    }

    # --- XEP-0466 expiry (ephemeral.tcl) -------------------------------------

    # A gateway's chat (ephemeral fromSend): its received rows still
    # waiting for a display count from their stamps now. Answers their
    # stamps.
    method ephemeralFromStamp {chatJid} {
        set started {}
        $db transaction {
            set started [$db eval {SELECT timestamp FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND eph_ttl != 0
                  AND eph_expires = 0 AND own_id = ''}]
            $db eval {UPDATE chat_message SET eph_expires = timestamp + eph_ttl * 1000000
                WHERE account_id=$account AND chat_jid=$chatJid AND eph_ttl != 0
                  AND eph_expires = 0 AND own_id = ''}
        }
        return $started
    }

    # The soonest end of a running countdown in microseconds, "" for none.
    # With `preserve_history` on an ended row is retracted, not deleted
    # (expireRow), so a retracted row's end is no longer waited for: the
    # statement says `retracted = 0` itself then, which chat_message_eph_live
    # serves (storage.tcl EPHEMERAL_INDEX).
    method ephemeralNext {} {
        if {[$self preserving]} {
            return [Hinted onecolumn $db {SELECT MIN(eph_expires)
                FROM chat_message INDEXED BY chat_message_eph_live
                WHERE account_id=$account AND eph_expires != 0 AND retracted = 0}]
        }
        One $db {SELECT MIN(eph_expires) FROM chat_message
            WHERE account_id=$account AND eph_expires != 0}
    }

    # The rows whose countdown ended by $now, as {chat_jid timestamp id}
    # triples, oldest end first; id the one a host names it by (the
    # server's, else the origin-id, else ours).
    method ephemeralDue {now} {
        set now [Int $now]
        set out {}
        set body {
            set id [if {$r(server_id) ne ""} {string cat $r(server_id)
                } elseif {$r(origin_id) ne ""} {string cat $r(origin_id)
                } else {string cat $r(own_id)}]
            lappend out [list $r(chat_jid) $r(timestamp) $id]
        }
        # As ephemeralNext: the live rows' index when ended ones stay.
        if {[$self preserving]} {
            Hinted eval $db {SELECT chat_jid, timestamp, server_id, origin_id, own_id
                FROM chat_message INDEXED BY chat_message_eph_live
                WHERE account_id=$account AND eph_expires != 0 AND retracted = 0
                  AND eph_expires <= $now
                ORDER BY eph_expires} r $body
        } else {
            $db eval {SELECT chat_jid, timestamp, server_id, origin_id, own_id FROM chat_message
                WHERE account_id=$account AND eph_expires != 0 AND eph_expires <= $now
                ORDER BY eph_expires} r $body
        }
        return $out
    }

    # The end of the row at $ts (XEP-0466). It obeys `preserve_history`:
    # on (the default) no message is
    # deleted by a timer, the row is retracted as a retraction is (what it
    # said kept as its history, the retraction last, stamped with its end)
    # and keeps its ttl and expires_at, by which a host words it as
    # disappeared rather than retracted;
    # answers {row R urls {} kept 1}. Off, it is deleted for good as
    # XEP-0466 has it ("after which a message MUST be discarded"): the row,
    # its revisions, the reactions, votes, patches and aliases that name
    # it, an archived copy of it; answers {row R urls U}, the row as it
    # was and the urls of its files that no live row still shows, for
    # message.tcl UncacheUrls. "" when there was no such row.
    method expireRow {chatJid ts} {
        set ts [Int $ts]
        set row [$self rowAt $chatJid $ts]
        if {$row eq ""} { return "" }
        if {[$self preserving]} {
            if {[dict get $row retracted] != 0} { return "" }
            set at [dict get $row eph_expires]
            if {![string is entier -strict $at] || $at <= 0} { set at [tacky::clock microseconds] }
            if {[$self applyRetractAt $chatJid $ts $at] eq ""} { return "" }
            return [dict create row $row urls {} kept 1]
        }
        set ids [RowWireIds $db $account $row]
        $db transaction {
            set urls [$self DropRow $chatJid $row]
            # The ids it went by, kept a while (the newest MaxGoneIds of the
            # chat): a correction, retraction, reaction or vote that names
            # it after its end is dropped, not held as a pending patch for
            # good with the content the end was to take (addPendingPatch).
            if {[llength $ids]} {
                set key gone:$chatJid
                set gone [$db onecolumn {SELECT value FROM module_state
                    WHERE account_id=$account AND module='ephemeral' AND key=$key}]
                set gone [if {$gone ne ""} {encoding convertfrom utf-8 $gone}]
                if {[catch {llength $gone}]} { set gone {} }
                set gone [lrange [concat $gone $ids] end-[expr {$MaxGoneIds - 1}] end]
                set value [encoding convertto utf-8 $gone]
                $db eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value)
                    VALUES ($account, 'ephemeral', $key, @value)}
            }
        }
        set out [$self UnshownUrls $urls]
        $self Scrub
        return [list row $row urls $out]
    }

    # The id a stored message's sender gave its stanza, as the wire has it:
    # what a copy's origin-id (or @id) is held against. A Matrix or Megolm
    # row's origin_id is its event's id, "$..." (matrix.tcl): the stanza's
    # own is its wire_id, which every incoming one of a 1:1 has. It is never
    # made by taking the "$" off: a Matrix server's event id is no stanza's,
    # with it or without.
    proc SentId {originId wireId} {
        if {[string index $originId 0] eq "\$" && $wireId ne ""} { return $wireId }
        return $originId
    }

    # The wire ids a row dict goes by: its server_id, origin_id and own_id,
    # those it has, and the id attribute it came with where that is none of
    # them (wire_id, which a row dict does not carry: read while the row is
    # stored).
    proc RowWireIds {db account row} {
        set ids {}
        foreach k {server_id origin_id own_id} {
            if {[dict get $row $k] ne ""} { lappend ids [dict get $row $k] }
        }
        set chatJid [dict get $row chat_jid]
        set ts [Int [dict get $row timestamp]]
        set wid [One $db {SELECT wire_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}]
        if {$wid ne ""} { lappend ids $wid }
        return $ids
    }

    # Delete the message row $row (a column dict, rowAt's) for good, in the
    # caller's transaction: the row, its revisions, an archived copy of it,
    # the reactions, votes, patches and aliases that name it and, for a
    # WebXDC app, its state. Answers
    # the urls of the files it and its revisions named (UnshownUrls says
    # which no live row still shows). expireRow's and deleteRows'.
    method DropRow {chatJid row} {
        set ts [Int [dict get $row timestamp]]
        set ids [RowWireIds $db $account $row]
        set urls {}
        $db eval {DELETE FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
        $db eval {SELECT attachments AS atts FROM message_revision
            WHERE account_id=$account AND chat_jid=$chatJid AND target_ts=$ts
              AND attachments != ''} {
            foreach a $atts { lappend urls [dict getdef $a url ""] }
        }
        $db eval {DELETE FROM message_revision WHERE account_id=$account
            AND chat_jid=$chatJid AND target_ts=$ts}
        $db eval {DELETE FROM message_archive WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
        foreach id $ids {
            $db eval {DELETE FROM message_reaction WHERE account_id=$account
                AND chat_jid=$chatJid AND target_id=$id}
            $db eval {DELETE FROM message_patch WHERE account_id=$account
                AND chat_jid=$chatJid AND target_id=$id}
            $db eval {DELETE FROM message_alias WHERE account_id=$account
                AND chat_jid=$chatJid AND (target_id=$id OR alias_id=$id)}
        }
        # A WebXDC app (XEP-0491, webxdc.tcl): its instance is the row's
        # thread, its state the updates filed under it, which go with it
        # unless another row of the chat is the same app.
        set app [dict get $row thread]
        if {$app ne "" && "webxdc" in [dict get $row media]
                && ![$db exists {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND thread=$app AND kind='message'
                    AND instr(media, 'webxdc') > 0}]} {
            $db eval {DELETE FROM webxdc_update WHERE account_id=$account
                AND chat_jid=$chatJid AND instance=$app}
            $db eval {DELETE FROM webxdc_instance WHERE account_id=$account
                AND chat_jid=$chatJid AND instance=$app}
        }
        foreach a [dict get $row attachments] { lappend urls [dict getdef $a url ""] }
        return $urls
    }

    # Of $urls, those no live row of the account shows, once each, sorted.
    # Up to $few are asked one by one (showsUrl, which finds a url inside a
    # longer one too); more -- a large delete's, or any purgeKept's, which
    # passes 0 -- in one pass over the account's rows with files, each
    # attachment's values looked up among them (a value equal to the url),
    # attachment's values looked up among them (a value equal to the url),
    # rather than a query per url over the whole account.
    method UnshownUrls {urls {few 8}} {
        set cand {}
        foreach u $urls { if {$u ne ""} { dict set cand $u 1 } }
        if {[dict size $cand] <= $few} {
            set out {}
            foreach u [lsort [dict keys $cand]] {
                if {![$self showsUrl $u]} { lappend out $u }
            }
            return $out
        }
        $db eval {SELECT attachments AS atts FROM chat_message WHERE account_id=$account
                AND retracted=0 AND attachments != ''} {
            if {[catch {
                foreach a $atts {
                    foreach v [dict values $a] {
                        if {[dict exists $cand $v]} { dict unset cand $v }
                    }
                }
            }]} {
                # A column that is no list of dicts: what it names, as
                # showsUrl's instr would find it.
                foreach u [dict keys $cand] {
                    if {[string first $u $atts] >= 0} { dict unset cand $u }
                }
            }
            if {![dict size $cand]} break
        }
        lsort [dict keys $cand]
    }

    # Newest unread past $floorTs, newest first, as {timestamp mention
    # from_jid body attachments silent origin_id server_id spoiler
    # spoiler_hint spans key_changed}.
    # A row another device of ours handed over (transferred_from) was read
    # there and never alerts here, though it may stand above the read mark
    # (markTransferredRead stops below a live unread message).
    method unreadTail {chatJid floorTs limit} {
        set floorTs [Int $floorTs]
        set limit [Int $limit]
        set out {}
        $db eval [string map [list THREAD_READ [ThreadReadSql chat_message]] {SELECT timestamp, mentions_me, from_jid, body, attachments, silent, origin_id, server_id,
                spoiler, spoiler_hint, spans, fail_reason FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND attached_ts=0 AND call=''
              AND own_id='' AND retracted=0 AND unreadable='' AND notice='' AND transferred_from=0
              AND timestamp > $floorTs
              AND timestamp > COALESCE((SELECT read_ts FROM chat_own_read
                                        WHERE account_id=$account AND chat_jid=$chatJid), 0)
              AND THREAD_READ
            ORDER BY timestamp DESC LIMIT $limit}] r {
            lappend out [list $r(timestamp) $r(mentions_me) $r(from_jid) $r(body) $r(attachments) $r(silent) \
                $r(origin_id) $r(server_id) $r(spoiler) $r(spoiler_hint) $r(spans) \
                [expr {$r(fail_reason) eq $KEY_CHANGED}]]
        }
        return $out
    }

    # The tallies unreadTally counted, kept on the connection (TEMP: in
    # memory, gone with it, nothing of it in the store) and right through
    # every write whoever makes it: a message that counts moves its chat's
    # by one; any other change a tally may hang on -- a row's columns the
    # count reads, a row gone or moved, the read point, a thread's own, what
    # a run counts -- drops the chat's, and the next question counts anew. A
    # transaction rolled back takes its changes here back with it. Counting
    # at each message of a room of 40,000 unread took 76 ms a message. One
    # that found fewer than TallyKeptFrom is not kept: it is counted sooner
    # than written down.
    #
    # A trigger sees its own connection alone. One process holds a profile
    # (client.tcl, the profile lock), and in it an account's messages are
    # written over its client's connection; but a store opened beside that,
    # by a host or an older build, is not kept out by SQLite: another
    # connection's commit changes data_version, and every tally goes.
    typevariable TallyKeptFrom 100
    variable TallyVersion ""
    proc KeepTallies {db} {
        $db eval {CREATE TEMP TABLE IF NOT EXISTS unread_tally (
            account_id INTEGER NOT NULL, chat_jid TEXT NOT NULL, read_ts INTEGER NOT NULL,
            unread INTEGER NOT NULL, mentions INTEGER NOT NULL, again INTEGER NOT NULL,
            PRIMARY KEY (account_id, chat_jid)) WITHOUT ROWID}
        # A new row that counts, by unreadTally's conditions.
        $db eval [string map [list THREAD_READ [ThreadReadSql new]] {
            CREATE TEMP TRIGGER IF NOT EXISTS unread_tally_new AFTER INSERT ON main.chat_message
            WHEN new.kind='message' AND new.attached_ts=0 AND new.call='' AND new.own_id=''
                AND new.retracted=0 AND new.unreadable='' AND new.notice='' AND new.transferred_from=0
                AND new.unread_again='' BEGIN
                UPDATE unread_tally SET unread = unread + 1, mentions = mentions + new.mentions_me
                    WHERE account_id = new.account_id AND chat_jid = new.chat_jid
                      AND new.timestamp > read_ts AND THREAD_READ;
            END}]
        foreach {name event drop} {
            odd {INSERT ON main.chat_message
                WHEN new.unreadable_live != 0 OR new.unread_again != ''} new
            changed {UPDATE OF account_id, chat_jid, timestamp, kind, attached_ts, call, own_id, retracted,
                unreadable, unreadable_live, notice, transferred_from, mentions_me, thread, unread_again
                ON main.chat_message} {old new}
            gone {DELETE ON main.chat_message WHEN old.kind='message'} old
            read {INSERT ON main.chat_own_read} new
            reread {UPDATE ON main.chat_own_read} {old new}
            unread {DELETE ON main.chat_own_read} old
            counted {INSERT ON main.chat_unreadable_msg WHEN new.live != 0} new
            recounted {UPDATE ON main.chat_unreadable_msg} {old new}
            uncounted {DELETE ON main.chat_unreadable_msg WHEN old.live != 0} old
        } {
            set body ""
            foreach row $drop {
                append body "DELETE FROM unread_tally WHERE account_id = $row.account_id AND chat_jid = $row.chat_jid; "
            }
            $db eval "CREATE TEMP TRIGGER IF NOT EXISTS unread_tally_$name AFTER $event BEGIN $body END"
        }
        # A thread read alone, whose key names its chat and the thread.
        foreach {name event row} {thread INSERT new rethread UPDATE new unthread DELETE old} {
            $db eval "CREATE TEMP TRIGGER IF NOT EXISTS unread_tally_$name AFTER $event ON main.module_state
                WHEN $row.module = 'thread_read' BEGIN
                DELETE FROM unread_tally WHERE account_id = $row.account_id
                    AND chat_jid = substr($row.key, 1, instr($row.key, char(10)) - 1); END"
        }
    }

    # {unread N mentions M again A} of a chat: the one kept (KeepTallies),
    # else counted.
    method unreadTally {chatJid} {
        set version [$db onecolumn {PRAGMA data_version}]
        if {$version ne $TallyVersion} {
            set TallyVersion $version
            if {[$db exists {SELECT 1 FROM unread_tally}]} { $db eval {DELETE FROM unread_tally} }
        }
        set kept [$db eval {SELECT unread, mentions, again FROM unread_tally
            WHERE account_id=$account AND chat_jid=$chatJid}]
        if {[llength $kept]} {
            lassign $kept unread mentions again
            return [list unread $unread mentions $mentions again $again]
        }
        set tally [$self CountUnread $chatJid]
        dict with tally {}
        if {$unread < $TallyKeptFrom} { return $tally }
        $db eval {INSERT OR REPLACE INTO unread_tally (account_id, chat_jid, read_ts, unread, mentions, again)
            VALUES ($account, $chatJid, COALESCE((SELECT read_ts FROM chat_own_read
                WHERE account_id=$account AND chat_jid=$chatJid), 0), $unread, $mentions, $again)}
        return $tally
    }

    # A handed-over row is not counted, as unreadTail does not alert for
    # it: the badge and the alerts agree.
    method CountUnread {chatJid} {
        lassign [$db eval [string map [list THREAD_READ [ThreadReadSql chat_message]] {SELECT COUNT(*), COALESCE(SUM(mentions_me=1),0) FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND attached_ts=0 AND call=''
              AND own_id='' AND retracted=0 AND unreadable='' AND notice='' AND transferred_from=0
              AND timestamp > COALESCE((SELECT read_ts FROM chat_own_read
                                        WHERE account_id=$account AND chat_jid=$chatJid), 0)
              AND THREAD_READ}]] \
            unread mentions
        # The rows a correction made unread again (unread_again), each at
        # or below the read point: counted among the unread, and among the
        # mentions those a correction named us in (`mention`) alone.
        lassign [$self unreadAgainTally $chatJid] again againMentions
        set read [dict get [$self ownRead $chatJid] read_ts]
        incr unread [llength [$self LiveUnread $chatJid $read]]
        list unread [expr {$unread + $again}] mentions [expr {$mentions + $againMentions}] again $again
    }

    # --- live unreadable ones -------------------------------------------
    # An OMEMO message this device cannot read (not_for_us, crypto) that came
    # live in a 1:1 chat is unread like any other and can be its chat's
    # preview (message.tcl CountsUnreadable; the app's issue #271). The mark
    # is on the message: chat_message.unreadable_live of a placeholder,
    # chat_unreadable_msg.live of one a run counts. So whatever takes the
    # message out (a readable copy, another device's, a clear) takes it out
    # of the count, and a run's other messages, an archive's, never count.

    # The SELECT of them all as chat_jid, ts; $cond adds to both WHEREs.
    proc LiveSql {{cond ""}} {
        string map [list COND $cond] {SELECT chat_jid, timestamp AS ts
                FROM chat_message INDEXED BY chat_message_unreadable_live
                WHERE account_id=$account AND kind='message' AND unreadable_live=1
                  AND unreadable IN ('not_for_us', 'crypto') AND retracted=0 COND
            UNION ALL SELECT chat_jid, timestamp AS ts FROM chat_unreadable_msg
                WHERE account_id=$account AND live=1 COND}
    }

    # The message a run of $chatJid counts by $serverId came live after all,
    # its archive copy ahead of it: 1 when it is marked so now.
    method countedLive {chatJid serverId} {
        if {$serverId eq ""} { return 0 }
        $db eval {UPDATE chat_unreadable_msg SET live=1 WHERE account_id=$account
            AND chat_jid=$chatJid AND server_id != '' AND server_id=$serverId AND live=0}
        expr {[$db changes] > 0}
    }

    # The stamps of $chatJid's past $fromTs.
    method LiveUnread {chatJid fromTs} {
        set fromTs [Int $fromTs]
        Hinted eval $db "SELECT ts FROM ([LiveSql {AND chat_jid=$chatJid AND timestamp > $fromTs}])"
    }

    # The newest of $chatJid as {ts rowTs}: its own stamp, and that of the
    # row that shows it (itself, or its day's run); "" for none.
    method liveUnreadable {chatJid} {
        set ts [Hinted onecolumn $db "SELECT MAX(ts) FROM ([LiveSql {AND chat_jid=$chatJid}])"]
        if {$ts eq ""} { return "" }
        if {[Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND timestamp=$ts AND kind='message'
                AND unreadable IN ('not_for_us', 'crypto')}]} { return [list $ts $ts] }
        set run [$self runOf $chatJid $ts]
        if {$run eq ""} { return "" }
        list $ts [dict get $run timestamp]
    }

    # chat_jid -> liveUnreadable, for every chat that has one.
    method liveUnreadables {} {
        set out {}
        foreach chat [Hinted eval $db "SELECT DISTINCT chat_jid FROM ([LiveSql])"] {
            set live [$self liveUnreadable $chat]
            if {$live ne ""} { dict set out $chat $live }
        }
        return $out
    }

    # --- Unread again (docs/corrections.md) -----------------
    # A message already read that a peer's correction changed late or much
    # is unread again here: a set of rows beside the linear read point,
    # which does not move. Kept on the row (chat_message.unread_again, the
    # reason), read off its own index (chat_message_unread_again).

    # How many rows of $chatJid are unread again, as {rows mentions}: those
    # at or below the read point (one above it is unread anyway and counted
    # there), and of them those a correction named us in (`mention`).
    method unreadAgainTally {chatJid} {
        $db eval {SELECT COUNT(*), COALESCE(SUM(unread_again='mention'),0) FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND unread_again != ''
              AND kind='message' AND retracted=0
              AND timestamp <= COALESCE((SELECT read_ts FROM chat_own_read
                                         WHERE account_id=$account AND chat_jid=$chatJid), 0)}
    }

    # The oldest row of $chatJid that is unread again, as {id timestamp},
    # or "": where a view opens, as on the first unread.
    method firstUnreadAgain {chatJid} {
        $db eval {SELECT id, timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND unread_again != ''
              AND kind='message' AND retracted=0
              AND timestamp <= COALESCE((SELECT read_ts FROM chat_own_read
                                         WHERE account_id=$account AND chat_jid=$chatJid), 0)
            ORDER BY timestamp LIMIT 1}
    }

    # Make the row at $ts unread again for $reason (`mention`, `late`,
    # `changed`, or `waited`: message.tcl KeepUnread); 1 when it was not so already, or is a mention now where it
    # was unread again for another reason. Only a peer's message that is
    # stored, not retracted, and at or below the read point: one above it
    # is unread already.
    method setUnreadAgain {chatJid ts reason} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unread_again=$reason
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND own_id='' AND retracted=0
              AND (unread_again='' OR ($reason='mention' AND unread_again != 'mention'))
              AND timestamp <= COALESCE((SELECT read_ts FROM chat_own_read
                                         WHERE account_id=$account AND chat_jid=$chatJid), 0)}
        expr {[$db changes] > 0}
    }

    # The row at $ts, unread again as a `mention`, names us no more: unread
    # again for $reason (`late` or `changed`) from now on, or "" for read.
    method lowerUnreadAgain {chatJid ts reason} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unread_again=$reason
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND unread_again='mention'}
    }

    # Whether the row at $ts names us (mentions_me), as a correction of it
    # says (message.tcl ApplyEditVerdict); 1 when that changed it.
    method setMentionsMe {chatJid ts value} {
        set ts [Int $ts]
        set value [expr {$value ? 1 : 0}]
        $db eval {UPDATE chat_message SET mentions_me=$value
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND mentions_me != $value}
        expr {[$db changes] > 0}
    }

    # The row at $ts was read again: 1 when it was unread again.
    method clearUnreadAgain {chatJid ts} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unread_again=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND unread_again != ''}
        expr {[$db changes] > 0}
    }

    # Each chat's count of rows unread again, and of them those that are a
    # mention: {chat {N M} ..}, the chats with none left out.
    method unreadAgainCounts {} {
        set out {}
        Hinted eval $db {SELECT m.chat_jid AS chat_jid, COUNT(*) AS n,
                COALESCE(SUM(m.unread_again='mention'),0) AS m
            FROM chat_message m INDEXED BY chat_message_unread_again
            WHERE m.account_id=$account AND m.unread_again != '' AND m.kind='message'
              AND m.retracted=0
              AND m.timestamp <= COALESCE((SELECT read_ts FROM chat_own_read
                                           WHERE account_id=$account AND chat_jid=m.chat_jid), 0)
            GROUP BY m.chat_jid} r {
            dict set out $r(chat_jid) [list $r(n) $r(m)]
        }
        return $out
    }

    method unreadCount {chatJid} {
        dict get [$self unreadTally $chatJid] unread
    }

    # Chat by chat down the primary key (lastMessages' walk), each chat's
    # unread rows counted from its read mark on in chat_message_unread: a
    # join of the whole index to the read marks read every peer message of
    # the account at each `chatlist get` (10.9 ms at 60,000 rows), where
    # this reads the chats and their unread rows alone. CROSS JOIN keeps
    # the chats the outer loop.
    method unreadTallies {} {
        set tallies {}
        # A lookup per unread row, for an account that read a thread alone.
        set threadRead [expr {[$db exists {SELECT 1 FROM module_state
            WHERE account_id=$account AND module='thread_read'}] ? [ThreadReadSql m] : 1}]
        Hinted eval $db [string map [list THREAD_READ $threadRead] {WITH RECURSIVE chats(jid) AS (
                    SELECT MIN(chat_jid) FROM chat_message WHERE account_id=$account
                    UNION ALL
                    SELECT (SELECT MIN(chat_jid) FROM chat_message
                            WHERE account_id=$account AND chat_jid > chats.jid)
                        FROM chats WHERE chats.jid IS NOT NULL)
            SELECT m.chat_jid AS chat_jid, COUNT(*) AS unread,
                    COALESCE(SUM(m.mentions_me=1),0) AS mentions
            FROM chats c CROSS JOIN chat_message m INDEXED BY chat_message_unread
            WHERE c.jid IS NOT NULL AND m.account_id=$account AND m.chat_jid=c.jid
              AND m.kind='message' AND m.attached_ts=0 AND m.call='' AND m.own_id='' AND m.retracted=0
              AND m.unreadable='' AND m.notice='' AND m.transferred_from=0
              AND m.timestamp > COALESCE((SELECT read_ts FROM chat_own_read
                                          WHERE account_id=$account AND chat_jid=c.jid), 0)
              AND THREAD_READ
            GROUP BY m.chat_jid}] r {
            dict set tallies $r(chat_jid) [list unread $r(unread) mentions $r(mentions) again 0]
        }
        Hinted eval $db "SELECT l.chat_jid AS chat, COUNT(*) AS n FROM ([LiveSql]) l
            WHERE l.ts > COALESCE((SELECT read_ts FROM chat_own_read
                                   WHERE account_id=\$account AND chat_jid=l.chat_jid), 0)
            GROUP BY l.chat_jid" r {
            set t [dict getdef $tallies $r(chat) {unread 0 mentions 0 again 0}]
            dict incr t unread $r(n)
            dict set tallies $r(chat) $t
        }
        dict for {jid nm} [$self unreadAgainCounts] {
            lassign $nm n m
            set t [dict getdef $tallies $jid {unread 0 mentions 0}]
            dict set tallies $jid [list unread [expr {[dict get $t unread] + $n}] \
                mentions [expr {[dict get $t mentions] + $m}] again $n]
        }
        return $tallies
    }

    method unreadCounts {} {
        set counts {}
        dict for {jid tally} [$self unreadTallies] {
            dict set counts $jid [dict get $tally unread]
        }
        return $counts
    }

    method mentionAt {chatJid ts} {
        set ts [Int $ts]
        set n [One $db {SELECT mentions_me FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}]
        expr {$n eq "" ? 0 : $n}
    }

    method mentionCount {chatJid} {
        dict get [$self unreadTally $chatJid] mentions
    }

    method mentionCounts {} {
        set counts {}
        dict for {jid tally} [$self unreadTallies] {
            set n [dict get $tally mentions]
            if {$n > 0} { dict set counts $jid $n }
        }
        return $counts
    }

    # --- Notification policy ---------------------------------------

    # {muted mentions}; without an override rooms start muted, 1:1 chats do not.
    method notifyPolicy {chatJid} {
        set res [dict create \
            muted [expr {[string match {*\?join} $chatJid] ? 1 : 0}] mentions 1]
        lassign [$db eval {SELECT muted, mentions FROM chat_notify
            WHERE account_id=$account AND chat_jid=$chatJid}] muted mentions
        if {$muted ne ""} {
            dict set res muted $muted
            dict set res mentions $mentions
        }
        return $res
    }

    # The chats with an override.
    method notifyChats {} {
        $db eval {SELECT chat_jid FROM chat_notify WHERE account_id=$account}
    }

    method setNotifyPolicy {chatJid muted mentions} {
        set muted [expr {$muted ? 1 : 0}]
        set mentions [expr {$mentions ? 1 : 0}]
        $db eval {INSERT OR REPLACE INTO chat_notify(account_id, chat_jid, muted, mentions)
            VALUES ($account, $chatJid, $muted, $mentions)}
        return
    }

    method dropNotifyPolicy {chatJid} {
        $db eval {DELETE FROM chat_notify WHERE account_id=$account AND chat_jid=$chatJid}
        return
    }

    # --- Last writer wins, across two clocks ------------------------
    # A correction's or reaction's time is the server's (the archive's
    # stamp, or a <delay/> message.tcl trusts) or ours (our own action, or a
    # live stanza with no stamp), and the two clocks can be minutes apart:
    # with the server's ahead, room history replayed on join or an archive
    # catch-up would read as newer than what we did since, with ours ahead
    # what another device did after us as older. So times are compared on
    # the same clock only. A local one came live, in the server's order, or
    # is our own doing: it is the newest. A server one against a local one
    # is newer only past the local one's mark, the newest server stamp its
    # chat had shown when it was taken. That can let an older archived patch
    # through over a live one; the archive holds the newer too, which a
    # forward walk brings later and which wins on stamps. Patches held for a
    # target not stored yet keep arrival order (takePendingPatches, by seq).

    # Whether a patch at $inTs on $inClock replaces one held at $heldTs
    # ("" or 0: none held) on $heldClock ('' from before the clock was
    # kept, read as local) with mark $heldAfter. Two server stamps that tie
    # go to the incoming one when $tieWins says it came after the other in
    # the archive's order (message.tcl EditTieWins).
    #
    # A third clock, `signed`: a signed OpenPGP message's own time, its
    # author's word (message.tcl ParsePatch). It says when the patch was
    # made however and whenever it came, so one is weighed by it against
    # whatever is held, and what else comes from the archive against it.
    proc PatchWins {inTs inClock heldTs heldClock heldAfter {tieWins 0}} {
        if {$heldTs eq "" || $heldTs == 0} { return 1 }
        if {$inClock eq "signed" || ($heldClock eq "signed" && $inClock eq "server")} {
            return [expr {$inTs > $heldTs || ($tieWins && $inTs == $heldTs)}]
        }
        if {$inClock ne "server"} { return 1 }
        if {$heldClock eq "server"} {
            return [expr {$inTs > $heldTs || ($tieWins && $inTs == $heldTs)}]
        }
        expr {$inTs > ($heldAfter eq "" ? 0 : $heldAfter)}
    }

    # The newest message row's stamp of $chatJid at or after $lo and before
    # $hi, "" for none (message.tcl SecondStamp).
    method newestTsBetween {chatJid lo hi} {
        if {![string is entier -strict $lo] || ![string is entier -strict $hi]} { return "" }
        One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND timestamp >= $lo AND timestamp < $hi ORDER BY timestamp DESC LIMIT 1}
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

    # The mark a patch on $clock is stored with: the chat's for a local
    # one, 0 for a server one (its stamp says when it was).
    method PatchAfter {chatJid clock} {
        $self FlushMarks
        if {$clock eq "server"} { return 0 }
        set mark [One $db {SELECT ts FROM chat_archive_mark
            WHERE account_id=$account AND chat_jid=$chatJid}]
        expr {$mark eq "" ? 0 : $mark}
    }

    # --- Reactions (XEP-0444) --------------------------------------

    # One reactor's whole current set, last writer wins by $ts. Answers the
    # target's stored timestamp, or "" when the reaction was stale or its
    # target is not stored (it is kept for when the target arrives).
    #
    # One reactor has one set per message, whichever of the message's ids
    # it named it by: a sender citing it once by origin-id and once by
    # stanza-id (or by a correction's id, message_alias) replaces its own
    # earlier set rather than adding a second. So the set is filed under the
    # id given (the original's, for a correction's), and every set of this
    # reactor filed under another id of the same message is weighed against
    # it and removed.
    #
    # $clock is the clock $ts is on, `server` or `local`, and the sets are
    # weighed by PatchWins.
    # A reactor known by more ids than $senderId (a room that gave everybody
    # new occupant ids) has one set too: $same are the others, and our own
    # sets are ours by is_own, whatever id they went under.
    #
    # $seal is who sealed the set (the column's words): the JID whose device
    # did, by its envelope, `-` for a clear one, "" not known. A clear one
    # the server can write itself, so (since 1.5.0-rc2) whatever the order
    # they come in a sealed set replaces a clear one, a clear one never a
    # sealed one, and a sealed one only one the same JID sealed: a room says
    # whose an occupant id is, an envelope who wrote it. Sets of one kind
    # are weighed by their time. $here 1 is what the user does on this
    # device, which replaces any.
    method applyReaction {chatJid targetId senderId senderLabel isOwn emojis ts {clock server} {same {}} {seal ""} {here 0}} {
        if {$targetId eq "" || $senderId eq ""} { return "" }
        # Nor a reaction to one whose end has passed (L8).
        if {[$self expired $chatJid $targetId]} { return "" }
        # Nor to one the user deleted here (deleteRows), a poll's vote
        # among them: what they asked to delete gets no new part.
        if {[$self deletedId $chatJid $targetId]} { return "" }
        set ts [Int $ts]
        set isOwn [expr {$isOwn ? 1 : 0}]
        set out ""
        $db transaction {
            set targetTs [RefTargetTs $db $account $chatJid $targetId]
            set targetId [CanonicalId $db $account $chatJid $targetId]
            set ids [TargetIds $db $account $chatJid $targetTs $targetId]
            set senders [list $senderId {*}$same]
            if {$isOwn} { lappend senders {*}[OwnReactors $db $account $chatJid $ids] }
            set senders [lsort -unique $senders]
            foreach id $ids {
                foreach sender $senders {
                    foreach {heldTs heldClock heldAfter heldSeal} [$db eval {SELECT ts, clock, after_ts, seal
                            FROM message_reaction WHERE account_id=$account
                            AND chat_jid=$chatJid AND target_id=$id AND sender_id=$sender}] {
                        if {!$here} {
                            if {[IsSealed $heldSeal] && $seal ne $heldSeal} {
                                jlog inform "a reaction in $chatJid not taken: it is not sealed as the one it would replace"
                                return ""
                            }
                            if {[IsSealed $seal] && ![IsSealed $heldSeal]} continue
                        }
                        if {![PatchWins $ts $clock $heldTs $heldClock $heldAfter]} { return "" }
                    }
                }
            }
            set after [$self PatchAfter $chatJid $clock]
            foreach id $ids {
                foreach sender $senders {
                    $db eval {DELETE FROM message_reaction WHERE account_id=$account
                        AND chat_jid=$chatJid AND target_id=$id AND sender_id=$sender}
                }
            }
            $db eval {INSERT INTO message_reaction(account_id, chat_jid, target_id,
                    sender_id, sender_label, is_own, emojis, ts, clock, after_ts, seal)
                VALUES ($account, $chatJid, $targetId, $senderId, $senderLabel, $isOwn, $emojis, $ts,
                        $clock, $after, $seal)}
            if {$targetTs eq ""} {
                CapOrphanReactions $db $account $chatJid $senderId \
                    $MaxOrphanReactionsPerSender $MaxOrphanReactions
            }
            set out $targetTs
        }
        return $out
    }

    # Our own set on the message made here is newer than what the server
    # stamped $ts, whatever its chat's mark was when it was made (message.tcl
    # OlderThanHeld); editPassed: so is our correction of the row at $targetTs.
    method reactionPassed {chatJid targetId ts} {
        set ts [Int $ts]
        set targetTs [RefTargetTs $db $account $chatJid $targetId]
        set targetId [CanonicalId $db $account $chatJid $targetId]
        foreach id [TargetIds $db $account $chatJid $targetTs $targetId] {
            $db eval {UPDATE message_reaction SET after_ts=$ts WHERE account_id=$account
                AND chat_jid=$chatJid AND target_id=$id AND is_own=1 AND clock='local' AND after_ts < $ts}
        }
    }
    method editPassed {chatJid targetTs ts} {
        set ts [Int $ts]
        set targetTs [Int $targetTs]
        $db eval {UPDATE chat_message SET edited_after=$ts WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$targetTs AND edited_clock='local' AND edited_after < $ts}
    }

    # Whether a set's `seal` names who sealed it.
    proc IsSealed {seal} { expr {$seal ni {"" -}} }

    # Whether a set sealed by $seal at $ts goes before one by $heldSeal at
    # $heldTs, both of one reactor and filed under two of a message's ids
    # before it was stored: as applyReaction weighs them.
    proc SetWins {seal ts heldSeal heldTs} {
        if {[IsSealed $seal] ne [IsSealed $heldSeal]} { return [IsSealed $seal] }
        expr {$ts > $heldTs}
    }

    # Who sealed our own set on a message (ownReactions), "" for none.
    method ownReactionSeal {chatJid targetId ownSenderId} {
        lindex [$self OwnSet $chatJid $targetId $ownSenderId] 1
    }

    # Our own set on a message went out in the clear after all (message.tcl
    # SendReactions); its row's stamp where that is news, else "".
    method ownReactionClear {chatJid targetId} {
        set targetTs [RefTargetTs $db $account $chatJid $targetId]
        set targetId [CanonicalId $db $account $chatJid $targetId]
        set news 0
        foreach id [TargetIds $db $account $chatJid $targetTs $targetId] {
            $db eval {UPDATE message_reaction SET seal='-' WHERE account_id=$account
                AND chat_jid=$chatJid AND target_id=$id AND is_own=1 AND seal != '-'}
            incr news [$db changes]
        }
        if {$news} { return $targetTs }
    }

    # --- Polls (urn:fluux:poll:0, polls.tcl) ------------------------------
    #
    # A poll's votes are its reactions (message_reaction), read when the
    # poll is (poll_view over reactionSets); what changes on the poll itself
    # (its close, the creator's answer, a close's check) is its column.

    # Replace the poll column of the row at $ts ("" makes the row words).
    method setPoll {chatJid ts poll} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET poll=$poll WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
    }

    # The chat's rows that carry a poll or a poll's close: {ts poll ...},
    # oldest first (the chat_message_poll index).
    method pollRows {chatJid} {
        $db eval {SELECT timestamp, poll FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND poll != '' ORDER BY timestamp}
    }

    # Whether the row at $ts carries a poll (or a poll's close).
    method isPoll {chatJid ts} {
        set ts [Int $ts]
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts AND poll != ''}
    }

    # A reaction whose target is not stored is kept for when it is, as a
    # pending correction is (addPendingPatch), and capped the same way: at
    # most MaxOrphanReactionsPerSender of one reactor's in a chat and
    # MaxOrphanReactions in all, the oldest going first. A contact, or an
    # occupant with an occupant-id, naming fresh ids would otherwise add a
    # row each that only clearChat removes. Run only when an orphan is filed.
    typevariable MaxOrphanReactions 500
    typevariable MaxOrphanReactionsPerSender 100
    proc OrphanReactions {db account chatJid {senderId ""}} {
        set bySender [expr {$senderId ne ""}]
        $db eval {SELECT target_id, sender_id FROM message_reaction r
            WHERE account_id=$account AND chat_jid=$chatJid
              AND (NOT $bySender OR sender_id=$senderId)
              AND NOT EXISTS (SELECT 1 FROM chat_message m WHERE m.account_id=$account
                    AND m.chat_jid=$chatJid AND m.server_id != '' AND m.server_id=r.target_id)
              AND NOT EXISTS (SELECT 1 FROM chat_message m WHERE m.account_id=$account
                    AND m.chat_jid=$chatJid AND m.origin_id != '' AND m.origin_id=r.target_id)
              AND NOT EXISTS (SELECT 1 FROM chat_message m WHERE m.account_id=$account
                    AND m.chat_jid=$chatJid AND m.own_id != '' AND m.own_id=r.target_id)
              AND NOT EXISTS (SELECT 1 FROM chat_message m WHERE m.account_id=$account
                    AND m.chat_jid=$chatJid AND m.wire_id != '' AND m.wire_id=r.target_id)
            ORDER BY ts DESC}
    }
    # OrphanReactions names each id only where the row has one (`!= ''`),
    # which takes the id's partial index: without it every reaction of the
    # chat walked the chat's rows, three times, twice per orphan filed. A
    # reaction with an empty target_id (only a backup import files one) so
    # counts as an orphan now, where a row with that id empty matched it.
    # The orphans are looked for only when the reactions they are among
    # (the reactor's, the chat's) are over the cap at all, as
    # addPendingPatch counts first.
    proc CapOrphanReactions {db account chatJid senderId perSender perChat} {
        foreach {cap who} [list $perSender $senderId $perChat ""] {
            if {[$db onecolumn {SELECT COUNT(*) FROM message_reaction
                    WHERE account_id=$account AND chat_jid=$chatJid
                      AND ($who = '' OR sender_id=$who)}] <= $cap} continue
            foreach {target sender} [lrange [OrphanReactions $db $account $chatJid $who] [expr {2 * $cap}] end] {
                $db eval {DELETE FROM message_reaction WHERE account_id=$account
                    AND chat_jid=$chatJid AND target_id=$target AND sender_id=$sender}
            }
        }
    }

    # Every wire id the message at $targetTs goes by -- its stanza-id,
    # origin-id, own id and the id attribute it came with (wire_id; in a
    # room its stanza-id only, RefTargetTs), and
    # the ids of its corrections -- with $given among them; just $given
    # when the message is not stored.
    proc TargetIds {db account chatJid targetTs given} {
        set ids [list $given]
        if {$targetTs ne ""} {
            set room [IsRoomChatJid $chatJid]
            foreach {sid oid own wid enc} [$db eval {SELECT server_id, origin_id, own_id, wire_id, encryption
                    FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs}] {
                foreach id [if {!$room} {list $sid $oid $own $wid} elseif {$enc eq "openpgp"} {list $sid $oid} else {list $sid}] {
                    if {$id ne ""} { lappend ids $id }
                }
            }
            foreach id [$db eval {SELECT alias_id FROM message_alias
                    WHERE account_id=$account AND chat_jid=$chatJid AND target_id IN
                        (SELECT server_id FROM chat_message WHERE account_id=$account
                           AND chat_jid=$chatJid AND timestamp=$targetTs AND server_id != ''
                         UNION SELECT origin_id FROM chat_message WHERE account_id=$account
                           AND chat_jid=$chatJid AND timestamp=$targetTs AND origin_id != ''
                         UNION SELECT own_id FROM chat_message WHERE account_id=$account
                           AND chat_jid=$chatJid AND timestamp=$targetTs AND own_id != '')}] {
                lappend ids $id
            }
        }
        lsort -unique $ids
    }

    # The ids our own reactions on a message (its wire ids $ids) went under.
    proc OwnReactors {db account chatJid ids} {
        set out {}
        foreach id $ids {
            lappend out {*}[$db eval {SELECT DISTINCT sender_id FROM message_reaction
                WHERE account_id=$account AND chat_jid=$chatJid AND target_id=$id AND is_own=1}]
        }
        lsort -unique $out
    }

    # The ids of all who reacted to the message $targetId names.
    method reactorsOf {chatJid targetId} {
        set targetTs [RefTargetTs $db $account $chatJid $targetId]
        set targetId [CanonicalId $db $account $chatJid $targetId]
        set out {}
        foreach id [TargetIds $db $account $chatJid $targetTs $targetId] {
            lappend out {*}[$db eval {SELECT DISTINCT sender_id FROM message_reaction
                WHERE account_id=$account AND chat_jid=$chatJid AND target_id=$id}]
        }
        lsort -unique $out
    }

    # Our own current set on a message, for toggling: the newest one we filed
    # under any of its ids, whatever id of ours it went under (is_own).
    method ownReactions {chatJid targetId ownSenderId} {
        lindex [$self OwnSet $chatJid $targetId $ownSenderId] 0
    }

    # {emojis seal} of it, {} for none.
    method OwnSet {chatJid targetId ownSenderId} {
        set targetTs [RefTargetTs $db $account $chatJid $targetId]
        set targetId [CanonicalId $db $account $chatJid $targetId]
        set best {}
        set bestTs ""
        foreach id [TargetIds $db $account $chatJid $targetTs $targetId] {
            foreach {e t seal} [$db eval {SELECT emojis, ts, seal FROM message_reaction WHERE account_id=$account
                    AND chat_jid=$chatJid AND target_id=$id
                    AND (sender_id=$ownSenderId OR is_own=1)}] {
                if {$bestTs eq "" || [SetWins $seal $t [lindex $best 1] $bestTs]} {
                    set best [list $e $seal]
                    set bestTs $t
                }
            }
        }
        return $best
    }

    # The message matching a wire id (server_id, origin_id or own_id), or "".
    # A stanza-id match wins: it is the one id unique across a room's
    # senders. Then our own send's id (own_id, which only our sends carry):
    # an origin-id is the sender's to write, and a peer that copies ours
    # into a message of its own must not have our edit or retraction land
    # on its row (nor its row be what a correction of ours is checked
    # against). Then the oldest, so the answer never rests on the order
    # SQLite happens to read the rows in. An id no row carries may be a
    # correction's (message_alias), which names the message it corrected.
    proc ResolveTargetTs {db account chatJid targetId} {
        if {$targetId eq ""} { return "" }
        set ts [DirectTargetTs $db $account $chatJid $targetId]
        if {$ts ne ""} { return $ts }
        set orig [One $db {SELECT target_id FROM message_alias
            WHERE account_id=$account AND chat_jid=$chatJid AND alias_id=$targetId}]
        if {$orig eq ""} { return "" }
        DirectTargetTs $db $account $chatJid $orig
    }

    # The message a reaction or a reply names by $targetId. In a 1:1 or a
    # PM as ResolveTargetTs finds it; in a room by the room's stanza-id
    # alone, or by a correction's id standing for the message it corrected
    # (message_alias, filed from a correction its author was checked for):
    # an origin-id is the occupant's to choose, so it can be another
    # message's stanza-id, and no other occupant knows our own id.
    proc RefTargetTs {db account chatJid targetId} {
        if {![IsRoomChatJid $chatJid]} {
            return [ResolveTargetTs $db $account $chatJid $targetId]
        }
        if {$targetId eq ""} { return "" }
        set ts [One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id != '' AND server_id=$targetId LIMIT 1}]
        if {$ts ne ""} { return $ts }
        # A message a carrier brought (message.tcl "Carriers") and filed in
        # the room's chat has no stanza-id of the room's: its id is the one
        # its author signed.
        set ts [One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id='' AND encryption='openpgp'
            AND origin_id != '' AND origin_id=$targetId ORDER BY +timestamp LIMIT 1}]
        if {$ts ne ""} { return $ts }
        set orig [One $db {SELECT target_id FROM message_alias
            WHERE account_id=$account AND chat_jid=$chatJid AND alias_id=$targetId}]
        if {$orig eq ""} { return "" }
        DirectTargetTs $db $account $chatJid $orig
    }

    # The row $targetId names: by its stanza-id first, then its own id,
    # then its origin-id, then the id attribute a one-to-one or private
    # message came with beside a different origin-id (wire_id: XEP-0424 5.2
    # has a one-to-one retraction name that), the oldest of each. One
    # lookup per id, each
    # spelling its partial index's condition (`server_id != ''` and so on):
    # SQLite takes a partial index only for a query that states it, and a
    # statement OR-ing the three ids, or one asking `server_id=$x` alone,
    # walks every row of the chat. The
    # order is `+timestamp`, not `timestamp`: ordered by the column, the
    # planner walks the primary key for the order and the chat again.
    proc DirectTargetTs {db account chatJid targetId} {
        if {$targetId eq ""} { return "" }
        set ts [One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND server_id != '' AND server_id=$targetId ORDER BY +timestamp LIMIT 1}]
        if {$ts ne ""} { return $ts }
        set ts [One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND own_id != '' AND own_id=+$targetId ORDER BY +timestamp LIMIT 1}]
        if {$ts ne ""} { return $ts }
        set ts [One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND origin_id != '' AND origin_id=$targetId ORDER BY +timestamp LIMIT 1}]
        if {$ts ne ""} { return $ts }
        One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND wire_id != '' AND wire_id=$targetId ORDER BY +timestamp LIMIT 1}
    }

    # The original a wire id stands for: itself, or what the alias it is
    # names (message_alias holds originals only, so one hop is the chain).
    proc CanonicalId {db account chatJid id} {
        set orig [One $db {SELECT target_id FROM message_alias
            WHERE account_id=$account AND chat_jid=$chatJid AND alias_id=$id}]
        if {$orig eq ""} {string cat $id} else {string cat $orig}
    }

    # --- Aliases and pending patches (XEP-0308 / XEP-0424) ---------

    # Record that $aliasId (a correction's own id) names the message $targetId
    # names. An alias of an alias is stored against the original, so every
    # chain is one hop; an id that is itself a stored message's is no alias.
    method addAlias {chatJid aliasId targetId} {
        if {$aliasId eq "" || $targetId eq "" || $aliasId eq $targetId} return
        $db transaction {
            if {[DirectTargetTs $db $account $chatJid $aliasId] ne ""} return
            set orig [CanonicalId $db $account $chatJid $targetId]
            if {$orig eq $aliasId} return
            # An alias already naming a different stored message stays: the
            # id is the sender's to choose, so another author's correction
            # under it must not re-point the first author's chain. Moving
            # it to another id of the same row (its stanza-id, once known)
            # is fine.
            set prev [One $db {SELECT target_id FROM message_alias
                WHERE account_id=$account AND chat_jid=$chatJid AND alias_id=$aliasId}]
            if {$prev ne "" && $prev ne $orig} {
                set prevTs [DirectTargetTs $db $account $chatJid $prev]
                if {$prevTs ne "" && $prevTs ne [DirectTargetTs $db $account $chatJid $orig]} return
            }
            $db eval {INSERT OR REPLACE INTO message_alias(account_id, chat_jid, alias_id, target_id)
                VALUES ($account, $chatJid, $aliasId, $orig)}
        }
        return
    }

    # Whether a correction with these wire ids ($ids, its stanza-id, our
    # own id for ours, its origin-id) was applied to the row at $targetTs
    # already: one of them is an alias of that row (addAlias, filed when a
    # correction is applied, or made, here). The same correction delivered
    # again -- replayed by a fresh session after its <a/> was lost, or our
    # own back from the archive or as a carbon -- is no new edit.
    method aliasesRow {chatJid targetTs ids} {
        set targetTs [Int $targetTs]
        foreach id $ids {
            if {$id eq ""} continue
            set orig [One $db {SELECT target_id FROM message_alias
                WHERE account_id=$account AND chat_jid=$chatJid AND alias_id=$id}]
            if {$orig ne "" && [DirectTargetTs $db $account $chatJid $orig] == $targetTs} { return 1 }
        }
        return 0
    }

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
    method addPendingPatch {chatJid targetId kind ts patch} {
        if {$targetId eq ""} return
        set ts [Int $ts]
        set targetId [CanonicalId $db $account $chatJid $targetId]
        # A patch for an ephemeral row whose end has passed is dropped
        # (expireRow keeps its ids).
        if {[$self expired $chatJid $targetId]} return
        # So is one for a message deleted here (deleteRows).
        if {[$self deletedId $chatJid $targetId]} return
        set sender [if {![catch {dict getdef $patch sender_key ""} k]} {string cat $k}]
        $db transaction {
            $db eval {INSERT INTO message_patch(account_id, chat_jid, target_id, kind, ts, patch)
                VALUES ($account, $chatJid, $targetId, $kind, $ts, $patch)}
            set cap $MaxPendingPerSender
            # Fewer in the chat than one sender may keep: nobody is over.
            if {$sender ne "" && [One $db {SELECT COUNT(*) FROM message_patch
                    WHERE account_id=$account AND chat_jid=$chatJid}] > $cap} {
                set mine {}
                $db eval {SELECT seq, patch AS p FROM message_patch
                        WHERE account_id=$account AND chat_jid=$chatJid ORDER BY seq DESC} {
                    if {![catch {dict getdef $p sender_key ""} k] && $k eq $sender} {
                        lappend mine $seq
                    }
                }
                foreach seq [lrange $mine $cap end] {
                    $db eval {DELETE FROM message_patch WHERE seq=$seq}
                }
            }
            set cap $MaxPendingPatches
            $db eval {DELETE FROM message_patch WHERE account_id=$account AND chat_jid=$chatJid
                AND seq NOT IN (SELECT seq FROM message_patch WHERE account_id=$account
                                AND chat_jid=$chatJid ORDER BY seq DESC LIMIT $cap)}
        }
        return
    }

    # Whether $id named an ephemeral row of the chat whose end has passed
    # (one of the newest MaxGoneIds expireRow kept).
    method expired {chatJid id} {
        set key gone:$chatJid
        set gone [$db onecolumn {SELECT value FROM module_state
            WHERE account_id=$account AND module='ephemeral' AND key=$key}]
        if {$gone eq "" || [catch {encoding convertfrom utf-8 $gone} g]
                || [catch {expr {$id in $g}} hit]} { return 0 }
        return $hit
    }

    # The pending patches naming any of $ids, oldest first, as {kind ts patch}
    # triples, taken out of the table.
    method takePendingPatches {chatJid ids} {
        set out {}
        $db transaction {
            foreach id [lsort -unique $ids] {
                if {$id eq ""} continue
                foreach {seq kind ts patch} [$db eval {SELECT seq, kind, ts, patch FROM message_patch
                        WHERE account_id=$account AND chat_jid=$chatJid AND target_id=$id}] {
                    lappend out [list $seq $kind $ts $patch]
                }
                $db eval {DELETE FROM message_patch WHERE account_id=$account
                    AND chat_jid=$chatJid AND target_id=$id}
            }
        }
        lmap p [lsort -integer -index 0 $out] { lrange $p 1 end }
    }

    # The chat's corrections waiting for their room's disco#info (message.tcl
    # ParseCorrection's await_info), oldest first, as {ts patch} pairs,
    # taken out of the table.
    method takeAwaitingPatches {chatJid} {
        set out {}
        $db transaction {
            foreach {seq ts patch} [$db eval {SELECT seq, ts, patch FROM message_patch
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='edit'
                    ORDER BY seq}] {
                if {[catch {dict getdef $patch await_info 0} a] || !$a} continue
                lappend out [list $ts $patch]
                $db eval {DELETE FROM message_patch WHERE seq=$seq}
            }
        }
        return $out
    }

    # Whether any patch waits in a chat: one indexed probe, which spares a
    # chat with none (nearly every one, nearly always) the row read and the
    # lookups by each of a stored row's ids (message.tcl OnInserted).
    method hasPendingPatches {chatJid} {
        Exists $db {SELECT 1 FROM message_patch WHERE account_id=$account
            AND chat_jid=$chatJid LIMIT 1}
    }

    # Tests and diagnostics: how many patches wait in a chat.
    method pendingPatchCount {chatJid} {
        One $db {SELECT COUNT(*) FROM message_patch WHERE account_id=$account AND chat_jid=$chatJid}
    }

    method resolveTargetTs {chatJid targetId} {
        ResolveTargetTs $db $account $chatJid $targetId
    }

    # The message a reaction, a reply or a shared pin names (RefTargetTs:
    # in a room by its stanza-id alone).
    method refTargetTs {chatJid targetId} {
        RefTargetTs $db $account $chatJid $targetId
    }

    # Whether the store holds any message of $chatJid.
    method hasChat {chatJid} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid LIMIT 1}
    }

    # The stamp of the chat's newest message under the occupant id, 0 for
    # none (muc.tcl NoteTaken).
    method newestOfOccupant {chatJid occupantId} {
        set ts [One $db {SELECT max(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND occupant_id=$occupantId}]
        expr {$ts eq "" ? 0 : $ts}
    }

    # Whether the user cleared the chat's history with its rows kept
    # (clearChat under preserve_history: message_archive holds them).
    method cleared {chatJid} {
        Exists $db {SELECT 1 FROM message_archive WHERE account_id=$account
            AND chat_jid=$chatJid LIMIT 1}
    }

    # --- A room's private chat following its occupant (message.tcl
    # MovePmChat) ---

    # The chat $from moved whole to $to (storage.tcl move_chat: a message
    # both hold kept once, any other row of $to standing), in one
    # transaction, a server stamp noted for $from and not yet written going
    # with it.
    method moveChat {from to} {
        if {$from eq $to} return
        $db transaction {
            $self FlushMarks
            ::tacky::core::storage::move_chat $db $account $from $to
        }
    }

    # The occupant-id on the newest message the other side of the room's
    # private chat $chatJid wrote that carries one, "" when none does.
    method peerOccupantId {chatJid} {
        One $db {SELECT occupant_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND own_id='' AND occupant_id != ''
            ORDER BY timestamp DESC LIMIT 1}
    }

    # The newest message in the private chat $chatJid by an occupant other
    # than $occ, below $ts: {timestamp occupantId}, or {}.
    method newestOfOthers {chatJid occ ts} {
        $db eval {SELECT timestamp, occupant_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND own_id='' AND timestamp < $ts
            AND occupant_id != '' AND occupant_id != $occ
            ORDER BY timestamp DESC LIMIT 1}
    }

    # The stamp of the other side's first message in $chatJid after $ts, "".
    method oldestPeerAfter {chatJid ts} {
        One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND own_id='' AND timestamp > $ts
            ORDER BY timestamp LIMIT 1}
    }

    # Whether the other side of $chatJid wrote any message in it.
    method hasPeerRows {chatJid} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND own_id='' LIMIT 1}
    }

    # The private chats of room $room (room/nick) in which an occupant
    # under the occupant-id $occ wrote, the newest first. A range down the
    # primary key: every room/... chat sorts between "room/" and "room0"
    # ('0' follows '/').
    method pmChatsOf {room occ} {
        if {$occ eq ""} { return {} }
        set lo $room/
        set hi ${room}0
        $db eval {SELECT chat_jid FROM chat_message WHERE account_id=$account
            AND chat_jid >= $lo AND chat_jid < $hi AND kind='message' AND own_id=''
            AND occupant_id=$occ
            GROUP BY chat_jid ORDER BY MAX(timestamp) DESC}
    }

    # Whether a message of $chatJid carries one of $ids as its stanza-id,
    # origin-id or own id.
    method holdsAnyId {chatJid ids} {
        foreach id $ids {
            if {$id eq ""} continue
            if {[Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND server_id != '' AND server_id=$id LIMIT 1}]
                || [Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND origin_id != '' AND origin_id=$id LIMIT 1}]
                || [Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND own_id != '' AND own_id=+$id LIMIT 1}]} {
                return 1
            }
        }
        return 0
    }

    # The chats holding a message of ours (an own_id), each once: who the
    # stranger rule admits for having been written to (hasOwn), for the
    # call tier's hints (client.tcl CallInboxHints).
    method ownChats {} {
        Hinted eval $db {SELECT DISTINCT chat_jid FROM chat_message INDEXED BY chat_message_own_id
            WHERE account_id=$account AND own_id != ''}
    }

    # The newest $limit messages from others in the 1:1 chats stamped $since
    # or later, oldest first, as a flat list {chat timestamp server_id
    # origin_id ...}: what the call tier's walk is not to tell again
    # (client.tcl CallFiledAsTold). Chat by chat down the primary key, as
    # newestArchived.
    method receivedSince {since limit} {
        $db eval {WITH RECURSIVE chats(jid) AS (
                SELECT MIN(chat_jid) FROM chat_message WHERE account_id=$account
                UNION ALL
                SELECT (SELECT MIN(chat_jid) FROM chat_message
                        WHERE account_id=$account AND chat_jid > chats.jid)
                    FROM chats WHERE chats.jid IS NOT NULL)
            SELECT chat_jid, timestamp, server_id, origin_id FROM (
                SELECT m.chat_jid, m.timestamp, m.server_id, m.origin_id
                FROM chats CROSS JOIN chat_message m
                WHERE m.account_id=$account AND m.chat_jid=chats.jid AND m.timestamp >= $since
                  AND m.kind='message' AND m.own_id='' AND chats.jid NOT LIKE '%?join'
                ORDER BY m.timestamp DESC LIMIT $limit)
            ORDER BY timestamp}
    }

    # The calls logged at $since or later, the newest $limit, oldest first, as
    # {chat sid ...}: none is missed anew by the call tier (client.tcl
    # CallFiledAsTold).
    method callsSince {since limit} {
        set out {}
        $db eval {SELECT chat_jid, call FROM chat_message
                WHERE account_id=$account AND kind='message' AND call != '' AND timestamp >= $since
                ORDER BY timestamp DESC LIMIT $limit} row {
            if {[catch {dict get $row(call) sid} sid] || $sid eq ""} continue
            set out [linsert $out 0 $row(chat_jid) $sid]
        }
        return $out
    }

    # Whether $chatJid holds a row of ours: one with an own id, which our
    # sends carry and so does our own copy from another device, by carbons
    # or from the archive (message.tcl ExtractEnvelopeIds). The stranger
    # rule's "written to" (message.tcl IsStranger), asked of every stanza
    # from someone not in the roster, so one probe of the own-id index.
    method hasOwn {chatJid} {
        expr {[llength [Hinted eval $db {SELECT 1 FROM chat_message INDEXED BY chat_message_own_id
            WHERE account_id=$account AND chat_jid=$chatJid AND own_id != '' LIMIT 1}]] > 0}
    }
    # Whether anybody's words are here: no hole, no notice, no call's line.
    method hasSaid {chatJid} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND notice='' AND call='' LIMIT 1}
    }

    # The message a stanza-id names (XEP-0359), by the server_id it was
    # stored with alone: never an origin-id or an id of ours, which a
    # sender chooses (in a room any occupant), nor a correction's alias.
    # XEP-0490's read points name messages this way. "" for none.
    method serverIdTs {chatJid serverId} {
        if {$serverId eq ""} { return "" }
        One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND server_id != '' AND server_id=$serverId ORDER BY +timestamp LIMIT 1}
    }

    # The stamp of the row that stands for the message $m (as `store` takes
    # it), by any of its ids or its words, "" for none.
    method copyOf {m} {
        lindex [IsDuplicate $db $account [dict get $m chat_jid] [MessageRow $m]] 0
    }

    # Whether $ts of the chat is taken, by anything but the row the archive
    # calls $serverId.
    method stampTaken {chatJid ts serverId} {
        set ts [Int $ts]
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts AND server_id != $serverId}
    }

    # serverIdTs, or the stamp of a message a run counts by that id: where
    # another device of ours, which read it, says it is (mds.tcl).
    method readPointTs {chatJid serverId} {
        set ts [$self serverIdTs $chatJid $serverId]
        if {$ts ne "" || $serverId eq ""} { return $ts }
        One $db {SELECT timestamp FROM chat_unreadable_msg
            WHERE account_id=$account AND chat_jid=$chatJid
              AND server_id != '' AND server_id=$serverId LIMIT 1}
    }

    # The stamp of the 1:1 message TARGETID (its own id) that a <displayed/>
    # of another device of ours names, one a run counts included: this
    # device cannot read it, that one did.
    method ownMarkerTs {chatJid targetId} {
        set ts [$self resolveTargetTs $chatJid $targetId]
        if {$ts ne "" || $targetId eq ""} { return $ts }
        One $db {SELECT timestamp FROM chat_unreadable_msg
            WHERE account_id=$account AND chat_jid=$chatJid
              AND origin_id != '' AND origin_id=$targetId LIMIT 1}
    }

    # readPointTs of each {chat serverId} pair of the flat list $pairs, in
    # their order, a statement per 50 pairs: each pair looked up by the
    # server_id index as serverIdTs is (mds.tcl resolve, after
    # every catch-up page). Not one statement for all: its cost per pair
    # grows with its length (5,000 pairs in one took twice what 5,000
    # serverIdTs did, 50 at a time a ninth), and the full chunks share one
    # cached statement.
    method readPointTsMany {pairs} {
        set out {}
        for {set o 0} {$o < [llength $pairs]} {incr o 100} {
            set rows {}
            set i 0
            foreach {c s} [lrange $pairs $o [expr {$o + 99}]] {
                set c$i $c
                set s$i $s
                lappend rows "($i, \$c$i, \$s$i)"
                incr i
            }
            set chunk [lrepeat $i ""]
            $db eval "WITH p(i, chat, sid) AS (VALUES [join $rows {, }])
                SELECT p.i AS i, COALESCE((SELECT timestamp FROM chat_message
                        WHERE account_id=\$account AND chat_jid=p.chat AND kind='message'
                          AND server_id != '' AND server_id=p.sid
                        ORDER BY +timestamp LIMIT 1),
                    (SELECT timestamp FROM chat_unreadable_msg
                        WHERE account_id=\$account AND chat_jid=p.chat
                          AND server_id != '' AND server_id=p.sid LIMIT 1)) AS ts
                    FROM p" {
                lset chunk $i $ts
            }
            lappend out {*}$chunk
        }
        return $out
    }

    # The row an archive copy names by its stanza-id $serverId alone, read
    # before anything else of the copy is (message.tcl ParseResultNode): a
    # page walked a second time, and the walk coming to the rows the
    # catch-up's newest page stored, are duplicates that need nothing of
    # the payload. {timestamp T sealed S origin_id O from_jid F}, S 1 for
    # a placeholder still to be opened (sealedOpened, Reopenable), which
    # its copy must be read for, O and F the row's (O as its stanza had it,
    # SentId), which say whether it is this copy's message at all; "" when
    # no row of the chat has the id (then the copy goes the whole way,
    # reconcile's lookups by its other ids included).
    method knownArchiveId {chatJid serverId} {
        if {$serverId eq ""} { return "" }
        set out ""
        $db eval {SELECT timestamp, unreadable, origin_id, wire_id, from_jid FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND server_id != '' AND server_id=$serverId
            ORDER BY +timestamp LIMIT 1} r {
            set out [list timestamp $r(timestamp) sealed [expr {$r(unreadable) in $Reopenable}] \
                origin_id [SentId $r(origin_id) $r(wire_id)] from_jid $r(from_jid)]
        }
        return $out
    }

    # A room's row holding archive id $serverId that was filed as another
    # occupant's, made ours (message.tcl RemarkArchivedOwn): own id $ownId
    # and, where it has none, occupant id $occ. Its stamp, or "" when no
    # such row is another's or a row of the chat has $ownId already.
    method markArchivedOwn {chatJid serverId ownId occ} {
        if {$serverId eq "" || $ownId eq ""} { return "" }
        if {[Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND own_id != '' AND own_id=+$ownId LIMIT 1}]} { return "" }
        set ts [One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND server_id != '' AND server_id=$serverId AND own_id=''
            ORDER BY +timestamp LIMIT 1}]
        if {$ts eq ""} { return "" }
        $db eval {UPDATE chat_message SET own_id=$ownId,
                occupant_id=CASE WHEN occupant_id='' THEN $occ ELSE occupant_id END
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND own_id=''}
        return $ts
    }

    # {origin_id from_jid} of the row of $chatJid holding the stanza-id
    # $serverId, the first as its stanza had it (SentId), "" for none:
    # whether a live copy naming that id is that message (message.tcl
    # Classify).
    method serverIdAuthor {chatJid serverId} {
        if {$serverId eq ""} { return "" }
        lassign [$db eval {SELECT origin_id, wire_id, from_jid FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND server_id != '' AND server_id=$serverId
            ORDER BY +timestamp LIMIT 1}] originId wireId from
        if {$from eq ""} { return "" }
        list [SentId $originId $wireId] $from
    }

    # The archive's copy of a message a peer sent, whose row holds another
    # stanza-id by our account: the one the live copy carried, which a
    # server that keeps a sender's forged element (Prosody) let through.
    # The archive's result id is its own word, so the row takes it, found
    # as IsDuplicate finds a copy without the id: by the sender's origin-id
    # (or @id; a Matrix or Megolm row's is its wire_id, SentId) from the
    # same author, and the same words $body unless the
    # row is encrypted (the copy's are ciphertext then), or the words it
    # had before it was corrected or taken back: another message
    # that reused the id is no copy (the MAM fuzzer's r_repeated_messages).
    # Only a row with no own id (a message
    # of ours keeps what the ack and reconcile gave it) and only when no
    # row of the chat has the archive's id already (message.tcl asks after
    # knownArchiveId found none). A row stored live with no id at all
    # takes it the same way: Openfire stamps no stanza-id on a live 1:1
    # message, only its archive has one, and an XEP-0490 item naming it
    # resolves to nothing here otherwise (#104). The row's
    # {timestamp old_id}, old_id "" for such a row, or "".
    # $ts, the archive's stamp on our clock: only a row within SameIdUs of
    # it, one with no archive id before one with another, then the nearest --
    # the id may name two messages with one text.
    method adoptArchiveId {chatJid serverId originId fromJid {body ""} {ts ""}} {
        if {$serverId eq "" || $originId eq ""} { return "" }
        # By the ids alone, a row or two, and the words here: the words'
        # terms in the query had it read ten times as long, for every
        # archived message.
        set hit ""
        set sameId $::tacky_messagestore::SameIdUs
        set said [Said $body]
        # (A query for each id: one of both would walk the chat.)
        foreach {at sid same changed} [concat \
                [$db eval {SELECT timestamp, server_id,
                        encryption != '' OR body=$body OR $body='', edited_ts != 0 OR retracted != 0 FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND origin_id != '' AND origin_id=$originId AND from_jid=$fromJid
                      AND own_id='' AND server_id != +$serverId
                      AND ($ts = '' OR ABS(timestamp - $ts) <= $sameId)
                    ORDER BY CASE WHEN $ts = '' THEN 0 ELSE server_id != '' END,
                        CASE WHEN $ts = '' THEN +timestamp ELSE ABS(timestamp - $ts) END}] \
                [$db eval {SELECT timestamp, server_id,
                        encryption != '' OR body=$body OR $body='', edited_ts != 0 OR retracted != 0 FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND wire_id != '' AND wire_id=$originId AND substr(origin_id, 1, 1)='$'
                      AND from_jid=$fromJid
                      AND own_id='' AND server_id != +$serverId
                      AND ($ts = '' OR ABS(timestamp - $ts) <= $sameId)
                    ORDER BY CASE WHEN $ts = '' THEN 0 ELSE server_id != '' END,
                        CASE WHEN $ts = '' THEN +timestamp ELSE ABS(timestamp - $ts) END}]] {
            # (As IsDuplicate has it, a copy with no words above too.)
            if {!$same} {
                set same [One $db {SELECT instr(raw_xml, $said) > 0 FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$at}]
            }
            if {!$same && $changed} {
                set first [$db eval {SELECT encryption != '' OR body=$body FROM message_revision
                    WHERE account_id=$account AND chat_jid=$chatJid AND target_ts=$at
                      AND kind='original'}]
                set same [expr {![llength $first] || 1 in $first}]
            }
            if {$same} {
                set hit [list $at $sid]
                break
            }
        }
        if {$hit eq ""} { return "" }
        lassign $hit ts old
        $db eval {UPDATE chat_message SET server_id=$serverId
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return [list $ts $old]
    }

    # adoptArchiveId for a row with no ids to go by: the one row of
    # $chatJid from $fromJid holding no stanza-id and no own id, with the
    # words $body, stored within NEAR_US of $ts (the archive's stamp on
    # our clock). Two such rows there are two candidates and neither takes
    # it. The row's {timestamp ""}, or "".
    typevariable NEAR_US 120000000
    method adoptArchiveIdNear {chatJid serverId fromJid body ts} {
        if {$serverId eq "" || $body eq "" || ![string is entier -strict $ts]} { return "" }
        if {[$db exists {SELECT 1 FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND server_id != '' AND server_id=$serverId}]} { return "" }
        set lo [expr {$ts - $NEAR_US}]
        set hi [expr {$ts + $NEAR_US}]
        set hits [$db eval {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND timestamp BETWEEN $lo AND $hi AND from_jid=$fromJid
              AND own_id='' AND server_id='' AND body=$body
            LIMIT 2}]
        if {[llength $hits] != 1} { return "" }
        set at [lindex $hits 0]
        $db eval {UPDATE chat_message SET server_id=$serverId
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$at}
        return [list $at ""]
    }

    # The plain rows of $chatJid with no id of the sender's that may be the
    # same message as a copy with none either (message.tcl IdlessCopy,
    # LiveCopyOf): from $fromJid's $resource, with the words $body, stamped
    # from $lo to $hi, neither corrected nor retracted; the 64 nearest $ts,
    # nearest first, each {timestamp T server_id S raw_xml X}. $which:
    # `unnamed` those holding no archive id, `named` those holding one,
    # `any` both. $own 1 looks at our own from another device, filed under
    # an id minted here (message.tcl ingestLive), else at a peer's.
    method idlessRows {chatJid fromJid resource body lo hi ts which {own 0}} {
        set out {}
        if {$body eq ""} { return $out }
        $db eval {SELECT timestamp, server_id, raw_xml FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND timestamp BETWEEN $lo AND $hi AND from_jid=$fromJid
              AND from_resource=$resource AND body=$body
              AND origin_id='' AND wire_id='' AND encryption='' AND unreadable=''
              AND edited_ts=0 AND retracted=0
              AND ($which='any' OR ($which='named') = (server_id != ''))
              AND (CASE WHEN $own THEN own_id GLOB 'own:*' ELSE own_id='' END)
            ORDER BY abs(timestamp - $ts), timestamp LIMIT 64} r {
            lappend out [list timestamp $r(timestamp) server_id $r(server_id) raw_xml $r(raw_xml)]
        }
        return $out
    }

    # The row at $ts, stored live with no archive id, takes $serverId. 1
    # when it did: a row takes one once.
    method nameRow {chatJid ts serverId} {
        $db eval {UPDATE chat_message SET server_id=$serverId
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND server_id=''}
        expr {[$db changes] > 0}
    }

    # Whether we wrote in $chatJid after $lo and before $hi.
    method ownBetween {chatJid lo hi} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND own_id != ''
            AND timestamp > $lo AND timestamp < $hi}
    }

    # Whether $chatJid has a row the archive named.
    method hasArchived {chatJid} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id != ''}
    }

    # A message the server archived twice (MongooseIM archives again what
    # it re-routes from a closing session's unacked queue, the first
    # archive id's <stanza-id/> still in it): the readable rows of $chatJid
    # either copy may already have made, each {timestamp T origin_id O
    # from_jid F body B raw_xml X}. $innerId is the stanza-id by our
    # account inside the copy at hand: the row holding it as its server_id
    # is the first copy's, and the only one answered. Else the rows from
    # $fromJid stamped from $ts - 1 s to RearchiveWindowUs after it with
    # the copy's origin-id $originId or body $body whose stanza holds the
    # copy's archive id $serverId (with $scan 1 only): one of them may be
    # the second copy, stored first (a peek's page, a backward walk). Which of
    # them names it as its inner stanza-id, and whether it is the same
    # message, is the caller's (message.tcl RearchivedRow).
    method rearchivedCandidates {chatJid serverId innerId fromJid ts originId body {scan 1}} {
        set out {}
        if {$innerId ne "" && $innerId ne $serverId} {
            $db eval {SELECT timestamp, origin_id, wire_id, from_jid, body FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND server_id != '' AND server_id=$innerId AND unreadable != 'sealed'
                ORDER BY +timestamp LIMIT 1} r {
                lappend out [list timestamp $r(timestamp) origin_id [SentId $r(origin_id) $r(wire_id)] \
                    from_jid $r(from_jid) body $r(body) raw_xml ""]
            }
            if {[llength $out]} { return $out }
        }
        if {!$scan || $serverId eq "" || $fromJid eq "" || ![string is entier -strict $ts]} { return {} }
        set lo [expr {$ts - 1000000}]
        set hi [expr {$ts + $RearchiveWindowUs}]
        $db eval {SELECT timestamp, origin_id, wire_id, from_jid, body, raw_xml FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND timestamp BETWEEN $lo AND $hi AND from_jid=$fromJid
              AND server_id != $serverId AND unreadable != 'sealed'
              AND ((origin_id != '' AND origin_id=$originId)
                   OR (wire_id != '' AND wire_id=$originId AND substr(origin_id, 1, 1)='$')
                   OR (body != '' AND body=$body))
              AND instr(raw_xml, $serverId) > 0
            ORDER BY timestamp} r {
            lappend out [list timestamp $r(timestamp) origin_id [SentId $r(origin_id) $r(wire_id)] \
                from_jid $r(from_jid) body $r(body) raw_xml $r(raw_xml)]
        }
        return $out
    }

    # --- Corrections (XEP-0308) / retractions (XEP-0424/0425) ------

    # Apply a correction unless the target is retracted or a newer one was
    # applied already (PatchWins, $clock the clock $ts is on: `server` or
    # `local`); answers the target's timestamp, or "". applyEdit names the
    # target by a wire id (ResolveTargetTs), applyEditAt by its row's
    # timestamp: what message.tcl uses, having picked the row by author
    # among those carrying the id (rowsByTarget).
    method applyEdit {chatJid targetId newBody rawXml ts stamp {clock server}} {
        set targetTs [ResolveTargetTs $db $account $chatJid $targetId]
        if {$targetTs eq ""} { return "" }
        $self applyEditAt $chatJid $targetTs $newBody $rawXml $ts $stamp $clock
    }

    method applyEditAt {chatJid targetTs newBody rawXml ts stamp {clock server}} {
        set targetTs [Int $targetTs]
        set ts [Int $ts]
        set encryption [dict get $stamp encryption]
        set senderFp [dict get $stamp sender_fp]
        set profiles [dict getdef $stamp omemo_profiles ""]
        set out ""
        set preserve [$self preserving]
        $db transaction {
            set held [$db eval {SELECT edited_ts, edited_clock, edited_after, retracted,
                    poll, location, omemo_profiles FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs
                  AND kind='message'}]
            if {![llength $held]} { return "" }
            lassign $held heldTs heldClock heldAfter retracted heldPoll heldLocation heldProfiles
            # A row once read under OMEMO 2 stays one: a correction that
            # came under 0.3 does not open it to a clear retraction
            # (message.tcl SealedRetractionOk).
            if {"v2" in $heldProfiles && "v2" ni $profiles} {
                set profiles [lmap p {v2 legacy} { if {$p ni [concat v2 $profiles]} continue; set p }]
            }
            # Kept even when it loses to a newer one already applied: an
            # archive walked backwards brings the newest correction first,
            # and the older ones are still part of what was said. With
            # `preserve_history` off the correction overwrites, keeping none.
            # A live location's move and a poll's new tally
            # are no revision of what was said -- only where the row is that
            # live location or that poll already and the correction moves
            # the place or changes the tally or the close alone
            # (NoRevisionChange); any other correction carrying a <poll/> or
            # a live <geoloc/> keeps one.
            set norevision [expr {[string is true -strict [dict getdef $stamp norevision 0]]
                && [NoRevisionChange $heldPoll $heldLocation [dict getdef $stamp columns {}]]}]
            if {$preserve && !$norevision && ($retracted == 0 || [$self HasRevisions $chatJid $targetTs])} {
                $self KeepRevision $chatJid $targetTs edit $ts $newBody "" $encryption
            }
            if {$retracted != 0 || ![PatchWins $ts $clock $heldTs $heldClock $heldAfter \
                    [dict getdef $stamp tie_wins 0]]} { return "" }
            set after [$self PatchAfter $chatJid $clock]
            $db eval {UPDATE chat_message SET body=$newBody, raw_xml=$rawXml, edited_ts=$ts,
                    edited_clock=$clock, edited_after=$after,
                    encryption=$encryption, sender_fp=$senderFp, omemo_profiles=$profiles
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs}
            # The reply it is, when the correction says ({id to}, message.tcl
            # CorrectedMentions).
            lassign [dict getdef $stamp reply {}] replyId replyTo
            if {$replyId ne ""} {
                $db eval {UPDATE chat_message SET reply_id=$replyId, reply_to=$replyTo
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs}
            }
            # A reply's words as corrected: whether they hold a quote left
            # for the host to strip (Message.reply_fallback) is the
            # correction's, not the first form's (a
            # quote line the author put first in an edit hid on both
            # sides). Unless the stamp says otherwise (a correction with an
            # unmarked quote, message.tcl ParseCorrection), a correction's
            # words hold none: ours, a Matrix m.new_content, an OTR or a
            # mail edit never carry a reply fallback.
            set rf [expr {[string is true -strict [dict getdef $stamp reply_fallback 1]] ? 1 : 0}]
            $db eval {UPDATE chat_message SET reply_fallback=$rf
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs
                  AND reply_id != ''}
            # A XEP-0382 spoiler is the correction's too, as it is the whole
            # message again: one that carries none takes it away. Only a
            # correction that says (`spoiler` in the stamp: ParseCorrection,
            # our own edit); a Matrix, OTR or mail edit leaves it.
            if {[dict exists $stamp spoiler]} {
                lassign [dict get $stamp spoiler] spFlag spHint
                set spFlag [expr {[string is true -strict $spFlag] && $spFlag ? 1 : 0}]
                if {!$spFlag} { set spHint "" }
                $db eval {UPDATE chat_message SET spoiler=$spFlag, spoiler_hint=$spHint
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs}
            }
            # The content a correction carries (message.tcl ParseCorrection).
            dict for {col val} [dict getdef $stamp columns {}] {
                # Files only onto a row holding none (message.tcl
                # ParseCorrection): a notice becoming the file it stood for.
                if {$col eq "attachments"} {
                    set cur [$db onecolumn {SELECT attachments FROM chat_message WHERE account_id=$account
                        AND chat_jid=$chatJid AND timestamp=$targetTs}]
                    if {[llength $cur] || ![llength $val]} continue
                    set kinds [MediaKinds $val $newBody]
                    $db eval {UPDATE chat_message SET attachments=$val, media=$kinds
                        WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs}
                    continue
                }
                if {$col ni {location contact poll spans quick mentions}} continue
                if {$col eq "quick"} { set val [QuickStamped $val $ts $clock] }
                $db eval "UPDATE chat_message SET $col=\$val WHERE account_id=\$account
                    AND chat_jid=\$chatJid AND timestamp=\$targetTs"
            }
            set out $targetTs
        }
        return $out
    }

    # The columns a correction of ours changes, as the row at $targetTs
    # holds them now (message.tcl edit keeps them for RevertEdit); "" when
    # no such message.
    method editStateAt {chatJid targetTs} {
        set targetTs [Int $targetTs]
        set out ""
        $db eval {SELECT body, raw_xml, edited_ts, edited_clock, edited_after,
                encryption, sender_fp, omemo_profiles, location, contact, poll, spans, quick,
                mentions, reply_fallback, spoiler, spoiler_hint
            FROM chat_message WHERE account_id=$account AND chat_jid=$chatJid
              AND timestamp=$targetTs AND kind='message'} r {
            set out [dict create]
            foreach c {body raw_xml edited_ts edited_clock edited_after encryption
                    sender_fp omemo_profiles location contact poll spans quick mentions reply_fallback
                    spoiler spoiler_hint} {
                dict set out $c $r($c)
            }
        }
        return $out
    }

    # Put back the columns $before (editStateAt) on the row at $targetTs,
    # whose correction of ours stamped $editTs was refused: only while
    # that correction is still the row's (not retracted, no newer edit
    # since). With `preserve_history` on, the refused form stays among the
    # revisions and the form put back is kept after it, at $ts, so the
    # history reads as it went. Answers $targetTs, or "" when nothing
    # changed.
    method revertEditAt {chatJid targetTs editTs before ts} {
        set targetTs [Int $targetTs]
        set editTs [Int $editTs]
        set ts [Int $ts]
        if {$before eq ""} { return "" }
        set out ""
        $db transaction {
            set held [$db eval {SELECT edited_ts, edited_clock, retracted FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs
                  AND kind='message'}]
            if {![llength $held]} { return "" }
            lassign $held heldTs heldClock retracted
            if {$retracted != 0 || $heldTs != $editTs || $heldClock ne "local"} { return "" }
            if {[$self preserving] && [$self HasRevisions $chatJid $targetTs]} {
                $self KeepRevision $chatJid $targetTs edit $ts [dict get $before body] "" \
                    [dict get $before encryption]
            }
            foreach c [dict keys $before] { set v($c) [dict get $before $c] }
            $db eval {UPDATE chat_message SET body=$v(body), raw_xml=$v(raw_xml),
                    edited_ts=$v(edited_ts), edited_clock=$v(edited_clock),
                    edited_after=$v(edited_after), encryption=$v(encryption),
                    sender_fp=$v(sender_fp), omemo_profiles=$v(omemo_profiles),
                    location=$v(location), contact=$v(contact), poll=$v(poll),
                    spans=$v(spans), quick=$v(quick), mentions=$v(mentions), reply_fallback=$v(reply_fallback),
                    spoiler=$v(spoiler), spoiler_hint=$v(spoiler_hint)
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs}
            set out $targetTs
        }
        return $out
    }

    # A correction that changes only the XEP-0439 actions and responses of
    # the row at $targetTs (a bot editing its keyboard, the words as they
    # were: message.tcl ApplyEditVerdict): the row's `quick` replaced, no
    # revision kept and the row not marked edited, unless the row is a
    # tombstone or a newer correction set them already (PatchWins against
    # the stamp the set it holds carries). Answers $targetTs, or "".
    method applyQuickAt {chatJid targetTs quick ts {clock server}} {
        set targetTs [Int $targetTs]
        set ts [Int $ts]
        set out ""
        $db transaction {
            set held [$db eval {SELECT retracted, quick FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs
                  AND kind='message'}]
            if {![llength $held]} { return "" }
            lassign $held retracted heldQuick
            if {$retracted != 0} { return "" }
            if {[catch {dict size $heldQuick}]} { set heldQuick {} }
            set heldTs [dict getdef $heldQuick ts 0]
            set heldClock [dict getdef $heldQuick clock server]
            if {![PatchWins $ts $clock $heldTs $heldClock ""]} { return "" }
            set val [QuickStamped $quick $ts $clock]
            $db eval {UPDATE chat_message SET quick=$val
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs}
            set out $targetTs
        }
        return $out
    }

    # A quick-response set as stored: its actions and responses with the
    # stamp of the correction that set it; '' when it offers none and no
    # correction stamped it.
    proc QuickStamped {quick ts clock} {
        if {[catch {dict size $quick}]} { set quick {} }
        dict create actions [dict getdef $quick actions {}] \
            responses [dict getdef $quick responses {}] ts $ts clock $clock
    }

    # Whether a correction's content $columns only moves the live location
    # $oldLocation or updates the poll $oldPoll (its tally, its close): the
    # poll's question, options and settings and the place's other fields
    # as they were, and nothing else in the correction but its spans.
    proc NoRevisionChange {oldPoll oldLocation columns} {
        set other [dict keys [dict remove $columns poll location spans quick mentions]]
        if {[llength $other]} { return 0 }
        if {[dict exists $columns poll]} {
            if {[dict exists $columns location]} { return 0 }
            set new [dict get $columns poll]
            if {$oldPoll eq "" || [catch {dict size $oldPoll}] || [catch {dict size $new}]} {
                return 0
            }
            set moving {results closed closed_ts answer verified}
            return [expr {[SortedDict [dict remove $oldPoll {*}$moving]]
                          eq [SortedDict [dict remove $new {*}$moving]]}]
        }
        if {[dict exists $columns location]} {
            set new [dict get $columns location]
            if {$oldLocation eq "" || [catch {dict size $oldLocation}] || [catch {dict size $new}]
                    || ![dict exists $oldLocation live_until] || ![dict exists $new live_until]} {
                return 0
            }
            set moving {lat lon accuracy heading live_until live_stopped}
            return [expr {[SortedDict [dict remove $oldLocation {*}$moving]]
                          eq [SortedDict [dict remove $new {*}$moving]]}]
        }
        return 0
    }
    proc SortedDict {d} {
        set out {}
        foreach k [lsort [dict keys $d]] { lappend out $k [dict get $d $k] }
        return $out
    }

    # Tombstone a message, named by a wire id (applyRetract) or by its
    # row's timestamp (applyRetractAt, as applyEditAt); answers its
    # timestamp, or "" when it is not stored. A room's moderation (XEP-0425)
    # names its moderator and reason, kept on the tombstone;
    # a row already a tombstone keeps the ones it has, and takes these only
    # when it names no moderator yet.
    method applyRetract {chatJid targetId} {
        set targetTs [ResolveTargetTs $db $account $chatJid $targetId]
        if {$targetTs eq ""} { return "" }
        $self applyRetractAt $chatJid $targetTs
    }

    method applyRetractAt {chatJid targetTs {ts ""} {moderatedBy ""} {reason ""}} {
        set targetTs [Int $targetTs]
        set ts [expr {$ts eq "" ? [tacky::clock microseconds] : [Int $ts]}]
        set out ""
        set preserve [$self preserving]
        $db transaction {
            # What the row said goes to its revisions first (KeepRevision),
            # the retraction after it: with `preserve_history` on (the
            # default) nothing a message said is lost. Off, the tombstone
            # below is all that is left.
            if {$preserve && [$db exists {SELECT 1 FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs
                      AND kind='message' AND retracted=0}]} {
                $self KeepRevision $chatJid $targetTs retract $ts "" "" ""
            }
            # The row itself keeps nothing of what was said: not the text,
            # not the stanza it came in, not its files or mentions. Those
            # are its revisions now (or gone, with the setting off);
            # `retracted` is what the row shows,
            # with the header a view redraws it by.
            $db eval {UPDATE chat_message SET retracted=1, body='', raw_xml='',
                    attachments='', media='', forward='', mentions='', link_metadata='', quick='',
                    retract_reason = CASE WHEN retracted=0 OR moderated_by=''
                        THEN $reason ELSE retract_reason END,
                    moderated_by = CASE WHEN retracted=0 OR moderated_by=''
                        THEN $moderatedBy ELSE moderated_by END
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs
                  AND kind='message'}
            if {[$db changes]} { set out $targetTs }
        }
        # Off, the words are gone for good: out of the -wal too.
        if {!$preserve && $out ne ""} { $self Scrub }
        # Told on the bus (webxdc.tcl: an instance whose widget this was
        # has no app now, its other widget rows drawn again).
        if {$out ne "" && $options(-client) ne ""} {
            catch {$options(-client) bus publish messagestore:<Retracted> \
                -jid $chatJid -timestamp $out}
        }
        return $out
    }

    # What applyRetractAt takes from the row at $targetTs, for a retraction
    # of ours that may never leave (message.tcl RevertRetraction); {} when it
    # is one already.
    method retractStateAt {chatJid targetTs} {
        set targetTs [Int $targetTs]
        $db eval {SELECT body, raw_xml, attachments, media, forward, mentions, link_metadata, quick
            FROM chat_message WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs
              AND kind='message' AND retracted=0} r {
            unset -nocomplain r(*)
            return [array get r]
        }
        return {}
    }

    # The retraction of the row at $targetTs undone, to $before.
    # Not one a moderator retracted. Answers $targetTs, or "".
    method revertRetractAt {chatJid targetTs before} {
        set targetTs [Int $targetTs]
        set out ""
        foreach c {body raw_xml attachments media forward mentions link_metadata quick} {
            set v($c) [dict get $before $c]
        }
        $db transaction {
            $db eval {UPDATE chat_message SET retracted=0, retract_reason='', body=$v(body), raw_xml=$v(raw_xml),
                    attachments=$v(attachments), media=$v(media), forward=$v(forward), mentions=$v(mentions),
                    link_metadata=$v(link_metadata), quick=$v(quick)
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs
                  AND kind='message' AND retracted=1 AND moderated_by=''}
            if {[$db changes]} {
                set out $targetTs
                # It was never taken back: the history as before it.
                $db eval {DELETE FROM message_revision WHERE account_id=$account AND chat_jid=$chatJid
                    AND target_ts=$targetTs AND kind='retract'}
                if {[$db onecolumn {SELECT count(*) FROM message_revision WHERE account_id=$account
                        AND chat_jid=$chatJid AND target_ts=$targetTs}] == 1} {
                    $db eval {DELETE FROM message_revision WHERE account_id=$account AND chat_jid=$chatJid
                        AND target_ts=$targetTs}
                }
            }
        }
        return $out
    }

    # --- Revisions --------------------------------------------------------
    # The installation setting `preserve_history` is the master switch
    # (since 1.1.3 on by default, unset is on). On, a message is never
    # deleted: a correction or retraction does not lose what the message
    # said before it, each form a row of message_revision (storage.tcl
    # REVISION_SQL), the first one the form the row had when the first patch
    # came, and clearChat archives rows (message_archive). Off (`0`), a
    # correction overwrites, a retraction leaves only the tombstone (and
    # message.tcl Retract drops its files), clearChat deletes, and turning
    # it off purges what was kept (purgeKept, from client.tcl SettingChanged
    # for the clients that exist and message.tcl's constructor sweep for one
    # built later).

    # Whether `preserve_history` is on: anything but `0`; with no client
    # (a store opened on its own) always.
    method preserving {} {
        if {$options(-client) eq ""} { return 1 }
        expr {[tacky_setting_get $options(-client) preserve_history 1] ne "0"}
    }

    # Delete everything the switch kept for the account: every message's
    # revisions and every row clearChat archived. Answers the urls of the
    # files only a kept form still named -- those of a retracted message, of
    # a form an edit replaced, of an archived row -- for message.tcl
    # PurgeKept to uncache; a url a live row of this account still shows is
    # left out (PurgeKept asks the other accounts). A cheap no-op on a store
    # with nothing kept.
    method purgeKept {} {
        set urls {}
        $db transaction {
            set cand {}
            # Every revision's files, a live row's earlier forms included
            # (an edit that replaced a file would leave it).
            $db eval {SELECT attachments AS atts FROM message_revision
                WHERE account_id=$account AND attachments != ''} {
                foreach a $atts {
                    set u [dict getdef $a url ""]
                    if {$u ne ""} { dict set cand $u 1 }
                }
            }
            # And every archived row's (#22: they were missed).
            $db eval {SELECT row FROM message_archive WHERE account_id=$account} {
                if {[catch {dict getdef $row attachments ""} atts]} continue
                foreach a $atts {
                    if {[catch {dict getdef $a url ""} u]} continue
                    if {$u ne ""} { dict set cand $u 1 }
                }
            }
            # One pass, each url looked up among the attachments' values
            # (deleteRows' test), not searched for in every row's column.
            set urls [$self UnshownUrls [dict keys $cand] 0]
            $db eval {DELETE FROM message_revision WHERE account_id=$account}
            $db eval {DELETE FROM message_archive WHERE account_id=$account}
            set purged [$db changes]
        }
        if {$purged} { $self Scrub }
        return $urls
    }

    # Whether a live (not retracted) row of this account shows $url.
    method showsUrl {url} {
        $db exists {SELECT 1 FROM chat_message WHERE account_id=$account
            AND retracted=0 AND instr(attachments, $url) > 0}
    }

    # Record the form $kind at $ts of the row at $targetTs, after the form
    # the row holds now when it has no revision yet. Inside the caller's
    # transaction; a form already kept (same stamp and kind) is not twice.
    method KeepRevision {chatJid targetTs kind ts body attachments encryption} {
        if {![$db exists {SELECT 1 FROM message_revision WHERE account_id=$account
                AND chat_jid=$chatJid AND target_ts=$targetTs}]} {
            $db eval {SELECT timestamp AS rts, edited_ts AS ets, body AS rbody,
                    attachments AS ratts, encryption AS renc
                FROM chat_message WHERE account_id=$account AND chat_jid=$chatJid
                  AND timestamp=$targetTs} {
                set baseKind [expr {$ets != 0 ? "edit" : "original"}]
                set baseTs [expr {$ets != 0 ? $ets : $rts}]
                $db eval {INSERT OR IGNORE INTO message_revision
                    (account_id, chat_jid, target_ts, ts, kind, body, attachments, encryption)
                    VALUES ($account, $chatJid, $targetTs, $baseTs, $baseKind,
                            $rbody, $ratts, $renc)}
            }
        }
        $db eval {INSERT OR IGNORE INTO message_revision
            (account_id, chat_jid, target_ts, ts, kind, body, attachments, encryption)
            VALUES ($account, $chatJid, $targetTs, $ts, $kind, $body, $attachments, $encryption)}
    }

    # The kept forms of the message at $ts, oldest first, as dicts
    # (the form it had before the first patch always first, the retraction
    # always last: a retraction that came before its message is stamped
    # before it, and a correction an archive brings after it is still one
    # it made before)
    # {timestamp kind body attachments encryption}; empty when none was kept.
    method revisions {chatJid ts} {
        set ts [Int $ts]
        set out {}
        $db eval {SELECT ts, kind, body, attachments, encryption FROM message_revision
            WHERE account_id=$account AND chat_jid=$chatJid AND target_ts=$ts
            ORDER BY CASE kind WHEN 'original' THEN 0 WHEN 'retract' THEN 2 ELSE 1 END, ts} {
            set atts [lmap a $attachments {
                dict merge {url "" name "" mime "" size ""} [dict filter $a key url name mime size]
            }]
            lappend out [dict create timestamp $ts kind $kind body $body \
                attachments $atts encryption $encryption]
        }
        return $out
    }

    # What the message at $ts said at $asOf, as a one-element list: the
    # words of its newest kept form (the original or a correction) stamped
    # at or before $asOf, else of its first form; empty when no form of it
    # was kept (`preserve_history` off, or never corrected).
    method bodyAsOf {chatJid ts asOf} {
        set ts [Int $ts]
        set asOf [Int $asOf]
        set best {}
        $db eval {SELECT body, kind, ts AS rts FROM message_revision
            WHERE account_id=$account AND chat_jid=$chatJid AND target_ts=$ts
              AND kind IN ('original','edit') ORDER BY ts ASC} {
            if {$kind eq "original"} {
                if {![llength $best]} { set best [list $body] }
            } elseif {$rts <= $asOf} {
                set best [list $body]
            }
        }
        return $best
    }

    # Whether the message at $ts has kept forms (Message.has_history).
    method HasRevisions {chatJid ts} {
        $db exists {SELECT 1 FROM message_revision WHERE account_id=$account
            AND chat_jid=$chatJid AND target_ts=$ts}
    }

    # Per-emoji aggregation of reactions on a displayed message:
    #   {emoji {reactors {Alice Bob} mine 0|1 ?unsealed {Bob}?} ...}
    # `unsealed`: those of them whose set came or went in the clear on a
    # message read or sent encrypted, where the server may have written it.
    # Each reactor counts once, with its newest set: two sets it filed under
    # two of the message's ids before the message was stored (so before
    # applyReaction could tell they were one) are one reactor's.
    # Each reactor's newest set on the message at $ts, filed under any of
    # its ids, a sealed one before a clear one (SetWins):
    # {sender {label own emojis ts seal} ...}, the key the reactor's
    # stable id (occupant id in a room, bare JID in a 1:1).
    method reactionSets {chatJid ts} {
        set ts [Int $ts]
        set latest [dict create]
        set ours ""
        # Most chats have none at all: the message's ids are not gathered.
        if {![$db exists {SELECT 1 FROM message_reaction
                WHERE account_id=$account AND chat_jid=$chatJid}]} { return $latest }
        foreach id [TargetIds $db $account $chatJid $ts ""] {
            if {$id eq ""} continue
            foreach {sender label own emojis rts seal} [$db eval {SELECT sender_id, sender_label, is_own,
                    emojis, ts, seal FROM message_reaction WHERE account_id=$account
                    AND chat_jid=$chatJid AND target_id=$id}] {
                # Ours are one reactor's, whatever id they went under.
                if {$own} {
                    if {$ours ne "" && $ours ne $sender} {
                        lassign [lrange [dict get $latest $ours] 3 4] heldTs heldSeal
                        if {![SetWins $seal $rts $heldSeal $heldTs]} continue
                        dict unset latest $ours
                    }
                    set ours $sender
                }
                if {[dict exists $latest $sender]} {
                    lassign [lrange [dict get $latest $sender] 3 4] heldTs heldSeal
                    if {![SetWins $seal $rts $heldSeal $heldTs]} continue
                }
                dict set latest $sender [list $label $own $emojis $rts $seal]
            }
        }
        return $latest
    }

    method reactionsForMessage {chatJid ts} {
        set order {}
        array set reactors {}
        array set mine {}
        set latest [$self reactionSets $chatJid $ts]
        array set unsealed {}
        set encrypted ""
        # In the order the sets arrived, as the rows were read before.
        foreach {sender entry} [concat {*}[lsort -integer -index {1 3} [lmap {k v} $latest { list $k $v }]]] {
            lassign $entry label own emojis - seal
            if {$seal eq "-" && $encrypted eq ""} {
                set at [Int $ts]
                set encrypted [$db exists {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND timestamp=$at AND encryption IN ('omemo', 'openpgp')}]
            }
            foreach e $emojis {
                if {$seal eq "-" && $encrypted} { lappend unsealed($e) $label }
                if {![info exists reactors($e)]} {
                    set reactors($e) {}
                    set mine($e) 0
                    lappend order $e
                }
                lappend reactors($e) $label
                if {$own} { set mine($e) 1 }
            }
        }
        set agg [dict create]
        foreach e $order {
            dict set agg $e [dict create reactors $reactors($e) mine $mine($e)]
            if {[info exists unsealed($e)]} { dict set agg $e unsealed $unsealed($e) }
        }
        return $agg
    }

    # Dedup by server_id/own_id before any decrypt. Verdicts: confirmed (a
    # pending send matched: flipped to '', server_id captured, moved to the
    # server ts), duplicate (stored_ts), new.
    #
    # $archivedOwn 1: the stanza is the archive's copy of a 1:1 or PM
    # message of ours (ParseResultNode: from our bare JID, so $ownId is
    # its id). An SM ack confirms most 1:1 sends before the archive hands
    # their copy back, and carries no id, so a settled send of ours that
    # this copy matches by our own id and that has no stanza-id yet takes
    # the archive's: replies, retractions, markers and the catch-up's
    # cursor name it by that id. Nothing else of the row changes (its
    # stamp stays this device's), and the verdict is still duplicate. A
    # peer's row, which has no own_id, is never matched by our own id.
    method reconcile {jid serverId ownId originId timestamp {occupantId ""} {archivedOwn 0} {fromRoom 0}} {
        if {$serverId eq "" && $ownId eq ""} {
            return [dict create verdict new]
        }
        set timestamp [Int $timestamp]
        set out [dict create verdict new]
        $db transaction {
            # The earliest row with either id, each by its own index
            # (DirectTargetTs).
            set dupTs ""
            set status ""
            set rowSid ""
            set sealed 0
            foreach {ts st sid ur} [concat \
                    [$db eval {SELECT timestamp, server_status, server_id, unreadable FROM chat_message
                        WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                          AND server_id != '' AND server_id=$serverId
                        ORDER BY +timestamp LIMIT 1}] \
                    [$db eval {SELECT timestamp, server_status, server_id, unreadable FROM chat_message
                        WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                          AND own_id != '' AND own_id=+$ownId
                        ORDER BY +timestamp LIMIT 1}]] {
                if {$dupTs eq "" || $ts < $dupTs} {
                    lassign [list $ts $st $sid [expr {$ur in $Reopenable}]] dupTs status rowSid sealed
                }
            }
            # The archive's copy of a message of ours that is an alias of
            # a row here: one of the files an album of ours went out as
            # one by one (message.tcl SendAttachTail, form `files`), which
            # the album's row stands for. Already stored; never a row of
            # its own, nor a copy this device could open (it was never
            # encrypted to it).
            if {$dupTs eq "" && $archivedOwn && $ownId ne ""} {
                set orig [CanonicalId $db $account $jid $ownId]
                if {$orig ne $ownId} {
                    set ts [One $db {SELECT timestamp FROM chat_message
                        WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                          AND own_id != '' AND own_id=+$orig
                        ORDER BY +timestamp LIMIT 1}]
                    if {$ts ne ""} {
                        return [dict create verdict duplicate stored_ts $ts sid_filled 0 sealed 0]
                    }
                }
            }
            if {$dupTs eq ""} { return [dict create verdict new] }
            if {$status eq "pending" && [$self EarlierAttempt $ownId $timestamp]} {
                return [dict create verdict duplicate stored_ts $dupTs sid_filled 0 sealed 0]
            }
            if {$status ne "pending"} {
                # A room's own copy ($fromRoom: its reflection, its archive;
                # never our account's copy, whose stanza-id is no room's
                # word) of our send that SM acked first (the
                # ack confirmed the row, so this copy is a duplicate) brings
                # the room's stanza-id all the same: what a reply, a
                # reaction, a retraction and an album's sources and caption
                # name the message by.
                set filled 0
                if {($archivedOwn || $fromRoom) && $status eq "" && $rowSid eq ""
                        && $serverId ne "" && $ownId ne ""} {
                    $db eval {UPDATE chat_message SET server_id=$serverId,
                            occupant_id=CASE WHEN occupant_id='' THEN $occupantId ELSE occupant_id END
                        WHERE account_id=$account AND chat_jid=$jid AND timestamp=$dupTs
                          AND own_id=$ownId AND server_id=''}
                    set filled [$db changes]
                }
                # `sealed` 1: the row is a placeholder the catch-up's newest
                # page could not open yet, or one of a sender the room did
                # not name (Reopenable), which this copy is to open
                # (sealedOpened).
                return [dict create verdict duplicate stored_ts $dupTs sid_filled $filled \
                    sealed $sealed]
            }
            set newTs [ConfirmPending $db $account $jid $dupTs $timestamp $serverId $occupantId]
            set out [dict create verdict confirmed chat_jid $jid timestamp $dupTs newtimestamp $newTs]
        }
        return $out
    }

    # --- OMEMO messages this device cannot read ---------------------------
    #
    # A message OMEMO could not open on this device -- not encrypted for it
    # (`not_for_us`), keyed for it and not decrypting (`crypto`), or a
    # room's from a sender the room did not name (`unknown_sender`) -- is one
    # of two things here. A placeholder row of its own, `unreadable` its
    # reason: one that arrived live, shown as itself (message.tcl
    # OnUnreadable); an `unknown_sender` one is opened in place by a later
    # copy that names its sender (Reopenable, sealedOpened). Or a count in its chat's run row for its day,
    # `unreadable` 'run', and stored nowhere else: its ids and stamp go into
    # chat_unreadable_msg, so the same archive page walked again counts
    # nothing twice and the catch-up's cursor moves past it (newestArchived,
    # cursorServerId). One counted for `unknown_sender` is read again when
    # another copy of it comes (message.tcl Open): a room's message that
    # first came as the MUC/Sub copy in our own archive, read before the
    # room said it vouches for occupant ids, and then from the room's
    # archive, which names its sender (issue #78). Stored readable, it
    # leaves the count (ReleaseCounted), and the run goes when it counted
    # nothing else. A run row's timestamp is the stamp of the newest
    # message it counts (bumped to a free one), so it moves as newer ones
    # join it; its counts are the Tcl dict in unreadable_run, {first_ts F
    # last_ts L not_for_us N crypto C unknown_sender U last_from J}, J the
    # newest one's from_jid (an older run has no U,
    # read as 0). It has no ids, no body and no sender: never a citizen, never
    # a chat's preview and never unread but for the live ones it counts
    # (liveUnreadable). Days are this device's local calendar days.

    # The microsecond bounds {lo hi} of the local day $ts falls in, hi
    # excluded.
    proc DayBounds {ts} {
        set day [clock format [expr {$ts / 1000000}] -format %Y-%m-%d]
        set lo [clock scan "$day 00:00:00" -format {%Y-%m-%d %H:%M:%S}]
        set hi [clock add $lo 1 day]
        list [expr {$lo * 1000000}] [expr {$hi * 1000000}]
    }

    method dayBounds {ts} { DayBounds [Int $ts] }

    # The run row of $jid in [lo, hi) as {timestamp T run D}, or "".
    proc RunIn {db account jid lo hi} {
        set out ""
        $db eval {SELECT timestamp, unreadable_run FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND unreadable='run'
              AND timestamp >= $lo AND timestamp < $hi
            ORDER BY timestamp DESC LIMIT 1} r {
            set out [dict create timestamp $r(timestamp) run $r(unreadable_run)]
        }
        return $out
    }

    # The run row of the day $ts falls in, as RunIn answers.
    method runOf {chatJid ts} {
        lassign [DayBounds [Int $ts]] lo hi
        RunIn $db $account $chatJid $lo $hi
    }

    # Whether the message the archive names $serverId is counted in a run.
    method isAbsorbed {chatJid serverId} {
        expr {[$self absorbedReason $chatJid $serverId] ne ""}
    }

    # The reason the message the archive names $serverId is counted in a
    # run for (not_for_us, crypto, unknown_sender), or "" when it is not.
    method absorbedReason {chatJid serverId} {
        if {$serverId eq ""} { return "" }
        One $db {SELECT reason FROM chat_unreadable_msg WHERE account_id=$account
            AND chat_jid=$chatJid AND server_id != '' AND server_id=$serverId LIMIT 1}
    }

    # Count the message $m (a message dict: timestamp, server_id, origin_id,
    # from_jid, a room's from_resource and occupant_id, and unreadable_live 1
    # for one that counts as unread) in the run of its day, for $reason (not_for_us, crypto or
    # unknown_sender), making the run when the day has none. "" when it is counted already:
    # by its stanza-id, or without one by its origin-id from the same
    # sender (one counted without a stanza-id takes this copy's); and "" when the chat holds it readable already by the same ids
    # (one another device of ours handed over, history.tcl, that the
    # archive brings again). Else {day LO timestamp T before B}: the day's start, the run's
    # stamp now, and its stamp before this message ("" when this one made
    # it).
    method absorbUnreadable {chatJid m reason} {
        if {$reason ni {not_for_us crypto unknown_sender}} {
            error "absorbUnreadable: reason must be not_for_us, crypto or unknown_sender, got: $reason"
        }
        NeedChat absorbUnreadable $chatJid
        set ts [Int [dict get $m timestamp]]
        set serverId [dict getdef $m server_id ""]
        set originId [dict getdef $m origin_id ""]
        set from [dict getdef $m from_jid ""]
        set resource [dict getdef $m from_resource ""]
        set occupant [dict getdef $m occupant_id ""]
        set live [Int [dict getdef $m unreadable_live 0]]
        set out ""
        $db transaction {
            if {$serverId ne ""} {
                if {[Exists $db {SELECT 1 FROM chat_unreadable_msg WHERE account_id=$account
                        AND chat_jid=$chatJid AND server_id != '' AND server_id=$serverId LIMIT 1}]} { return "" }
                if {[Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                        AND chat_jid=$chatJid AND server_id != '' AND server_id=$serverId
                        AND kind='message' AND unreadable='' LIMIT 1}]} { return "" }
                # One counted as it came live, from a server that gives a
                # live message no stanza-id: its archive copy names it.
                if {$originId ne ""} {
                    set held [One $db {SELECT rowid FROM chat_unreadable_msg WHERE account_id=$account
                        AND chat_jid=$chatJid AND origin_id != '' AND origin_id=$originId
                        AND from_jid=$from AND server_id='' ORDER BY timestamp LIMIT 1}]
                    if {$held ne ""} {
                        $db eval {UPDATE chat_unreadable_msg SET server_id=$serverId WHERE rowid=$held}
                        return ""
                    }
                }
            } elseif {$originId ne ""} {
                if {[Exists $db {SELECT 1 FROM chat_unreadable_msg WHERE account_id=$account
                        AND chat_jid=$chatJid AND origin_id != '' AND origin_id=$originId AND from_jid=$from
                        LIMIT 1}]} { return "" }
                if {[Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                        AND chat_jid=$chatJid AND origin_id != '' AND origin_id=$originId AND from_jid=$from
                        AND kind='message' AND unreadable='' LIMIT 1}]} { return "" }
            }
            $db eval {INSERT INTO chat_unreadable_msg(account_id, chat_jid, timestamp,
                    server_id, origin_id, from_jid, reason, from_resource, occupant_id, live)
                VALUES ($account, $chatJid, $ts, $serverId, $originId, $from, $reason,
                    $resource, $occupant, $live)}
            lassign [DayBounds $ts] lo hi
            set run [RunIn $db $account $chatJid $lo $hi]
            if {$run eq ""} {
                set stats [dict create first_ts $ts last_ts $ts not_for_us 0 crypto 0 \
                    unknown_sender 0 last_from $from]
                dict incr stats $reason
                set rowTs [BumpTs $db $account $chatJid $ts 1]
                set id [::tacky::core::storage::new_message_id $db]
                $db eval {INSERT INTO chat_message(account_id, timestamp, chat_jid,
                        encryption, unreadable, unreadable_run, id)
                    VALUES ($account, $rowTs, $chatJid, 'omemo', 'run', $stats, $id)}
                set out [dict create day $lo timestamp $rowTs before ""]
            } else {
                set before [dict get $run timestamp]
                set stats [dict get $run run]
                dict incr stats $reason
                if {$ts < [dict get $stats first_ts]} { dict set stats first_ts $ts }
                set rowTs $before
                if {$ts > [dict get $stats last_ts]} {
                    dict set stats last_ts $ts
                    dict set stats last_from $from
                    if {$ts > $before} { set rowTs [BumpTs $db $account $chatJid $ts 1] }
                }
                $db eval {UPDATE chat_message SET timestamp=$rowTs, unreadable_run=$stats
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$before}
                set out [dict create day $lo timestamp $rowTs before $before]
            }
        }
        return $out
    }

    # The message a run of $chatJid counts by $serverId (or, without one,
    # by $originId from $from: absorbUnreadable's rule) taken out of the
    # count, because a readable row of it is stored now: the run settled
    # (SettleRun), gone when it counted nothing else, and the change kept
    # for message.tcl to tell (takeReleased). Inside the caller's
    # transaction. The row carries the same stanza-id at about the same
    # stamp, so the catch-up's cursor (newestArchived, cursorServerId)
    # stays where it was.
    method ReleaseCounted {chatJid serverId originId from} {
        set counted {}
        if {$serverId ne ""} {
            set counted [$db eval {SELECT rowid, timestamp FROM chat_unreadable_msg
                WHERE account_id=$account AND chat_jid=$chatJid AND server_id != ''
                  AND server_id=$serverId LIMIT 1}]
        } elseif {$originId ne ""} {
            set counted [$db eval {SELECT rowid, timestamp FROM chat_unreadable_msg
                WHERE account_id=$account AND chat_jid=$chatJid AND origin_id != ''
                  AND origin_id=$originId AND from_jid=$from LIMIT 1}]
        }
        if {![llength $counted]} return
        lassign $counted rid uts
        $db eval {DELETE FROM chat_unreadable_msg WHERE rowid=$rid}
        $self ResettleRun $chatJid $uts
    }

    # Whether the message the archive names $serverId, from $from (its
    # occupant id in a room $occ), is a correction applied to a message of
    # the same sender here: its ids became that message's (message_alias, at
    # ApplyEditVerdict, which only an opened correction reaches). By the
    # sender too, since an alias may be an id its sender chose: nobody hides
    # another's message by correcting one of their own under its id. In a
    # room by the occupant id alone.
    method correctionBy {chatJid serverId from occ} {
        if {$serverId eq ""} { return 0 }
        set orig [$self aliasOf $chatJid $serverId]
        if {$orig eq ""} { return 0 }
        foreach row [DirectRows $db $account $chatJid $orig] {
            if {[IsMucChatJid $chatJid]} {
                if {$occ ne "" && [dict get $row occupant_id] eq $occ} { return 1 }
            } elseif {$from ne "" && [dict get $row from_jid] eq $from} {
                return 1
            }
        }
        return 0
    }

    # The messages the runs count as `crypto` that are such corrections,
    # taken out of them (takeReleased has the runs to tell); how many.
    method uncountCorrections {} {
        set n 0
        $db transaction {
            foreach {chatJid serverId from resource occ} [$db eval {
                    SELECT u.chat_jid, u.server_id, u.from_jid, u.from_resource, u.occupant_id
                    FROM chat_unreadable_msg u JOIN message_alias a
                      ON a.account_id=u.account_id AND a.chat_jid=u.chat_jid AND a.alias_id=u.server_id
                    WHERE u.account_id=$account AND u.server_id != '' AND u.reason='crypto'}] {
                if {![$self correctionBy $chatJid $serverId $from $occ]} continue
                $self ReleaseCounted $chatJid $serverId "" ""
                incr n
            }
        }
        return $n
    }

    # The message a run of $chatJid counts as `unknown_sender` by $serverId
    # counted for $reason (not_for_us or crypto) instead: another copy of
    # it named its sender and still could not be read (message.tcl Open),
    # so it is not read again on the next walk. The run settled and the
    # change kept as ReleaseCounted keeps it. 1 when such a count was
    # found.
    method recountAbsorbed {chatJid serverId reason} {
        if {$serverId eq "" || $reason ni {not_for_us crypto}} { return 0 }
        set out 0
        $db transaction {
            set uts [One $db {SELECT timestamp FROM chat_unreadable_msg
                WHERE account_id=$account AND chat_jid=$chatJid AND server_id != ''
                  AND server_id=$serverId AND reason='unknown_sender' LIMIT 1}]
            if {$uts eq ""} { return 0 }
            $db eval {UPDATE chat_unreadable_msg SET reason=$reason
                WHERE account_id=$account AND chat_jid=$chatJid AND server_id != ''
                  AND server_id=$serverId AND reason='unknown_sender'}
            $self ResettleRun $chatJid $uts
            set out 1
        }
        return $out
    }

    # The run of the day $uts falls in settled again after what it counts
    # changed (SettleRun), its stamp and id before the first such change
    # kept for message.tcl to tell (takeReleased). Inside the caller's
    # transaction.
    method ResettleRun {chatJid uts} {
        lassign [DayBounds $uts] lo hi
        set run [RunIn $db $account $chatJid $lo $hi]
        if {$run eq ""} return
        set runTs [dict get $run timestamp]
        if {![dict exists $Released $chatJid $lo]} {
            dict set Released $chatJid $lo [dict create before $runTs \
                id [One $db {SELECT id FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND timestamp=$runTs}]]
        }
        SettleRun $db $account $chatJid $runTs $lo $hi
    }

    # The live `unknown_sender` placeholder at $ts made the placeholder of
    # $reason (not_for_us or crypto) with its text $body: a copy that named
    # its sender could not be read either, and the row is then no longer
    # read again (Reopenable). $ts, or "" when the row is no such
    # placeholder. $unread 1: one that waited in vain to be opened (`sealed`,
    # message.tcl ReadKeyWaits) too, and it counts as unread from now on, as one
    # that came live does. Without it a sealed row is the walk's, and left alone.
    method placeholderReason {chatJid ts reason body {unread 0}} {
        if {$reason ni {not_for_us crypto}} { return "" }
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unreadable=$reason, body=$body,
                unreadable_live=CASE WHEN $unread THEN 1 ELSE unreadable_live END
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND (unreadable='unknown_sender' OR ($unread AND unreadable='sealed'))}
        expr {[$db changes] ? $ts : ""}
    }

    # The runs ReleaseCounted and recountAbsorbed changed since the last
    # call, as
    # {chat day before id ...}, and forgotten here.
    method takeReleased {} {
        set out {}
        dict for {chatJid days} $Released {
            dict for {day r} $days {
                lappend out $chatJid $day [dict get $r before] [dict get $r id]
            }
        }
        set Released {}
        return $out
    }

    # --- history from another device of ours (history.tcl) ------------------

    # What this device hands another device of ours (history.tcl,
    # docs/protocol/history-0.md): the end-to-end encrypted messages it
    # read. An allow-list: only OMEMO and MLS rows (MLS: a 1.3 beta's; OTR, MTProto, Matrix,
    # an unreadable:<ns> method and any kind added later stay out, and so
    # does every row of a secret chat, which the callers leave out by its
    # chat), not a run or a placeholder (this device could not read those
    # either), a notice, a call, a send still on its way or failed, nor
    # an ephemeral row whose end has passed ($now the caller's variable).
    proc TransferWhere {} {
        return "kind='message' AND unreadable='' AND encryption IN ('omemo', 'mls')
            AND notice='' AND call='' AND server_status=''
            AND (eph_expires=0 OR eph_expires > \$now OR retracted != 0)"
    }

    # Whether nothing of $chatJid is ever handed over: a secret chat (OTR,
    # MTProto).
    method TransferShut {chatJid} {
        expr {$chatJid in [::tacky_backup::SecretChats $db $account] || [$self OtrOnly $chatJid]}
    }

    # A page of $chatJid's messages of TransferWhere's kind stamped from
    # $start to $end (microseconds, "" for no bound), as XEP-0313 pages an
    # archive: $dir `before` the $max newest older than the cursor (""
    # for the newest of all), `after` the $max oldest newer than it (""
    # from the start). A cursor is a row's stamp. Answers {rows R first C
    # last C complete 0|1}: R row dicts (::tacky_backup::RowColumns)
    # oldest first, the cursors of the page's ends ("" for an empty page),
    # and whether nothing lies further the way the walk goes. One range of
    # the primary key per page.
    method transferQuery {chatJid start end dir cursor max} {
        set max [expr {max(1, [Int $max])}]
        set out [dict create rows {} first "" last "" complete 1]
        if {$chatJid eq "" || [$self TransferShut $chatJid]} { return $out }
        foreach v {start end cursor} {
            if {[set $v] ne "" && ![string is entier -strict [set $v]]} { return $out }
        }
        set now [tacky::clock microseconds]
        set lo [expr {$start eq "" ? 0 : [Int $start]}]
        set hi [expr {$end eq "" ? 9223372036854775807 : [Int $end]}]
        if {$dir eq "before"} {
            if {$cursor ne ""} { set hi [expr {min($hi, [Int $cursor] - 1)}] }
            set order DESC
        } else {
            if {$cursor ne ""} { set lo [expr {max($lo, [Int $cursor] + 1)}] }
            set order ASC
        }
        set limit [expr {$max + 1}]
        set cols $::tacky_backup::RowColumns
        set rows {}
        $db eval "SELECT [join $cols {, }] FROM chat_message
            WHERE account_id=\$account AND chat_jid=\$chatJid
              AND timestamp BETWEEN \$lo AND \$hi AND [TransferWhere]
            ORDER BY timestamp $order LIMIT \$limit" r {
            set row [dict create]
            foreach c $cols { dict set row $c $r($c) }
            lappend rows $row
        }
        if {[llength $rows] > $max} {
            set rows [lrange $rows 0 end-1]
            dict set out complete 0
        }
        if {$order eq "DESC"} { set rows [lreverse $rows] }
        if {[llength $rows]} {
            dict set out first [dict get [lindex $rows 0] timestamp]
            dict set out last [dict get [lindex $rows end] timestamp]
        }
        dict set out rows $rows
        return $out
    }

    # The chats this device has messages of TransferWhere's kind in,
    # stamped no later than $end ("" for no bound): {chats {{jid count
    # first last} ...} complete 0|1}, at most $max of them in the order of
    # their names after $after ("" from the start), never a secret chat.
    method transferChats {end after max {all 0}} {
        set max [expr {max(1, [Int $max])}]
        set now [tacky::clock microseconds]
        set hi [expr {[string is entier -strict $end] ? [Int $end] : 9223372036854775807}]
        set secret [::tacky_backup::SecretChats $db $account]
        set chats {}
        set complete 1
        set last $after
        while 1 {
            set n 0
            set limit [expr {$max + 1}]
            # $all: every chat with a message, of any kind of encryption or
            # none, counted 0 when nothing of it is handed over; its stamps
            # are those of all its messages.
            set what [expr {$all
                ? "SUM(CASE WHEN [TransferWhere] THEN 1 ELSE 0 END)" : "COUNT(*)"}]
            set which [expr {$all ? "kind='message' AND notice='' AND call=''" : [TransferWhere]}]
            $db eval "SELECT chat_jid, $what AS n, MIN(timestamp) AS lo, MAX(timestamp) AS hi2
                FROM chat_message
                WHERE account_id=\$account AND chat_jid > \$last AND timestamp <= \$hi
                  AND $which
                GROUP BY chat_jid ORDER BY chat_jid LIMIT \$limit" r {
                incr n
                if {[llength $chats] >= $max} { set complete 0; break }
                set last $r(chat_jid)
                if {$r(chat_jid) in $secret || [$self OtrOnly $r(chat_jid)]} continue
                lappend chats [list $r(chat_jid) $r(n) $r(lo) $r(hi2)]
            }
            # A page the secret chats thinned is filled from the next.
            if {!$complete || $n < $limit} break
        }
        dict create chats $chats complete $complete
    }

    # How many messages of TransferWhere's kind this device holds in
    # $chatJid stamped no later than $end: what a pull compares with the
    # holder's count (history.tcl).
    method transferHeld {chatJid end} {
        set now [tacky::clock microseconds]
        set hi [expr {[string is entier -strict $end] ? [Int $end] : 9223372036854775807}]
        $db onecolumn "SELECT COUNT(*) FROM chat_message
            WHERE account_id=\$account AND chat_jid=\$chatJid AND timestamp <= \$hi
              AND [TransferWhere]"
    }

    # A day's run row made to say what it still counts, after messages were
    # taken out of it (adoptTransferred): its counts, its first and last
    # stamps and last sender read off the messages left, and the row moved
    # to the last of them, where a run stands -- left at its old stamp it
    # would sit after messages that were handed over since, at the end of
    # the day's chat, with nothing unreadable near it. With none left the
    # row goes. Answers the row's stamp now, "" when it went.
    # $held, when given, is the counts the row holds now: a run in place
    # with the same counts is not written again.
    proc SettleRun {db account jid runTs lo hi {held ""}} {
        set stats [dict create first_ts 0 last_ts 0 not_for_us 0 crypto 0 unknown_sender 0 last_from ""]
        set n 0
        $db eval {SELECT timestamp, from_jid, reason FROM chat_unreadable_msg
            WHERE account_id=$account AND chat_jid=$jid AND timestamp >= $lo AND timestamp < $hi
            ORDER BY timestamp} r {
            if {!$n} { dict set stats first_ts $r(timestamp) }
            dict set stats last_ts $r(timestamp)
            dict set stats last_from $r(from_jid)
            if {[dict exists $stats $r(reason)]} { dict incr stats $r(reason) }
            incr n
        }
        if {!$n} {
            $db eval {DELETE FROM chat_message WHERE account_id=$account
                AND chat_jid=$jid AND timestamp=$runTs AND unreadable='run'}
            return ""
        }
        set last [dict get $stats last_ts]
        set rowTs $runTs
        # At the last message's stamp, or the first free one after it: a row
        # that is there already, a step or two past it, stays.
        if {$runTs < $last || $runTs - $last > 16} {
            set rowTs [BumpTs $db $account $jid $last 1]
        }
        if {$rowTs == $runTs && $held ne "" && $held eq $stats} { return $rowTs }
        $db eval {UPDATE chat_message SET timestamp=$rowTs, unreadable_run=$stats
            WHERE account_id=$account AND chat_jid=$jid AND timestamp=$runTs AND unreadable='run'}
        return $rowTs
    }

    # Every run row settled (SettleRun): for runs older builds left at
    # their old stamps. Answers the chats whose run moved
    # or went. Run on every <Ready>: the runs found by the unreadable rows'
    # index (the statement states its `unreadable != ''`, as sealedRows
    # does; `unreadable='run'` alone read every row of the account), each
    # with its counts in the one read, and a run already in place and
    # counted right is not written again.
    method settleRuns {} {
        set moved {}
        $db transaction {
            foreach {jid ts stats} [Hinted eval $db {SELECT chat_jid, timestamp, unreadable_run
                    FROM chat_message INDEXED BY chat_message_unreadable
                    WHERE account_id=$account AND kind='message'
                      AND unreadable != '' AND unreadable='run'}] {
                # The run's day is the day of the messages it counts, which
                # its own stamp may have left: read it off its record.
                set at [expr {[catch {dict get $stats last_ts} v] || $v eq "" ? $ts : $v}]
                lassign [DayBounds $at] lo hi
                if {[SettleRun $db $account $jid $ts $lo $hi $stats] ne $ts} { dict set moved $jid 1 }
            }
        }
        dict keys $moved
    }

    # A row our device $device (its OMEMO id) handed over (a row dict of
    # ::tacky_backup::RowColumns, as RowFromResult makes it), kept unless it
    # is here already: the stamp it was stored at, or "" for a row this
    # device has (IsDuplicate), one the user deleted here (IsDeleted) or
    # one that is no OMEMO or MLS message (the allow-list TransferWhere has) or is
    # in a secret chat here. A placeholder of the
    # same message goes, and a message counted in a run of unreadable ones
    # is taken out of the count, the run with it when it was the last.
    # $args: the secret chats' JIDs (::tacky_backup::SecretChats), when the
    # caller read them once for many rows.
    # The row is kept as the other device's word, not as this device's own
    # reading: its sender_fp is cleared (no trust is
    # read from it, no untrusted_sender), and transferred_from names
    # $device.
    method adoptTransferred {row device args} {
        set secret [if {[llength $args]} {lindex $args 0} else {::tacky_backup::SecretChats $db $account}]
        set jid [dict get $row chat_jid]
        set ts [dict get $row timestamp]
        if {$jid eq "" || ![string is entier -strict $ts] || $ts <= 0
                || [dict get $row encryption] ni {omemo mls}
                || [dict get $row kind] ne "message" || [dict get $row call] ne ""
                || [dict get $row notice] ne "" || $jid in $secret || [$self OtrOnly $jid]} { return "" }
        set ts [Int $ts]
        set serverId [dict get $row server_id]
        set originId [dict get $row origin_id]
        set from [dict get $row from_jid]
        dict set row server_status ""
        dict set row fail_reason ""
        dict set row sender_fp ""
        foreach c {edited_ts retracted mentions_me sticker attached_ts silent eph_ttl eph_expires spoiler} {
            if {![string is entier -strict [dict get $row $c]]} { dict set row $c 0 }
        }
        set stored ""
        $db transaction {
            if {[IsDeleted $db $account $jid $serverId [dict get $row own_id] $originId \
                    $from [dict get $row from_resource] [dict get $row body] $ts]} { return "" }
            # The placeholder a live copy this device could not read left,
            # found by the id's partial index (`!= ''` stated; without it
            # each row handed over walked the chat, twice).
            if {$serverId ne ""} {
                $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
                    AND kind='message' AND unreadable IN ('not_for_us', 'crypto')
                    AND server_id != '' AND server_id=$serverId}
            }
            if {$originId ne ""} {
                $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
                    AND kind='message' AND unreadable IN ('not_for_us', 'crypto')
                    AND origin_id != '' AND origin_id=$originId AND from_jid=$from}
            }
            if {[IsDuplicate $db $account $jid $row] ne ""} { return "" }
            # Counted in a run: by its stanza-id, or without one by its
            # origin-id from the same sender (absorbUnreadable's rule).
            set counted {}
            if {$serverId ne ""} {
                set counted [$db eval {SELECT rowid, timestamp, reason FROM chat_unreadable_msg
                    WHERE account_id=$account AND chat_jid=$jid AND server_id != ''
                      AND server_id=$serverId LIMIT 1}]
            }
            if {![llength $counted] && $originId ne ""} {
                set counted [$db eval {SELECT rowid, timestamp, reason FROM chat_unreadable_msg
                    WHERE account_id=$account AND chat_jid=$jid AND origin_id != ''
                      AND origin_id=$originId AND from_jid=$from LIMIT 1}]
            }
            if {[llength $counted]} {
                lassign $counted rid uts reason
                $db eval {DELETE FROM chat_unreadable_msg WHERE rowid=$rid}
                lassign [DayBounds $uts] lo hi
                set run [RunIn $db $account $jid $lo $hi]
                if {$run ne ""} { SettleRun $db $account $jid [dict get $run timestamp] $lo $hi }
            }
            set stored [BumpTs $db $account $jid $ts 1]
            dict set row timestamp $stored
            dict set row media [MediaOf [dict get $row media] [dict get $row attachments] [dict get $row body]]
            set newId [::tacky::core::storage::new_message_id $db]
            set cols $::tacky_backup::RowColumns
            set names {}
            foreach c $cols {
                set v_$c [dict get $row $c]
                lappend names "\$v_$c"
            }
            set fromDev [Int $device]
            $db eval "INSERT INTO chat_message(account_id, id, transferred_from, [join $cols {, }])
                VALUES (\$account, \$newId, \$fromDev, [join $names {, }])"
        }
        return $stored
    }

    # adoptTransferred for each of $rows (from our device $device) in one
    # transaction: the stamps, "" for a row not kept, in their order.
    method adoptAllTransferred {rows device} {
        set out {}
        $db transaction {
            set secret [::tacky_backup::SecretChats $db $account]
            foreach row $rows { lappend out [$self adoptTransferred $row $device $secret] }
        }
        return $out
    }

    # One message of TransferWhere's kind, for a device of ours that asks
    # for it by its ids (history.tcl): the row in $chatJid the archive
    # names $serverId; else (none asked, or none here by it) the row of
    # $originId from $from -- after a stanza-id that found nothing, only a
    # row that has no stanza-id itself, as our own send keeps until a
    # catch-up fills it; "" when this device has
    # no such row it may hand over. TransferWhere's rows, so a row handed
    # over to this device is handed on.
    method transferLookup {chatJid serverId originId from} {
        if {$serverId eq "" && $originId eq ""} { return "" }
        if {$chatJid in [::tacky_backup::SecretChats $db $account] || [$self OtrOnly $chatJid]} { return "" }
        set now [tacky::clock microseconds]
        set cols $::tacky_backup::RowColumns
        # Each id by its partial index (`!= ''` stated), the oldest match
        # first as the walk down the chat found it before.
        set bys {}
        if {$serverId ne ""} { lappend bys {server_id != '' AND server_id=$serverId} }
        if {$originId ne ""} {
            lappend bys [expr {$serverId ne ""
                ? {server_id='' AND origin_id != '' AND origin_id=$originId AND from_jid=$from}
                : {origin_id != '' AND origin_id=$originId AND from_jid=$from}}]
        }
        foreach by $bys {
            set out ""
            $db eval "SELECT [join $cols {, }] FROM chat_message
                WHERE account_id=\$account AND chat_jid=\$chatJid AND $by
                  AND kind='message' AND unreadable='' AND encryption IN ('omemo', 'mls')
                  AND notice='' AND call='' AND server_status=''
                  AND (eph_expires=0 OR eph_expires > \$now OR retracted != 0)
                ORDER BY +timestamp LIMIT 1" r {
                set out [dict create]
                foreach c $cols { dict set out $c $r($c) }
            }
            if {$out ne ""} { return $out }
        }
        return ""
    }

    # The messages this device holds and cannot read, newest first, at most
    # $limit: {chat server_id origin_id from_jid from_resource occupant_id}
    # each (a room's sender as it came: its nick and occupant id), the ones its runs
    # count and then its placeholders (history.tcl asks for them).
    # Never a secret chat's, nor one from a sender the room did not name
    # (unknown_sender): no device of ours could have read those.
    method unreadableList {limit} {
        set limit [Int $limit]
        set secret [::tacky_backup::SecretChats $db $account]
        set out {}
        set skip [dict create]
        set page [expr {max($limit, 1) * 2}]
        foreach sql {
            {SELECT chat_jid, server_id, origin_id, from_jid, from_resource, occupant_id
                FROM chat_unreadable_msg
                WHERE account_id=$account AND (server_id != '' OR origin_id != '')
                  AND reason != 'unknown_sender'
                ORDER BY timestamp DESC LIMIT $page OFFSET $at}
            {SELECT chat_jid, server_id, origin_id, from_jid, from_resource, occupant_id
                FROM chat_message INDEXED BY chat_message_unreadable
                WHERE account_id=$account AND kind='message'
                  AND unreadable != '' AND unreadable IN ('not_for_us', 'crypto')
                  AND (server_id != '' OR origin_id != '')
                ORDER BY timestamp DESC LIMIT $page OFFSET $at}
        } {
            # The placeholders by the unreadable rows' index, its condition
            # stated: `unreadable IN (...)` alone read and sorted every row
            # of the account at each page a relay asked for.
            set at 0
            while {[llength $out] < $limit} {
                set rows [Hinted eval $db $sql]
                foreach {chat sid oid from res occ} $rows {
                    if {![dict exists $skip $chat]} {
                        dict set skip $chat [expr {$chat in $secret || [$self OtrOnly $chat]}]
                    }
                    if {[dict get $skip $chat]} continue
                    lappend out [list $chat $sid $oid $from $res $occ]
                    if {[llength $out] >= $limit} break
                }
                if {[llength $rows] < $page * 6} break
                incr at $page
            }
        }
        return $out
    }

    # Fold the placeholder row at $ts into the run of its day
    # (absorbUnreadable) and delete it. absorbUnreadable's answer, or ""
    # when the row at $ts is no placeholder.
    method foldPlaceholder {chatJid ts} {
        set ts [Int $ts]
        set out ""
        $db transaction {
            set row [lindex [Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='message' AND timestamp=$ts}] 0]
            if {$row eq "" || [dict get $row unreadable] ni {not_for_us crypto unknown_sender}} { return "" }
            dict set row unreadable_live [One $db {SELECT unreadable_live FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}]
            $db eval {DELETE FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND timestamp=$ts}
            set out [$self absorbUnreadable $chatJid $row [dict get $row unreadable]]
        }
        return $out
    }

    # The newest row of a chat that a view draws (any message, a
    # placeholder or a run), as a plain column dict, or "".
    method tailRow {chatJid} {
        lindex [Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND attached_ts=0 ORDER BY timestamp DESC LIMIT 1}] 0
    }

    # A run row as the wire has it: content type `unreadable` with its
    # counts, and an English line for a host that draws no notice of its own.
    method RunToDict {row} {
        set stats [dict get $row unreadable_run]
        set nfu [dict getdef $stats not_for_us 0]
        set crypto [dict getdef $stats crypto 0]
        set unknown [dict getdef $stats unknown_sender 0]
        set n [expr {$nfu + $crypto + $unknown}]
        set body [expr {$n == 1
            ? "1 encrypted message cannot be read on this device"
            : "$n encrypted messages cannot be read on this device"}]
        set d $row
        foreach k {body attachments kind call forward invite invite_room
                   invite_id invite_state unreadable_run mentions notice location omemo_left_out
                   sticker_pack sticker_pack_uri fail_text silent attach_to attached_ts
                   attach poll contact spans link_metadata quick eph_ttl eph_expires
                   moderated_by retract_reason reply_fallback transferred_from
                   spoiler spoiler_hint unread_again} { dict unset d $k }
        dict set d mentions_me 0
        dict set d sticker 0
        dict set d is_outgoing 0
        dict set d edited 0
        dict set d retracted 0
        dict set d content [dict create type unreadable count $n not_for_us $nfu \
            crypto $crypto unknown_sender $unknown first_ts [dict getdef $stats first_ts 0] \
            last_ts [dict getdef $stats last_ts 0] body $body]
        return $d
    }

    # --- Point lookups and maintenance (callers: tacky_message and friends) ----

    # The stored row at a stamp (any kind), as a plain column dict, or "".
    # What a subscriber of messagestore:<Inserted> reads off a row it was
    # told of, without the whole row (rowAt, raw_xml and all): kind, from_jid,
    # the three ids and wire_id, attach_to, attached_ts and attachments, as stored; ""
    # for no row.
    method rowFacts {chatJid ts} {
        set ts [Int $ts]
        set out ""
        $db eval {SELECT kind, from_jid, server_id, origin_id, own_id, wire_id, attach_to,
                attached_ts, attachments, poll, invite_room FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND timestamp=$ts} r {
            set out [dict create kind $r(kind) from_jid $r(from_jid) \
                server_id $r(server_id) origin_id $r(origin_id) own_id $r(own_id) \
                wire_id $r(wire_id) \
                attach_to $r(attach_to) attached_ts $r(attached_ts) \
                attachments $r(attachments) poll $r(poll) invite_room $r(invite_room)]
        }
        return $out
    }

    # The account's bare JID, "" for a store with no client (a fixture).
    method OwnBare {} {
        if {$options(-client) eq "" || [catch {jid bare [$options(-client) cget -jid]} b]} { return "" }
        return $b
    }

    method rowAt {chatJid ts} {
        set ts [Int $ts]
        lindex [Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}] 0
    }

    # The id attribute the row at $ts came with where it is none of its
    # other ids (wire_id), or "".
    method wireIdAt {chatJid ts} {
        if {![string is entier -strict $ts]} { return "" }
        set ts [Int $ts]
        One $db {SELECT wire_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
    }

    # The id of the row at $ts (chat_message.id), or "" when there is none.
    method idAt {chatJid ts} {
        if {![string is entier -strict $ts]} { return "" }
        set ts [Int $ts]
        One $db {SELECT id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
    }

    # The stamp of the newest message of ours in $chatJid, among its
    # newest 200 that offer XEP-0439 buttons, whose actions hold $actionId
    # (message.tcl ActionSelected: a pressed action names no message, and
    # a sender keeps its ids apart across its messages, XEP-0439 §5), or
    # "". Not a tombstone.
    method ownActionRow {chatJid actionId} {
        foreach {ts quick} [$db eval {SELECT timestamp, quick FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND own_id != '' AND retracted=0 AND quick != ''
                ORDER BY timestamp DESC LIMIT 200}] {
            if {[catch {dict getdef $quick actions {}} as] || [catch {llength $as}]} continue
            foreach a $as {
                if {![catch {dict getdef $a id ""} id] && $id eq $actionId} { return $ts }
            }
        }
        return ""
    }

    # Whether a received row of $chatJid may show its buttons' web app
    # marks: the chat is a bot on a registered gateway known to speak
    # mtproto/1 (mtprotoapps GatewayContact, audit W-M1). Decided when the
    # row is read, so marks stored before the gateway's features were known
    # show once they are.
    method WebappSender {chatJid} {
        set c $options(-client)
        if {$c eq "" || [catch {$c has mtprotoapps} has] || !$has} { return 0 }
        expr {![catch {$c mtprotoapps GatewayContact $chatJid} ok] && $ok}
    }

    # The newest received message of $chatJid, among its newest 200 that
    # offer XEP-0439 buttons, with a button marked as a web app of ref
    # $ref (mtproto/1, message.tcl ParseQuick): {ts T encryption E}, or ""
    # when none (mtprotoapps.tcl webapp_open: a ref is asked only of the sender of a
    # message that offered it). Not ours, not a tombstone.
    method peerAppRow {chatJid ref} {
        foreach {ts quick encryption} [$db eval {SELECT timestamp, quick, encryption
                FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND own_id = '' AND retracted=0 AND quick != ''
                ORDER BY timestamp DESC LIMIT 200}] {
            if {[catch {dict size $quick}]} continue
            foreach k {actions responses} {
                set l [dict getdef $quick $k {}]
                if {[catch {llength $l}]} continue
                foreach e $l {
                    if {[catch {dict getdef $e app_ref ""} r]} continue
                    if {$r ne "" && $r eq $ref && [dict getdef $e app 0]} {
                        return [dict create ts $ts encryption $encryption]
                    }
                }
            }
        }
        return ""
    }

    # The stamp the row of id $id is at now, or "" when no row of $chatJid
    # has it.
    method stampOf {chatJid id} {
        if {$id eq ""} { return "" }
        One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND id != '' AND id=$id AND chat_jid=$chatJid}
    }

    # The message matching a wire id (server_id, origin_id or own_id, or a
    # correction's id standing for the message it corrected), or "".
    method rowByTarget {chatJid targetId} {
        set ts [ResolveTargetTs $db $account $chatJid $targetId]
        if {$ts eq ""} { return "" }
        $self rowAt $chatJid $ts
    }

    # Every message a wire id names, in rowByTarget's order of preference:
    # the rows carrying it as their stanza-id, origin-id or own id, else
    # the rows of the message a correction's id stands for. Several can
    # share an origin-id, which is the sender's to choose, so a correction
    # or a retraction picks its row among them by author (message.tcl
    # PatchTarget).
    method rowsByTarget {chatJid targetId} {
        if {$targetId eq ""} { return {} }
        set rows [DirectRows $db $account $chatJid $targetId]
        if {[llength $rows]} { return $rows }
        set orig [$self aliasOf $chatJid $targetId]
        if {$orig eq ""} { return {} }
        DirectRows $db $account $chatJid $orig
    }

    # Every row $targetId names: those by stanza-id, then by own id, then
    # by origin-id, then by wire_id, each oldest first and each row once
    # (DirectTargetTs).
    proc DirectRows {db account chatJid targetId} {
        if {$targetId eq ""} { return {} }
        set out {}
        set seen [dict create]
        foreach row [concat \
                [Rows $db {SELECT COLS FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND server_id != '' AND server_id=$targetId ORDER BY +timestamp}] \
                [Rows $db {SELECT COLS FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND own_id != '' AND own_id=+$targetId ORDER BY +timestamp}] \
                [Rows $db {SELECT COLS FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND origin_id != '' AND origin_id=$targetId ORDER BY +timestamp}] \
                [Rows $db {SELECT COLS FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND wire_id != '' AND wire_id=$targetId ORDER BY +timestamp}]] {
            set ts [dict get $row timestamp]
            if {[dict exists $seen $ts]} continue
            dict set seen $ts 1
            lappend out $row
        }
        return $out
    }

    # The ids standing for the message $targetId names (message_alias):
    # a Matrix send's event id (matrix.tcl), a correction's id.
    method aliasesOf {chatJid targetId} {
        $db eval {SELECT alias_id FROM message_alias
            WHERE account_id=$account AND chat_jid=$chatJid AND target_id=$targetId}
    }

    # A Matrix placeholder (unreadable `matrix_key`) decrypted in place
    # (matrix.tcl): its text, sending device, stanza and reply, and since
    # 1.3.0 COLUMNS {location L sticker 0|1 mentions M}, the place or the
    # sticker it opened to and whom it names; it is no placeholder any more. Answers its timestamp, ""
    # when it is none.
    method matrixOpened {chatJid ts body senderFp rawXml replyId {columns {}}} {
        set ts [Int $ts]
        # What the event opened to beside its words: a place,
        # a sticker.
        set location [dict getdef $columns location ""]
        set sticker [expr {[dict getdef $columns sticker 0] ? 1 : 0}]
        set mentions [dict getdef $columns mentions ""]
        $db eval {UPDATE chat_message SET body=$body, sender_fp=$senderFp, raw_xml=$rawXml,
                reply_id=$replyId, unreadable='', encryption='matrix',
                location=$location, sticker=$sticker, mentions=$mentions
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='matrix_key'}
        expr {[$db changes] ? $ts : ""}
    }

    # A Matrix row opened under a key backup's copy of its session
    # (sender_fp `backup`) whose session a vouched key replaced: its
    # sender_fp the sending device's now (matrix.tcl Remark); or one under
    # the sender_fp WAS that another occupant's line repeats (RowFp). Answers
    # its timestamp, "" for none.
    method matrixRemarked {chatJid ts senderFp {was backup}} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET sender_fp=$senderFp
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND encryption='matrix' AND sender_fp=$was}
        expr {[$db changes] ? $ts : ""}
    }

    # A Matrix placeholder (unreadable `matrix_key`) whose key came and
    # that is no message of its own -- an edit or a reaction its patch path
    # applied, a call's or a verification's event (matrix.tcl Handled): no
    # placeholder any more, and folded under a stamp no row has (attached_ts
    # -1), which hides it from every page, count and the chat list
    # (MoveCaptions); never deleted. Answers its timestamp, "" for none.
    method matrixHandled {chatJid ts} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unreadable='', attached_ts=-1
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='matrix_key'}
        expr {[$db changes] ? $ts : ""}
    }

    # The rows of an encrypted event of namespace NS filed as one we cannot
    # read (encryption `unreadable:NS`): {chat_jid timestamp raw_xml} each,
    # flat, oldest first.
    method matrixUnread {ns} {
        set enc unreadable:$ns
        $db eval {SELECT chat_jid, timestamp, raw_xml FROM chat_message
            WHERE account_id=$account AND encryption=$enc AND kind='message' AND retracted=0
            ORDER BY timestamp}
    }

    # One of them a Matrix placeholder after all, waiting for its key
    # (matrix.tcl WaitAfterAll), its body TEXT. Answers its timestamp, "" for
    # none.
    method matrixWaits {chatJid ts ns text} {
        set ts [Int $ts]
        set enc unreadable:$ns
        $db eval {UPDATE chat_message SET body=$text, encryption='matrix', unreadable='matrix_key'
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND encryption=$enc}
        expr {[$db changes] ? $ts : ""}
    }

    # The placeholders that wait for a Megolm key, {CHAT TS ...}, the newest
    # first (matrix.tcl Refile).
    method matrixWaiting {} {
        Hinted eval $db {SELECT chat_jid, timestamp FROM chat_message INDEXED BY chat_message_unreadable
            WHERE account_id=$account AND unreadable != '' AND unreadable='matrix_key'
              AND encryption='matrix' AND kind='message' AND retracted=0
            ORDER BY timestamp DESC}
    }

    # A Matrix placeholder's text: why it stays unread (a withheld key).
    method matrixPlaceholderText {chatJid ts text} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET body=$text
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='matrix_key'}
        expr {[$db changes] ? $ts : ""}
    }

    # A Matrix placeholder (unreadable `matrix_key`) whose late key showed
    # no message (a reaction, applied to its message, or another event)
    # taken off the chat: it leaves pages (get latest, before, after,
    # around), unread counts, the chat list's last row and its activity,
    # lastUnreadable and search, as a folded caption does (attached_ts,
    # here -1, which no row's stamp is), and is no placeholder any more
    # (unreadable ''). The row and its ids stay, so a duplicate of the
    # event or a relation naming it still finds it (rowByTarget, get ids).
    # Answers its timestamp the first time, "" when it is no such row or
    # hidden already; the caller then emits `message <Removed>` once
    # (matrix.tcl DecryptInPlace).
    method matrixHide {chatJid ts} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET attached_ts=-1, unreadable=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='matrix_key' AND attached_ts=0}
        expr {[$db changes] ? $ts : ""}
    }

    # --- Sealed placeholders ---------------------------------------------
    #
    # An OMEMO message the catch-up's newest page could not open out of
    # order is stored as it came (raw_xml its wire stanza, its ids and
    # stamp), unreadable `sealed`: a placeholder like any other (no unread
    # count, no preview, no alert), but no run counts it, so the walk that
    # reaches it in order finds it by its stanza-id (reconcile's `sealed`)
    # and opens it in place. The row keeps its key (chat_jid, timestamp)
    # and its ids throughout, so the host's row is the same row.

    # The placeholder at $ts opened: every column of what it says, from the
    # message dict $msg as a new row would take it (MessageRow), replaces
    # the placeholder's; its stamp, ids and sender stay (an id the row
    # lacks is taken from $msg). Also a live `unknown_sender` placeholder
    # a copy naming its sender opened (Reopenable). A run counting the
    # message lets it go (ReleaseCounted). Answers $ts, or "" when the
    # row is no such placeholder (opened already, or never one).
    method sealedOpened {chatJid ts msg} {
        set ts [Int $ts]
        dict set msg timestamp $ts
        dict set msg chat_jid $chatJid
        set m [MessageRow $msg]
        set opened ""
        $db transaction {
            if {![Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND timestamp=$ts AND kind='message'
                    AND unreadable IN ('sealed', 'unknown_sender', 'waiting')}]} {
                return ""
            }
            set m [$self EphemeralRow $chatJid $m $ts]
            if {$m eq ""} {
                # Its timer ran out before it could be read: no row, as a
                # copy stored that late is none (EphemeralRow).
                set opened [$self sealedHide $chatJid $ts]
                return $opened
            }
            dict with m {
                $db eval {UPDATE chat_message SET body=$body, raw_xml=$raw_xml,
                        encryption=$encryption, sender_fp=$sender_fp,
                        own_id = CASE WHEN own_id = '' THEN $own_id ELSE own_id END,
                        origin_id = CASE WHEN origin_id = '' THEN $origin_id ELSE origin_id END,
                        occupant_id = CASE WHEN occupant_id = '' THEN $occupant_id ELSE occupant_id END,
                        reply_id=$reply_id, reply_to=$reply_to, fail_reason=$fail_reason,
                        mentions_me=$mentions_me, attachments=$attachments, call=$call,
                        forward=$forward, thread=$thread, thread_parent=$thread_parent,
                        media=$media, mentions=$mentions, invite=$invite,
                        invite_room=$invite_room, invite_id=$invite_id,
                        invite_state=$invite_state, omemo_profiles=$omemo_profiles,
                        omemo_left_out=$omemo_left_out, unreadable=$unreadable,
                        notice=$notice, location=$location, sticker=$sticker,
                        sticker_pack=$sticker_pack, sticker_pack_uri=$sticker_pack_uri,
                        fail_text=$fail_text, silent=$silent, attach_to=$attach_to,
                        attached_ts=$attached_ts, attach=$attach, poll=$poll,
                        contact=$contact, spans=$spans, link_metadata=$link_metadata,
                        quick=$quick, eph_ttl=$eph_ttl, eph_expires=$eph_expires,
                        reply_fallback=$reply_fallback,
                        spoiler=$spoiler, spoiler_hint=$spoiler_hint
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
                      AND kind='message' AND unreadable IN ('sealed', 'unknown_sender', 'waiting')}
            }
            set opened $ts
            if {[dict get $m unreadable] eq "" && [dict get $m encryption] ne ""} {
                $db eval {SELECT server_id, origin_id, from_jid FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts} r {
                    $self ReleaseCounted $chatJid $r(server_id) $r(origin_id) $r(from_jid)
                }
            }
        }
        return $opened
    }

    # The placeholder at $ts opened to no row of its own (a reaction, a
    # correction, a heartbeat, what a page would drop): taken off the chat
    # as matrixHide takes a Matrix one (attached_ts -1: off every page,
    # count and preview), its ids kept so a copy walked again is still its
    # duplicate. Also an `unknown_sender` placeholder, which sealedOpened
    # hides when the copy that opened it had outlived its timer. Answers
    # $ts the first time, "" after; the caller emits `message <Removed>`.
    #
    # $part 1: what it opened to went into another row, which its sender's id
    # stands for from then on (addAlias), so it keeps the archive's alone.
    method sealedHide {chatJid ts {part 0}} {
        set ts [Int $ts]
        if {$part} {
            $db eval {UPDATE chat_message SET origin_id='', wire_id=''
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
                  AND kind='message' AND unreadable IN ('sealed', 'unknown_sender', 'waiting')}
        }
        $db eval {UPDATE chat_message SET attached_ts=-1, unreadable=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable IN ('sealed', 'unknown_sender', 'waiting')}
        expr {[$db changes] ? $ts : ""}
    }

    # The placeholders waiting for their carrier to open them (message.tcl
    # "Carriers"), newest first, at most $limit, as sealedRows has them.
    method waitingRows {limit} {
        set limit [Int $limit]
        set out {}
        Hinted eval $db {SELECT chat_jid, timestamp, raw_xml
            FROM chat_message INDEXED BY chat_message_unreadable
            WHERE account_id=$account
              AND kind='message' AND unreadable != '' AND unreadable='waiting'
            ORDER BY timestamp DESC LIMIT $limit} r {
            lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) raw_xml $r(raw_xml)]
        }
        return $out
    }
    # One of them given up on: it keeps its place and reads as $reason, its
    # stanza $rawXml from then on ("": as it is).
    method waitingOver {chatJid ts reason {rawXml ""}} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unreadable='', encryption=$reason,
                raw_xml=CASE WHEN $rawXml != '' THEN $rawXml ELSE raw_xml END
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='waiting'}
        expr {[$db changes] ? $ts : ""}
    }

    # The one-to-one messages of namespace $ns filed as ones we cannot read
    # (encryption `unreadable:NS`, their text $body, the notice of a client
    # without the method, a glob, or $tried, that of one tried with a key),
    # oldest first: {chat_jid timestamp ...}.
    # With them what a process that ended left between the two steps of
    # opening one (foreignWaits): `waiting`, its raw_xml naming <$tag>.
    method foreignRows {ns body tag {tried ""}} {
        set enc unreadable:$ns
        set like %<$tag%
        $db eval {SELECT chat_jid, timestamp FROM chat_message
            WHERE account_id=$account AND kind='message' AND retracted=0 AND chat_jid NOT LIKE '%?join'
              AND ((encryption=$enc AND (body GLOB $body OR ($tried != '' AND body=$tried)))
                OR (unreadable != '' AND unreadable='waiting' AND raw_xml LIKE $like))
            ORDER BY timestamp}
    }
    # One of them about to be opened (sealedOpened, sealedHide).
    method foreignWaits {chatJid ts ns} {
        set ts [Int $ts]
        set enc unreadable:$ns
        $db eval {UPDATE chat_message SET encryption='', unreadable='waiting'
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND encryption=$enc}
    }
    # One of them that does not open: its text $body from now on. 1 when it
    # was another.
    method foreignStays {chatJid ts ns body} {
        set ts [Int $ts]
        set enc unreadable:$ns
        $db eval {UPDATE chat_message SET body=$body, encryption=$enc, unreadable=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND ((encryption=$enc AND body != $body) OR unreadable='waiting')}
        expr {[$db changes] > 0}
    }

    # The placeholders still sealed, oldest first: of $chatJid, or of every
    # chat when it is "" -- what a walk's settle classifies. A list of
    # dicts {chat_jid timestamp server_id origin_id own_id from_jid raw_xml}.
    # One chat's are asked with `chat_jid=$chatJid` stated (a room's
    # settle): `($chatJid = '' OR ...)` ran down the index's every chat.
    method sealedRows {{chatJid ""}} {
        set out {}
        set body {
            lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) \
                server_id $r(server_id) origin_id $r(origin_id) own_id $r(own_id) \
                from_jid $r(from_jid) raw_xml $r(raw_xml)]
        }
        if {$chatJid eq ""} {
            Hinted eval $db {SELECT chat_jid, timestamp, server_id, origin_id, own_id, from_jid, raw_xml
                FROM chat_message INDEXED BY chat_message_unreadable
                WHERE account_id=$account
                  AND kind='message' AND unreadable != '' AND unreadable='sealed'
                ORDER BY timestamp} r $body
        } else {
            Hinted eval $db {SELECT chat_jid, timestamp, server_id, origin_id, own_id, from_jid, raw_xml
                FROM chat_message INDEXED BY chat_message_unreadable
                WHERE account_id=$account AND chat_jid=$chatJid
                  AND kind='message' AND unreadable != '' AND unreadable='sealed'
                ORDER BY timestamp} r $body
        }
        return $out
    }

    # The placeholder at $ts settled as a message this device cannot read:
    # $reason (not_for_us, crypto or unknown_sender) becomes its
    # `unreadable`, and $body, when given, its text (tacky's notice, as a
    # live one's: OnUnreadable). Answers $ts, or "" when it is no sealed
    # placeholder. To count it in its day's run instead, absorbUnreadable
    # it and then sealedHide it: the run then counts it, and its copy
    # walked again is still a duplicate of the hidden row.
    method sealedClassify {chatJid ts reason {body ""}} {
        if {$reason ni {not_for_us crypto unknown_sender}} {
            error "sealedClassify: reason must be not_for_us, crypto or unknown_sender, got: $reason"
        }
        set ts [Int $ts]
        set hasBody [expr {$body ne ""}]
        $db eval {UPDATE chat_message SET unreadable=$reason,
                body = CASE WHEN $hasBody THEN $body ELSE body END
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='sealed'}
        expr {[$db changes] ? $ts : ""}
    }

    # The id of the message a correction's id $id stands for
    # (message_alias), or "" when $id is no alias.
    method aliasOf {chatJid id} {
        One $db {SELECT target_id FROM message_alias
            WHERE account_id=$account AND chat_jid=$chatJid AND alias_id=$id}
    }

    # Whether a send of ours waits for the server in $chatJid: a probe of
    # the pending-sends index (PENDING_INDEX), which holds a handful of rows
    # at most. The unary + keeps SQLite off the primary key, whose
    # (account, chat) prefix it would otherwise take and walk the chat.
    method hasPendingIn {chatJid} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND server_status='pending' AND +chat_jid=$chatJid LIMIT 1}
    }

    # --- Attached captions (XEP-0367; message.tcl FoldCaption) -----------
    #
    # A caption is a row of its own (its edits, retraction, reactions and
    # markers are a message's) with `attach_to` the id its <attach-to/>
    # named. Folded into the media row that id names, it carries that row's
    # stamp as `attached_ts` and is hidden from pages, unread counts and the
    # chat list; RowToDict shows its text as the media row's caption.

    # The caption folded into the media row at $ts that is shown: the
    # newest not retracted, as a column dict, or "".
    # The text of the caption attached to $row (a column dict), "" for none.
    method captionText {chatJid row} {
        if {$row eq "" || ![llength [dict getdef $row attachments {}]]} { return "" }
        set cap [$self captionOf $chatJid [dict get $row timestamp]]
        if {$cap ne ""} { return [string trim [dict get $cap body]] }
        set attach [dict getdef $row attach ""]
        if {$attach ne ""} { return [string trim [dict getdef $attach caption ""]] }
        return ""
    }

    # The caption of the row at $ts. By the partial index of folded rows
    # (chat_message_attached), named: for a bound stamp the planner took
    # the chat's whole key range instead, a read of every row of the chat
    # per call.
    method captionOf {chatJid ts} {
        set ts [Int $ts]
        if {$ts == 0} { return "" }
        lindex [HintedRows $db {SELECT COLS FROM chat_message INDEXED BY chat_message_attached
            WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND attached_ts=$ts AND attached_ts != 0 AND retracted=0
            ORDER BY timestamp DESC LIMIT 1}] 0
    }

    # Every caption row folded into the row at $ts, retracted or not.
    method captionsOf {chatJid ts} {
        set ts [Int $ts]
        if {$ts == 0} { return {} }
        HintedRows $db {SELECT COLS FROM chat_message INDEXED BY chat_message_attached
            WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND attached_ts=$ts AND attached_ts != 0 ORDER BY timestamp}
    }

    # Fold the caption row at $captionTs into the row at $targetTs ($targetTs
    # 0 unfolds it: a visible text row again). A caption that mentions us
    # makes the media row mention us too, the caption being hidden from the
    # counts.
    method foldCaption {chatJid captionTs targetTs} {
        set captionTs [Int $captionTs]
        set targetTs [Int $targetTs]
        $db transaction {
            $db eval {UPDATE chat_message SET attached_ts=$targetTs WHERE account_id=$account
                AND chat_jid=$chatJid AND timestamp=$captionTs}
            if {$targetTs != 0} {
                $db eval {UPDATE chat_message SET mentions_me=1 WHERE account_id=$account
                    AND chat_jid=$chatJid AND timestamp=$targetTs AND EXISTS (
                        SELECT 1 FROM chat_message c WHERE c.account_id=$account
                        AND c.chat_jid=$chatJid AND c.timestamp=$captionTs AND c.mentions_me=1)}
            }
        }
    }

    # The caption rows not folded yet whose attach-to names one of $ids:
    # a media row stored after its caption (an archive walked backwards).
    # `+timestamp`: sorted after the lookup, so SQLite takes
    # chat_message_attach_to and never walks the chat by its key to skip
    # the sort (once per stored file message, it read the whole chat).
    method looseCaptions {chatJid ids} {
        set out {}
        foreach id [lsort -unique $ids] {
            if {$id eq ""} continue
            lappend out {*}[Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='message' AND attach_to != '' AND attach_to=$id
                AND attached_ts=0 ORDER BY +timestamp}]
        }
        return $out
    }

    # Our own media row's caption and album sources still to send
    # (message.tcl SendAttachTail): a Tcl dict, "" for none.
    method setAttach {chatJid ts attach} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET attach=$attach WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
    }

    # Our own rows the server has whose caption or sources are still to go
    # (attach state `wait`), oldest first: of $chatJid, or of every chat
    # with "". Each a dict of the three columns FlushAttachTails reads,
    # chat_jid, timestamp and attach. `attach` stays on a row once its tail
    # went (state `sent`; `retract` reads its src_ids), so these read every
    # captioned file and album of ours ever sent: a room's settle asks for
    # its own chat's alone (chat_message_attach is keyed by chat), and no
    # row's other columns are read, its stanza least of all.
    method attachWaiting {{chatJid ""}} {
        set out {}
        set where [expr {$chatJid eq "" ? "" : { AND chat_jid=$chatJid}}]
        Hinted eval $db "SELECT chat_jid, timestamp, attach
                FROM chat_message INDEXED BY chat_message_attach
                WHERE account_id=\$account$where AND kind='message' AND attach != ''
                  AND own_id != '' AND server_status='' AND retracted=0
                ORDER BY timestamp, rowid" r {
            if {[dict getdef $r(attach) state ""] eq "wait"} {
                lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) attach $r(attach)]
            }
        }
        return $out
    }

    # Our own album rows with source messages the server has not acked
    # (message.tcl SourceWrite, AckSources), oldest first; as attachWaiting.
    method attachSourcesPending {{chatJid ""}} {
        set out {}
        set where [expr {$chatJid eq "" ? "" : { AND chat_jid=$chatJid}}]
        Hinted eval $db "SELECT chat_jid, timestamp, attach, encryption, server_status
                FROM chat_message INDEXED BY chat_message_attach
                WHERE account_id=\$account$where AND kind='message' AND attach != ''
                  AND own_id != '' AND retracted=0 AND attach LIKE '%src_pending%'
                ORDER BY timestamp, rowid" r {
            if {[llength [dict getdef $r(attach) src_pending {}]]} {
                lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) attach $r(attach) \
                    encryption $r(encryption) server_status $r(server_status)]
            }
        }
        return $out
    }

    method rowByOwnId {chatJid ownId} {
        if {$ownId eq ""} { return "" }
        lindex [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND own_id != '' AND own_id=+$ownId
            LIMIT 1}] 0
    }

    # Clear one chat's history from view, or every chat's with "". With
    # `preserve_history` off it is deleted (ClearDelete). On (the default),
    # its messages (and call logs, invites, notices: every row of kind
    # `message`) move to message_archive, each as the column dict it was,
    # and its holes, the read watermark, the archive cursor mark and the
    # unreadable ids a run counted go. Nothing a message said is deleted
    # (since 1.1.3): its revisions, reactions, aliases and pending patches,
    # the notification policy and a WebXDC app's state stay where they
    # are, and a copy the archive brings back finds them again. Returns the
    # row count that left the chat. The full-text index follows through
    # the delete trigger, so an archived row is not found by search.
    # $keep 1 archives whatever `preserve_history` says: a chat tacky
    # itself takes back (message.tcl RecoverRoomChat), not
    # one the user cleared.
    method clearChat {{chatJid ""} {keep 0}} {
        if {!$keep && ![$self preserving]} { return [$self ClearDelete $chatJid] }
        set n 0
        # Every chat: one chat at a time, each in a transaction of its own,
        # so neither the rows nor the write lock of a whole account's
        # history are held at once; what is left of
        # the bookkeeping of chats with no rows goes after.
        if {$chatJid eq ""} {
            foreach c [$db eval {SELECT DISTINCT chat_jid FROM chat_message
                    WHERE account_id=$account}] {
                incr n [$self clearChat $c]
            }
            $db transaction {
                foreach t {chat_archive_mark chat_unreadable_msg chat_own_read chat_reader} {
                    $db eval "DELETE FROM $t WHERE account_id=\$account"
                }
                set Marks {}
            }
            return $n
        }
        set now [tacky::clock microseconds]
        $db transaction {
            # Each row copied as it is read, never the chat's rows at once.
            $db eval {SELECT * FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND kind='message'} r {
                # An ephemeral message (XEP-0466) is archived like any
                # other: `preserve_history` on keeps every message.
                set row {}
                foreach c $r(*) { if {$c ne "account_id"} { dict set row $c $r($c) } }
                set rowTs $r(timestamp)
                $db eval {INSERT OR REPLACE INTO message_archive
                    (account_id, chat_jid, timestamp, archived_at, row)
                    VALUES ($account, $chatJid, $rowTs, $now, $row)}
            }
            # One chat here ("" went above): `chat_jid=$chatJid` stated, so
            # each delete takes the chat's rows by the key, where
            # `($chatJid = '' OR ...)` scanned the account's.
            $db eval {DELETE FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid}
            set n [$db changes]
            $db eval {DELETE FROM chat_archive_mark WHERE account_id=$account
                AND chat_jid=$chatJid}
            $db eval {DELETE FROM chat_unreadable_msg WHERE account_id=$account
                AND chat_jid=$chatJid}
            set Marks [dict remove $Marks $chatJid]
            $db eval {DELETE FROM chat_own_read WHERE account_id=$account
                AND chat_jid=$chatJid}
            $db eval {DELETE FROM chat_reader WHERE account_id=$account
                AND chat_jid=$chatJid}
        }
        return $n
    }

    # clearChat with `preserve_history` off: one chat's rows (messages,
    # holes, call logs, their reactions, poll votes, patches, aliases and revisions,
    # the read watermark), or every chat's with "", deleted. The
    # notification policy stays: a muted chat emptied is still muted. The
    # full-text index follows through the delete trigger; the WebXDC tables
    # are cleared too. Returns the row count.
    method ClearDelete {chatJid} {
        set n 0
        # The chat named plainly when there is one, so each delete takes
        # its rows by the key rather than scanning the account's.
        set which [expr {$chatJid eq "" ? "" : { AND chat_jid=$chatJid}}]
        $db transaction {
            $db eval "DELETE FROM chat_message WHERE account_id=\$account$which"
            set n [$db changes]
            foreach table {message_reaction message_patch message_alias chat_archive_mark
                    chat_unreadable_msg message_revision message_archive chat_own_read chat_reader
                    webxdc_update webxdc_instance} {
                $db eval "DELETE FROM $table WHERE account_id=\$account$which"
            }
            set Marks [expr {$chatJid eq "" ? {} : [dict remove $Marks $chatJid]}]
        }
        $self Scrub
        return $n
    }

    # After a purge: the store checkpoints and truncates its write-ahead
    # log, whose frames still hold the deleted rows (tacky_store scrub; a
    # no-op inside a caller's transaction or burst).
    method Scrub {} {
        catch {$options(-store) scrub}
        return
    }

    # Delete the message rows of $chatJid whose ids (chat_message.id) are
    # $ids (`message delete`), with the captions folded into each
    # (foldCaption): the row a view draws is the file and its words. With
    # `preserve_history` on (the default) nothing is deleted: each row moves
    # to message_archive as clearChat moves one, its revisions, reactions
    # and downloaded files kept. Off, each is deleted with its revisions,
    # its reactions, votes, patches and aliases and an archived copy of it
    # (DropRow). Either way the ids it went by go into message_deleted, so
    # the copy the archive, a carbon or a room's reflection brings later is
    # known (isDeleted) and not stored again, which clearChat's rows are.
    # Any number of ids, in one transaction: every statement names one row
    # (bound by its own few variables, never an IN list of the ids), so
    # SQLite's limit on a statement's variables is never met. An id no
    # message row of the chat has is passed over (message.tcl checks them
    # first). The read watermark is not touched: a point a row
    # deleted there stood at still reads the rows below it as read. Answers
    # {ids I urls U}: the ids of the rows that went, those named first and
    # the captions after, and with the setting off the urls of their files
    # no live row still shows, for message.tcl UncacheUrls.
    method deleteRows {chatJid ids} {
        set keep [$self preserving]
        set now [tacky::clock microseconds]
        set gone {}
        set urls {}
        $db transaction {
            set rows {}
            set seen {}
            foreach id $ids {
                set ts [$self stampOf $chatJid $id]
                if {$ts eq ""} continue
                set row [$self rowAt $chatJid $ts]
                if {$row eq "" || [dict get $row kind] ne "message"} continue
                lappend rows $row
                dict set seen [dict get $row id] 1
            }
            foreach row $rows {
                foreach cap [$self captionsOf $chatJid [dict get $row timestamp]] {
                    if {[dict exists $seen [dict get $cap id]]} continue
                    dict set seen [dict get $cap id] 1
                    lappend rows $cap
                }
            }
            foreach row $rows {
                set ts [Int [dict get $row timestamp]]
                # A run deleted: the messages it counted are unread no more.
                # Their ids stay, so the archive read again does not count
                # them, and make the run, anew.
                if {[dict get $row unreadable] eq "run"} {
                    lassign [DayBounds [dict get $row unreadable_run last_ts]] lo hi
                    $db eval {UPDATE chat_unreadable_msg SET live=0 WHERE account_id=$account
                        AND chat_jid=$chatJid AND timestamp >= $lo AND timestamp < $hi}
                }
                foreach {kind col} {server server_id own own_id origin origin_id} {
                    set wid [dict get $row $col]
                    if {$wid eq ""} continue
                    set fj ""
                    set fr ""
                    set bh ""
                    if {$kind eq "origin"} {
                        set fj [dict get $row from_jid]
                        set fr [dict get $row from_resource]
                        set bh [BodyHash [FirstWords $db $account $row]]
                    }
                    $db eval {INSERT OR IGNORE INTO message_deleted
                        (account_id, chat_jid, wire_id, kind, from_jid, from_resource, deleted_at, body_hash)
                        VALUES ($account, $chatJid, $wid, $kind, $fj, $fr, $now, $bh)}
                }
                if {$keep} {
                    $db eval {SELECT * FROM chat_message WHERE account_id=$account
                            AND chat_jid=$chatJid AND timestamp=$ts} r {
                        set copy {}
                        foreach c $r(*) { if {$c ne "account_id"} { dict set copy $c $r($c) } }
                        $db eval {INSERT OR REPLACE INTO message_archive
                            (account_id, chat_jid, timestamp, archived_at, row)
                            VALUES ($account, $chatJid, $ts, $now, $copy)}
                    }
                    $db eval {DELETE FROM chat_message WHERE account_id=$account
                        AND chat_jid=$chatJid AND timestamp=$ts}
                } else {
                    lappend urls {*}[$self DropRow $chatJid $row]
                }
                lappend gone [dict get $row id]
            }
        }
        if {$keep} {
            set urls {}
        } else {
            set urls [$self UnshownUrls $urls]
            if {[llength $gone]} { $self Scrub }
        }
        return [dict create ids $gone urls $urls]
    }

    # Some files of the message row at $ts leave it on this device
    # (`message delete_files`, since 1.3.0-rc1): its attachments become
    # $keep (the rest, in their order, the caller's choice) and the urls of
    # those that went leave its body, which falls back to the first kept
    # file's url when nothing else is left of it, as a file's row reads;
    # its media kinds follow. Nothing else of the row changes: its ids,
    # its raw stanza, its revisions and its caption stay. Answers the urls
    # of the files that went that no live row shows any more, for
    # message.tcl UncacheUrls.
    method dropFiles {chatJid ts keep} {
        set ts [Int $ts]
        set row [$self rowAt $chatJid $ts]
        if {$row eq ""} { return {} }
        set keptUrls {}
        foreach a $keep { lappend keptUrls [dict getdef $a url ""] }
        set goneUrls {}
        set map {}
        foreach a [dict get $row attachments] {
            set u [dict getdef $a url ""]
            if {$u eq "" || $u in $keptUrls} continue
            lappend goneUrls $u
            lappend map $u ""
        }
        set body [dict get $row body]
        if {[llength $map]} {
            set stripped [string trim [string map $map $body]]
            if {$stripped ne [string trim $body]} {
                set body $stripped
                if {$body eq "" && [llength $keep]} {
                    set body [dict getdef [lindex $keep 0] url ""]
                }
            }
        }
        set media [MediaKinds $keep $body]
        $db eval {UPDATE chat_message SET attachments=$keep, body=$body, media=$media
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        $self UnshownUrls $goneUrls
    }

    # Whether a message of $chatJid with these ids is one the user deleted
    # here (deleteRows): its stanza-id or our own id, or its origin-id from
    # the same author (from_jid and from_resource as the row had them; ""
    # for $fromJid skips that test), as IsDuplicate matches a row -- and,
    # as IsDuplicate does, in a 1:1 chat from another resource of
    # the same sender when the body is the deleted one's (its hash kept):
    # a fresh session replays a send from a new resource, which would
    # else slip past this check and be stored again. In a room the
    # resource is the occupant and stays part of
    # the key.
    # An origin-id is the sender's to use again: a message stamped after the
    # deletion is the deleted one only with the words it came with (or where
    # they are not known), and only within SameIdUs of it (a replay); $ts "" asks nothing of the time.
    method isDeleted {chatJid serverId ownId originId {fromJid ""} {fromResource ""} {body ""} {ts ""}} {
        IsDeleted $db $account $chatJid $serverId $ownId $originId $fromJid $fromResource $body $ts
    }

    proc IsDeleted {db account jid serverId ownId originId fromJid fromResource {body ""} {ts ""}} {
        foreach {kind wid} [list server $serverId own $ownId] {
            if {$wid ne "" && [$db exists {SELECT 1 FROM message_deleted
                    WHERE account_id=$account AND chat_jid=$jid AND wire_id=$wid
                      AND kind=$kind}]} { return 1 }
        }
        if {$originId eq "" || $fromJid eq ""} { return 0 }
        set anyResource [expr {![string match {*\?join} $jid]}]
        set hash [BodyHash $body]
        set bh [if {$anyResource} {string cat $hash}]
        set ts [if {$ts ne ""} {Int $ts} else {expr {0}}]
        set replay [expr {$ts - $::tacky_messagestore::SameIdUs}]
        $db exists {SELECT 1 FROM message_deleted
            WHERE account_id=$account AND chat_jid=$jid AND wire_id=$originId
              AND kind='origin' AND from_jid=$fromJid
              AND (from_resource=$fromResource
                   OR ($bh != '' AND body_hash=$bh))
              AND (deleted_at >= $ts OR (body_hash IN ('', $hash) AND deleted_at >= $replay))}
    }

    # BODY as the raw_xml of a row that came with it holds it.
    proc Said {body} {
        set x [::tacky::core::xml::write [j body -body $body]]
        string range $x [string first > $x] end
    }

    # The words the row dict ROW came with, "" where they are not known any
    # more: a correction, a retraction or a file taken off since.
    proc FirstWords {db account row} {
        set jid [dict get $row chat_jid]
        set ts [Int [dict get $row timestamp]]
        set body [dict getdef $row body ""]
        if {[dict getdef $row edited_ts 0] != 0 || [dict getdef $row retracted 0] != 0} {
            return [One $db {SELECT body FROM message_revision
                WHERE account_id=$account AND chat_jid=$jid AND target_ts=$ts AND kind='original'}]
        }
        set raw [dict getdef $row raw_xml ""]
        # (A stanza kept with no words, a sealed one's, says nothing of them.)
        if {[string first </body> $raw] >= 0 && [string first [Said $body] $raw] < 0} { return "" }
        return $body
    }

    # The sha-256 of a body in hex, as message_deleted keeps it; "" for none.
    proc BodyHash {body} {
        if {$body eq ""} { return "" }
        # As a string, not the byte array `binary encode hex` makes: the
        # STRICT table takes TEXT, and sqlite binds a pure byte array as a BLOB.
        string tolower [binary encode hex [tacky::crypto::digest sha-256 [encoding convertto utf-8 $body]]]
    }

    # Whether $id, any wire id, named a message of $chatJid deleted here
    # (deleteRows): a patch naming it is dropped, not held (addPendingPatch).
    method deletedId {chatJid id} {
        if {$id eq ""} { return 0 }
        $db exists {SELECT 1 FROM message_deleted
            WHERE account_id=$account AND chat_jid=$chatJid AND wire_id=$id}
    }

    # Whether $chatJid is an OTR secret chat, whose rows are OTR's alone.
    method OtrOnly {chatJid} {
        set client $options(-client)
        if {$client eq "" || [string first / $chatJid] < 0} { return 0 }
        expr {![catch {$client privateChat $chatJid} p] && $p eq "otr"}
    }

    # An OTR secret chat's rows that are not OTR's -- what a 0.8.1 store
    # filed under the device's full JID from the archive (OMEMO the device
    # could not read) -- moved to message_archive as clearChat moves a
    # chat's rows: out of the page, the preview and the counts, nothing
    # deleted. Its unreadable bookkeeping goes with them (OTR keeps none).
    # Returns how many rows left the chat.
    method archiveForeign {chatJid} {
        set now [tacky::clock microseconds]
        set n 0
        $db transaction {
            set stamps {}
            $db eval {SELECT * FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND kind='message' AND encryption != 'otr'} r {
                set row {}
                foreach c $r(*) { if {$c ne "account_id"} { dict set row $c $r($c) } }
                set rowTs $r(timestamp)
                $db eval {INSERT OR REPLACE INTO message_archive
                    (account_id, chat_jid, timestamp, archived_at, row)
                    VALUES ($account, $chatJid, $rowTs, $now, $row)}
                lappend stamps $rowTs
            }
            foreach ts $stamps {
                $db eval {DELETE FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND timestamp=$ts}
                incr n [$db changes]
            }
            if {$n} {
                $db eval {DELETE FROM chat_unreadable_msg WHERE account_id=$account
                    AND chat_jid=$chatJid}
                $db eval {DELETE FROM chat_archive_mark WHERE account_id=$account
                    AND chat_jid=$chatJid}
                set Marks [dict remove $Marks $chatJid]
            }
        }
        return $n
    }

    # The rows clearChat moved out of $chatJid (every chat's with ""), as
    # the column dicts they were, oldest first; a row cleared twice once,
    # as it was last.
    method archived {{chatJid ""}} {
        set out {}
        $db eval {SELECT row FROM message_archive WHERE account_id=$account
                AND ($chatJid = '' OR chat_jid=$chatJid) ORDER BY timestamp} {
            lappend out $row
        }
        return $out
    }

    # --- Invites ----------------------------------------------------------
    # A row that is an invitation (message.tcl, "Invites") keeps the invite
    # dict, its room and id, and what became of it (invite_state: '' while
    # pending). A room's own membership is not stored: a group chat invite
    # reads `joined` from its bookmark (message.tcl InviteContent). One that
    # took us into its room is `accepted` (message.tcl InvitesAccepted):
    # used up, no request that waits, though the room is left again.

    # The invite stored at $ts in $chatJid as {invite state}, or "" when that
    # row is none.
    method inviteAt {chatJid ts} {
        set ts [Int $ts]
        set found ""
        $db eval {SELECT invite, invite_state FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND invite != ''} r {
            set found [dict create invite $r(invite) state $r(invite_state)]
        }
        return $found
    }

    # An invite row's invite dict rewritten in place (message.tcl
    # FoldInvites: a second invitation from the same room merged into it).
    method setInvite {chatJid ts invite} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET invite=$invite
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND invite != ''}
    }

    method setInviteState {chatJid ts state} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET invite_state=$state
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND invite != ''}
    }

    # Every invite of $kind (room or call) to $room, wherever it sits, as
    # {chat_jid ts}, oldest first.
    method invitesToRoom {room {kind ""}} {
        set out {}
        $db eval {SELECT chat_jid, timestamp, invite FROM chat_message
            WHERE account_id=$account AND invite_room != '' AND invite_room=$room AND kind='message'
            ORDER BY timestamp} r {
            if {$kind ne "" && [dict getdef $r(invite) kind ""] ne $kind} continue
            lappend out [list $r(chat_jid) $r(timestamp)]
        }
        return $out
    }

    # The rows of $chatJid carrying the call invite $id, as {ts state room}.
    method invitesById {chatJid id} {
        set out {}
        $db eval {SELECT timestamp, invite_state, invite_room FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND invite_id=$id
              AND invite_id != '' AND kind='message'} r {
            lappend out [list $r(timestamp) $r(invite_state) $r(invite_room)]
        }
        return $out
    }

    # The newest invite of $kind in $chatJid, as {ts room}, or "": off the
    # account's invites, as pendingInvite.
    method newestInvite {chatJid kind} {
        set found ""
        Hinted eval $db {SELECT timestamp, invite_room, invite FROM chat_message
            INDEXED BY chat_message_invite_room
            WHERE account_id=$account AND chat_jid=$chatJid AND invite_room != ''
              AND kind='message' ORDER BY timestamp DESC} r {
            if {[dict getdef $r(invite) kind ""] ne $kind} continue
            set found [list $r(timestamp) $r(invite_room)]
            break
        }
        return $found
    }

    # Whether $chatJid holds a group chat invite not yet turned down. Read
    # off the account's invites (chat_message_invite_room: a room invite
    # always names its room) rather than the chat's every row: the chat
    # list asks it for each room it lists that is not joined, and a room
    # with a long history took milliseconds each time (12 ms at 50,000
    # rows).
    method pendingInvite {chatJid} {
        foreach inv [Hinted eval $db {SELECT invite FROM chat_message
                INDEXED BY chat_message_invite_room
                WHERE account_id=$account AND invite_room != '' AND chat_jid=$chatJid
                  AND kind='message' AND invite != '' AND invite_state = ''}] {
            if {[dict getdef $inv kind ""] eq "room"} { return 1 }
        }
        return 0
    }

    # Whether everything $chatJid holds is invitations turned down: a room
    # we were only ever invited to, and said no.
    method onlyDeclinedInvites {chatJid} {
        expr {[Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'}]
              && ![Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                    AND (invite = '' OR invite_state != 'declined')}]}
    }

    # Every room invite with no state yet that sits in its room's own chat,
    # as {chat_jid ts room}, oldest first.
    method pendingRoomInvites {} {
        set out {}
        $db eval {SELECT chat_jid, timestamp, invite, invite_room FROM chat_message
            WHERE account_id=$account AND kind='message' AND invite_room != ''
              AND invite_state = '' AND chat_jid = invite_room || '?join'
            ORDER BY timestamp} r {
            if {[dict getdef $r(invite) kind ""] ne "room"} continue
            lappend out [list $r(chat_jid) $r(timestamp) $r(invite_room)]
        }
        return $out
    }

    # Every invite row, as {chat_jid timestamp body raw_xml invite}: the
    # one-time tidy of 1.2.6 (message.tcl TidyInvites) reads them.
    method inviteRows {} {
        set out {}
        $db eval {SELECT chat_jid, timestamp, body, raw_xml, invite FROM chat_message
            WHERE account_id=$account AND kind='message' AND invite != ''} r {
            lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) \
                body $r(body) raw_xml $r(raw_xml) invite $r(invite)]
        }
        return $out
    }

    # An invite row's body and stored stanza rewritten in place (the tidy's
    # redaction of a room password), nothing else of it touched.
    method redactInvite {chatJid ts body rawXml} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET body=$body, raw_xml=$rawXml
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND invite != ''}
    }

    # The plain chats (no `?join`, no resource) holding an invite to the
    # chat's own JID: a room taken for a contact.
    # The invite rows by chat_message_invite_room (`invite_room != ''`
    # stated; else the planner walks the account), in chat order.
    method selfInviteChats {} {
        Hinted eval $db {SELECT DISTINCT chat_jid FROM chat_message INDEXED BY chat_message_invite_room
            WHERE account_id=$account AND kind='message' AND invite != ''
              AND invite_room != '' AND invite_room=chat_jid AND chat_jid NOT LIKE '%?join'
              AND chat_jid NOT LIKE '%/%'
            ORDER BY chat_jid}
    }

    # Whether $chatJid holds invites to itself and nothing else: no row of
    # another kind but holes, no message that is no such invite, nothing
    # cleared into the archive.
    method onlySelfInvites {chatJid} {
        expr {[Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'}]
              && ![Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind != 'hole'
                    AND (kind != 'message' OR invite = '' OR invite_room != chat_jid)}]
              && ![Exists $db {SELECT 1 FROM message_archive
                  WHERE account_id=$account AND chat_jid=$chatJid}]}
    }

    # Whether $chatJid, a plain chat with a room's own JID, holds nothing
    # but what a host that took the room for a contact leaves there
    # (message.tcl TidyRoomChats): the room's own invites to itself,
    # our own sends (each went to the room as a 1:1 message, which a room
    # refuses), the room's own XEP-0158 challenges (its
    # captcha on our join or MUC/Sub subscribe, a <captcha/> in the row's
    # stanza), holes; and at least one message. An incoming row of any
    # other kind is someone's word, and keeps it.
    #
    # $known 1: the JID is a room on record (a bookmark, a
    # room known or subscribed to, rows in its room?join chat), and every
    # message from the chat's own JID is the room's traffic too -- what an
    # older build filed there from the room's archive or the MUC/Sub copies
    # in ours, once a host had opened the room's bare JID as a contact's:
    # no person writes from a room's JID.
    method onlyRoomChatRows {chatJid {known 0}} {
        set known [expr {$known ? 1 : 0}]
        expr {[Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'}]
              && ![Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind != 'hole'
                    AND (kind != 'message'
                         OR (own_id = '' AND (invite = '' OR invite_room != chat_jid)
                             AND NOT (from_jid = chat_jid
                                      AND ($known OR instr(raw_xml, 'urn:xmpp:captcha') > 0))))}]}
    }

    # The plain chats holding a XEP-0158 challenge from their own JID (a
    # room's, filed as a contact's message): TidyRoomChats' candidates
    # beside the self-invite chats.
    # Off chat_message_self_challenge, whose condition the statement
    # states word for word (storage.tcl SWEEP_INDEX), so no incoming
    # row's stanza is read for it.
    method selfChallengeChats {} {
        Hinted eval $db {SELECT DISTINCT chat_jid FROM chat_message INDEXED BY chat_message_self_challenge
            WHERE account_id=$account AND kind = 'message' AND own_id = ''
              AND from_jid = chat_jid AND instr(raw_xml, 'urn:xmpp:captcha') > 0
              AND chat_jid NOT LIKE '%?join' AND chat_jid NOT LIKE '%/%'
            ORDER BY chat_jid}
    }

    # The plain chats whose JID is also a room's with rows here (a
    # room?join chat of the same bare JID): TidyRoomChats' candidates
    # beside the bookmarked rooms. Chat by chat down the
    # primary key (newestArchived says how), each plain one asked for its
    # room's chat and a message of its own by the key: the DISTINCT over
    # the account would read every row of it once a client run.
    method plainChatsOfRooms {} {
        $db eval {WITH RECURSIVE chats(jid) AS (
                SELECT MIN(chat_jid) FROM chat_message WHERE account_id=$account
                UNION ALL
                SELECT (SELECT MIN(chat_jid) FROM chat_message
                        WHERE account_id=$account AND chat_jid > chats.jid)
                    FROM chats WHERE chats.jid IS NOT NULL)
            SELECT jid FROM chats
            WHERE jid IS NOT NULL AND jid NOT LIKE '%?join' AND jid NOT LIKE '%/%'
              AND EXISTS (SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid = chats.jid || '?join')
              AND EXISTS (SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid = chats.jid AND kind='message')}
    }

    # The invite rows of $chatJid to its own JID, each as the row dict
    # `store` takes (TidyRoomChats files them in the room's chat).
    method selfInviteRowsOf {chatJid} {
        set out {}
        $db eval {SELECT timestamp, from_jid, from_resource, body, server_id,
                origin_id, raw_xml, invite, invite_state FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND invite != '' AND invite_room=chat_jid
            ORDER BY timestamp} r {
            lappend out [dict create timestamp $r(timestamp) from_jid $r(from_jid) \
                from_resource $r(from_resource) body $r(body) server_id $r(server_id) \
                own_id "" origin_id $r(origin_id) raw_xml $r(raw_xml) invite $r(invite) \
                invite_state $r(invite_state)]
        }
        return $out
    }

    # Whether $chatJid holds a call row for the call $sid, among its newest
    # CALL_SID_REACH call rows (calls.tcl ObserveArchive asks it of an
    # archived propose: a call the call tier's ledger or a run before a
    # restart logged is not logged again). The sid is
    # in the row's `call` dict, not a column of its own: the chat's last
    # call rows are read and their dicts asked. Down the account's call rows
    # (chat_message_call, `+chat_jid` keeps the planner off the chat's key):
    # down the chat's key it would read every message of a chat with fewer calls.
    method callLogged {chatJid sid} {
        if {$sid eq ""} { return 0 }
        set limit $CALL_SID_REACH
        foreach call [$db eval {SELECT call FROM chat_message
                WHERE account_id=$account AND +chat_jid=$chatJid AND kind='message'
                  AND call != '' ORDER BY timestamp DESC LIMIT $limit}] {
            if {![catch {dict get $call sid} s] && $s eq $sid} { return 1 }
        }
        return 0
    }

    # Logged calls across every chat, newest first; $before "" for the newest
    # page, else the stamp to page back from. Down chat_message_call from
    # the page's start, stopping at its end; the bound is a statement's own
    # (`$beforeTs IS NULL OR ...` kept the planner off the index's range):
    # without the index every row of the account was read for a page, and
    # the call rows sorted.
    method callRows {limit {before ""}} {
        set limit [expr {max([Int $limit], 0)}]
        if {$before eq ""} {
            set rows [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND kind='message' AND call != ''
                ORDER BY timestamp DESC LIMIT $limit}]
        } else {
            set beforeTs [Int $before]
            set rows [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND kind='message' AND call != ''
                  AND timestamp < $beforeTs
                ORDER BY timestamp DESC LIMIT $limit}]
        }
        lmap row $rows { $self RowToDict $row }
    }

    # The media browser's page (MEDIA.md §3): rows of $chatJid ("" for the
    # account) carrying media, newest first, $limit at a time; $kind "" for
    # any, `media` for image or video, else one kind; $before "" for the
    # newest page, else the stamp to page back from. A sticker (sticker 1,
    # whose media is `image` from its mime) is no media the chat shared:
    # neither here nor in mediaCounts.
    # The chat and the bound are stated only when given: an optional
    # `($chatJid IS NULL OR chat_jid=$chatJid)` kept the planner to the
    # account's range of chat_message_media, so one chat's page read and
    # sorted every media row of the account; stated, the chat's rows are
    # walked newest first and the walk stops at the page's end.
    method mediaRows {chatJid kind limit {before ""}} {
        set limit [expr {max([Int $limit], 0)}]
        if {$kind eq ""} { unset kind }
        set sql {SELECT COLS FROM chat_message
            WHERE account_id=$account AND kind='message' AND retracted=0 AND media != ''
              AND sticker=0
              AND ($kind IS NULL
                   OR ($kind='media' AND (instr(' '||media||' ', ' image ') > 0
                                       OR instr(' '||media||' ', ' video ') > 0))
                   OR instr(' '||media||' ', ' '||$kind||' ') > 0)}
        if {$chatJid ne ""} { append sql { AND chat_jid=$chatJid} }
        if {$before ne ""} {
            set beforeTs [Int $before]
            append sql { AND timestamp < $beforeTs}
        }
        append sql { ORDER BY timestamp DESC LIMIT $limit}
        set rows [Rows $db $sql]
        if {$chatJid ne ""} { return [$self Dressed $rows] }
        lmap row $rows { $self RowToDict $row }
    }

    # kind -> count over the rows mediaRows pages, every kind present (0
    # when none) plus `media`, the image-or-video union. Counted per
    # distinct `media` set in the statement (a handful of them), the chat
    # stated plainly as in mediaRows, rather than every row's set read out.
    method mediaCounts {chatJid} {
        set kinds {image video audio file webxdc link}
        set out [dict create]
        foreach k $kinds { dict set out $k 0 }
        set media 0
        set sql {SELECT media, COUNT(*) FROM chat_message
                WHERE account_id=$account AND kind='message' AND retracted=0 AND media != ''
                  AND sticker=0}
        if {$chatJid ne ""} { append sql { AND chat_jid=$chatJid} }
        append sql { GROUP BY media}
        foreach {kindSet n} [$db eval $sql] {
            set visual 0
            foreach word [split $kindSet " "] {
                if {$word in $kinds} {
                    dict incr out $word $n
                    if {$word in {image video}} { set visual 1 }
                }
            }
            if {$visual} { incr media $n }
        }
        dict set out media $media
        return $out
    }

    # The newest message of one chat as a message dict, or "" when it has
    # none. A hole is not a message and is never the answer, nor is an OMEMO
    # message this device cannot read (a placeholder, a run) but for a live
    # one newer than all it can read (liveUnreadable): the row that shows it. Notices are not, but for
    # the subscription notices (roster.tcl Notice: a contact
    # request and its answer), which date and preview a chat that has
    # nothing else, so a request's chat stays in the list once answered;
    # their dict is stored with `type` first, which the test reads.
    method lastMessage {chatJid} {
        set row [lindex [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND attached_ts=0 AND unreadable=''
              AND (notice='' OR substr(notice, 1, 17)='type subscription')
            ORDER BY timestamp DESC LIMIT 1}] 0]
        set live [$self liveUnreadable $chatJid]
        if {$live ne "" && ($row eq "" || [lindex $live 0] > [dict get $row timestamp])} {
            return [$self MessageAt $chatJid [lindex $live 1]]
        }
        if {$row eq ""} { return "" }
        return [$self RowToDict $row]
    }

    # The message row at $ts as a message dict.
    method MessageAt {chatJid ts} {
        $self RowToDict [lindex [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND timestamp=$ts}] 0]
    }

    # The newest subscription notice of a chat (roster.tcl Notice) as its
    # notice dict, "" when it has none.
    method lastSubscriptionNotice {chatJid} {
        lindex [$db eval {SELECT notice FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND substr(notice, 1, 17)='type subscription'
            ORDER BY timestamp DESC LIMIT 1}] 0
    }

    # chat_jid -> newest message dict, for every chat with history, in one
    # pass. What a chat list previews from without a `get` per row.
    # timestamp is unique within a chat, so the join picks one row per chat.
    method lastMessages {} {
        set out {}
        # Chat by chat down the primary key, each chat's newest such row
        # read from its newest end (newestArchived says why): the GROUP BY
        # over the account read every row of it, page by page decrypted
        # again on an encrypted store, at every `chatlist get` (0.67 s at
        # 62,000 messages, three times a catch-up as the host redraws).
        foreach row [Rows $db {WITH RECURSIVE chats(jid) AS (
                    SELECT MIN(chat_jid) FROM chat_message WHERE account_id=$account
                    UNION ALL
                    SELECT (SELECT MIN(chat_jid) FROM chat_message
                            WHERE account_id=$account AND chat_jid > chats.jid)
                        FROM chats WHERE chats.jid IS NOT NULL)
                SELECT COLS FROM chat_message WHERE rowid IN (
                    SELECT (SELECT rowid FROM chat_message
                            WHERE account_id=$account AND chat_jid=chats.jid AND kind='message'
                              AND attached_ts=0 AND unreadable=''
                              AND (notice='' OR substr(notice, 1, 17)='type subscription')
                            ORDER BY timestamp DESC LIMIT 1)
                        FROM chats WHERE jid IS NOT NULL)
                ORDER BY timestamp DESC}] {
            dict set out [dict get $row chat_jid] [$self RowToDict $row]
        }
        dict for {chat live} [$self liveUnreadables] {
            lassign $live ts rowTs
            if {$ts > [dict getdef $out $chat timestamp 0]} {
                dict set out $chat [$self MessageAt $chat $rowTs]
            }
        }
        return $out
    }

    # The stamp of a chat's newest row this device cannot read (a run, a
    # placeholder), or "" when it has none: what dates a chat that has
    # nothing readable for lastMessage, so it is in the chat list all the
    # same.
    method lastUnreadable {chatJid} {
        Hinted onecolumn $db {SELECT MAX(timestamp) FROM chat_message INDEXED BY chat_message_unreadable
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND unreadable != ''}
    }

    # chat_jid -> lastUnreadable, for every chat that has such a row, in
    # one pass, over chat_message_unreadable's few rows.
    method lastUnreadables {} {
        Hinted eval $db {SELECT chat_jid, MAX(timestamp) FROM chat_message INDEXED BY chat_message_unreadable
            WHERE account_id=$account AND kind='message' AND unreadable != ''
            GROUP BY chat_jid}
    }

    # chat_jid -> newest message timestamp, most recent chat first; what this
    # device cannot read moves no chat up but as lastMessage has it, nor does a row
    # taken off the chat (matrixHide's attached_ts -1; a folded caption,
    # attached_ts its media row's stamp, still does).
    method activity {} {
        # Chat by chat down the primary key, each chat's newest such row read
        # from its newest end (newestArchived says why): a GROUP BY over the
        # account read every row of it at each client's start.
        set out {}
        set live [$self liveUnreadables]
        $db eval {WITH RECURSIVE chats(jid) AS (
                SELECT MIN(chat_jid) FROM chat_message WHERE account_id=$account
                UNION ALL
                SELECT (SELECT MIN(chat_jid) FROM chat_message
                        WHERE account_id=$account AND chat_jid > chats.jid)
                    FROM chats WHERE chats.jid IS NOT NULL)
            SELECT jid, (SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=chats.jid
                      AND kind='message' AND unreadable='' AND attached_ts >= 0
                      AND (notice='' OR substr(notice, 1, 17)='type subscription')
                    ORDER BY timestamp DESC LIMIT 1) AS ts
                FROM chats WHERE jid IS NOT NULL} {
            lassign [dict getdef $live $jid {0 0}] at rowTs
            if {$at > ($ts eq "" ? 0 : $ts)} { set ts $rowTs }
            if {$ts ne ""} { lappend out [list $jid $ts] }
        }
        concat {*}[lsort -integer -decreasing -index 1 $out]
    }

    # The stanza-id of the newest message at or before $ts that is not
    # ours (no own_id, and in a 1:1 chat not from $ownBare, our bare JID),
    # among those that have one; "" when none does. XEP-0490's read point.
    method newestInboundServerId {chatJid ts {ownBare ""}} {
        set ts [Int $ts]
        One $db {SELECT server_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id != ''
            AND own_id = '' AND timestamp <= $ts
            AND ($ownBare = '' OR NOT (from_jid = $ownBare
                 OR substr(from_jid, 1, length($ownBare) + 1) = $ownBare || '/'))
            ORDER BY timestamp DESC LIMIT 1}
    }

    # The newest $limit messages after $fromTs and at or before $toTs that
    # are not ours (no own_id, and in a 1:1 chat not from $ownBare, our
    # bare JID), newest first, as {timestamp raw_xml} dicts: what a send
    # of ours or a read of this device passed (message.tcl ReadBySend,
    # mark_displayed's look back).
    method inboundRowsBetween {chatJid fromTs toTs ownBare limit} {
        set fromTs [Int $fromTs]
        set toTs [Int $toTs]
        set limit [Int $limit]
        set out {}
        $db eval {SELECT timestamp, raw_xml FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND own_id = '' AND timestamp > $fromTs AND timestamp <= $toTs
              AND ($ownBare = '' OR NOT (from_jid = $ownBare
                   OR substr(from_jid, 1, length($ownBare) + 1) = $ownBare || '/'))
            ORDER BY timestamp DESC LIMIT $limit} {
            lappend out [dict create timestamp $timestamp raw_xml $raw_xml]
        }
        return $out
    }

    # The newest $limit messages at or before $ts that are not ours (no
    # own_id), newest first, as {id timestamp raw_xml} triples: the
    # candidates a room's displayed marker may name (message.tcl
    # RoomDisplayed, which takes the first that asked for markers). The id
    # is the room's stanza-id; for a message the room gave
    # none (a room keeping no archive), the id its sender gave it: its
    # origin-id, as a reply names it (reply::pick_id), else its id
    # attribute.
    method inboundMarkIds {chatJid ts limit} {
        set ts [Int $ts]
        set limit [Int $limit]
        set out {}
        $db eval {SELECT server_id, wire_id, origin_id, timestamp, raw_xml FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND (server_id != '' OR wire_id != '' OR origin_id != '')
              AND own_id = '' AND timestamp <= $ts
            ORDER BY timestamp DESC LIMIT $limit} {
            set id [if {$server_id ne ""} {string cat $server_id
                } elseif {$origin_id ne ""} {string cat $origin_id
                } else {string cat $wire_id}]
            lappend out [list $id $timestamp $raw_xml]
        }
        return $out
    }

    # The stamp of the oldest message of $chatJid the room gave no stanza-id
    # that carries $id as the id its sender gave it (origin-id or id
    # attribute), or "": what a room's marker names in a room keeping no
    # archive (message.tcl ApplyRoomMarker). A message with a
    # stanza-id is named by that alone. Each id by its own index
    # (DirectTargetTs): the two in one condition walked the room.
    method unstampedIdTs {chatJid id} {
        if {$id eq ""} { return "" }
        One $db {SELECT MIN(t) FROM (
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND origin_id != '' AND origin_id=$id AND server_id=''
            UNION ALL
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND wire_id != '' AND wire_id=$id AND server_id='')}
    }

    # Newest real message timestamp for a chat, or "". One chat's MAX on
    # the (account, chat, timestamp) index: every live row's <Tail> asks
    # this, and the whole account's `activity` GROUP BY per arrival grew
    # with the store.
    method maxTimestamp {chatJid} {
        One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message'}
    }

    # The chat's oldest message's stamp, "" for none.
    method minTimestamp {chatJid} {
        One $db {SELECT MIN(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message'}
    }

    # chat_jid -> newest server_id-bearing timestamp; one chat or every chat.
    # A message a run counts (chat_unreadable_msg) is the archive's as much
    # as a stored one: the catch-up walks on from it, not back over it.
    method newestArchived {{chatJid ""}} {
        if {$chatJid ne ""} {
            set ts [One $db {SELECT MAX(ts) FROM (
                SELECT MAX(timestamp) AS ts FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND kind='message' AND server_id != ''
                UNION ALL
                SELECT MAX(timestamp) AS ts FROM chat_unreadable_msg WHERE account_id=$account
                    AND chat_jid=$chatJid AND server_id != '')}]
            return [expr {$ts eq "" ? {} : [list $chatJid $ts]}]
        }
        # Chat by chat down the primary key, (account_id, chat_jid,
        # timestamp): each chat's chat_jid found from the one before it,
        # and its newest server_id-bearing row read from its newest end,
        # which is nearly always that row. One GROUP BY over the account's
        # rows read every row, raw_xml pages and all, once a catch-up
        # (CatchupAnchor) and again where it settles (68 ms at 300,000 rows).
        set newest [dict create]
        $db eval {WITH RECURSIVE chats(jid) AS (
                SELECT MIN(chat_jid) FROM chat_message WHERE account_id=$account
                UNION ALL
                SELECT (SELECT MIN(chat_jid) FROM chat_message
                        WHERE account_id=$account AND chat_jid > chats.jid)
                    FROM chats WHERE chats.jid IS NOT NULL)
            SELECT jid, (SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=chats.jid
                      AND kind='message' AND server_id != ''
                    ORDER BY timestamp DESC LIMIT 1) AS ts
                FROM chats WHERE jid IS NOT NULL} {
            if {$ts ne ""} { dict set newest $jid $ts }
        }
        $db eval {SELECT chat_jid, MAX(timestamp) AS ts FROM chat_unreadable_msg
                WHERE account_id=$account AND server_id != '' GROUP BY chat_jid} {
            if {![dict exists $newest $chat_jid] || $ts > [dict get $newest $chat_jid]} {
                dict set newest $chat_jid $ts
            }
        }
        lsort -stride 2 -index 0 $newest
    }

    # chat_jid -> the stamp of its newest message at or below $ts, for every
    # chat with one: with an archive id or without, stored or counted by a
    # run. Chat by chat down the primary key, as newestArchived.
    method newestUnder {ts} {
        set ts [Int $ts]
        set newest [dict create]
        $db eval {WITH RECURSIVE chats(jid) AS (
                SELECT MIN(chat_jid) FROM chat_message WHERE account_id=$account
                UNION ALL
                SELECT (SELECT MIN(chat_jid) FROM chat_message
                        WHERE account_id=$account AND chat_jid > chats.jid)
                    FROM chats WHERE chats.jid IS NOT NULL)
            SELECT jid, (SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=chats.jid
                      AND kind='message' AND timestamp <= $ts
                    ORDER BY timestamp DESC LIMIT 1) AS at
                FROM chats WHERE jid IS NOT NULL} {
            if {$at ne ""} { dict set newest $jid $at }
        }
        $db eval {SELECT chat_jid, MAX(timestamp) AS at FROM chat_unreadable_msg
                WHERE account_id=$account AND server_id != '' AND timestamp <= $ts GROUP BY chat_jid} {
            if {![dict exists $newest $chat_jid] || $at > [dict get $newest $chat_jid]} {
                dict set newest $chat_jid $at
            }
        }
        return $newest
    }

    # Distinct senders stored for a chat.
    method authors {chatJid} {
        $db eval {SELECT DISTINCT from_jid FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND from_jid != ''}
    }

    # `authors` kept up by its caller (author.tcl), reading only the rows
    # stored since it last asked: {full 0|1 authors $list mark $mark}. With
    # the `mark` an earlier answer gave, `authors` are the senders of the
    # chat's rows stored since (full 0), else the chat's every sender (full
    # 1: no mark, or the marked row is gone). The mark is the newest row
    # with an id, as {rowid id}: while that row stands, every row stored
    # later has a greater rowid (SQLite gives a new row the largest rowid
    # plus one), whatever path stored it -- a transfer's or an import's
    # rows too, which tell nobody; the id, random and never reused, tells
    # the row apart from one given its rowid after it went. NOT INDEXED
    # keeps both walks on the rowids: by the chat's key the read went
    # through the chat, and the mark by an id index would sort every row.
    # Invariant, once the store is open: a row enters a chat (chat_jid,
    # from_jid, kind) only by an INSERT; no UPDATE of chat_message sets
    # those columns, or a row moved into the chat below the mark would never
    # be seen (test_perf_q.tcl checks the literal statements in the
    # sources). The one exception is the one-time JID migration as the
    # store opens (storage MigrateJids), which re-keys them through SQL it
    # builds, before any mark exists.
    # The walk covers every chat's rows since the mark, so past
    # AuthorsSinceMax of them (a catch-up's thousands, in other chats) the
    # chat is read whole by its key instead (full 1), which costs its own
    # rows only.
    typevariable AuthorsSinceMax 4096
    method authorsSince {chatJid mark} {
        set full 1
        set newMark [$db eval {SELECT rowid, id FROM chat_message NOT INDEXED
            WHERE id != '' ORDER BY rowid DESC LIMIT 1}]
        if {[llength $mark] == 2} {
            lassign $mark since sinceId
            set since [Int $since]
            set full [expr {![Exists $db {SELECT 1 FROM chat_message
                WHERE rowid = $since AND id = $sinceId}]}]
            if {!$full && [lindex $newMark 0] - $since > $AuthorsSinceMax} { set full 1 }
        }
        if {$full} {
            set authors [$self authors $chatJid]
        } else {
            set authors [$db eval {SELECT DISTINCT from_jid FROM chat_message NOT INDEXED
                WHERE rowid > $since AND account_id=$account AND chat_jid=$chatJid
                  AND kind='message' AND from_jid != ''}]
        }
        dict create full $full authors $authors mark $newMark
    }

    # The archive cursor for a MAM page: mode `before` (first citizen at or
    # after ts), `after` (last citizen at or before ts), `first` (the
    # oldest). `first` takes `?-thread $scope?` as the page calls do, so a
    # thread or the timeline is paged from its own oldest row (none: the
    # archive's newest page), not from a row of another scope.
    method cursorServerId {chatJid mode {ts ""} args} {
        if {$ts ne ""} { set ts [Int $ts] }
        if {$mode eq "before" && $ts ne ""} {
            return [One $db {SELECT server_id FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='message' AND server_id != '' AND timestamp >= $ts
                ORDER BY timestamp ASC LIMIT 1}]
        }
        if {$mode eq "after" && $ts ne ""} {
            # Each table from its newest end at or under $ts, the newer of
            # the two (a UNION ALL under one ORDER BY sorted the whole chat).
            set best ""
            set bestTs ""
            $db eval {SELECT server_id, timestamp FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND kind='message' AND server_id != '' AND timestamp <= $ts
                    ORDER BY timestamp DESC LIMIT 1} {
                set best $server_id
                set bestTs $timestamp
            }
            $db eval {SELECT server_id, timestamp FROM chat_unreadable_msg WHERE account_id=$account
                    AND chat_jid=$chatJid AND server_id != '' AND timestamp <= $ts
                    ORDER BY timestamp DESC LIMIT 1} {
                if {$bestTs eq "" || $timestamp > $bestTs} {
                    set best $server_id
                    set bestTs $timestamp
                }
            }
            return $best
        }
        set scope [ThreadScope {*}$args]
        if {[llength $scope]} { set thread [lindex $scope 0] }
        One $db {SELECT server_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id != ''
            AND IN_SCOPE
            ORDER BY timestamp ASC LIMIT 1}
    }

    # The stored rows with an archive id a page of $chatJid can go on from,
    # as a flat {serverId timestamp ...} from the edge inwards, $limit of
    # them at most: $dir `older` the oldest at or after $ts and up, `newer`
    # the newest at or before it and down; no further than the nearest hole,
    # beyond which the rows are not one run (mam.tcl EdgeOf).
    method cursorRows {chatJid dir ts limit} {
        set ts [Int $ts]
        if {$dir eq "older"} {
            set hole [One $db {SELECT MIN(timestamp) FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='hole' AND timestamp > $ts}]
            if {$hole eq ""} { set hole 9223372036854775807 }
            return [$db eval {SELECT server_id, timestamp FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='message' AND server_id != ''
                AND timestamp >= $ts AND timestamp < $hole
                ORDER BY timestamp ASC LIMIT $limit}]
        }
        set hole [One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='hole' AND timestamp < $ts}]
        if {$hole eq ""} { set hole -1 }
        $db eval {SELECT server_id, timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id != ''
            AND timestamp <= $ts AND timestamp > $hole
            ORDER BY timestamp DESC LIMIT $limit}
    }

    # A chat's stored archive ids strictly below $ts, newest first, at
    # most $limit, as a flat {serverId timestamp ...} list: the rows a
    # catch-up may continue after when the archive no longer knows the one
    # it anchored on (message.tcl ProbeIds). A row we hold as retracted is
    # left out (a moderated row's id is the one the archive dropped), as is
    # a hole; a counted unreadable row is the archive's as much as a
    # stored one (newestArchived).
    method archivedIdsBelow {chatJid ts limit} {
        set ts [Int $ts]
        set limit [Int $limit]
        set out {}
        $db eval {SELECT server_id, timestamp FROM (
                SELECT * FROM (SELECT server_id, timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND server_id != '' AND retracted=0 AND timestamp < $ts
                    ORDER BY timestamp DESC LIMIT $limit)
                UNION ALL
                SELECT * FROM (SELECT server_id, timestamp FROM chat_unreadable_msg
                    WHERE account_id=$account AND chat_jid=$chatJid
                      AND server_id != '' AND timestamp < $ts
                    ORDER BY timestamp DESC LIMIT $limit))
            ORDER BY timestamp DESC LIMIT $limit} {
            lappend out $server_id $timestamp
        }
        return $out
    }

    # A chat's oldest stored archive id below $ts, as {serverId timestamp},
    # {} for none; the same rows as archivedIdsBelow.
    method archivedIdOldest {chatJid ts} {
        set ts [Int $ts]
        set out {}
        $db eval {SELECT server_id, timestamp FROM (
                SELECT * FROM (SELECT server_id, timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND server_id != '' AND retracted=0 AND timestamp < $ts
                    ORDER BY timestamp ASC LIMIT 1)
                UNION ALL
                SELECT * FROM (SELECT server_id, timestamp FROM chat_unreadable_msg
                    WHERE account_id=$account AND chat_jid=$chatJid
                      AND server_id != '' AND timestamp < $ts
                    ORDER BY timestamp ASC LIMIT 1))
            ORDER BY timestamp ASC LIMIT 1} {
            set out [list $server_id $timestamp]
        }
        return $out
    }

    # Pending sends, oldest first, optionally narrowed by encryption and chat.
    method pendingSends {{encryption ""} {chatJid ""}} {
        if {$encryption eq ""} { unset encryption }
        if {$chatJid eq ""} { unset chatJid }
        Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND kind='message' AND server_status='pending'
              AND ($encryption IS NULL OR encryption=$encryption)
              AND ($chatJid IS NULL OR chat_jid=$chatJid)
            ORDER BY timestamp}
    }

    # The XEP-0511 previews of our own row at $ts (message.tcl
    # LinkPreviewReady: fetched after the row was stored).
    method setLinkMetadata {chatJid ts value} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET link_metadata=$value
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }

    method setRawXml {chatJid ownId rawXml} {
        $db eval {UPDATE chat_message SET raw_xml=$rawXml
            WHERE account_id=$account AND chat_jid=$chatJid AND own_id != '' AND own_id=+$ownId}
        return
    }

    method setEncryption {chatJid ts encryption} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET encryption=$encryption
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }

    # Whose key signed the row, known after it was stored (message.tcl
    # SetSigner).
    method setSenderFp {chatJid ts fp} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET sender_fp=$fp
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }

    # The OMEMO versions a row of ours went out in, as its stanza was built
    # again (a retry, an upload that finished): `v2`, `legacy`, both, or ""
    # for none.
    method setOmemoProfiles {chatJid ts profiles} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET omemo_profiles=$profiles
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }

    # The room members a row of ours left out (omemo.tcl last_left_out), as
    # its stanza was built again: bare JIDs, {} for no one.
    method setOmemoLeftOut {chatJid ts leftOut} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET omemo_left_out=$leftOut
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        return
    }

    # Back to pending with the failure cleared, for a retry.
    method retryPending {chatJid ts} {
        set ts [Int $ts]
        set oid [$db onecolumn {SELECT own_id FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND server_status='failed'}]
        $db eval {UPDATE chat_message SET server_status='pending', fail_reason='', fail_text=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}
        if {$oid ne ""} {
            dict unset Resent $oid
            dict set Resent $oid [tacky::clock microseconds]
            if {[dict size $Resent] > $ResentMax} {
                set Resent [dict remove $Resent [lindex [dict keys $Resent] 0]]
            }
        }
        return
    }

    # Our row at $ts is pending again though it was sent: the room it went to
    # refused it as from outside (message.tcl RoomRefused).
    method unsend {chatJid ts} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET server_status='pending', fail_reason='', fail_text=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts AND server_id=''}
        return
    }

    # Whether a copy of our send $ownId stamped $ts is of an attempt from
    # before the row was last set going again (Resent).
    method EarlierAttempt {ownId ts} {
        if {$ownId eq "" || ![dict exists $Resent $ownId]} { return 0 }
        if {![string is entier -strict $ts]} { return 0 }
        expr {$ts < [dict get $Resent $ownId]}
    }

    # A failed row's words (fail_text, the row's `error`) set or replaced:
    # what a refused resend said (message.tcl resend).
    method setFailText {chatJid ts text} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET fail_text=$text
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND server_status='failed'}
        return
    }

    # Pending -> failed with a reason; returns the row's timestamp, or "" when
    # no row changed (none pending, so nothing to tell). With $acked a row our
    # server already took (server_status '') fails too: a bounce from the
    # peer's side comes after our server's ack.
    # The chats holding a send of ours under $ownId that a bounce may still
    # fail: pending, or acked ('') and stamped at $since or later
    # (message.tcl OwnBounceChat). By chat_message_pending,
    # as pendingChatsOf.
    method ownIdChats {ownId since} {
        set since [Int $since]
        Hinted eval $db {SELECT DISTINCT chat_jid FROM chat_message INDEXED BY chat_message_pending
            WHERE account_id=$account AND own_id != '' AND own_id=+$ownId
              AND kind='message'
              AND (server_status='pending' OR (server_status='' AND timestamp >= $since))}
    }

    method markFailed {chatJid ownId reason {acked 0} {text ""}} {
        $db eval {UPDATE chat_message SET server_status='failed', fail_reason=$reason,
                fail_text=$text
            WHERE account_id=$account AND chat_jid=$chatJid AND own_id != '' AND own_id=+$ownId
              AND kind='message'
              AND (server_status='pending' OR ($acked AND server_status=''))}
        if {[$db changes] == 0} { return "" }
        One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND own_id != '' AND own_id=+$ownId}
    }

    # Every stored row (holes included) of one chat or of the account, as plain
    # column dicts in (chat, timestamp) order. For tests and diagnostics.
    method rows {{chatJid ""}} {
        Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
            AND ($chatJid = '' OR chat_jid=$chatJid) ORDER BY chat_jid, timestamp}
    }

    # The attachments column of every row that may name an aesgcm://, an
    # aescbc://, an mtproto: or an mxc:// url (file.tcl's at-rest walk, which keeps only
    # the encrypted ones), and nothing else of the rows.
    # Every row's attachments list that is not empty (file.tcl
    # ForgetDownloads, an anonymous account's).
    method attachmentLists {} {
        $db eval {SELECT attachments FROM chat_message WHERE account_id=$account
            AND attachments IS NOT NULL AND attachments != '' AND attachments != '{}'}
    }

    method omemoAttachmentLists {} {
        $db eval {SELECT attachments FROM chat_message WHERE account_id=$account
            AND (attachments LIKE '%aesgcm:%' OR attachments LIKE '%mtproto:%'
                 OR attachments LIKE '%mxc:%' OR attachments LIKE '%aescbc:%')}
    }

    # Whether a chat holds any row stamped with $encryption (message.tcl
    # SecretChat asks for `otr`).
    method hasEncryption {chatJid encryption} {
        expr {[One $db {SELECT COUNT(*) FROM (SELECT 1 FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid
              AND encryption=$encryption LIMIT 1)}] > 0}
    }

    # Whether a message of the chat went out or came in encrypted: one that
    # waits to go, or failed, never did.
    # With $encryption, under that one alone (`omemo`: a gateway room's
    # Megolm rows say nothing of OMEMO there); with $own 1, a message of
    # ours alone.
    method wasEncrypted {chatJid {encryption ""} {own 0}} {
        if {$encryption eq ""} { unset encryption }
        # Ours off the index of our rows: with none encrypted, a room only
        # read was walked whole.
        if {$own} {
            return [expr {[llength [Hinted eval $db {SELECT 1 FROM chat_message
                INDEXED BY chat_message_own_id
                WHERE account_id=$account AND chat_jid=$chatJid AND own_id != '' AND encryption <> ''
                  AND ($encryption IS NULL OR encryption=$encryption)
                  AND server_status NOT IN ('pending', 'uploading', 'failed') LIMIT 1}]] > 0}]
        }
        Exists $db {SELECT 1 FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND encryption <> ''
              AND ($encryption IS NULL OR encryption=$encryption)
              AND server_status NOT IN ('pending', 'uploading', 'failed') LIMIT 1}
    }

    # Row count, for tests: every row, one chat, one kind.
    method count {{chatJid ""} {kind ""}} {
        One $db {SELECT COUNT(*) FROM chat_message WHERE account_id=$account
            AND ($chatJid = '' OR chat_jid=$chatJid) AND ($kind = '' OR kind=$kind)}
    }

    # The rows of one chat as message dicts, what they ask of the store
    # asked once for all of them (PageFacts).
    method Dressed {rows} {
        set facts [if {[llength $rows] > 1} {$self PageFacts $rows}]
        lmap row $rows { $self RowToDict $row $facts }
    }

    # What RowToDictFull would ask for each of $rows, all of one chat, one
    # by one:
    #   reacted   the stamps of those that have a reaction, under an id of
    #             their own or of a correction: a row not named has none
    #             (one named may have none that counts: it asks)
    #   captions  stamp -> its caption's row (captionOf)
    #   roots     thread -> {stamp id} of its root, {} for none
    # A key that is absent is not known, and the row asks.
    method PageFacts {rows} {
        set jid [dict get [lindex $rows 0] chat_jid]
        set stamps {}
        set files 0
        set roots {}
        foreach row $rows {
            lappend stamps [dict get $row timestamp]
            if {[dict get $row attachments] ne ""} { set files 1 }
            set thread [dict get $row thread]
            if {$thread ne "" && ![dict exists $roots $thread]} {
                set ts [$self threadRoot $jid $thread]
                dict set roots $thread [if {$ts ne ""} {list $ts [$self idAt $jid $ts]}]
            }
        }
        set stamps "\[[join $stamps ,]\]"
        set facts [dict create roots $roots reacted {}]
        if {[$db exists {SELECT 1 FROM message_reaction WHERE account_id=$account AND chat_jid=$jid}]} {
            foreach ts [$db eval {SELECT m.timestamp FROM json_each($stamps) j CROSS JOIN chat_message m
                    WHERE m.account_id=$account AND m.chat_jid=$jid AND m.timestamp=j.value
                      AND (EXISTS (SELECT 1 FROM message_reaction r WHERE r.account_id=$account AND r.chat_jid=$jid
                              AND r.target_id IN (m.server_id, m.origin_id, m.own_id, m.wire_id))
                        OR EXISTS (SELECT 1 FROM message_alias a CROSS JOIN message_reaction r
                              WHERE a.account_id=$account AND a.chat_jid=$jid
                                AND a.target_id IN (m.server_id, m.origin_id, m.own_id)
                                AND r.account_id=$account AND r.chat_jid=$jid AND r.target_id=a.alias_id))}] {
                dict set facts reacted $ts 1
            }
        }
        dict set facts captions {}
        if {$files} {
            # The newest last, so it stands.
            foreach cap [HintedRows $db {SELECT COLS FROM chat_message INDEXED BY chat_message_attached
                    WHERE account_id=$account AND chat_jid=$jid
                      AND attached_ts IN (SELECT value FROM json_each($stamps)) AND attached_ts != 0
                      AND kind='message' AND retracted=0 ORDER BY +timestamp}] {
                dict set facts captions [dict get $cap attached_ts] $cap
            }
        }
        return $facts
    }

    # Single enrichment point for stored rows -> message dicts. All get methods
    # funnel through here; event emitters read back via `get ids` so live
    # messages are enriched too.
    #
    # A row that cannot be read in full is a bug in the reading, not in the
    # row (one reply with no to= would fail every history page and
    # chat-list update it is on): it is read as
    # FaultRow has it, in its place, and logged (Fault). The row is kept as
    # stored, so the version that fixes the bug reads it in full.
    #
    # Not an error of the storage's own (StorageError): a busy or full
    # file, a disk error, a closed store say nothing of the row, and a row
    # read as a fault then would be drawn and cached by the host as one.
    # They raise, and the host reads the page
    # again.
    #
    # $facts: what is known already of the row's page (PageFacts).
    method RowToDict {row {facts {}}} {
        # The row an archive result that could not be filed left in its
        # place (message.tcl FaultPlaceholder).
        set n [dict getdef $row notice ""]
        if {$n ne "" && ![catch {dict get $n type} nt] && $nt eq "fault"} {
            return [FaultRow $row filed]
        }
        if {[catch {$self RowToDictFull $row $facts} d opts]} {
            if {[StorageError $d $opts]} { return -options $opts $d }
            $self Fault "row [dict getdef $row id ?] of [dict getdef $row chat_jid ?]" \
                $d $opts
            return [FaultRow $row]
        }
        return $d
    }

    # Whether the error $msg (with its -options $opts) is the storage's
    # own rather than a fault of the code that met it: the store closed
    # (core storage's errorcode), a burst whose commit failed and is rolled
    # back (client.tcl Settle: the server delivers it again), or SQLite's word for a busy or locked
    # file (SQLITE_BUSY after busy_timeout: another connection, a `storage
    # export`, holding the write lock), a full disk, an I/O error, a
    # corrupt or unreadable file, memory, an interrupt. tclsqlite gives
    # these as sqlite3_errmsg's text with no errorcode, so the text is
    # what is matched. Such an error is no bug in the row or the filing:
    # it is raised, not made a fault (RowToDict, message.tcl CatchupPage),
    # so the caller's transaction is not committed and the work is done
    # again once the file is writable.
    proc StorageError {msg opts} {
        set ec [dict getdef $opts -errorcode NONE]
        if {[lrange $ec 0 1] in {{TACKY tacky::core::storage} {TACKY store}}} { return 1 }
        return [regexp {^(?:database is locked|database table is locked|database or disk is full|disk I/O error|database disk image is malformed|malformed database schema|file is not a database|unable to open database file|attempt to write a readonly database|out of memory|locking protocol|database schema has changed|interrupted$)} $msg]
    }
    method StorageError {msg opts} { StorageError $msg $opts }

    # Whether such a failure may be over at the next try (client.tcl
    # StoreFailed): by the code where the store gives one, by SQLite's words
    # else. A corrupt file or a constraint is there the next time too.
    proc StoragePasses {msg opts} {
        set ec [dict getdef $opts -errorcode NONE]
        if {[lindex $ec 3] in {LOCKED CLOSED} && [lindex $ec 1] eq "tacky::core::storage"} { return 1 }
        if {[lrange $ec 0 2] eq {TACKY store COMMIT}} { return 1 }
        return [regexp {^(?:storage backend error: )?(?:database is locked|database table is locked|database or disk is full|disk I/O error|unable to open database file|attempt to write a readonly database|out of memory|locking protocol|database schema has changed|interrupted$)} $msg]
    }

    # A fault met at $what (RowToDict, message.tcl CatchupPage): logged,
    # with the trace jlog redacts, and kept in Faults, once per $what for
    # this store. The caller goes on as a user's library does; whether a
    # fault fails anything is the harness's word (TakeFaults).
    method Fault {what msg opts} {
        if {[dict exists $FaultsSaid $what]} return
        if {[dict size $FaultsSaid] >= 256} { set FaultsSaid {} }
        dict set FaultsSaid $what 1
        set trace [dict getdef $opts -errorinfo ""]
        catch {jlog error "fault: $what: $msg\n$trace" -obj $self}
        lappend Faults [dict create what $what error $msg trace $trace]
        if {[llength $Faults] > $FaultsMax} { set Faults [lrange $Faults end-[expr {$FaultsMax - 1}] end] }
        return
    }

    # The faults met since the last call (Faults), and forgotten.
    typemethod TakeFaults {} {
        set out $Faults
        set Faults {}
        return $out
    }

    # The Message a row RowToDict could not read is drawn as: `fault` read
    # (or `filed`, for the row an archive result that could not be filed
    # left in its place, message.tcl FaultPlaceholder),
    # and only what the row holds as plain columns -- its ids, chat, sender,
    # stamps and state -- none of what is derived from them (the reply's
    # quote, the reactions, the thread's root, the styling). Its text is the
    # body as stored when the row is a plain text message; anything else (a
    # file, whose body may be an aesgcm:// URL with its key, a call, a
    # notice, an invitation, a poll, a card, a place, an OMEMO placeholder)
    # is FaultText. A tombstone stays one. A host that knows no `fault`
    # still draws the text.
    proc FaultRow {row {fault read}} {
        set d {}
        foreach k {id timestamp chat_jid from_jid from_resource server_id own_id
                   origin_id occupant_id edited_ts reply_id reply_to raw_xml
                   server_status remote_status encryption sender_fp fail_reason
                   thread thread_parent} {
            if {[dict exists $row $k]} { dict set d $k [dict get $row $k] }
        }
        set ts [dict getdef $row timestamp 0]
        dict set d timestamp [expr {[string is entier -strict $ts] ? $ts : 0}]
        set ets [dict getdef $row edited_ts 0]
        dict set d edited_ts [expr {[string is entier -strict $ets] ? $ets : 0}]
        dict set d edited [expr {[dict get $d edited_ts] != 0}]
        set retracted [expr {[string is true -strict [dict getdef $row retracted 0]]}]
        dict set d retracted $retracted
        dict set d is_outgoing [expr {[dict getdef $row own_id ""] ne ""}]
        dict set d mentions_me 0
        dict set d sticker 0
        dict set d fault $fault
        if {$retracted} { return $d }
        set plain [expr {[dict getdef $row kind message] eq "message"}]
        foreach k {attachments call invite notice poll contact location attach
                   unreadable unreadable_run} {
            if {[dict getdef $row $k ""] ne ""} { set plain 0 }
        }
        set body [dict getdef $row body ""]
        if {!$plain || $body eq ""} { set body [FaultText] }
        dict set d content [dict create type text body $body]
        return $d
    }

    # The text a fault row (FaultRow) shows when it has none of its own to.
    proc FaultText {} { return "This message could not be displayed." }

    method RowToDictFull {row {facts {}}} {
        # `body` is the text as it was sent, directives and all: XEP-0393 §8
        # says the directives stay on screen, and the search's match offsets
        # index this same string. The tree the clients draw (`styled`,
        # styling.tcl) is built from it below and is the only styled form.
        set d $row
        if {[dict getdef $d unreadable ""] eq "run"} { return [$self RunToDict $d] }
        # Direction is a protocol fact: a message is ours iff it carries an
        # own_id, which ingest sets when it resolves the sender as us.
        dict set d is_outgoing [expr {[dict get $d own_id] ne ""}]
        # Why a send failed, in words (fail_text): the row's `error`, absent
        # when nothing said.
        set failText [dict getdef $d fail_text ""]
        dict unset d fail_text
        # Whom a room send of ours left out (omemo.tcl PlanRoom): named only
        # when it left out someone.
        if {[dict getdef $d omemo_left_out ""] eq ""} { dict unset d omemo_left_out }
        if {$failText ne "" && [dict getdef $d server_status ""] eq "failed"} {
            dict set d error $failText
        }
        dict set d edited [expr {[dict get $d edited_ts] != 0}]
        dict set d retracted [expr {[dict get $d retracted] != 0}]
        # A room's moderation (XEP-0425): who and why, named
        # only on a tombstone that has them.
        foreach k {moderated_by retract_reason} {
            if {![dict get $d retracted] || [dict getdef $d $k ""] eq ""} { dict unset d $k }
        }
        # A row another device of ours handed over: which one.
        if {[dict getdef $d transferred_from 0] == 0} { dict unset d transferred_from }
        # An MTProto secret chat's self-destruct timer (mtproto.tcl
        # RowTimer): `ttl`, and `expires_at` once the countdown runs.
        if {[dict getdef $d encryption ""] eq "mtproto" && ![dict get $d retracted]
                && $options(-client) ne ""
                && ![catch {$options(-client) mtproto RowTimer [dict get $d chat_jid] \
                    [dict getdef $d origin_id ""]} timer]} {
            set d [dict merge $d $timer]
        } elseif {[dict getdef $d eph_ttl 0] > 0} {
            # XEP-0466 (ephemeral.tcl): the row's timer, and its end once
            # the countdown runs.
            dict set d ttl [dict get $d eph_ttl]
            if {[dict get $d eph_expires] > 0} { dict set d expires_at [dict get $d eph_expires] }
        }
        dict unset d eph_ttl
        dict unset d eph_expires
        if {([dict get $d edited] || [dict get $d retracted])
                && [$self HasRevisions [dict get $d chat_jid] [dict get $d timestamp]]} {
            dict set d has_history 1
        }
        # Unread again (a correction's doing): named only on such a row,
        # and only while the read point is at or past it.
        if {[dict getdef $d unread_again ""] eq "" || [dict get $d retracted]
                || [dict get $d timestamp] > [dict get [$self ownRead [dict get $d chat_jid]] read_ts]} {
            dict unset d unread_again
        }
        # An attached caption (XEP-0367, folded by message.tcl FoldCaption):
        # its text is this row's caption, its stamp `caption_ts`, and a
        # reply it carries (a caption may answer a message) is this row's
        # when the row has none of its own.
        set capRow ""
        if {[llength [dict getdef $d attachments {}]] > 0 && ![dict get $d retracted]} {
            set capRow [if {[dict exists $facts captions]} {
                dict getdef $facts captions [dict get $d timestamp] ""
            } else {
                $self captionOf [dict get $d chat_jid] [dict get $d timestamp]
            }]
        }
        if {$capRow ne ""} {
            dict set d caption_ts [dict get $capRow timestamp]
            dict set d caption_id [dict get $capRow id]
            if {[dict get $d reply_id] eq "" && [dict get $capRow reply_id] ne ""} {
                dict set d reply_id [dict get $capRow reply_id]
                dict set d reply_to [dict get $capRow reply_to]
            }
            if {[dict get $capRow edited_ts] != 0} { dict set d edited 1 }
            if {[dict getdef $d mentions ""] eq ""} { dict set d mentions [dict get $capRow mentions] }
        }
        if {[dict exists $d reply_id] && [dict get $d reply_id] ne ""} {
            set chatJid [dict get $d chat_jid]
            set targetTs [$self resolveReply $chatJid \
                [dict get $d reply_id] [dict get $d reply_to]]
            if {$targetTs ne ""} {
                dict set d reply_to_ts $targetTs
                # Trust the resolved row's own from_jid over the stanza's
                # reply-to attribute, which peer clients can get wrong.
                set target [$self rowAt $chatJid $targetTs]
                if {$target ne ""} { dict set d reply_to_id [dict get $target id] }
                set targetFrom [if {$target ne ""} {dict get $target from_jid}]
                set targetBody [if {$target ne ""} {dict get $target body}]
                # A quote keeps what the message said when it was answered:
                # a correction that came after this reply does not rewrite
                # the reply's quote (bodyAsOf, from the kept revisions; with
                # none kept the row's words are all there is).
                set earlier 0
                if {$target ne "" && [dict get $target edited_ts] > [dict get $d timestamp]
                        && ![dict get $target retracted]} {
                    set was [$self bodyAsOf $chatJid $targetTs [dict get $d timestamp]]
                    if {[llength $was]} {
                        set targetBody [lindex $was 0]
                        set earlier 1
                    }
                }
                set author [ReplyAuthorJid $chatJid $targetFrom]
                # A room's row with no nick in it (a MUX channel of ours
                # sent before this session's native join said our nick,
                # since 1.3.0-rc7): ours is our own bare JID, a host's
                # "You"; another's is the reply's own to= where that names
                # the nick.
                if {$target ne "" && [IsMucChatJid $chatJid]
                        && ($author eq "" || [catch {jid resource $author} res] || $res eq "")} {
                    if {[dict getdef $target own_id ""] ne ""} {
                        set author [$self OwnBare]
                    } else {
                        set to [ReplyAuthorJid $chatJid [dict get $d reply_to]]
                        if {$to ne "" && ![catch {jid resource $to} r] && $r ne ""} { set author $to }
                    }
                }
                dict set d reply_author_jid $author
                # A file is quoted by its kind and its caption, never by the
                # URL its body carries (an aesgcm:// one holds the key).
                lassign [ReplyMedia $target [$self captionText $chatJid $target]] replyKind replyWords
                if {$replyKind ne ""} {
                    dict set d reply_kind $replyKind
                    set targetBody $replyWords
                }
                # The words a spoiler of spans-0.md covers stay covered in the
                # quote, which a host shows as it is. The spans are counted on
                # the row's words as they stand: an earlier form's, and a
                # file's caption, are covered whole when the message has one.
                if {$target ne "" && $targetBody ne ""} {
                    set spans [dict getdef $target spans ""]
                    if {$replyKind ne ""} {
                        set cap [$self captionOf $chatJid $targetTs]
                        if {$cap ne ""} { set spans [concat $spans [dict getdef $cap spans ""]] }
                    }
                    set targetBody [content::cover_spoilers $targetBody $spans \
                        [expr {$replyKind eq "" && !$earlier}]]
                }
                # A XEP-0382 spoiler is quoted by its hint alone, never its
                # words or files.
                if {$target ne "" && [string is true -strict [dict getdef $target spoiler 0]]
                        && [dict getdef $target spoiler 0]} {
                    dict set d reply_kind spoiler
                    set targetBody [dict getdef $target spoiler_hint ""]
                }
                if {$targetBody ne ""} {
                    dict set d reply_body [ReplyPreview $targetBody]
                }
            } else {
                dict set d reply_author_jid \
                    [ReplyAuthorJid $chatJid [dict get $d reply_to]]
            }
        }
        # XEP-0201: where the row's thread was opened from, when this chat
        # holds that message; a row whose thread has none is on the
        # timeline as well (ScopeSql), and a host scoping a live row by its
        # thread reads it there.
        if {[dict getdef $d thread ""] ne ""} {
            if {[dict exists $facts roots [dict get $d thread]]} {
                lassign [dict get $facts roots [dict get $d thread]] rootTs rootId
            } else {
                set rootTs [$self threadRoot [dict get $d chat_jid] [dict get $d thread]]
                set rootId [if {$rootTs ne ""} {$self idAt [dict get $d chat_jid] $rootTs}]
            }
            if {$rootTs ne ""} {
                dict set d thread_root_ts $rootTs
                dict set d thread_root_id $rootId
            }
        }
        # A forward is a message with a header, like a reply: who wrote the
        # original and when. The row keeps a dict {name from date peer id};
        # the wire gets the two a view draws.
        if {[dict exists $d forward] && [dict get $d forward] ne ""} {
            set fw [dict get $d forward]
            set author [dict getdef $fw name ""]
            if {$author eq ""} { set author [dict getdef $fw from ""] }
            dict set d forward_author $author
            dict set d forward_from [dict getdef $fw from ""]
            dict set d forward_date [expr {[dict exists $fw date] ? [dict get $fw date] : 0}]
            # Our own forward knows where its original is kept here.
            if {[dict getdef $fw src_chat ""] ne ""} {
                dict set d forward_chat [dict get $fw src_chat]
                dict set d forward_timestamp [dict getdef $fw src_ts 0]
            }
        }
        # Fold the payload into a typed content union; a retracted row is a
        # tombstone with no content. A logged call is its own content type:
        # the call record, nothing of a message's (see message.tcl log_call).
        if {[dict getdef $d notice ""] ne ""} {
            # A notice (message.tcl, "Notices"): its own content type, with
            # an English line for a host that draws no notice of its own.
            set n [dict get $d notice]
            dict set d content [dict merge $n [dict create body [NoticeBody $n]]]
            if {[dict getdef $n type ""] eq "service"} { dict unset d content text }
        } elseif {[dict exists $d call] && [dict get $d call] ne ""} {
            dict set d content [dict merge \
                {type call state ended direction in duration_ms 0 video 0 sid "" reason ""} \
                [dict get $d call]]
            dict set d content type call
        } elseif {![dict get $d retracted]} {
            if {[dict exists $d attachments]
                && [llength [dict get $d attachments]] > 0} {
                set atts [lmap a [dict get $d attachments] {
                    set a [dict merge \
                        {url "" path "" type file name "" size "" mime "" \
                         thumb "" thumb_width 0 thumb_height 0 kind "" duration 0} $a]
                    # A sent sticker's hashes, kept for its retry
                    # (message.tcl StickerNodes), are no field of the host's.
                    dict unset a hashes
                    dict unset a sha256
                    # The host's small PNG for the wire (message.tcl
                    # SfsNode), no field of the host's either.
                    dict unset a thumb_png
                    set a
                }]
                # The caption: an attached one's text, else the words our own
                # send still holds to attach (attach), else the body's.
                if {$capRow ne ""} {
                    set caption [dict get $capRow body]
                } elseif {[dict getdef $d attach ""] ne ""
                        && [dict getdef [dict get $d attach] caption ""] ne ""} {
                    set caption [dict get [dict get $d attach] caption]
                } else {
                    set caption [attachment_caption [dict get $d body] $atts]
                }
                # A file's XEP-0446 <desc/> that repeats the caption (the
                # desktop copies it there) is not said twice.
                if {$caption ne ""} {
                    set atts [lmap a $atts {
                        if {[dict getdef $a desc ""] eq $caption} { dict set a desc "" }
                        set a
                    }]
                }
                set content [dict create type media \
                    attachments $atts \
                    caption $caption]
            } elseif {[dict get $d invite] ne "" && $options(-invitecmd) ne ""} {
                set content [{*}$options(-invitecmd) $d]
            } elseif {[dict getdef $d poll ""] ne ""} {
                # urn:fluux:poll:0: the poll as it stands, its reactions
                # tallied (poll_view).
                set content [dict create type poll body [dict get $d body] \
                    poll [poll_view $d [$self reactionSets [dict get $d chat_jid] [dict get $d timestamp]]]]
            } elseif {[dict getdef $d contact ""] ne ""} {
                set card [dict get $d contact]
                set content [dict create type contact body [dict get $d body] \
                    jid [dict getdef $card jid ""] name [dict getdef $card name ""] \
                    tel [dict getdef $card tel {}]]
            } elseif {[dict getdef $d location ""] ne ""} {
                # XEP-0080 in a message (or a geo: URI body): the place,
                # beside the body a client without it shows.
                set loc [dict get $d location]
                set content [dict create type location body [dict get $d body] \
                    lat [dict getdef $loc lat ""] lon [dict getdef $loc lon ""] \
                    text [dict getdef $loc text ""]]
                if {[dict getdef $loc accuracy ""] ne ""} {
                    dict set content accuracy [dict get $loc accuracy]
                }
                # A venue's name, address and page; a live location's end,
                # heading and stop (content-spec.md §1.2).
                dict set content name [dict getdef $loc description ""]
                set parts [lsearch -all -inline -not -exact [lmap k {street locality postalcode country} {
                    dict getdef $loc $k ""
                }] ""]
                dict set content address [if {[llength $parts]} {
                    join $parts ", "
                } else {
                    dict getdef $loc text ""
                }]
                dict set content uri [dict getdef $loc uri ""]
                foreach k {live_until heading} {
                    if {[dict getdef $loc $k ""] ne ""} { dict set content $k [dict get $loc $k] }
                }
                if {[dict getdef $loc live_stopped 0]} { dict set content live_stopped 1 }
            } else {
                set content [dict create type text body [dict get $d body]]
            }
            dict set d content $content
            # XEP-0393: `styled` beside the plain body, for the text the
            # bubble shows -- a share whose body is only its url has none.
            set shownText [if {[dict get $content type] eq "media"} {
                dict get $content caption
            } else {
                dict get $content body
            }]
            # XEP-0245: a /me action says so, and what is styled is the
            # text after the command, which the client draws after
            # "* <name> " (the body itself keeps it, as sent).
            if {[styling::is_me $shownText]} {
                dict set d me 1
                set shownText [string range $shownText 4 end]
            }
            # XEP-0394 marks (content::parse_markup, kept in the spans
            # column), shifted with the /me command.
            set marks {}
            if {[dict get $content type] eq "text"} {
                set shift [expr {[dict getdef $d me 0] ? 4 : 0}]
                foreach m [expr {[catch {llength [dict getdef $d spans ""]}] ? {} : [dict getdef $d spans ""]}] {
                    if {[dict getdef $m kind ""] ni {markup bcode bquote}} continue
                    dict incr m begin -$shift
                    dict incr m end -$shift
                    if {[dict get $m begin] < 0} continue
                    lappend marks $m
                }
            }
            set styled [styling::marked_blocks $shownText [dict get $d raw_xml] \
                [expr {[dict exists $d unstyled] && [dict get $d unstyled]}] $marks]
            if {$styled ne ""} { dict set d styled $styled }
        }
        # XEP-0372: the mentions the body carries, {begin end uri} each;
        # absent when it has none (and on a tombstone, which has no body).
        if {[dict getdef $d mentions ""] ne "" && ![dict get $d retracted]} {
            set m [dict get $d mentions]
            if {[catch {llength $m}]} { set m {} }
            dict set d mentions $m
        } else {
            dict unset d mentions
        }
        # Whether the row names us, as MentionsMe decided at arrival (a room
        # row only; ours and a 1:1 chat's are 0), and never a tombstone.
        set mm [dict getdef $d mentions_me 0]
        dict set d mentions_me [expr {[string is true -strict $mm] && $mm ne ""
            && ![dict get $d retracted] ? 1 : 0}]
        # A XEP-0449 sticker: its share is the row's attachment, drawn
        # inline; the pack it named beside it ("" for none). Not a
        # tombstone's.
        set st [dict getdef $d sticker 0]
        dict set d sticker [expr {[string is true -strict $st] && ![dict get $d retracted] ? 1 : 0}]
        if {![dict get $d sticker]} {
            dict unset d sticker_pack
            dict unset d sticker_pack_uri
        } elseif {![dict exists $d sticker_pack_uri]} {
            dict set d sticker_pack_uri ""
        }
        # A silent message (docs/protocol/hints-0.md): `silent` 1, absent
        # when it was not.
        if {![string is true -strict [dict getdef $d silent 0]]} { dict unset d silent }
        # A reply whose quote tacky took out (or never put in, ours): its
        # body is the sender's own words alone; absent otherwise.
        if {[string is true -strict [dict getdef $d reply_fallback 0]] && ![dict get $d retracted]} {
            dict set d reply_fallback 1
        } else {
            dict unset d reply_fallback
        }
        # A XEP-0382 spoiler: `spoiler` 1 and its `spoiler_hint` ("" for
        # none), both absent on a message that is none and on a tombstone.
        if {[string is true -strict [dict getdef $d spoiler 0]] && [dict getdef $d spoiler 0]
                && ![dict get $d retracted]} {
            dict set d spoiler 1
            dict set d spoiler_hint [dict getdef $d spoiler_hint ""]
        } else {
            dict unset d spoiler
            dict unset d spoiler_hint
        }
        # https://ns.another.im/spans/0 (hidden links, spoilers): absent when none, and
        # on a tombstone. A caption's are the media row's.
        set sp [expr {$capRow ne "" ? [dict get $capRow spans] : [dict getdef $d spans ""]}]
        if {[catch {llength $sp}]} { set sp "" }
        set sp [lmap s $sp { if {[dict getdef $s kind ""] ni {link spoiler}} continue; set s }]
        if {![llength $sp] || [dict get $d retracted]} {
            dict unset d spans
        } else {
            dict set d spans $sp
        }
        # XEP-0511 link previews (linkmeta.tcl): absent when none, on a
        # tombstone, and while the setting `link_previews` is `never`.
        set lm [dict getdef $d link_metadata ""]
        if {[catch {llength $lm}] || ![llength $lm] || [dict get $d retracted]
                || ($options(-client) ne ""
                    && ![catch {$options(-client) linkmeta Showing} showing] && !$showing)} {
            dict unset d link_metadata
        } else {
            # A preview whose url the body no longer has is stale: a
            # correction changed the link. The text it
            # is checked against is the row's as shown now, its caption's
            # too.
            set text "[dict getdef $d body ""]\n[dict getdef $d caption ""]"
            if {$capRow ne ""} { append text \n [dict getdef $capRow body ""] }
            set lm [lmap p $lm {
                if {[catch {dict getdef $p url ""} u] || $u eq ""
                        || [string first $u $text] < 0} continue
                set p
            }]
            if {[llength $lm]} {
                dict set d link_metadata $lm
            } else {
                dict unset d link_metadata
            }
        }
        # XEP-0439 quick responses (message.tcl ParseQuick): `actions` and
        # `responses`, each absent when the row offers none, and on a
        # tombstone.
        # A button's web app mark (mtproto/1's <webapps/>, since 1.4.0: `app`,
        # `app_ref`) is a received message's alone: on a row of ours it
        # opens nothing (mtproto webapp_open asks only the sender of a row that is
        # not ours), so it is not shown.
        set q [dict getdef $d quick ""]
        if {[catch {dict size $q}] || [dict get $d retracted]} { set q {} }
        foreach k {actions responses} {
            set l [dict getdef $q $k {}]
            if {[catch {llength $l}] || ![llength $l]} { continue }
            if {[dict get $d is_outgoing] || ![$self WebappSender [dict get $d chat_jid]]} {
                set l [lmap e $l { dict remove $e app app_ref }]
            }
            dict set d $k $l
        }
        foreach k {body caption attachments kind call forward unstyled
                   invite invite_room invite_id invite_state unreadable_run notice location
                   attach_to attached_ts attach poll contact quick} { dict unset d $k }
        if {[dict getdef $d fail_reason ""] eq $KEY_CHANGED} {
            dict set d fail_reason ""
            dict set d unreadable $KEY_CHANGED
        }
        if {[dict getdef $d unreadable ""] eq ""} { dict unset d unreadable }
        if {$options(-sendertrustcmd) ne "" && [dict get $d encryption] in {omemo matrix mls openpgp}
                && [dict get $d sender_fp] ne ""
                && [{*}$options(-sendertrustcmd) [dict get $d from_jid] [dict get $d sender_fp]]} {
            dict set d untrusted_sender 1
        }
        # A row of ours that waits for its room to say what it is (since
        # 1.5.0-rc1): stamped `omemo` so that nothing of it leaves in the
        # clear meanwhile, though it may yet go so. The stamp stays what
        # this library reads; a host is shown `unknown` in its place
        # (encryption_shown, which tacky::core::wire writes as
        # `encryption`), and draws neither a padlock nor an open one.
        if {$options(-undecidedcmd) ne "" && [dict get $d encryption] eq "omemo"
                && ([dict getdef $d server_status ""] in {pending uploading}
                    || [dict getdef $d fail_reason ""] eq "room_unknown")
                && ![catch {{*}$options(-undecidedcmd) [dict get $d chat_jid] [dict get $d timestamp]} und] && $und} {
            dict set d encryption_shown unknown
        }
        # An OpenPGP row: trusted only when signed by a key message's
        # SenderUntrusted vouches for (sender_fp pgp:<fpr>); an unsigned one
        # is untrusted.
        if {[dict get $d encryption] eq "openpgp"
                && ([dict get $d sender_fp] eq "" || $options(-sendertrustcmd) eq ""
                    || [{*}$options(-sendertrustcmd) [dict get $d from_jid] [dict get $d sender_fp]])} {
            dict set d untrusted_sender 1
        }
        set reactions [if {![dict exists $facts reacted] || [dict exists $facts reacted [dict get $d timestamp]]} {
            $self reactionsForMessage [dict get $d chat_jid] [dict get $d timestamp]
        }]
        # Reactions someone gave the caption's own id (a client that shows
        # it as a text) are the media row's.
        if {$capRow ne ""} {
            dict for {e r} [$self reactionsForMessage [dict get $d chat_jid] \
                    [dict get $capRow timestamp]] {
                if {![dict exists $reactions $e]} {
                    dict set reactions $e $r
                    continue
                }
                set cur [dict get $reactions $e]
                dict set reactions $e [dict create \
                    reactors [lsort -unique [concat [dict get $cur reactors] [dict get $r reactors]]] \
                    mine [expr {[dict get $cur mine] || [dict get $r mine]}]]
                set clear [lsort -unique [concat [dict getdef $cur unsealed {}] [dict getdef $r unsealed {}]]]
                if {[llength $clear]} { dict set reactions $e unsealed $clear }
            }
        }
        if {[dict size $reactions] > 0} {
            dict set d reactions $reactions
        }
        return $d
    }
}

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
