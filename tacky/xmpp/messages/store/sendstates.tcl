# The way of a message of ours: uploading, pending, failed, confirmed by the
# server, received and read by the other side; what a start finds of it, and
# the user's Retry.

tacky::type tacky_messagestore_sendstates {
    store_part -client

    # own_id -> when a failed row of ours was set going again (retryPending,
    # the user's Retry), microseconds. A copy of it the archive or a carbon
    # hands back stamped before that is of the attempt that failed -- a
    # server keeps the refused one in our archive (ejabberd and Prosody
    # store a room's refused private message) -- and confirms
    # nothing: the row waits for this attempt's own ack or copy. Memory
    # only, ResentMax at most (the oldest go).
    variable Resent {}
    typevariable ResentMax 256

    method markUploaded {jid ownId url rawXml attachments {encryption ""} {media __derive__}} {
        # The uploaded row's body becomes the url, which is the share's own
        # and so never a `link`; the kinds come from the attachments.
        if {$media eq "__derive__"} { set media [MediaKinds $attachments $url] }
        $db eval {UPDATE chat_message SET body=$url, raw_xml=$rawXml, attachments=$attachments,
                server_status='pending', encryption=$encryption, media=$media
            WHERE account_id=$account AND chat_jid=$jid AND own_id != '' AND own_id=+$ownId AND server_status='uploading'}
        return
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

    # A direct transfer's row: the fields given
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

    # An incoming direct offer from a previous run that never completed:
    # its row gets fail_reason `expired`, so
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
    # again (message directs reoffer) keeps its `declined`: a retry of it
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
                if {[catch {$ms store [list $msg]} err]} {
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
    # `cleared 1`. $from: no row stamped before it moves (message/pmchats.tcl
    # readFrom).
    method markRemoteStatus {chatJid targetId status {from 0}} {
        if {$targetId eq ""} { return {} }
        set rows {}
        $db transaction {
            set targetTs [$ms markerTargetTs $chatJid $targetId]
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

    proc RemoteRank {status} {
        switch -- $status { read { return 2 } delivered { return 1 } default { return 0 } }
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

    # Our rows in $chatJid the server took and nobody has shown us, from
    # $sinceTs on, oldest first (message/roomlost.tcl).
    method ackedUnseen {chatJid sinceTs} {
        set sinceTs [Int $sinceTs]
        Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp >= $sinceTs
              AND kind='message' AND own_id != '' AND server_id='' AND server_status=''
              AND retracted=0 AND room_shown=0
            ORDER BY timestamp LIMIT 200}
    }

    # The room showed our line $ownId without a stanza-id, which would have
    # said so on the row; and whether it did.
    method markRoomShown {chatJid ownId} {
        if {$ownId eq ""} return
        $db eval {UPDATE chat_message SET room_shown=1
            WHERE account_id=$account AND chat_jid=$chatJid AND own_id != '' AND own_id=$ownId
              AND kind='message' AND server_id='' AND room_shown=0}
        return
    }
    method roomShown {chatJid ownId} {
        Exists $db {SELECT 1 FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND own_id != '' AND own_id=$ownId
              AND kind='message' AND room_shown=1}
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
}
namespace eval ::tacky_messagestore_sendstates { namespace path [list ::tacky_messagestore {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_messagestore {
    # The message module's `media_kinds` when it is loaded;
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
}
