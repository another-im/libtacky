if 0 {
    XEP-0363 HTTP File Upload, what happens to a row: a file of ours goes
    up, then its message out. tacky_message_httpupload, the message module's
    part `httpupload`; the bytes are the file module's, and a host that puts
    files up itself asks hostupload.tcl.

    A file sent is a row at once, `uploading`, with its local path. The
    upload runs under the row's stamp, by which `file <Update>` tells its
    progress. Up, the row is `pending` and its message leaves as a line's
    does; failed, the row says why, and retry_upload or a direct transfer
    (directs.tcl) takes it on.

    A file goes up encrypted exactly when its message is, in one place
    (put). What decides is the row's encryption, and what the chat is by
    then, looked at twice:
      before a byte goes up (start)
          a room that has not said what it is is waited for;
          a row in the clear is sealed when its chat is encrypted by now;
          a chat that takes nothing in the clear and cannot be sealed for,
          or require_encryption, stops it
      once it is up (Arrived)
          the link of an encrypted file, which holds its key, goes inside
          the encryption alone, nothing beside it that describes the file;
          one that went up in the clear is told to nobody when the chat is
          encrypted by now: it goes up again, encrypted, or the row fails

    require_encryption: a row sent so is kept by its id until its files are
    up, in the store too (module message_sealed_only, id -> chat), and stops
    at both looks unless its chat is known to be encrypted.

    The face, for hosts:
      send_file, uploaded, retry_upload, pending_uploads
    for the module and the other parts:
      start CHAT OID TS PATH ATT ENC ?DIRECT?   a row's file goes up
      put ID CHAT ENC PATH NAME CMD ONERROR     the one place a file goes up
      done CHAT OID TS PATH ATT ENC DIRECT URL ?TEXT?
                                an upload's end, URL "" for one that failed
      fail CHAT OID TS ?TEXT? ?DIRECT?          the row fails, and is told
    a row's way, each told as it is stored:
      newRow MSG ENC            a row with files begins, written under ENC: its
                                stamp
      isUploading CHAT OID TS   a failed one goes again
      isUp CHAT OID TS BODY STANZA ATTS ENC   its files are up
      write CHAT OID STANZA     its message in the clear is with the session
    may it go:
      modeNow CHAT              what a file sent now goes under
      elsewhere CHAT            1 for a chat of another network's
      rowWaits, clearWaits ...  1 while a room has not said what it is
      clearStops CHAT OID TS ATT AGAIN   1 when a file in the clear goes no
                                further; AGAIN runs if it may after all
      needSealed WHAT CHAT      an error unless CHAT is known as encrypted;
                                notSealed is that error
      sealedMark OID CHAT, sealedStops OID CHAT TS, sealedFails OID CHAT TS ENC
                                require_encryption's rows

    Asked of the module, what decides: sealing mode, sealing mustEncrypt,
    sealing encryptsNow, sealing raise, sealing notOpenpgp, sealing openpgpChosen, sealing stamp (what the
    chat is), UploadEncrypt, UploadHide, UploadPeer (how a file goes),
    lobby pending, lobby defer, lobby marks, lobby uploadGo, lobby away, lobby written (what
    waits for a room), RefuseSecret, RefuseRoomAddress, PrivateChat,
    writers of, writers carrier, writers carried (whose chat it is). The rest: the stanza
    (compose wire, RetrySend, WriteOrFail, MarkWired, DeriveAddressing,
    replies target, shares hash), the row (RowArgs, lobby retried, EmitTail,
    EmitMessagePatch, ReadBySend), Unhold.
}

