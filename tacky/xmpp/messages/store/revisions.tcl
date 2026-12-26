# Corrections (XEP-0308) and retractions (XEP-0424, XEP-0425) on their rows,
# what each message said before, and the end of all that when the user keeps no
# history.

tacky::type tacky_messagestore_revisions {
    store_part -client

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
        set preserve [$ms preserving]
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
            set after [$ms PatchAfter $chatJid $clock]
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
            if {[$ms preserving] && [$self HasRevisions $chatJid $targetTs]} {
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
        set preserve [$ms preserving]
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
        if {!$preserve && $out ne ""} { $ms Scrub }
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
            set urls [$ms UnshownUrls [dict keys $cand] 0]
            $db eval {DELETE FROM message_revision WHERE account_id=$account}
            $db eval {DELETE FROM message_archive WHERE account_id=$account}
            set purged [$db changes]
        }
        if {$purged} { $ms Scrub }
        return $urls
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
}
namespace eval ::tacky_messagestore_revisions { namespace path [list ::tacky_messagestore {*}[namespace path]] }
