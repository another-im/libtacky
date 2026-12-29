# A message into the store: `store`, the one way in. Whether it is a copy of a
# row held (IsDuplicate), or of one deleted here; the stamp it stands at, for
# no two rows of a chat share one; its timer; the row of it (MessageRow).

tacky::type tacky_messagestore_insert {
    store_part -client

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
        if {[$ms OtrOnly $jid]} {
            set messages [lmap m $messages {
                if {[dict getdef $m encryption ""] ne "otr"} continue
                set m
            }]
            if {![llength $messages]} { return {} }
        }
        set confirmed {}
        set inserted {}
        set holed 0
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
            set arrived 0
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
                    if {$status eq "pending" && [$ms EarlierAttempt [dict get $m own_id] \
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
                            $ms nameRow $jid $dupTs [dict get $m server_id]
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
                    set at [expr {$lo eq "" || $lo < $ts - $::tacky_messagestore::BelowRunUs
                        ? $ts - $::tacky_messagestore::BelowRunUs : $lo + 1}]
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
                    $db eval [Sql {INSERT INTO chat_message(account_id, timestamp, chat_jid, id, STORED)
                        VALUES ($account, $ts, $jid, $id, STORED_VALUES)}]
                }
                set prevTs $ts
                lappend inserted $ts
                if {$live} { set arrived 1 }
                if {[dict getdef $m thread ""] ne ""} { set threaded 1 }
                # A message a run counted as unreadable that another copy
                # of it opened after all (message.tcl Open): out of the
                # count, now that it is a row.
                if {[dict get $m unreadable] eq "" && [dict get $m encryption] ne ""} {
                    $ms ReleaseCounted $jid [dict get $m server_id] [dict get $m origin_id] \
                        [dict get $m from_jid]
                }
            }
            if {$hadRealOverlap || ($hadDeleted && [llength $inserted])} {
                $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
                    AND kind='hole' AND timestamp > $batchMin AND timestamp < $batchMax}
                set holed [$db changes]
            }
            $ms FlushMarks
        }
        if {$holed} { $ms HolesMoved [list $jid] }
        if {$options(-client) ne "" && [llength $inserted]} {
            # -expiring: whether a row stored has a countdown running, the
            # only rows ephemeral's timer (Arm) has to look again for;
            # -threaded: whether one is in a XEP-0201 thread (message
            # <Threads>); -live: whether one came live (ingestLive's word).
            $options(-client) bus publish messagestore:<Inserted> \
                -jid $jid -timestamps $inserted -expiring $expiring -threaded $threaded -live $arrived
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
        if {$expires > 0 && $expires <= [tacky::clock microseconds] && ![$ms preserving]} { return "" }
        dict set m eph_expires $expires
        return $m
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

    # The chat $from moved whole to $to (storage.tcl move_chat: a message
    # both hold kept once, any other row of $to standing), in one
    # transaction, a server stamp noted for $from and not yet written going
    # with it.
    method moveChat {from to} {
        if {$from eq $to} return
        $db transaction {
            $ms FlushMarks
            ::tacky::core::storage::move_chat $db $account $from $to
        }
    }

    # The stamp of the row that stands for the message $m (as `store` takes
    # it), by any of its ids or its words, "" for none.
    method copyOf {m} {
        lindex [IsDuplicate $db $account [dict get $m chat_jid] [MessageRow $m]] 0
    }
}
namespace eval ::tacky_messagestore_insert { namespace path [list ::tacky_messagestore {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_messagestore {
    # Walk from $ts in steps of $step until a free microsecond.
    proc BumpTs {db account jid ts step} {
        while {[Exists $db {SELECT 1 FROM chat_message
                WHERE account_id=$account AND chat_jid=$jid AND timestamp=$ts}]} {
            incr ts $step
        }
        return $ts
    }

    # The row form of a message dict: every text field present ("" for what
    # the stanza did not carry), the timestamp an integer, mentions_me 0|1.
    proc MessageRow {m} {
        set row [dict create timestamp [Int [dict get $m timestamp]] \
                     chat_jid [dict get $m chat_jid]]
        foreach k [Texts] {
            dict set row $k [dict getdef $m $k ""]
        }
        # A XEP-0382 spoiler (spoilers.tcl ParseSpoiler, send -spoiler): 0 or 1,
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
        # A silent message (https://ns.another.im/hints/0, silent.tcl IsSilent): 0 or 1.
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
        # The media-kinds set is derived here, once, from what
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
        # An archive's tombstone stored as one (retractions.tcl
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
            # An archive's id is one message's, but for ejabberd's, a
            # microsecond two may share (mam.tcl Wire): in a 1:1 chat another
            # author's, or one of another origin-id, is no copy (as
            # message.tcl SidHolderDiffers has it). A Matrix event's id
            # ($...) may stand for the sender's own: not told apart by it.
            set hit {}
            foreach {ts status} [concat \
                    [$db eval {SELECT timestamp, server_status FROM chat_message
                        WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                          AND server_id != '' AND server_id=$server_id
                          AND (NOT $anyResource OR lower(from_jid)=lower($from_jid)
                               AND ($origin_id='' OR origin_id='' OR origin_id=$origin_id
                                   OR '$' IN (substr(origin_id, 1, 1), substr($origin_id, 1, 1))))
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
        # direct-file offers from one sender in one second
        # have no ids and no body, and are two files, told apart by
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
}
