# XEP-0444 reactions as they are kept, a set a sender and message; and which of
# two changes wins, across the server's clock and ours, which a correction asks
# too.

tacky::type tacky_messagestore_reactionrows {
    store_part

    # The newest message row's stamp of $chatJid at or after $lo and before
    # $hi, "" for none (message/stamps.tcl withinSecond).
    method newestTsBetween {chatJid lo hi} {
        if {![string is entier -strict $lo] || ![string is entier -strict $hi]} { return "" }
        One $db {SELECT timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND timestamp >= $lo AND timestamp < $hi ORDER BY timestamp DESC LIMIT 1}
    }

    # The mark a patch on $clock is stored with: the chat's for a local
    # one, 0 for a server one (its stamp says when it was).
    method PatchAfter {chatJid clock} {
        $ms FlushMarks
        if {$clock eq "server"} { return 0 }
        set mark [One $db {SELECT ts FROM chat_archive_mark
            WHERE account_id=$account AND chat_jid=$chatJid}]
        expr {$mark eq "" ? 0 : $mark}
    }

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
        if {[$ms expired $chatJid $targetId]} { return "" }
        # Nor to one the user deleted here (deleteRows), a poll's vote
        # among them: what they asked to delete gets no new part.
        if {[$ms deletedId $chatJid $targetId]} { return "" }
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
                    $::tacky_messagestore::MaxOrphanReactionsPerSender $::tacky_messagestore::MaxOrphanReactions
            }
            set out $targetTs
        }
        return $out
    }

    # Our own set on the message made here is newer than what the server
    # stamped $ts, whatever its chat's mark was when it was made (changes.tcl
    # outranks); editPassed: so is our correction of the row at $targetTs.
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
}
namespace eval ::tacky_messagestore_reactionrows { namespace path [list ::tacky_messagestore {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_messagestore {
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
}
