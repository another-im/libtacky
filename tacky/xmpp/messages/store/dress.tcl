# A row as the wire's Message (schema: Message): what a host draws of it, its
# caption, reactions, thread and the message it replies to put in; a page of
# rows asked for these once. A row that cannot be dressed becomes a row that
# says so, and a fault (Fault).

tacky::type tacky_messagestore_dress {
    store_part -client -invitecmd -sendertrustcmd -undecidedcmd

    # The faults logged already, once each per store: a broken row is read
    # again by every page and chat-list update it is on.
    variable FaultsSaid {}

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
                set ts [$ms threadRoot $jid $thread]
                dict set roots $thread [if {$ts ne ""} {list $ts [$ms idAt $jid $ts]}]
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
        # place (archivepage.tcl FaultPlaceholder).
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

    method StorageError {msg opts} { StorageError $msg $opts }

    # A fault met at $what (RowToDict, message.tcl CatchupPage): logged,
    # with the trace jlog redacts, and kept in ::tacky_messagestore::Faults, once per $what for
    # this store. The caller goes on as a user's library does; whether a
    # fault fails anything is the harness's word (TakeFaults).
    method Fault {what msg opts} {
        if {[dict exists $FaultsSaid $what]} return
        if {[dict size $FaultsSaid] >= 256} { set FaultsSaid {} }
        dict set FaultsSaid $what 1
        set trace [dict getdef $opts -errorinfo ""]
        catch {jlog error "fault: $what: $msg\n$trace" -obj $self}
        lappend ::tacky_messagestore::Faults [dict create what $what error $msg trace $trace]
        if {[llength $::tacky_messagestore::Faults] > $::tacky_messagestore::FaultsMax} { set ::tacky_messagestore::Faults [lrange $::tacky_messagestore::Faults end-[expr {$::tacky_messagestore::FaultsMax - 1}] end] }
        return
    }

    # The Message a row RowToDict could not read is drawn as: `fault` read
    # (or `filed`, for the row an archive result that could not be filed
    # left in its place, archivepage.tcl FaultPlaceholder),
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
        if {[dict getdef $d unreadable ""] eq "run"} { return [$ms RunToDict $d] }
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
                && [$ms HasRevisions [dict get $d chat_jid] [dict get $d timestamp]]} {
            dict set d has_history 1
        }
        # Unread again (a correction's doing): named only on such a row,
        # and only while the read point is at or past it.
        if {[dict getdef $d unread_again ""] eq "" || [dict get $d retracted]
                || [dict get $d timestamp] > [dict get [$ms ownRead [dict get $d chat_jid]] read_ts]} {
            dict unset d unread_again
        }
        set capRow ""
        if {[llength [dict getdef $d attachments {}]] > 0 && ![dict get $d retracted]} { $self Caption }
        if {[dict exists $d reply_id] && [dict get $d reply_id] ne ""} { $self Reply }
        if {[dict getdef $d thread ""] ne ""} { $self Root }
        if {[dict exists $d forward] && [dict get $d forward] ne ""} { $self Forward }
        # Fold the payload into a typed content union; a retracted row is a
        # tombstone with no content. A logged call is its own content type:
        # the call record, nothing of a message's (see message.tcl log_call).
        if {[dict getdef $d notice ""] ne ""} {
            # A notice (message/callrows.tcl): its own content type, with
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
            set content [$self Said]
            dict set d content $content
            $self Styled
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
        if {[dict getdef $d link_metadata ""] eq ""} { dict unset d link_metadata } else { $self Previews }
        if {[dict getdef $d quick ""] ne ""} { $self Buttons }
        # An invitation to a meeting (XEP-0483), absent on any other row.
        if {[dict getdef $d invite ""] ne "" && ![dict get $d retracted]
                && [set meeting [meetings::of_row $d]] ne ""} { dict set d meeting $meeting }
        foreach k {body caption attachments kind call forward unstyled
                   invite invite_room invite_id invite_state unreadable_run notice location
                   attach_to attached_ts attach poll contact quick} { dict unset d $k }
        if {[dict getdef $d fail_reason ""] eq $::tacky_messagestore::KEY_CHANGED} {
            dict set d fail_reason ""
            dict set d unreadable $::tacky_messagestore::KEY_CHANGED
        }
        if {[dict getdef $d unreadable ""] eq ""} { dict unset d unreadable }
        if {[dict get $d encryption] ne ""} { $self Trust }
        set reactions [if {![dict exists $facts reacted] || [dict exists $facts reacted [dict get $d timestamp]]} {
            $ms reactionsForMessage [dict get $d chat_jid] [dict get $d timestamp]
        }]
        if {$capRow ne ""} { $self CaptionReactions }
        if {[dict size $reactions] > 0} {
            dict set d reactions $reactions
        }
        return $d
    }

    # Whether the user is to be told that the sender's key is not one they
    # trust, and whether what the row says of its encryption holds yet.
    method Trust {} {
        upvar 1 d d
        if {$options(-sendertrustcmd) ne "" && [dict get $d encryption] in {omemo matrix mls}
                && [dict get $d sender_fp] ne ""
                && [set why [{*}$options(-sendertrustcmd) [dict get $d from_jid] [dict get $d sender_fp]]]} {
            dict set d untrusted_sender 1
            if {$why == 2} { dict set d untrusted_reason unlisted }
        }
        # (`claimed:` is how the row says so, not part of the key.)
        if {[dict get $d encryption] eq "omemo" && [string match claimed:* [dict get $d sender_fp]]} {
            dict set d sender_fp [string trimright [string range [dict get $d sender_fp] 8 end] +]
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
        # SenderUntrusted vouches for (sender_fp pgp:<fpr>), in a room as the
        # occupant's; an unsigned one is untrusted.
        if {[dict get $d encryption] eq "openpgp"
                && ([dict get $d sender_fp] eq "" || $options(-sendertrustcmd) eq ""
                    || [{*}$options(-sendertrustcmd) [dict get $d from_jid] [dict get $d sender_fp] \
                        [dict getdef $d occupant_id ""]])} {
            dict set d untrusted_sender 1
        }
    }

    # An attached caption (XEP-0367, folded by message.tcl FoldCaption):
    # its text is this row's caption, its stamp `caption_ts`, and a
    # reply it carries (a caption may answer a message) is this row's
    # when the row has none of its own.
    method Caption {} {
        upvar 1 d d capRow capRow facts facts
        set capRow [if {[dict exists $facts captions]} {
            dict getdef $facts captions [dict get $d timestamp] ""
        } else {
            $ms captionOf [dict get $d chat_jid] [dict get $d timestamp]
        }]
        if {$capRow eq ""} return
        dict set d caption_ts [dict get $capRow timestamp]
        dict set d caption_id [dict get $capRow id]
        if {[dict get $d reply_id] eq "" && [dict get $capRow reply_id] ne ""} {
            dict set d reply_id [dict get $capRow reply_id]
            dict set d reply_to [dict get $capRow reply_to]
        }
        if {[dict get $capRow edited_ts] != 0} { dict set d edited 1 }
        if {[dict getdef $d mentions ""] eq ""} { dict set d mentions [dict get $capRow mentions] }
    }

    # The message a reply answers (XEP-0461): where it is here, its author and
    # its words.
    method Reply {} {
        upvar 1 d d
        set chatJid [dict get $d chat_jid]
        set targetTs [$ms resolveReply $chatJid \
            [dict get $d reply_id] [dict get $d reply_to]]
        if {$targetTs eq ""} {
            dict set d reply_author_jid [ReplyAuthorJid $chatJid [dict get $d reply_to]]
            return
        }
        dict set d reply_to_ts $targetTs
        # Trust the resolved row's own from_jid over the stanza's
        # reply-to attribute, which peer clients can get wrong.
        set target [$ms rowAt $chatJid $targetTs]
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
            set was [$ms bodyAsOf $chatJid $targetTs [dict get $d timestamp]]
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
                set author [$ms OwnBare]
            } else {
                set to [ReplyAuthorJid $chatJid [dict get $d reply_to]]
                if {$to ne "" && ![catch {jid resource $to} r] && $r ne ""} { set author $to }
            }
        }
        dict set d reply_author_jid $author
        set words [$self Quote $chatJid $target $targetTs $targetBody $earlier]
        if {$words ne ""} { dict set d reply_body [ReplyPreview $words] }
    }

    # The words the quote of $target shows, $words being what it said when it
    # was answered ($earlier 1: before a correction); sets the kind.
    method Quote {chatJid target targetTs targetBody earlier} {
        upvar 1 d d
        # A file is quoted by its kind and its caption, never by the
        # URL its body carries (an aesgcm:// one holds the key).
        lassign [ReplyMedia $target [$ms captionText $chatJid $target]] replyKind replyWords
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
                set cap [$ms captionOf $chatJid $targetTs]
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
        return $targetBody
    }

    # XEP-0201: where the row's thread was opened from, when this chat
    # holds that message; a row whose thread has none is on the
    # timeline as well (ScopeSql), and a host scoping a live row by its
    # thread reads it there.
    method Root {} {
        upvar 1 d d facts facts
        if {[dict exists $facts roots [dict get $d thread]]} {
            lassign [dict get $facts roots [dict get $d thread]] rootTs rootId
        } else {
            set rootTs [$ms threadRoot [dict get $d chat_jid] [dict get $d thread]]
            set rootId [if {$rootTs ne ""} {$ms idAt [dict get $d chat_jid] $rootTs}]
        }
        if {$rootTs ne ""} {
            dict set d thread_root_ts $rootTs
            dict set d thread_root_id $rootId
        }
    }

    # A forward is a message with a header, like a reply: who wrote the
    # original and when. The row keeps a dict {name from date peer id};
    # the wire gets the two a view draws.
    method Forward {} {
        upvar 1 d d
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

    # What the message says, as the typed union a host draws.
    method Said {} {
        upvar 1 d d capRow capRow
        if {[llength [dict getdef $d attachments {}]] > 0} { return [$self Media] }
        if {[dict get $d invite] ne "" && $options(-invitecmd) ne ""} {
            set content [{*}$options(-invitecmd) $d]
        } elseif {[dict getdef $d poll ""] ne ""} {
            # urn:fluux:poll:0: the poll as it stands, its reactions
            # tallied (poll_view).
            set content [dict create type poll body [dict get $d body] \
                poll [poll_view $d [$ms reactionSets [dict get $d chat_jid] [dict get $d timestamp]]]]
        } elseif {[dict getdef $d contact ""] ne ""} {
            set card [dict get $d contact]
            set content [dict create type contact body [dict get $d body] \
                jid [dict getdef $card jid ""] name [dict getdef $card name ""] \
                tel [dict getdef $card tel {}]]
        } elseif {[dict getdef $d location ""] ne ""} {
            set content [$self Place]
        } else {
            set content [dict create type text body [dict get $d body]]
        }
        return $content
    }

    # Its files, and the words with them.
    method Media {} {
        upvar 1 d d capRow capRow
        set atts [lmap a [dict get $d attachments] {
            set a [dict merge \
                {url "" path "" type file name "" size "" mime "" \
                 thumb "" thumb_width 0 thumb_height 0 kind "" duration 0} $a]
            # A sent sticker's hashes, kept for its retry
            # (stickershare.tcl StickerNodes), are no field of the host's.
            dict unset a hashes
            dict unset a sha256
            # The host's small PNG for the wire (message.tcl
            # shares sfs), no field of the host's either.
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
        dict create type media \
            attachments $atts \
            caption $caption
    }

    method Place {} {
        upvar 1 d d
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
        # heading and stop.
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
        return $content
    }

    # How its words are drawn: `styled`, and `me`.
    method Styled {} {
        upvar 1 d d content content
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

    # XEP-0511 link previews (linkpreview.tcl): absent when none, on a
    # tombstone, and while the setting `link_previews` is `never`.
    method Previews {} {
        upvar 1 d d capRow capRow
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
    }

    # XEP-0439 quick responses (quickresponses.tcl ParseQuick): `actions` and
    # `responses`, each absent when the row offers none, and on a
    # tombstone.
    # A button's web app mark (mtproto/1's <webapps/>, since 1.4.0: `app`,
    # `app_ref`) is a received message's alone: on a row of ours it
    # opens nothing (mtproto webapp_open asks only the sender of a row that is
    # not ours), so it is not shown.
    method Buttons {} {
        upvar 1 d d
        set q [dict getdef $d quick ""]
        if {[catch {dict size $q}] || [dict get $d retracted]} { set q {} }
        foreach k {actions responses} {
            set l [dict getdef $q $k {}]
            if {[catch {llength $l}] || ![llength $l]} { continue }
            if {[dict get $d is_outgoing] || ![$ms WebappSender [dict get $d chat_jid]]} {
                set l [lmap e $l { dict remove $e app app_ref }]
            }
            dict set d $k $l
        }
    }

    # Reactions someone gave the caption's own id (a client that shows
    # it as a text) are the media row's.
    method CaptionReactions {} {
        upvar 1 d d capRow capRow reactions reactions
        dict for {e r} [$ms reactionsForMessage [dict get $d chat_jid] \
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
}
namespace eval ::tacky_messagestore_dress { namespace path [list ::tacky_messagestore {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_messagestore {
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
        # Of whoever was asked (client/ask.tcl).
        if {[lrange $ec 0 1] eq {ASK CLOSED} && [llength $ec] == 6} {
            return [StorageError [lindex $ec 5] [dict create -errorcode [lindex $ec 4]]]
        }
        if {[lrange $ec 0 1] in {{TACKY tacky::core::storage} {TACKY store}}} { return 1 }
        return [regexp {^(?:database is locked|database table is locked|database or disk is full|disk I/O error|database disk image is malformed|malformed database schema|file is not a database|unable to open database file|attempt to write a readonly database|out of memory|locking protocol|database schema has changed|interrupted$)} $msg]
    }

    # Whether such a failure may be over at the next try (client.tcl
    # StoreFailed): by the code where the store gives one, by SQLite's words
    # else. A corrupt file or a constraint is there the next time too.
    proc StoragePasses {msg opts} {
        set ec [dict getdef $opts -errorcode NONE]
        # Of whoever was asked, as above.
        if {[lrange $ec 0 1] eq {ASK CLOSED} && [llength $ec] == 6} {
            return [StoragePasses [lindex $ec 5] [dict create -errorcode [lindex $ec 4]]]
        }
        if {[lindex $ec 3] in {LOCKED CLOSED} && [lindex $ec 1] eq "tacky::core::storage"} { return 1 }
        if {[lrange $ec 0 2] eq {TACKY store COMMIT}} { return 1 }
        return [regexp {^(?:storage backend error: )?(?:database is locked|database table is locked|database or disk is full|disk I/O error|unable to open database file|attempt to write a readonly database|out of memory|locking protocol|database schema has changed|interrupted$)} $msg]
    }
}
