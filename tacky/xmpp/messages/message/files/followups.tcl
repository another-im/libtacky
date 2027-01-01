if 0 {
    XEP-0367 Message Attaching, what happens to a row: what follows a file
    of ours as messages of their own, attached to it: its caption, and an
    album's sources, a file each (XEP-0447). tacky_message_followups, the
    message module's part `followups`. What a caption's element says is
    content/captions.tcl's, a source's content/sfs.tcl's.

    A row whose followers are still to go keeps them in its `attach`:
      state      wait, then sent
      form       file; album (an announcement, its sources follow); or
                 files (every file a message of its own)
      caption, mentions, reply_ts, silent    the caption, until it is sent
      after_oids the rows whose messages the caption follows too
      src_ids    the ids of the source messages, once sent
      src_pending {id url ref, sfs_id or idx} of each the server has not got
    They go once the row's message is out: in a one-to-one chat as it is
    written, in a room once its reflection brought the stanza-id they name,
    and at a connect what an earlier stream left.

    What a source may say (SourceWrite):
      its row sealed, or the chat set to OpenPGP since     it is sealed; one
          that cannot be fails the album, one whose keys are awaited waits
      a link that carries a key                            never in the clear,
          whatever became of its row
      any other                                            in the clear while
          the chat takes that: a room that has not said what it is is waited
          for, a chat encrypted by now fails the album
    So an album never looks sent with its files missing.

    The face:
      set_caption ...     the wire method
      written CHAT OID    a message of ours was written
      send CHAT TS        the row's message is out: what follows it goes
      flush ?CHAT?        an archive was read: what was left over goes
      flushSealed         keys came: the sources that waited go
      resend CHAT ROW     the user's retry of a failed album
      acked IDS           the server has these
      refused CHAT ID WHY   a room takes nothing now: the source ID waits
      paced CHAT          it may take one again: the sources that waited go
      status ...          message:<Status>, for a caption that waits for an
                          album's other files

    Asked of the module, what decides: sealing notOpenpgp, sealing mustEncrypt, sealing encryptsNow
    (what the chat is), SealAs (who seals), RefuseSecret. The rest: the
    session (IsWired, MarkWired, ClearWired, WriteHeld), the stanza
    (compose wire, DeriveAddressing, EsfsSource), the row (RowArgs,
    MessageRowAt, EmitMessagePatch), and the caption itself, which is a line
    as any other (send, edit, retract).
}