tacky::type tacky_message_httpupload {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    typevariable SEALED_ONLY message_sealed_only
    # The rows of require_encryption whose files are not up yet: own id ->
    # chat; "-" until they are read from the store.
    variable SealedOnlyRows -

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # The wire method. -path: the file's row is stored and told at once, its
    # upload starts, and its message leaves when it is up. -url: the host put
    # the bytes up itself (upload_slot; a browser holds no path): the same
    # from there on, -name, -size and -mime being what it knows of the file.
    #
    # -caption: words under the file, a message of its own that follows it
    # (followups.tcl), as the row's `attach` until then. A reply rides on the
    # caption when there is one, else on the file's message.
    #
    # Answers the row's stamp, as `send` does.
    method send_file {args} {
        set args [$message RowArgs $args 0 -reply_to_id -reply_ts]
        array set opts {-chat "" -path "" -url "" -name "" -size "" -mime "" \
            -thumb "" -thumb-width 0 -thumb-height 0 -thumb-png "" -kind "" -duration 0 \
            -width 0 -height 0 -desc "" -caption "" -reply_ts "" -hash "" \
            -thread "" -thread_parent "" -silent 0 -mentions {} -caption_after {} -after "" \
            -animation 0 -require_encryption 0}
        array set opts $args
        CheckThreadParent opts
        set chatJid $opts(-chat)
        # XEP-0382: the file's message a spoiler (its caption too), as
        # `send` takes it.
        lassign [SpoilerArgs opts] spoiler spoilerHint
        # -animation 1 (since 1.3.0, docs/protocol/animation-0.md): a GIF,
        # a WebM or an MP4 to be drawn playing, muted and looping; its
        # share's <file/> carries the hint. Anything else is refused now.
        set animation [expr {[string is true -strict $opts(-animation)] && $opts(-animation)}]
        if {$animation} {
            if {[catch {AnimationMime $opts(-path) $opts(-url) $opts(-name) $opts(-mime) \
                    $opts(-kind)} animMime]} {
                error "send_file: $animMime"
            }
            set opts(-kind) animation
            set opts(-mime) $animMime
        }
        set silent [expr {[string is true -strict $opts(-silent)] && $opts(-silent)}]
        set caption [string trim [XmlText $opts(-caption)]]
        set carrier [$message writers by $chatJid SendFile]
        if {$carrier ne ""} {
            # The animation hint is XMPP's: another network takes the clip as
            # the video or picture it is, but for a secret chat's module, which
            # has an animated document of its own.
            if {$animation && $carrier ne [$message writers private $chatJid]} { set opts(-kind) "" }
            return [$client $carrier SendFile {*}[ReplyTsOut [array get opts]]]
        }
        $message RefuseRoomAddress send_file $chatJid
        $message writers refuse $chatJid "a file"
        set sealedOnly [string is true -strict $opts(-require_encryption)]
        if {$sealedOnly} { $self needSealed send_file $chatJid }
        # A file of no bytes is refused before any row: a host whose bridge
        # lost the bytes on the way (Android's file_put once handed over an
        # empty file) would otherwise send an empty attachment for good.
        if {$opts(-url) eq "" && $opts(-path) ne "" && [file isfile $opts(-path)]
                && [file size $opts(-path)] == 0} {
            error "send_file: the file is empty: [file tail $opts(-path)]"
        }
        set sentAt [tacky::clock microseconds]
        set oid [new_wire_id]
        lassign [$message DeriveAddressing $chatJid] msgType toJid fromJid fromRes
        # The first thing for a contact asked about once more: a link in the
        # clear waits as a line does; a file to go up, before it does (begin),
        # and one that is up encrypted, before its message.
        set link [expr {$opts(-url) ne "" && ![is_media_key_url $opts(-url)]}]
        if {$link} { $message sealing asksFirst $chatJid }
        set encMode [$message sealing [expr {$link ? "mode" : "uploadMode"}] $chatJid $msgType]
        # Before the row is there, so that there is no moment at which it is
        # and is not held to it. A send that fails below leaves a mark of no
        # row, dropped at the next start (SealedRows).
        if {$sealedOnly} { $self sealedMark $oid $chatJid }
        # Internal (send_album): the file whose message this one's follows.
        $message albums after $oid $opts(-after)
        set att [ShareAttachment -path $opts(-path) -name $opts(-name) \
            -size $opts(-size) -mime $opts(-mime) -url $opts(-url) \
            -thumb $opts(-thumb) -thumb-width $opts(-thumb-width) \
            -thumb-height $opts(-thumb-height) -thumb-png $opts(-thumb-png) \
            -kind $opts(-kind) -duration $opts(-duration) \
            -width $opts(-width) -height $opts(-height) -desc $opts(-desc)]
        if {$animation} { dict set att mime $animMime }
        if {[ValidSha256 $opts(-hash)]} { dict set att sha256 $opts(-hash) }
        # The reply: on the caption when there is one, else on the file's own
        # message (XEP-0461, no quote: the body is the file's url).
        set replyId ""
        set replyTo ""
        set attach ""
        # The caption's mentions, checked now as `send` checks
        # them, so a bad one sends nothing; they ride on the caption.
        set mentions [CaptionMentions $opts(-caption) $caption $opts(-mentions)]
        if {$caption ne ""} {
            set attach [dict create state wait form file caption $caption \
                reply_ts $opts(-reply_ts) silent $silent mentions $mentions]
            # Internal (send_album): the own ids of the album's other
            # files, whose messages the caption follows too.
            if {[llength $opts(-caption_after)]} {
                dict set attach after_oids $opts(-caption_after)
            }
        } elseif {$opts(-reply_ts) ne ""} {
            lassign [$message replies target $chatJid $opts(-reply_ts)] replyId replyTo
        }
        set msg [dict create \
            timestamp $sentAt chat_jid $chatJid \
            from_jid $fromJid from_resource $fromRes \
            body "" server_id "" own_id $oid origin_id $oid raw_xml "" \
            encryption $encMode \
            attachments [ShareAttachments $att ""] \
            reply_id $replyId reply_to $replyTo reply_fallback [expr {$replyId ne ""}] attach $attach \
            thread $opts(-thread) thread_parent $opts(-thread_parent) \
            server_status uploading silent $silent \
            spoiler $spoiler spoiler_hint $spoilerHint]
        set ts [$self newRow $msg $encMode]
        if {$opts(-url) ne ""} {
            # Steps 1 and 2 were the caller's; this is step 3 reached at once,
            # by the same method the file module would have reached it by.
            $self Arrived $chatJid $oid $ts $att $encMode $opts(-url)
            return $ts
        }
        $self begin $chatJid $oid $ts $opts(-path) $att $encMode
        return $ts
    }

    # A row's file is on its way, once a contact asked about once more is
    # answered for.
    method begin {chatJid oid ts path att encMode} {
        if {![IsRoomChatJid $chatJid]} {
            if {[$self rowWaits $chatJid $oid $ts $encMode begin $path $att]} return
            if {[$self sealedStops $oid $chatJid $ts]} return
            set encMode [$message sealing raise $chatJid $oid $ts $encMode uploading]
        }
        # A file goes direct when directs target names a device;
        # otherwise it uploads, the target being "" there.
        set target [$message directs targetFor $chatJid $path]
        if {$target ne "" && [$message directs offer $chatJid $oid $ts $target $path $att $encMode \
                [list $message directs ended $chatJid $oid $ts $att $encMode $path ""]]} return
        # A file the server is known to take no upload of (no service, or
        # over its limit) is not tried: its end is the failed
        # upload's at once, direct or the host's choice (done).
        # Not for a chat at a gateway, whose own service may take it
        # (file AtGateway): the file module finds out.
        if {$path ne "" && [file isfile $path]
                && !($encMode eq "" && [$client file AtGateway $chatJid])} {
            set wire [expr {[file size $path]
                + ([$message sealing upload $encMode $chatJid] ? 16 : 0)}]
            if {[$message directs noUpload $wire]} {
                $self done $chatJid $oid $ts $path $att $encMode 1 "" \
                    [$message directs noUploadWords $wire]
                return
            }
        }
        $self start $chatJid $oid $ts $path $att $encMode
    }

    # uploaded -chat CHAT -id ID -url URL: a host that PUT the bytes
    # itself after <UploadNeeded> finishes the same row, exactly as the
    # file module's upload would have. -size and -hash (its SHA-256, base64)
    # are of the file as it went up, which a host may have changed (a photo
    # without its metadata). Without -hash the message tells none.
    method uploaded {args} {
        set args [$message RowArgs $args]
        array set opts {-chat "" -timestamp "" -url "" -size "" -hash ""}
        array set opts $args
        set chatJid $opts(-chat)
        # A secret chat's uploads are its module's own: a plaintext share
        # of one (name, size, type, thumbnail, the plaintext's hash) never
        # goes to its JID.
        $message writers refuse $chatJid "a file"
        set row [lindex [$store get ids $chatJid [list $opts(-timestamp)]] 0]
        if {$row eq "" || [dict get $row server_status] ne "uploading"
                || ![dict exists $row content] || [dict get $row content type] ne "media"} {
            error "uploaded: no upload in progress at $opts(-timestamp)"
        }
        set att [dict remove [lindex [dict get $row content attachments] 0] url]
        if {[ValidSha256 $opts(-hash)]} { dict set att sha256 $opts(-hash) }
        if {$opts(-size) ne ""} { dict set att size $opts(-size) }
        set encMode [dict getdef $row encryption ""]
        $self Arrived $chatJid [dict get $row own_id] [dict get $row timestamp] \
            $att $encMode $opts(-url)
        return
    }

    # The transfer id is the message id (== own_id == timestamp), so the GUI,
    # which keys an outgoing attachment by its message id, correlates upload
    # progress without a handshake. Progress/terminal state reach the GUI via
    # the file module's `file <Update>` event; Arrived is the internal
    # completion that turns the GET URL into the actual outgoing stanza.
    #
    # Not while the chat is a room whose mode is not known yet: an
    # upload's encryption is fixed when it starts, so it starts when the
    # room has said (lobby uploadGo), and fails with the wait's words when
    # the room cannot be heard. Nor in the clear for a chat that takes
    # nothing in the clear (a row stamped so before its room was known as
    # encrypted, retried): no byte goes up.
    method start {chatJid oid ts path att encMode {direct 1}} {
        if {[$self sealedStops $oid $chatJid $ts]} return
        if {[$self rowWaits $chatJid $oid $ts $encMode file $path $att $direct]} return
        if {$encMode ne "omemo" && [$message sealing mustEncrypt $chatJid]} {
            $self fail $chatJid $oid $ts "the channel is encrypted; send the file again"
            return
        }
        if {[$message sealing notOpenpgp $chatJid $encMode]} {
            set encMode openpgp
            $message sealing stamp $chatJid $ts openpgp uploading
        }
        # A chat encrypted since the row was made (a retry): sealed.
        set encMode [$message sealing raise $chatJid $oid $ts $encMode uploading]
        $self put $ts $chatJid $encMode $path [dict getdef $att name ""] \
            [mymethod done $chatJid $oid $ts $path $att $encMode $direct] \
            [mymethod PutFailed $chatJid $oid $ts $path $att $encMode $direct]
    }

    # 1 when a row's file waits for its room to say what it is: it goes on
    # by what the room says (lobby uploadGo, HOW `file`, `begin` or `album`, with ARGS),
    # or fails with the wait's words. An open room that we are out of is
    # waited for too, by a row in the clear: it may be a private one by now.
    # So is a contact asked about once more (lobby away).
    method rowWaits {chatJid oid ts encMode how args} {
        set fail [mymethod fail $chatJid $oid $ts]
        if {[$message lobby pending $chatJid]} {
            $message lobby defer $chatJid [list $message lobby uploadGo $chatJid $oid $ts \
                [dict getdef [$message lobby marks] $chatJid ""] $how {*}$args] $fail $ts
            return 1
        }
        expr {$encMode eq "" && [$message lobby away $chatJid \
            [list $message lobby uploadGo $chatJid $oid $ts "" $how {*}$args] $fail $ts]}
    }

    # The same for something in the clear about a file that is up already:
    # AGAIN runs once the room has said, FAIL is given the words when it
    # cannot be heard. ID: the transfer's, for a cancel.
    method clearWaits {chatJid again fail {id ""}} {
        if {[$message lobby away $chatJid $again $fail $id]} { return 1 }
        if {![$message lobby pending $chatJid]} { return 0 }
        $message lobby defer $chatJid $again $fail $id
        return 1
    }

    # A file of $chatJid, whose message goes under $encMode ("" in the
    # clear), goes up as the transfer $id: encrypted exactly when its message
    # is, its name hidden from the server as far as that allows, and one in
    # the clear to the chat's gateway where that takes files. Every file of a
    # chat goes up here, but a sticker's picture (stickercopy.tcl), which is
    # always encrypted.
    method put {id chatJid encMode path name cmd ecb} {
        $client file upload -id $id -path $path -name $name \
            -encrypt [$message sealing upload $encMode $chatJid] \
            -hide [$message sealing uploadHide $encMode $chatJid] \
            -peer [$message sealing uploadPeer $chatJid $encMode] \
            -command $cmd -onerror $ecb
    }

    # The file module's words for a failed upload (-onerror): the same end
    # as done's with no url, the words kept on the row.
    method PutFailed {chatJid oid ts path att encMode direct err} {
        $self done $chatJid $oid $ts $path $att $encMode $direct "" $err
    }

    # A row whose upload failed: failed, fail_reason `upload`, and the
    # words it failed with kept as its `error` (Message) and told in the
    # <Status>, so a host can say why rather than only that. One the user
    # stopped (`file cancel`: the file module's word is `cancelled`) has
    # fail_reason `cancelled`: no failure to show them. retry_upload takes
    # either.
    # $direct: what the <Status> says of a direct send (directs status).
    method fail {chatJid oid ts {text ""} {direct {}}} {
        # Told only when a row changed: one retracted or moved on meanwhile
        # is not failed now.
        set reason [expr {$text eq "cancelled" ? "cancelled" : "upload"}]
        # Its room did not say what it is (lobby wake): room_unknown, as a
        # line's row.
        if {[string match "* $::tacky_message::ROOM_UNKNOWN" $text]} {
            set reason room_unknown
            set text [string range $text 0 end-[expr {[string length $::tacky_message::ROOM_UNKNOWN] + 1}]]
        }
        if {![$store markUploadFailed $chatJid $oid $text $reason]} return
        set extra [expr {$text ne "" ? [list -error $text] : {}}]
        lappend extra {*}$direct
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status failed -fail_reason $reason {*}$extra
        # A forward's file that was holding later sends (Held) failed.
        $message Unhold $chatJid $oid
    }

    # An upload's end. One that failed, for any reason but a cancel (the
    # user's, never sent another way), goes direct where the chat allows,
    # once -- never again after a direct send that fell back to it
    # ($direct 0) -- when file_direct_fallback is on (directs fallsBack, the
    # default); else, and where no device can take it, the row fails with
    # its <Status> saying whether `send_direct` can still send it, and
    # why not (directs status).
    method done {chatJid oid ts path att encMode direct url {text ""}} {
        if {$url eq "" && $direct && $text ne "cancelled" && $path ne "" && [file isfile $path]} {
            set size [file size $path]
            set why [if {$text ne ""} {string cat $text} else {string cat "the upload failed"}]
            if {[$message directs fallsBack]} {
                set target [$message directs target $chatJid $size 1]
                if {$target ne ""} { set encMode [$message sealing raise $chatJid $oid $ts $encMode uploading] }
                if {$target ne "" && [$message directs offer $chatJid $oid $ts $target $path $att $encMode \
                        [list $message directs ended $chatJid $oid $ts $att $encMode $path $why]]} {
                    return
                }
            }
            $self fail $chatJid $oid $ts $text [$message directs status $chatJid $size]
            return
        }
        $self Arrived $chatJid $oid $ts $att $encMode $url $text
    }

    # Whether a file in the clear for row $oid goes no further in $chatJid.
    # Its room may be a private one by now and has not said: AGAIN runs once
    # it has. The chat is encrypted since: nothing more of the file is told or
    # put up in the clear, and it goes up again, encrypted, from ATT's local
    # file; the row fails where that is gone (or for a MUX channel).
    method clearStops {chatJid oid ts att again} {
        if {[$self clearWaits $chatJid $again [mymethod fail $chatJid $oid $ts] $ts]} { return 1 }
        if {[$message sealing mustEncrypt $chatJid]} {
            $self fail $chatJid $oid $ts "the room is encrypted now; send the file again"
            return 1
        }
        if {![$message sealing encryptsNow $chatJid $oid]} { return 0 }
        set path [dict getdef $att path ""]
        if {$path ne "" && [file isfile $path]} {
            $self start $chatJid $oid $ts $path [dict remove $att url] ""
        } else {
            $self fail $chatJid $oid $ts "the chat is encrypted now, and the file is not on this device: send it again"
        }
        return 1
    }

    # -- encrypted or not at all (send_file and send_album -require_encryption,
    # since 1.5-rc3) --------------------------------------------------------
    #
    # Whether what is sent to $chatJid now goes encrypted, and that is known:
    # not while a room has not said what it is.
    method SealedNow {chatJid} {
        if {[$message sealing openpgpChosen $chatJid]} { return 1 }
        if {[$message lobby pending $chatJid] || [catch {$client omemo ChatState $chatJid} st]} { return 0 }
        expr {[dict get $st enabled] && [dict get $st reason] ne "mode_pending"}
    }
    # The refusal of a call that asks for encryption where it is not known.
    method notSealed {what chatJid} {
        return -code error -errorcode {TACKY_MESSAGE SEND NOT_ENCRYPTED} \
            "$what: $chatJid is not encrypted, or has not said yet whether it is: nothing was sent"
    }
    method needSealed {what chatJid} { if {![$self SealedNow $chatJid]} { $self notSealed $what $chatJid } }
    # A row sent so, its files not up yet, is kept in the store as well: a
    # retry after a restart is held to it. What went on is encrypted by its
    # row's stamp and never sent in the clear. A row that cannot be kept so is
    # not sent: the call fails.
    method sealedMark {oid chatJid} {
        $self SealedRows
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] $SEALED_ONLY $oid $chatJid]]
        dict set SealedOnlyRows $oid $chatJid
    }
    # The last look, its files up and its message to go under $encMode: held
    # to it no more, or 1 and the row failed where that is the clear.
    method sealedFails {oid chatJid ts encMode} {
        if {![dict exists [$self SealedRows] $oid]} { return 0 }
        if {![Encrypts $encMode]} {
            $self fail $chatJid $oid $ts "the chat is not encrypted: nothing was sent"
            return 1
        }
        dict unset SealedOnlyRows $oid
        tacky::kept::drop $client $SEALED_ONLY $oid
        return 0
    }
    # 1 when $oid is one of them and its chat is not, or no more, known to be
    # encrypted: the row failed.
    method sealedStops {oid chatJid ts} {
        if {![dict exists [$self SealedRows] $oid] || [$self SealedNow $chatJid]} { return 0 }
        $self fail $chatJid $oid $ts "the chat is not encrypted: nothing was sent"
        return 1
    }
    # Read the first time it is asked. A store that cannot be read is an
    # error here, not an empty table: nothing goes up on a guess.
    method SealedRows {} {
        if {$SealedOnlyRows ne "-"} { return $SealedOnlyRows }
        set kept [[$client store] module_prefix [$client account_id] $SEALED_ONLY ""]
        # Kept only once read whole: a store that fails on a row fails the
        # next question too, and no file is taken for one free to go clear.
        set rows [dict create]
        foreach {id chat} $kept {
            set chat [encoding convertfrom utf-8 $chat]
            # One deleted, or gone on, needs it no more.
            set row [$store rowByOwnId $chat $id]
            if {$row ne "" && [dict get $row server_status] in {uploading failed}} {
                dict set rows $id $chat
            } else {
                tacky::kept::drop $client $SEALED_ONLY $id
            }
        }
        return [set SealedOnlyRows $rows]
    }

    # A row's file is up at $url, or with "" is not, for $text's reason: the
    # second look at what may be told of it, then its message.
    method Arrived {chatJid oid ts att encMode url {text ""}} {
        if {$url eq ""} {
            $self fail $chatJid $oid $ts $text
            return
        }
        set ownRow [$store rowByOwnId $chatJid $oid]
        # The row is gone (`delete`): nothing of it is sent.
        if {$ownRow eq ""} return
        # One of several files, whose message goes after another's.
        if {[$message albums turn $chatJid $oid $ts \
                [mymethod Arrived $chatJid $oid $ts $att $encMode $url $text]]} return
        if {[$self sealedStops $oid $chatJid $ts]} return
        $message writers refuse $chatJid "a file"
        # One that went up encrypted goes on so (a host's, whose row may
        # have been made in the clear).
        if {[is_media_key_url $url]} { set encMode [$message sealing raise $chatJid $oid $ts $encMode uploading] }
        if {![Encrypts $encMode] && [$self clearStops $chatJid $oid $ts $att \
                [mymethod Arrived $chatJid $oid $ts $att $encMode $url $text]]} return
        # The same for a chat set to OpenPGP meanwhile; one that went up
        # encrypted goes on under it.
        if {[$message sealing notOpenpgp $chatJid $encMode]} {
            if {![is_media_key_url $url]} {
                $self fail $chatJid $oid $ts "this chat is set to OpenPGP now; send the file again"
                return
            }
            set encMode openpgp
        }
        # Only now: what waited above comes here again and is asked again.
        if {[$self sealedFails $oid $chatJid $ts $encMode]} return
        $self SendShare $chatJid $oid $ts $ownRow $att $encMode $url
    }

    # What a file sent to $chatJid now goes under: "", omemo or openpgp.
    method modeNow {chatJid} {
        $message sealing mode $chatJid [lindex [$message DeriveAddressing $chatJid] 0]
    }

    # Whether what is sent to $chatJid goes as another network's or another
    # format's message, an album file by file.
    method elsewhere {chatJid} {
        expr {[$message writers of $chatJid] ne "" || [$message writers carried $chatJid]}
    }

    # A row's message in the clear, its files up, is with the session: marked
    # so first, or a retry would write it twice; and what follows it goes.
    method write {chatJid oid stanza} {
        $message MarkWired $oid
        $message WriteOrFail $chatJid $oid $stanza
        $message followups written $chatJid $oid
    }

    # The message of $row, whose file ATT is up at $url and may go under
    # $encMode: every question of whether it may was asked by Arrived.
    method SendShare {chatJid oid ts ownRow att encMode url} {
        lassign [$message DeriveAddressing $chatJid] msgType toJid
        lassign [RowThread $ownRow] thread threadParent
        # Kept on the row: a forward tells it once the host has let its copy
        # of the file go (shares withHash).
        set hash [$message shares hash $att]
        if {$hash ne ""} { dict set att sha256 $hash }
        # A file sent as a reply (send_file -reply_to_id with no caption).
        set replyId [dict get $ownRow reply_id]
        set replyTo [dict get $ownRow reply_to]
        set out [dict create chat $chatJid to $toJid type $msgType id $oid \
            reply_id $replyId reply_to $replyTo share [dict replace $att url $url] \
            thread $thread thread_parent $threadParent {*}[SpoilerMore $ownRow]]
        # OMEMO: the aesgcm:// fragment carries the media key, so the URL must
        # ride inside the OMEMO body, never a cleartext OOB. RetrySend encrypts
        # it and parks the row pending if the session isn't ready yet.
        if {[Encrypts $encMode]} {
            # A forward keeps its words, and its wrapper (compose row).
            set said $url
            set wireBody $url
            set extra {}
            if {[dict getdef $ownRow forward ""] ne ""} {
                if {[dict get $ownRow body] ne ""} { set said [dict get $ownRow body] }
                lassign [$message forwarding wire $chatJid [dict get $ownRow forward] $said [dict replace $att url $url] $encMode] wireBody extra
            }
            $self isUp $chatJid $oid $ts $said \
                [$message compose record [dict replace $out enc $encMode body $wireBody extra $extra]] \
                [ShareAttachments $att $url] $encMode
            $message RetrySend [dict create chat_jid $chatJid body $said \
                own_id $oid encryption $encMode reply_id $replyId reply_to $replyTo]
            return
        }
        # A forward's file (a retried one's): the message is the forward.
        if {[dict getdef $ownRow forward ""] ne ""} {
            $message forwarding fileUp $chatJid $oid $ts $att [dict get $ownRow forward] [dict get $ownRow body] $url
            return
        }
        # Plaintext share: the url is both the body and the XEP-0066 <x>.
        # The share dict is the SIMS envelope's contents, and is given only
        # here. The OMEMO branch above emits no OOB and no SIMS: both would be
        # cleartext beside an encrypted body, and a XEP-0264 thumbnail in the
        # clear is a preview of the picture the user asked us to encrypt.
        set stanza [dict get [$message compose wire [dict replace $out enc "" body $url oob $url]] stanza]
        $self isUp $chatJid $oid $ts $url $stanza [ShareAttachments $att $url] ""
        $self write $chatJid $oid $stanza
    }

    # A row of ours with files stored and told, before any of them is up:
    # its stamp.
    method newRow {msg encMode} {
        set chatJid [dict get $msg chat_jid]
        $message lobby written $chatJid [dict get $msg own_id] $encMode
        set inserted [dict get [$store store [list $msg]] inserted]
        set ts [lindex $inserted 0]
        $client emit message <New> -jid $chatJid -message [lindex [$store get ids $chatJid $inserted] 0]
        $message EmitTail $chatJid
        $message ReadBySend $chatJid $ts
        return $ts
    }

    # A row's files are up: it is a pending line from here, saying BODY, its
    # record STANZA (the readable one of a sealed message), ATTS with their
    # links. Told as the row again before its status, which carries no
    # attachment: a host that let its copy of the file go has nothing else to
    # fetch the picture by.
    method isUp {chatJid oid ts body stanza atts encMode} {
        $store markUploaded $chatJid $oid $body [::tacky::core::xml::write $stanza] $atts $encMode
        $message EmitMessagePatch $chatJid $ts
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status pending
    }

    # A failed row's file goes again.
    method isUploading {chatJid oid ts} {
        $store markUploading $chatJid $oid
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status uploading -fail_reason ""
    }

    # pending_uploads: every row of ours whose file is still only on this
    # device -- `uploading`, or `failed` with retry_upload still to come --
    # with the path it would be sent from, oldest first. A host that keeps
    # a copy of each file it sends, so a failed upload can be retried after
    # a restart, bounds those copies by a size and removes the oldest; this
    # names the ones it must keep, since without the file there is nothing
    # to retry from. A row whose attachment names no path (a url the host
    # uploaded itself, a direct transfer's) is left out: nothing of it is
    # on disk to keep.
    method pending_uploads {args} {
        set out {}
        foreach row [$store pendingUploads] {
            # One entry per file kept: an album names several.
            foreach att [dict getdef $row attachments {}] {
                set path [dict getdef $att path ""]
                if {$path eq ""} continue
                lappend out [dict create chat [dict get $row chat_jid] \
                    timestamp [dict get $row timestamp] path $path \
                    server_status [dict get $row server_status]]
            }
        }
        return $out
    }

    # Re-attempt a failed upload using the local file recorded on the row. A
    # missing source surfaces as a `file <Update>` failed (file upload checks
    # readability), so no separate guard is needed here.
    method retry_upload {args} {
        set args [$message RowArgs $args]
        array set opts $args
        set chatJid $opts(-chat)
        set carrier [$message writers by $chatJid RetryUpload]
        if {$carrier ne ""} { return [$client $carrier RetryUpload $chatJid $opts(-timestamp)] }
        $message writers refuse $chatJid "a file"
        set ts $opts(-timestamp)
        $message lobby retried $chatJid $ts
        set row [lindex [$store get ids $chatJid [list $ts]] 0]
        if {$row eq "" || ![dict exists $row content] \
            || [dict get $row content type] ne "media"} return
        set atts [dict get $row content attachments]
        # An album goes on from its first file still without a url.
        if {[llength $atts] > 1} {
            set oid [dict get $row own_id]
            $self isUploading $chatJid $oid $ts
            $message albums next $chatJid $oid [dict get $row timestamp]
            return
        }
        set att [lindex $atts 0]
        # The host's small PNG (thumb_png) is no field of the host's view
        # above; the stored row keeps it for this retry (shares sfs, and the
        # tiny thumbnail of a share in the clear, shares simsBare).
        set rawAtt [lindex [dict getdef [$store rowAt $chatJid $ts] attachments {}] 0]
        if {[catch {dict get $rawAtt thumb_png} png] == 0 && $png ne ""} {
            dict set att thumb_png $png
        }
        set path [dict get $att path]
        # Nothing to retry from: the bytes were uploaded by whoever sent this
        # and we never had a copy. Retrying would mark the row failed for a
        # reason that says "file not readable", which is true and useless.
        # A forward has its original here to take them from.
        if {$path eq "" && [dict get $row server_status] eq "failed"
                && [dict getdef $row encryption ""] eq ""} {
            $message forwarding retry $chatJid [dict get $row own_id] [dict get $row timestamp] $rawAtt \
                [$store rowAt $chatJid $ts]
        }
        if {$path eq ""} return
        # A file the contact declined is theirs to take or not: a retry offers
        # it to their device again and waits
        # for their Accept, as the first offer did, and never puts it on a
        # server for them to get without one. No device of theirs can be
        # offered it now: refused, the row left declined.
        if {[dict get $row server_status] eq "failed"
                && [dict getdef $row fail_reason ""] eq "declined"} {
            return [$message directs reoffer $chatJid $row $att $path]
        }
        set oid [dict get $row own_id]
        set encMode [dict getdef $row encryption ""]
        $self isUploading $chatJid $oid $ts
        $self start $chatJid $oid $ts $path [dict remove $att url] $encMode
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_httpupload { namespace path [list ::tacky_message {*}[namespace path]] }
