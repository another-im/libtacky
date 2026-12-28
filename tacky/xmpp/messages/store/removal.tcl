# The end of rows: a chat cleared, messages deleted, a chat of another protocol
# put away; kept as the user's history or gone for good, with the files no row
# shows any more and the memory of what was deleted.

tacky::type tacky_messagestore_removal {
    store_part -store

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
        set app [$self AppGone $chatJid $row]
        if {$app ne ""} {
            $db eval {DELETE FROM webxdc_update WHERE account_id=$account
                AND chat_jid=$chatJid AND instance=$app}
            $db eval {DELETE FROM webxdc_instance WHERE account_id=$account
                AND chat_jid=$chatJid AND instance=$app}
        }
        foreach a [dict get $row attachments] { lappend urls [dict getdef $a url ""] }
        return $urls
    }

    # The WebXDC app that went from the chat with $row, a row deleted: its
    # thread, or "" for a row that was none, or while another row of the
    # chat is the same app.
    method AppGone {chatJid row} {
        set app [dict get $row thread]
        if {$app eq "" || "webxdc" ni [dict get $row media]
                || [$db exists {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND thread=$app AND kind='message'
                    AND instr(media, 'webxdc') > 0}]} { return "" }
        return $app
    }

    # The rows of what the updates of the app $app said (webxdc.tcl
    # InfoRow), and no other notice's: they go as the app's message does.
    method InfoRowsOf {chatJid app} {
        if {$app eq ""} { return {} }
        set out {}
        $db eval {SELECT timestamp AS ts, notice AS n FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='message' AND instr(notice, 'webxdc_info') > 0} {
            if {[catch {list [dict get $n type] [dict get $n app_id]} is]
                    || [lindex $is 0] ne "webxdc_info" || [lindex $is 1] ne $app} continue
            lappend out [$ms rowAt $chatJid $ts]
        }
        return $out
    }

    # Of $urls, those no live row of the account shows, once each, sorted:
    # in one walk over the account's rows with files, however many urls.
    # The rows' `media` is not asked: a row restored by an older version has
    # files and names no kinds, and its file would be taken for unshown.
    # Up to $few urls are also shown by a longer url they are part of, as
    # showsUrl has it; more -- a large delete's, or any purgeKept's, which
    # passes 0 -- only by an attachment's value equal to them.
    method UnshownUrls {urls {few 8}} {
        set cand {}
        foreach u $urls { if {$u ne ""} { dict set cand $u 1 } }
        if {![dict size $cand]} { return {} }
        set part [expr {[dict size $cand] <= $few}]
        $db eval {SELECT attachments AS atts FROM chat_message WHERE account_id=$account
                AND retracted=0 AND attachments != ''} {
            # A column that is no list of dicts: what it names, by its text.
            if {$part || [catch {
                foreach a $atts {
                    foreach v [dict values $a] {
                        if {[dict exists $cand $v]} { dict unset cand $v }
                    }
                }
            }]} {
                foreach u [dict keys $cand] {
                    if {[string first $u $atts] >= 0} { dict unset cand $u }
                }
            }
            if {![dict size $cand]} break
        }
        lsort [dict keys $cand]
    }

    # Whether a live (not retracted) row of this account shows $url.
    method showsUrl {url} {
        $db exists {SELECT 1 FROM chat_message WHERE account_id=$account
            AND retracted=0 AND instr(attachments, $url) > 0}
    }

    # A copy of a row of chat_message, the caller's array $rowVar with every
    # column, as message_archive keeps it: a dict of the columns by name.
    proc ToArchive {db rowVar now} {
        upvar 1 $rowVar r
        set row {}
        foreach c $r(*) { if {$c ne "account_id"} { dict set row $c $r($c) } }
        set account $r(account_id)
        set chatJid $r(chat_jid)
        set ts $r(timestamp)
        $db eval {INSERT OR REPLACE INTO message_archive (account_id, chat_jid, timestamp, archived_at, row)
            VALUES ($account, $chatJid, $ts, $now, $row)}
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
    # itself takes back (message/tidying.tcl), not
    # one the user cleared.
    method clearChat {{chatJid ""} {keep 0}} {
        if {!$keep && ![$ms preserving]} { return [$self ClearDelete $chatJid] }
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
                $ms forgetMarks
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
                ToArchive $db r $now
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
            $ms forgetMarks $chatJid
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
            $ms forgetMarks $chatJid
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
    # (foldCaption): the row a view draws is the file and its words, and
    # with a WebXDC app's last message the rows of what its updates said
    # (InfoRowsOf). With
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
        set keep [$ms preserving]
        set now [tacky::clock microseconds]
        set gone {}
        set urls {}
        $db transaction {
            set rows {}
            set seen {}
            foreach id $ids {
                set ts [$ms stampOf $chatJid $id]
                if {$ts eq ""} continue
                set row [$ms rowAt $chatJid $ts]
                if {$row eq "" || [dict get $row kind] ne "message"} continue
                lappend rows $row
                dict set seen [dict get $row id] 1
            }
            foreach row $rows {
                foreach cap [$ms captionsOf $chatJid [dict get $row timestamp]] {
                    if {[dict exists $seen [dict get $cap id]]} continue
                    dict set seen [dict get $cap id] 1
                    lappend rows $cap
                }
            }
            # The list grows: an app's info rows follow it.
            for {set i 0} {$i < [llength $rows]} {incr i} {
                set row [lindex $rows $i]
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
                        ToArchive $db r $now
                    }
                    $db eval {DELETE FROM chat_message WHERE account_id=$account
                        AND chat_jid=$chatJid AND timestamp=$ts}
                } else {
                    lappend urls {*}[$self DropRow $chatJid $row]
                }
                lappend gone [dict get $row id]
                foreach info [$self InfoRowsOf $chatJid [$self AppGone $chatJid $row]] {
                    if {[dict exists $seen [dict get $info id]]} continue
                    dict set seen [dict get $info id] 1
                    lappend rows $info
                }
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
        set row [$ms rowAt $chatJid $ts]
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

    # Whether $id, any wire id, named a message of $chatJid deleted here
    # (deleteRows): a patch naming it is dropped, not held (addPendingPatch).
    method deletedId {chatJid id} {
        if {$id eq ""} { return 0 }
        $db exists {SELECT 1 FROM message_deleted
            WHERE account_id=$account AND chat_jid=$chatJid AND wire_id=$id}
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
                ToArchive $db r $now
                lappend stamps $r(timestamp)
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
                $ms forgetMarks $chatJid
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

    # The attachments column of every row that may name an aesgcm://, an
    # aescbc://, an mtproto: or an mxc:// url (file.tcl's at-rest walk, which keeps only
    # the encrypted ones), and nothing else of the rows.
    # Every row's attachments list that is not empty (atrest.tcl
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
}
namespace eval ::tacky_messagestore_removal { namespace path [list ::tacky_messagestore {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_messagestore {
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
}
