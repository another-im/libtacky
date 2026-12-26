# A correction, retraction or reaction whose message is not here yet: kept
# until it comes, bounded in number.

tacky::type tacky_messagestore_pendingpatches {
    store_part

    method addPendingPatch {chatJid targetId kind ts patch} {
        if {$targetId eq ""} return
        set ts [Int $ts]
        set targetId [CanonicalId $db $account $chatJid $targetId]
        # A patch for an ephemeral row whose end has passed is dropped
        # (expireRow keeps its ids).
        if {[$ms expired $chatJid $targetId]} return
        # So is one for a message deleted here (deleteRows).
        if {[$ms deletedId $chatJid $targetId]} return
        set sender [if {![catch {dict getdef $patch sender_key ""} k]} {string cat $k}]
        $db transaction {
            $db eval {INSERT INTO message_patch(account_id, chat_jid, target_id, kind, ts, patch)
                VALUES ($account, $chatJid, $targetId, $kind, $ts, $patch)}
            set cap $::tacky_messagestore::MaxPendingPerSender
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
            set cap $::tacky_messagestore::MaxPendingPatches
            $db eval {DELETE FROM message_patch WHERE account_id=$account AND chat_jid=$chatJid
                AND seq NOT IN (SELECT seq FROM message_patch WHERE account_id=$account
                                AND chat_jid=$chatJid ORDER BY seq DESC LIMIT $cap)}
        }
        return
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

    # Whether a send of ours waits for the server in $chatJid: a probe of
    # the pending-sends index (PENDING_INDEX), which holds a handful of rows
    # at most. The unary + keeps SQLite off the primary key, whose
    # (account, chat) prefix it would otherwise take and walk the chat.
    method hasPendingIn {chatJid} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND server_status='pending' AND +chat_jid=$chatJid LIMIT 1}
    }
}
namespace eval ::tacky_messagestore_pendingpatches { namespace path [list ::tacky_messagestore {*}[namespace path]] }
