# Runs: the messages of a day that this device cannot read, one row for all of
# them, with its counts; settled as one of them is opened after all.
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

tacky::type tacky_messagestore_runs {
    store_part

    # The runs a readable row took a message out of (ReleaseCounted), or
    # whose counts changed reason (recountAbsorbed), not told yet: chat -> day -> {before B id I}, the run's stamp and id
    # before the first such change. message.tcl takes them (takeReleased)
    # and tells them with the runs it touched itself (FlushRuns).
    variable Released {}

    method dayBounds {ts} { DayBounds [Int $ts] }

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
    # (one another device of ours handed over, devicehistory.tcl, that the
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
        set orig [$ms aliasOf $chatJid $serverId]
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

    # The messages this device holds and cannot read, newest first, at most
    # $limit: {chat server_id origin_id from_jid from_resource occupant_id}
    # each (a room's sender as it came: its nick and occupant id), the ones its runs
    # count and then its placeholders (devicehistory.tcl asks for them).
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
                        dict set skip $chat [expr {$chat in $secret || [$ms OtrOnly $chat]}]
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
}
namespace eval ::tacky_messagestore_runs { namespace path [list ::tacky_messagestore {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_messagestore {
    # The microsecond bounds {lo hi} of the local day $ts falls in, hi
    # excluded.
    proc DayBounds {ts} {
        set day [clock format [expr {$ts / 1000000}] -format %Y-%m-%d]
        set lo [clock scan "$day 00:00:00" -format {%Y-%m-%d %H:%M:%S}]
        set hi [clock add $lo 1 day]
        list [expr {$lo * 1000000}] [expr {$hi * 1000000}]
    }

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
}
