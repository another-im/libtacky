# What the archive says of the rows we hold: a copy confirms one, gives it its
# stanza-id, or is a second archiving of it.

tacky::type tacky_messagestore_copies {
    store_part

    # The placeholders a later copy of their message is read for
    # (reconcile's and knownArchiveId's `sealed`, sealedOpened): `sealed`,
    # the peek's, and `unknown_sender`, a room's message from a sender the
    # room did not name, which used no key of this device (read.tcl
    # RoomDecrypt) and which the room's own copy may name (issue #78).
    typevariable Reopenable {sealed unknown_sender waiting}
    # How long after a message its second archive copy may come
    # (rearchivedCandidates): MongooseIM re-routes a dropped session's
    # queue when its resumption ends, 600 s by default.
    typevariable RearchiveWindowUs 900000000
    # adoptArchiveId for a row with no ids to go by: the one row of
    # $chatJid from $fromJid holding no stanza-id and no own id, with the
    # words $body and no id of its sender's, stamped as an arrival is beside
    # $ts, the archive's stamp on our clock (message.tcl IdlessCopy): further
    # off it is another message with the same words. Two such rows there are two candidates and neither takes
    # it. The row's {timestamp ""}, or "".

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
        foreach {jid ts} [$ms newestArchived $chatJid] {
            if {$ts < $at || $chatJid eq "" && [string match {*\?join} $jid]} continue
            $db eval {UPDATE chat_message SET server_id='' WHERE account_id=$account
                AND chat_jid=$jid AND timestamp >= $at AND +server_id != ''}
            $db eval {UPDATE chat_unreadable_msg SET server_id='' WHERE account_id=$account
                AND chat_jid=$jid AND timestamp >= $at AND +server_id != ''}
        }
        return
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
        set row [Oldest $db $account $chatJid server_id $serverId]
        if {![llength $row]} { return "" }
        lassign $row ts unreadable originId from wireId
        list timestamp $ts sealed [expr {$unreadable in $Reopenable}] \
            origin_id [SentId $originId $wireId] from_jid $from
    }

    # A room's row holding archive id $serverId that was filed as another
    # occupant's, made ours (sender.tcl MakeOurs): own id $ownId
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
        set row [Oldest $db $account $chatJid server_id $serverId]
        if {![llength $row]} { return "" }
        lassign $row - - originId from wireId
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

    method adoptArchiveIdNear {chatJid serverId fromJid body ts} {
        if {$serverId eq "" || $body eq "" || ![string is entier -strict $ts]} { return "" }
        if {[$db exists {SELECT 1 FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND server_id != '' AND server_id=$serverId}]} { return "" }
        set lo [expr {$ts - $::tacky_message::IdlessNearUs}]
        set hi [expr {$ts + $::tacky_message::IdlessLateUs}]
        set hits [$db eval {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND timestamp BETWEEN $lo AND $hi AND from_jid=$fromJid
              AND own_id='' AND server_id='' AND origin_id='' AND wire_id='' AND body=$body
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
            if {$status eq "pending" && [$ms EarlierAttempt $ownId $timestamp]} {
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
                #
                # Its reflection moves the row to the room's stamp, as it does
                # a pending one, where a line the room had before it (one with
                # the room's id) stands after it here. Else the row keeps the
                # stamp the ack settled, which a host names it by.
                set filled 0
                if {$fromRoom && !$archivedOwn && $status eq "" && $rowSid eq ""
                        && $serverId ne "" && $ownId ne ""
                        && [Exists $db {SELECT 1 FROM chat_message
                            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND server_id != ''
                              AND timestamp > $dupTs AND timestamp < $timestamp LIMIT 1}]} {
                    set newTs [ConfirmPending $db $account $jid $dupTs $timestamp $serverId $occupantId]
                    return [dict create verdict confirmed chat_jid $jid timestamp $dupTs newtimestamp $newTs]
                }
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
}
namespace eval ::tacky_messagestore_copies { namespace path [list ::tacky_messagestore {*}[namespace path]] }
