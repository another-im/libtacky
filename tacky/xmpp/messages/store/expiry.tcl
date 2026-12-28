# XEP-0466 as it is kept: which rows run out and when, and a row's end.

tacky::type tacky_messagestore_expiry {
    store_part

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
        if {[$ms preserving]} {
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
        if {[$ms preserving]} {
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
    # was (with `infos`, the ids of the rows a WebXDC app took with it, InfoRowsOf, where there were any) and the urls of its files that no live row still shows, for
    # message.tcl UncacheUrls. "" when there was no such row.
    method expireRow {chatJid ts} {
        set ts [Int $ts]
        set row [$ms rowAt $chatJid $ts]
        if {$row eq ""} { return "" }
        if {[$ms preserving]} {
            if {[dict get $row retracted] != 0} { return "" }
            set at [dict get $row eph_expires]
            if {![string is entier -strict $at] || $at <= 0} { set at [tacky::clock microseconds] }
            if {[$ms applyRetractAt $chatJid $ts $at] eq ""} { return "" }
            return [dict create row $row urls {} kept 1]
        }
        set ids [RowWireIds $db $account $row]
        $db transaction {
            set urls [$ms DropRow $chatJid $row]
            set infos {}
            foreach info [$ms InfoRowsOf $chatJid [$ms AppGone $chatJid $row]] {
                $ms DropRow $chatJid $info
                lappend infos [dict get $info id]
            }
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
                set gone [lrange [concat $gone $ids] end-[expr {$::tacky_messagestore::MaxGoneIds - 1}] end]
                set value [encoding convertto utf-8 $gone]
                $db eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value)
                    VALUES ($account, 'ephemeral', $key, @value)}
            }
        }
        set out [$ms UnshownUrls $urls]
        $ms Scrub
        return [list row $row urls $out {*}[if {[llength $infos]} {list infos $infos}]]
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
}
namespace eval ::tacky_messagestore_expiry { namespace path [list ::tacky_messagestore {*}[namespace path]] }