tacky::type tacky_message_followups {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    # An album source message's id -> {chat ts} of its row, while the
    # server has not acked it (SourceWrite, acked).
    variable SourceOwners {}
    # An album source message's id -> {chat ts src} of the newest OutMax
    # written to a room, which may refuse one after the server's ack.
    variable SourcesOut {}
    typevariable OutMax 256
    # chat -> 1 where sources wait for the room to take them (roompace.tcl).
    variable PaceWaits {}
    # chat -> 1 where a sealed album's source message waits for keys
    # (SourceWrite's NOT_READY), looked at again when OMEMO says keys came
    # (flushSealed).
    variable SealedWaits {}
    # chat -> the own ids of rows whose caption waits for an album's other
    # files (after_oids, WaitForOthers), and the pending look at them.
    variable CaptionWaits {}
    variable CaptionLook ""

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    destructor {
        if {$CaptionLook ne ""} { tacky::clock after cancel $CaptionLook }
    }

    # A message of ours was written: its caption and sources follow at once
    # in a one-to-one chat.
    method written {chatJid oid} {
        if {[IsRoomChatJid $chatJid]} return
        set row [$store rowByOwnId $chatJid $oid]
        if {$row eq "" || [dict get $row attach] eq ""} return
        if {[dict get $row server_status] eq "failed"} return
        $self send $chatJid [dict get $row timestamp]
    }

    method send {chatJid ts} {
        set row [$store rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row retracted] || [dict get $row own_id] eq ""} return
        set attach [dict get $row attach]
        if {$attach eq "" || [dict getdef $attach state ""] ne "wait"} return
        # An album's caption goes after every file's message (send_album):
        # one still uploading holds it, and its message going out (or its
        # failure) looks again (status).
        foreach o [dict getdef $attach after_oids {}] {
            set other [$store rowByOwnId $chatJid $o]
            if {$other ne "" && [dict get $other server_status] eq "uploading"} {
                $self WaitForOthers $chatJid [dict get $row own_id]
                return
            }
        }
        if {[IsRoomChatJid $chatJid]} {
            # The room's stanza-id is what anything attached names.
            set ref [dict get $row server_id]
            if {$ref eq ""} return
        } else {
            set ref [dict get $row origin_id]
            if {$ref eq ""} { set ref [dict get $row own_id] }
        }
        set silent [string is true -strict [dict getdef $attach silent 0]]
        dict set attach state sent
        # Each source message is kept on the row (`src_pending`, {id sfs_id
        # url ref}) until the server acks it (acked): one a stream lost
        # without resume took with it -- or a restart -- goes again, the
        # same id, on the next connect (flush), as a row's
        # retry does.
        set srcs {}
        if {[dict getdef $attach form ""] eq "album"} {
            # A sealed album's sources (encryption `omemo`) name an
            # encrypted file's url too: their envelope carries its key.
            set sealed [Encrypts [dict get $row encryption]]
            foreach att [dict get $row attachments] {
                set url [dict getdef $att url ""]
                set sfsId [dict getdef $att sfs_id ""]
                if {$sfsId eq "" || ![is_remote_attachment_url $url]
                        || ([is_media_key_url $url] && !$sealed)} continue
                set id [sfs_new_id]
                lappend srcs [dict create id $id sfs_id $sfsId url $url ref $ref]
                # A reaction or a reply to it (a client that shows it as a
                # url message) is the album's.
                $store addAlias $chatJid $id $ref
            }
            dict set attach src_ids [lmap s $srcs { dict get $s id }]
            dict set attach src_pending $srcs
        } elseif {[dict getdef $attach form ""] eq "files"} {
            # File by file: every file after the first is a message of its
            # own, as send_file sends one (FileSourceStanza), `idx` its
            # attachment; its id an alias of the row, so a reaction, a
            # reply or the archive's copy of it is the album's, and
            # retracting the album retracts it. The caption names the last.
            set i 0
            foreach att [dict get $row attachments] {
                if {[incr i] == 1} continue
                set url [dict getdef $att url ""]
                if {$url eq ""} continue
                set id [new_wire_id]
                lappend srcs [dict create id $id idx [expr {$i - 1}] url $url ref $ref]
                $store addAlias $chatJid $id $ref
            }
            dict set attach src_ids [lmap s $srcs { dict get $s id }]
            dict set attach src_pending $srcs
        }
        set caption [dict getdef $attach caption ""]
        set replyTs [dict getdef $attach reply_ts ""]
        set mentions [dict getdef $attach mentions {}]
        set sealedOnly [dict getdef $attach sealed_only 0]
        dict unset attach caption
        dict unset attach mentions
        $store setAttach $chatJid $ts $attach
        foreach s $srcs { $self SourceWrite $chatJid $ts $s $silent }
        if {$caption ne ""} {
            set last [if {[dict getdef $attach form ""] eq "files" && [llength $srcs]} {
                list -attach_ref [dict get [lindex $srcs end] id]
            }]
            $message send -chat $chatJid -body $caption -attach_ts $ts {*}$last \
                -reply_ts $replyTs -silent $silent -mentions $mentions -sealed_only $sealedOnly \
                -spoiler [dict getdef $row spoiler 0] -spoiler_hint [dict getdef $row spoiler_hint ""]
        }
    }

    # A caption held for an album's other files (send): looked at
    # again when a row of the chat leaves `uploading`.
    method WaitForOthers {chatJid oid} {
        set waits [dict getdef $CaptionWaits $chatJid {}]
        if {$oid ni $waits} { dict set CaptionWaits $chatJid [linsert $waits end $oid] }
    }

    # A status of one of our rows: where a caption waits in that chat, it is
    # looked at once the event's own work is done (the row's message is
    # written in the same turn as its <Status>).
    method status {args} {
        set chatJid [dict getdef $args -jid ""]
        if {![dict exists $CaptionWaits $chatJid]} return
        if {[dict getdef $args -server_status ""] eq "uploading"} return
        if {$CaptionLook eq ""} {
            set CaptionLook [tacky::clock after idle [mymethod LookAtCaptions]]
        }
    }

    method LookAtCaptions {} {
        set CaptionLook ""
        set waits $CaptionWaits
        set CaptionWaits {}
        dict for {chatJid oids} $waits {
            foreach oid $oids {
                set row [$store rowByOwnId $chatJid $oid]
                if {$row eq "" || [dict getdef [dict get $row attach] state ""] ne "wait"} continue
                # Its own message not out yet: its own write sends the
                # caption (written, HandleConfirmation).
                if {[dict get $row server_status] ni {pending ""}} continue
                if {[IsRoomChatJid $chatJid] && [dict get $row server_id] eq ""} continue
                $self send $chatJid [dict get $row timestamp]
            }
        }
    }

    # Our own media rows the server took while no tail could follow (a room's
    # reflection after a restart, a one-to-one send acked meanwhile): their
    # caption and sources go now. Those of $chatJid, a room whose walk has
    # settled (CatchupSettled), or of every chat with "" (the account's
    # settle): a room's settle read every chat's such rows before, once per
    # room.
    method flush {{chatJid ""}} {
        set only $chatJid
        # Source messages the server never acked and no stream holds: again.
        foreach row [$store attachSourcesPending $only] {
            set chatJid [dict get $row chat_jid]
            # A failed album's sources go on the user's retry alone
            # (SourceFailed, resend).
            if {[dict get $row server_status] eq "failed"} continue
            if {[$self OutOfRoom $chatJid]} continue
            $self SourcesAgain $chatJid $row
        }
        foreach row [$store attachWaiting $only] {
            set chatJid [dict get $row chat_jid]
            if {[$self OutOfRoom $chatJid]} continue
            $self send $chatJid [dict get $row timestamp]
        }
    }

    # Whether $chatJid is a room we are not in: its join's catch-up sends
    # what waits there.
    method OutOfRoom {chatJid} {
        if {![IsRoomChatJid $chatJid]} { return 0 }
        expr {[catch {$client muc is_joined -jid [RoomOfChat $chatJid]} j] || !$j}
    }

    # The sources of $row that the server has not got and no stream holds.
    method SourcesAgain {chatJid row} {
        set attach [dict get $row attach]
        set silent [string is true -strict [dict getdef $attach silent 0]]
        foreach src [dict getdef $attach src_pending {}] {
            if {[$message IsWired [dict get $src id]]} continue
            $self SourceWrite $chatJid [dict get $row timestamp] $src $silent
        }
    }

    # One source message of an album of ours (XEP-0447 §4.2, the desktop's
    # form): body url and OOB for a client without XEP-0447, <attach-to/>
    # the announcement, <sources id/>, the push hint and <store/>. Wired
    # like a row's message, and its ack is waited for (acked). A
    # sealed album's (SealedSourceStanza) goes in an OMEMO 2 envelope.
    method SourceWrite {chatJid ts src silent} {
        if {[$message roompace holds $chatJid]} {
            dict set PaceWaits $chatJid 1
            return
        }
        lassign [$message DeriveAddressing $chatJid] msgType toJid
        set id [dict get $src id]
        set url [dict get $src url]
        set row [$store rowAt $chatJid $ts]
        if {$row ne "" && [$message sealing notOpenpgp $chatJid [dict get $row encryption]]} {
            dict set row encryption openpgp
        }
        if {$row ne "" && [Encrypts [dict get $row encryption]]} {
            if {[catch {
                if {[dict exists $src idx]} {
                    $self FileSourceStanza $chatJid $msgType $toJid $row $src
                } else {
                    $self SealedSourceStanza $chatJid $msgType $toJid $src [dict get $row encryption]
                }
            } stanza opts]} {
                if {[lindex [dict get $opts -errorcode] 0] eq "TACKY_OMEMO_NOT_READY"} {
                    # Kept in src_pending: it goes once OMEMO has the keys
                    # (flushSealed), or on the next connect
                    # (flush).
                    jlog debug "album $chatJid: a source message waits for keys: $stanza"
                    dict set SealedWaits $chatJid 1
                } else {
                    # No key will come for it now (a device turned
                    # untrusted): not sent, and the album fails (SourceFailed).
                    jlog warn "album $chatJid: a source message cannot be sealed: $stanza"
                    $self SourceFailed $chatJid $ts $id "a file of the album could not be encrypted: $stanza"
                }
                return
            }
        } elseif {[is_media_key_url $url]} {
            # An encrypted file's url carries its key: never in the clear,
            # whatever became of its row (gone, or no longer encrypted).
            jlog warn "album $chatJid: an encrypted file's source is not sent in the clear"
            $self SourceFailed $chatJid $ts $id "a file of the album is not sent without encryption"
            return
        } else {
            # A file that went up in the clear is told of in the clear while
            # the chat takes that: not while its room has yet to say what it
            # is, nor once the chat is encrypted.
            if {$row ne "" && [$message sealedonly held [dict get $row own_id]]} {
                $self SourceFailed $chatJid $ts $id $::tacky_message_sealedonly::WORDS $::tacky_message_sealedonly::REASON
                return
            }
            set again [mymethod SourceAgain $chatJid $ts $src $silent]
            set fail [mymethod SourceFailed $chatJid $ts $id]
            if {[$message httpupload clearWaits $chatJid $again $fail]} return
            if {[$message sealing mustEncrypt $chatJid] || [$message sealing encryptsNow $chatJid \
                    [if {$row ne ""} {dict get $row own_id}]]} {
                jlog warn "album $chatJid: a file that went up unencrypted is not told of in an encrypted chat"
                $self SourceFailed $chatJid $ts $id \
                    "the chat is encrypted now, and the files were uploaded without encryption: send them again"
                return
            }
            set stanza [PlainSourceStanza $msgType $toJid $src]
        }
        if {$silent} { set stanza [WithSilent $stanza] }
        if {[IsRoomChatJid $chatJid]} {
            dict set SourcesOut $id [list $chatJid $ts $src]
            if {[dict size $SourcesOut] > $OutMax} { DropOldestKey SourcesOut }
            $message roompace wrote $chatJid $id
        }
        $self SourceOut $chatJid $ts $id $stanza
    }

    # The room $chatJid takes nothing at this moment, the source $id neither
    # (message RoomSaysWait): it is on its row to be sent again. $why, {condition
    # text}: it has said so for too long, and the album fails with that. 1
    # when $id is a source that was out.
    method refused {chatJid id why} {
        lassign [dict getdef $SourcesOut $id {}] chat ts src
        if {$chat ne $chatJid} { return 0 }
        dict unset SourcesOut $id
        dict unset SourceOwners $id
        $message ClearWired $id
        set row [$store rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row attach] eq "" || [dict get $row retracted]} { return 1 }
        set attach [dict get $row attach]
        set pending [dict getdef $attach src_pending {}]
        if {$id ni [lmap s $pending { dict get $s id }]} {
            dict set attach src_pending [linsert $pending end $src]
            $store setAttach $chatJid $ts $attach
        }
        dict set PaceWaits $chatJid 1
        if {$why ne ""} { $self SourceFailed $chatJid $ts $id [lindex $why 1] [lindex $why 0] }
        return 1
    }

    method paced {chatJid} {
        if {![dict exists $PaceWaits $chatJid]} return
        dict unset PaceWaits $chatJid
        $self flush $chatJid
    }

    # A source that waited for its room, unless it went meanwhile.
    method SourceAgain {chatJid ts src silent} {
        if {![$message IsWired [dict get $src id]]} { $self SourceWrite $chatJid $ts $src $silent }
    }

    # A sealed album's source message: in its OMEMO 2
    # envelope the url as the body, <attach-to/> the announcement, the
    # <sources id/> with the file's XEP-0448 <encrypted/> source (its key)
    # or, for a url in the clear, its <url-data/>, and the XEP-0428 mark
    # that the body stands in for the share; beside the ciphertext the
    # fallback body, the marker, the push hint and <store/>. Raises as
    # encrypt_message does.
    method SealedSourceStanza {chatJid msgType toJid src enc} {
        set id [dict get $src id]
        set url [dict get $src url]
        set inside [list \
            [j attach-to -ns urn:xmpp:message-attaching:1 -id [dict get $src ref]] \
            [expr {[is_media_key_url $url]
                ? [j sources -ns urn:xmpp:sfs:0 -id [dict get $src sfs_id] {
                      j #as-is [$message shares esfs $url] }]
                : [j sources -ns urn:xmpp:sfs:0 -id [dict get $src sfs_id] {
                      j url-data -ns http://jabber.org/protocol/url-data -target $url }]}] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]
        set encNodes [$message sealing as $enc encrypt_message $chatJid $url $inside]
        return [j message -to $toJid -type $msgType -id $id {
            foreach n $encNodes { j #as-is $n }
            foreach n [$message sealing beside $enc $encNodes] { j #as-is $n }
            j no-push -ns $::content::NS_HINTS -kind sources
            j store -ns urn:xmpp:hints
        }]
    }

    # A file of an album sent file by file (send, form `files`):
    # the message send_file sends for an OMEMO chat's file (httpupload Arrived,
    # RetrySend), its url the body and its share inside the encryption.
    # Raises as compose wire does.
    method FileSourceStanza {chatJid msgType toJid row src} {
        set att [lindex [dict get $row attachments] [dict get $src idx]]
        set url [dict get $src url]
        lassign [RowThread $row] thread threadParent
        dict get [$message compose wire [dict create chat $chatJid to $toJid type $msgType \
            id [dict get $src id] enc [dict get $row encryption] body $url share [dict replace $att url $url] \
            thread $thread thread_parent $threadParent \
            sealed_only [$message sealedonly held [dict get $row own_id]]]] stanza
    }

    # A source message that cannot go now. Its row, when there still is
    # one, keeps it in src_pending and fails, fail_reason `encrypt` with
    # $text, so the album never looks delivered with its files missing on
    # the other side; `retry` sends the sources again (resend). A
    # source whose row is gone is dropped. $reason: another fail_reason.
    method SourceFailed {chatJid ts id text {reason encrypt}} {
        set row [$store rowAt $chatJid $ts]
        if {$row eq "" || [dict get $row own_id] eq ""} {
            dict unset SourceOwners $id
            return
        }
        set failed [$store markFailed $chatJid [dict get $row own_id] $reason 1 $text]
        if {$failed ne ""} {
            $client emit message <Status> -jid $chatJid -timestamp $ts \
                -server_status failed -fail_reason $reason -error $text
        }
    }

    # `retry` of an album whose announcement is out and whose sources
    # failed (SourceFailed): the sources go again, the announcement not;
    # the row is the server's again once none fails.
    method resend {chatJid row} {
        set ts [dict get $row timestamp]
        set oid [dict get $row own_id]
        $store retryPending $chatJid $ts
        $client emit message <Status> -jid $chatJid -timestamp $ts \
            -server_status pending -fail_reason ""
        $self SourcesAgain $chatJid $row
        if {[llength [$store confirmByOwnIds [list $oid]]]} {
            $client emit message <Status> -jid $chatJid -timestamp $ts -server_status ""
        }
    }

    # Sealed sources that waited for keys (SourceWrite) go now: omemo said
    # a session, a device list or our own account is ready. Each chat once
    # per look; one still not ready waits again.
    method flushSealed {} {
        if {![dict size $SealedWaits]} return
        set chats [dict keys $SealedWaits]
        set SealedWaits {}
        foreach row [$store attachSourcesPending] {
            set chatJid [dict get $row chat_jid]
            # One written in the clear before its chat was set to OpenPGP
            # waits as a sealed one does (SourceWrite).
            set enc [dict get $row encryption]
            if {$chatJid ni $chats || [dict get $row server_status] eq "failed"
                    || !([Encrypts $enc] || [$message sealing notOpenpgp $chatJid $enc])} continue
            if {[$self OutOfRoom $chatJid]} continue
            $self SourcesAgain $chatJid $row
        }
    }

    # A source message goes out, wired like a row's message.
    method SourceOut {chatJid ts id stanza} {
        dict set SourceOwners $id [list $chatJid $ts]
        $message MarkWired $id
        if {[catch {$client write $stanza} err]} {
            $message ClearWired $id
            jlog warn "album $chatJid: a source message was not sent: $err"
        } elseif {![$message WriteHeld]} {
            # A live stream without SM: nothing will ever ack it, and no row
            # of the archive settles a source (it is a patch of the
            # announcement), so written is sent -- else every connect would write
            # it again, forever. The cost is
            # the one a plain message has there: a stream lost under it.
            $self acked [list $id]
        }
    }

    # The server acked these message ids (ConfirmOwnIds), or they went out
    # on a stream without SM (SourceOut, and the module's OnReady): the source messages
    # among them are off their row's src_pending.
    method acked {ids} {
        set byRow [dict create]
        foreach id $ids {
            if {![dict exists $SourceOwners $id]} continue
            dict lappend byRow [dict get $SourceOwners $id] $id
            dict unset SourceOwners $id
        }
        dict for {key acked} $byRow {
            lassign $key chatJid ts
            set row [$store rowAt $chatJid $ts]
            if {$row eq "" || [dict get $row attach] eq ""} continue
            set attach [dict get $row attach]
            dict set attach src_pending [lmap s [dict getdef $attach src_pending {}] {
                if {[dict get $s id] in $acked} continue
                set s
            }]
            $store setAttach $chatJid $ts $attach
        }
    }

    # set_caption -chat CHAT -id ID -caption TEXT: set, change or
    # remove the caption of a media row of ours (since 1.1.5). One still to
    # go (attach) is changed in place; an attached one is corrected
    # (XEP-0308), or retracted when TEXT is empty; with none, a new caption
    # message is attached to the row. Answers the caption row's stamp, ""
    # when there is none.
    method set_caption {args} {
        set args [$message RowArgs $args]
        array set opts {-chat "" -timestamp "" -caption "" -mentions {} -require_encryption 0}
        array set opts $args
        set chatJid $opts(-chat)
        $message writers refuse $chatJid "a caption"
        set row [$message MessageRowAt $chatJid $opts(-timestamp)]
        if {$row eq "" || [dict get $row own_id] eq "" || [dict get $row retracted]
                || ![llength [dict get $row attachments]]} {
            error "set_caption: no file of ours at that stamp"
        }
        set sealedOnly [string is true -strict $opts(-require_encryption)]
        if {$sealedOnly} { $message sealedonly need set_caption $chatJid }
        set ts [dict get $row timestamp]
        set caption [string trim [XmlText $opts(-caption)]]
        set mentions [CaptionMentions $opts(-caption) $caption $opts(-mentions)]
        set attach [dict get $row attach]
        if {$attach ne "" && [dict getdef $attach state ""] eq "wait"} {
            dict set attach caption $caption
            dict set attach mentions $mentions
            if {$sealedOnly} { dict set attach sealed_only 1 }
            $store setAttach $chatJid $ts $attach
            $message EmitMessagePatch $chatJid $ts
            return ""
        }
        set cap [$store captionOf $chatJid $ts]
        if {$cap ne ""} {
            if {$caption eq ""} {
                $message retract -chat $chatJid -id [dict get $cap id]
                return ""
            }
            # The correction carries the caption's own mentions the new words
            # still have (edit), not -mentions.
            $message edit -chat $chatJid -id [dict get $cap id] -body $caption -require_encryption $sealedOnly
            return [dict get $cap timestamp]
        }
        if {$caption eq ""} { return "" }
        if {[IsRoomChatJid $chatJid] && [dict get $row server_id] eq ""} {
            error "set_caption: the file has not reached the room yet"
        }
        return [$message send -chat $chatJid -body $caption -attach_ts $ts \
            -silent [dict get $row silent] -mentions $mentions -require_encryption $sealedOnly \
            -spoiler [dict getdef $row spoiler 0] -spoiler_hint [dict getdef $row spoiler_hint ""]]
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_followups { namespace path [list ::tacky_message {*}[namespace path]] }
