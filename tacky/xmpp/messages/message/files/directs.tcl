if 0 {
    XEP-0234 Jingle File Transfer, as a chat sees it: the rows of files that
    go straight from device to device. tacky_message_directs, the message
    module's part `directs`; the transfer itself is jinglefile's.

    A file goes direct only to a contact's device in a one-to-one chat, and
    only where the user chose it (`file_transfer_p2p`) or an upload cannot
    go. An OMEMO chat's needs a device that takes it encrypted (JET,
    XEP-0391), an OpenPGP chat's never goes so (target). Whether it is
    encrypted is told to jinglefile in one place (offer), by the row; a row
    in the clear is sealed first when its chat is encrypted by now: nothing
    goes direct in the clear in an encrypted chat.

    Sent: once the contact's device has the file, the row's own message
    says so (Announce), sealed as the row is. A transfer that failed goes on
    as an upload, one the contact declined never does.
    Received: the offer makes the row, and the sender's message is merged
    into it when it comes from the device the transfer was with, and is
    encrypted where the transfer was.

    The face:
      p2p_target, send_direct     wire methods
      targetFor CHAT PATH, target CHAT SIZE ?FALLBACK?
                                  the device's full JID, "" for an upload
      fallsBack                   whether a failed upload may go direct
      canOffer, refusal, status   what a failed upload's row says of that
      noUpload, noUploadWords SIZE   the server is known to take no such file
      hostUploads                 this build puts files up by itself
      offer ...                   the one place a direct transfer starts
      ended ...                   the end of a transfer we offered
      reoffer ...                 the user's retry of a declined one
      insert_p2p_offer, mark_p2p_received, mark_p2p_state, retried, thumb
                                  jinglefile: the row of one offered to us
      merge CHAT MSGVAR           1 when the message was the row's

    Asked of the module, what decides: sealing openpgpChosen, sealing notOpenpgp, sealing raise
    (what the chat is), RefuseSecret. The rest: the stanza
    (compose wire, RetrySend, DeriveAddressing), the row (RowArgs,
    EmitMessagePatch, EmitTail), IsSelfChat.
}

tacky::type tacky_message_directs {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # The full JID a direct transfer of the file at $path to $chatJid goes
    # to, or "" for an upload (target).
    method targetFor {chatJid path} {
        if {$path eq "" || ![file isfile $path]} { return "" }
        return [$self target $chatJid [file size $path]]
    }

    # p2p_target -chat CHAT ?-size N?: the same answer for a host that
    # uploads its own bytes (the browser), so it knows whether to hand the
    # file to send_file -path or upload as it always did. -size stands in
    # for the file's size when there is no path yet.
    method p2p_target {args} {
        array set opts {-chat "" -size 0}
        array set opts $args
        set size $opts(-size)
        if {![string is entier -strict $size]} { set size 0 }
        return [$self target $opts(-chat) $size]
    }

    # The policy. A file goes direct only in a one-to-one chat with a
    # contact (a roster subscription either way: never a room, a room's
    # occupant, oneself or a stranger), to the contact's device that
    # advertises XEP-0234 and a transport we share (jinglefile `target`).
    # An OMEMO chat goes direct only over an encrypting transport, JET
    # (XEP-0391), with a profile both ends speak: never plaintext p2p in an
    # encrypted chat; without one it uploads, under its own aesgcm. Any
    # failure on the way falls back to the upload (ended).
    #
    # And only when chosen: the setting `file_transfer_p2p` "1" sends
    # direct where the rest allows; unset or anything else only where an
    # upload cannot go (noUpload): a server with no upload service,
    # or a file over its limit.
    method target {chatJid size {fallback 0}} {
        if {!$fallback && [tacky_setting_get $client file_transfer_p2p 0] ne "1"
                && !([$self fallsBack] && [$self noUpload $size])} {
            return ""
        }
        set bare [$self Contact $chatJid]
        if {$bare eq ""} { return "" }
        # Under OpenPGP none goes direct: the transport's encryption is
        # OMEMO's (JET), and in the clear it never goes.
        if {[$message sealing openpgpChosen $chatJid]} { return "" }
        set encrypt [expr {[$message httpupload modeNow $chatJid] eq "omemo"}]
        return [$client jinglefile target $bare $size $encrypt]
    }

    # The contact whose one-to-one chat $chatJid is, bare; "" for a room or
    # its occupant, oneself, and a stranger.
    method Contact {chatJid} {
        if {[IsMucChatJid $chatJid] || [$message IsSelfChat $chatJid]} { return "" }
        if {[string first @ $chatJid] < 0 || [string first / $chatJid] >= 0} { return "" }
        set bare [jid bare $chatJid]
        if {[catch {$client roster subscription -jid $bare} sub] || $sub ni {to from both}} { return "" }
        return $bare
    }

    # A row's file offered to the device $target, encrypted exactly when its
    # message is ($encMode): the one place a direct transfer starts. 0 when it
    # could not; its end goes to $cmd. One that would go in the clear against
    # require_encryption is over: 1, its row failed.
    method offer {chatJid oid ts target path att encMode cmd} {
        if {[$message sealedonly fails $oid $chatJid $ts $encMode]} { return 1 }
        $client jinglefile send -id $ts -chat $chatJid -oid $oid -to $target -path $path -att $att \
            -encrypt [Encrypts $encMode] -command $cmd
    }

    # Whether the file module knows an upload of $size cannot go: the
    # server, probed this session, has no XEP-0363 service, or one whose
    # limit $size is over. Not probed yet is not known: an upload is tried,
    # and its failure comes back to httpupload done.
    method noUpload {size} {
        set s [$self Services]
        if {![dict getdef $s discovered 0]} { return 0 }
        if {[dict getdef $s upload ""] eq ""} { return 1 }
        set max [dict getdef $s upload_max 0]
        expr {$max > 0 && $size > $max}
    }

    # The words of an upload noUpload said cannot go, as the row's
    # error: the file module's own for a file over the limit it knows.
    method noUploadWords {size} {
        set s [$self Services]
        if {[dict getdef $s upload ""] eq ""} { return "no upload service advertised by server" }
        return "file exceeds server limit ($size > [dict getdef $s upload_max 0])"
    }

    # What the file module knows of the upload service, {} when it cannot
    # say. The suites give the answer in UploadServicesForTest.
    method Services {} {
        if {$::tacky_message::UploadServicesForTest ne ""} { return $::tacky_message::UploadServicesForTest }
        if {[catch {$client file services} s]} { return {} }
        return $s
    }

    # The installation setting file_direct_fallback (since 1.2.9; "0" off,
    # unset or anything else on): a file whose upload failed, for any
    # reason but the user's cancel, goes direct at once where the chat
    # allows (httpupload done). Off, the row fails and its <Status> says
    # whether `send_direct` can send it (-direct), for the host to ask.
    method fallsBack {} {
        set v ""
        catch {set v [tacky_setting_get $client file_direct_fallback 1]}
        expr {$v ne "0"}
    }

    # Whether a failed upload's row may be offered to go direct, for its
    # <Status> -direct: "" where it never is -- a room or its occupant,
    # oneself, a stranger, a user of a gateway (XEP-0100), whose files a device of theirs never takes --, "1" when
    # a device of the contact can take a file of $size now
    # (target), "0" when none can (refusal says why). Nothing
    # waits for a device to come online: a direct send needs one there.
    method canOffer {chatJid size} {
        set bare [$self Contact $chatJid]
        if {$bare eq "" || ![catch {$client roster transportUser $bare} gw] && $gw} { return "" }
        expr {[$self target $chatJid $size 1] ne "" ? 1 : 0}
    }

    # Why canOffer answers 0, as jinglefile `refusal` has it: offline,
    # unknown, unsupported or {too-large LIMIT}.
    method refusal {chatJid size} {
        if {[$message sealing openpgpChosen $chatJid]} { return unsupported }
        set encrypt [expr {[$message httpupload modeNow $chatJid] eq "omemo"}]
        return [$client jinglefile refusal [jid bare $chatJid] $size $encrypt]
    }

    # canOffer as a failed upload's <Status> says it: {} or -direct,
    # with 0 the reason and, when the size is it, the limit in bytes.
    method status {chatJid size} {
        set offer [$self canOffer $chatJid $size]
        if {$offer eq ""} { return {} }
        if {$offer} { return {-direct 1} }
        lassign [$self refusal $chatJid $size] word limit
        set out [list -direct 0 -direct_reason $word]
        if {$limit ne ""} { lappend out -direct_limit $limit }
        return $out
    }

    # Whether this build can PUT a file itself: the backend's transfer backend
    # moves files (`builtin` or `host`), not `none` or
    # `memory` -- the browser worker, whose page keeps its own upload seam. A backend that has
    # no transfer object (a bare front end in a suite) is taken to upload.
    # HostUploadsForTest, when set, is the answer: the suites use it to play
    # the browser without a second backend.
    method hostUploads {} {
        if {$::tacky_message::HostUploadsForTest ne ""} { return $::tacky_message::HostUploadsForTest }
        set backend [$client cget -owner]
        if {[catch {$backend transfer cget -backend} mode]} { return 1 }
        return [expr {$mode ni {none memory}}]
    }

    # The end of a direct send (jinglefile.tcl): `ok URL SID PEER` and the
    # file is announced (§3.7); `failed REASON FALLBACK` and the same row
    # goes on as an upload when the transport was the fault -- here when
    # this build uploads, else the host is asked (<UploadNeeded>, and
    # `uploaded` finishes the row); `cancelled` or a refusal marks the row
    # failed, with `declined` as its reason when the peer said no.
    # $why: the words of the upload this direct send stands in for (an
    # upload the server took no part of, httpupload done), "" for a send that
    # went direct first. That upload is not tried again, and its words stay
    # on the row should the direct send fail too.
    method ended {chatJid oid ts att encMode path why outcome args} {
        switch -- $outcome {
            ok {
                lassign $args url sid peer
                $self Announce $chatJid $oid $ts $att $encMode $url $sid $peer
            }
            failed {
                lassign $args reason fallback
                if {$fallback && $why eq ""} {
                    if {[$self hostUploads]} {
                        $message httpupload start $chatJid $oid $ts $path $att $encMode 0
                    } else {
                        # -jid as every message event names the chat, and
                        # -chat as the page reads it.
                        $client emit message <UploadNeeded> -jid $chatJid -chat $chatJid \
                            -timestamp $ts -path $path
                    }
                    return
                }
                if {$fallback} {
                    # The upload it stood in for could not go: that is why.
                    $message httpupload fail $chatJid $oid $ts $why
                    return
                }
                $self SendFailed $chatJid $oid $ts $reason $why
            }
            cancelled { $self SendFailed $chatJid $oid $ts cancelled $why }
        }
    }

    method SendFailed {chatJid oid ts reason {text ""}} {
        if {[$store rowByOwnId $chatJid $oid] eq ""} return
        $store markUploadFailed $chatJid $oid $text
        $store setP2pRow $chatJid $ts -fail_reason $reason
        set extra [expr {$text ne "" ? [list -error $text] : {}}]
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status failed -fail_reason $reason {*}$extra
    }

    # send_direct -chat CHAT -id ID (since 1.2.9): a file of ours whose
    # upload failed goes straight to the contact's device instead,
    # the host's answer to a failed <Status> that said
    # -direct 1. The same row goes on: `uploading`, then the transfer's
    # `file <Update>`s, and the announcement once it is done; a direct
    # send that fails too leaves the row failed with the upload's words.
    # Refused (an error) for a row that is no failed file of ours with
    # its file on this device, an album, and a chat no device of which
    # can take it now: errorcode {TACKY MESSAGE SEND_DIRECT WORD ?LIMIT?}
    # with refusal's word (unsupported where canOffer is "": a
    # room, a gateway's user, a stranger), which the error's own words
    # begin with after `send_direct: `, as a host gets those alone.
    method send_direct {args} {
        set args [$message RowArgs $args]
        array set opts {-chat "" -timestamp ""}
        array set opts $args
        set chatJid $opts(-chat)
        $message writers refuse $chatJid "a file"
        set row [lindex [$store get ids $chatJid [list $opts(-timestamp)]] 0]
        if {$row eq "" || [dict get $row server_status] ne "failed"
                || [dict get $row own_id] eq ""
                || ![dict exists $row content] || [dict get $row content type] ne "media"} {
            error "send_direct: no failed file at $opts(-timestamp)"
        }
        if {[$message sealedonly held [dict get $row own_id]]} { $message sealedonly need send_direct $chatJid }
        set atts [dict get $row content attachments]
        if {[llength $atts] != 1} { error "send_direct: an album goes by upload only" }
        set att [dict remove [lindex $atts 0] url]
        set path [dict getdef $att path ""]
        if {$path eq "" || ![file isfile $path]} {
            error "send_direct: the file is not on this device"
        }
        set size [file size $path]
        set offer [$self canOffer $chatJid $size]
        if {$offer ne "1"} {
            set why unsupported
            if {$offer ne ""} { set why [$self refusal $chatJid $size] }
            lassign $why word limit
            set bare [jid bare $chatJid]
            return -code error -errorcode [list TACKY MESSAGE SEND_DIRECT {*}$why] \
                "send_direct: $word, [switch -- $word {
                    offline { string cat "no device of $bare is online" }
                    unknown { string cat "what the devices of $bare can take is not known yet" }
                    too-large { string cat "$bare can take at most $limit bytes directly" }
                    default { string cat "no device of $bare can take a file directly" }
                }]"
        }
        set target [$self target $chatJid $size 1]
        set oid [dict get $row own_id]
        set ts [dict get $row timestamp]
        set encMode [$message sealing raise $chatJid $oid $ts [dict getdef $row encryption ""] uploading]
        set why [dict getdef $row error ""]
        # A stopped upload sent direct now: should that fail, it is no
        # cancel of the user's any more (httpupload fail).
        if {$why in {"" cancelled}} { set why "the upload failed" }
        $message httpupload isUploading $chatJid $oid $ts
        if {![$self offer $chatJid $oid $ts $target $path $att $encMode \
                [mymethod ended $chatJid $oid $ts $att $encMode $path $why]]} {
            $message httpupload fail $chatJid $oid $ts $why
            error "send_direct: the direct transfer could not start"
        }
        return $ts
    }

    # The announcement of a file sent directly: the row's own stanza, so
    # history, carbons, the archive and the peer's other devices know a
    # file was sent. XEP-0447 with XEP-0446 metadata and the session as
    # its source (<jinglepub from=our full JID id=SID/>, XEP-0358), the
    # thumbnail's bytes, and a fallback body saying a file was offered
    # directly; inside the OMEMO 2 envelope in an OMEMO chat. A legacy
    # OMEMO peer's element carries the body alone (compose wire):
    # the row on the device that took the file is its session-initiate's.
    method Announce {chatJid oid ts att encMode url sid peer} {
        set ownRow [$store rowByOwnId $chatJid $oid]
        # The row is gone (`delete`): nothing of it is announced.
        if {$ownRow eq ""} return
        $message writers refuse $chatJid "a file"
        lassign [$message DeriveAddressing $chatJid] msgType toJid
        lassign [RowThread $ownRow] thread threadParent
        # A file sent as a reply (send_file -reply_to_id with no caption).
        set replyId [dict get $ownRow reply_id]
        set replyTo [dict get $ownRow reply_to]
        set share [dict replace $att url $url p2p 1 p2p_sid $sid p2p_to $peer \
            p2p_from [$client cget -jid]]
        set body [p2p_fallback_body [dict get $share name]]
        set encMode [$message sealing raise $chatJid $oid $ts $encMode pending]
        if {[$message sealing notOpenpgp $chatJid $encMode]} { set encMode openpgp }
        if {[$message sealedonly fails $oid $chatJid $ts $encMode]} return
        set out [dict create chat $chatJid to $toJid type $msgType id $oid enc $encMode body $body \
            reply_id $replyId reply_to $replyTo share $share thread $thread thread_parent $threadParent \
            {*}[SpoilerMore $ownRow]]
        if {[Encrypts $encMode]} {
            $message httpupload isUp $chatJid $oid $ts $url \
                [$message compose record $out] \
                [list $share] $encMode
            $message RetrySend [dict create chat_jid $chatJid body $body \
                own_id $oid encryption $encMode reply_id $replyId reply_to $replyTo]
            return
        }
        set stanza [dict get [$message compose wire $out] stanza]
        $message httpupload isUp $chatJid $oid $ts $url $stanza [list $share] ""
        $message httpupload write $chatJid $oid $stanza
    }

    # insert_p2p_offer -chat CHAT -from FULL -att DICT -encryption omemo|""
    # ?-sender_fp FP?: the row an incoming offer makes (jinglefile.tcl),
    # answered with its timestamp. An incoming row: no own id, so
    # is_outgoing is 0. CHAT is the sender's bare JID. FP is the key of the
    # device that opened a JET offer's secret: the row is flagged
    # untrusted_sender while the user does not trust it, as a message from
    # it is. The key is the device row's bytes, kept as the text a message
    # row's is (a pure byte array would bind as a BLOB).
    method insert_p2p_offer {args} {
        array set opts {-chat "" -from "" -att {} -encryption "" -sender_fp ""}
        array set opts $args
        set chatJid $opts(-chat)
        set msg [dict create \
            timestamp [tacky::clock microseconds] chat_jid $chatJid \
            from_jid [jid bare $opts(-from)] from_resource [jid resource $opts(-from)] \
            body "" server_id "" own_id "" origin_id "" raw_xml "" \
            encryption $opts(-encryption) sender_fp [encoding convertfrom iso8859-1 $opts(-sender_fp)] \
            attachments [list $opts(-att)] \
            server_status ""]
        set inserted [dict get [$store store [list $msg]] inserted]
        if {![llength $inserted]} { error "the offer's row was not stored" }
        set ts [lindex $inserted 0]
        set dbMsg [lindex [$store get ids $chatJid $inserted] 0]
        $client emit message <New> -jid $chatJid -message $dbMsg
        $message EmitTail $chatJid
        return $ts
    }

    # mark_p2p_received -chat -id -url ?-verified 0|1?: the offer's row
    # has its file, its bytes checked against a hash the sender gave (or a
    # JET tag) or, -verified 0, kept with none to check them by.
    method mark_p2p_received {args} {
        set args [$message RowArgs $args]
        array set opts {-chat "" -timestamp "" -url "" -verified 1}
        array set opts $args
        set row [$store rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq ""} return
        $self Mark $row [dict create url $opts(-url) p2p_state received \
            verified [expr {$opts(-verified) ? 1 : 0}]] -body $opts(-url)
    }

    # The row of a file offered to us: CHANGES of its attachment, and of the
    # row (messagestore setP2pRow), kept and told.
    method Mark {row changes args} {
        set atts [dict get $row attachments]
        set att [dict merge [lindex $atts 0] $changes]
        $store setP2pRow [dict get $row chat_jid] [dict get $row timestamp] \
            -attachments [lreplace $atts 0 0 $att] {*}$args
        $message EmitMessagePatch [dict get $row chat_jid] [dict get $row timestamp]
    }

    # retried -chat -timestamp -sid SID: an offer's row whose file is
    # asked for again (files/direct/resume.tcl, Request): in flight once more under
    # the new session, its old ending cleared.
    method retried {args} {
        array set opts {-chat "" -timestamp "" -sid ""}
        array set opts $args
        set row [$store rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq "" || [lindex [dict get $row attachments] 0] eq ""} return
        $store clearFailReason $opts(-chat) $opts(-timestamp)
        $self Mark $row [dict create p2p_state "" p2p_sid $opts(-sid)]
    }

    # thumb -chat -timestamp -thumb DATAURI: the offer's XEP-0264
    # thumbnail, fetched after its row was made (jinglefile.tcl), unless the
    # row has one.
    method thumb {args} {
        array set opts {-chat "" -timestamp "" -thumb ""}
        array set opts $args
        set row [$store rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq "" || $opts(-thumb) eq ""} return
        set att [lindex [dict get $row attachments] 0]
        if {$att eq "" || [dict getdef $att thumb ""] ne ""} return
        $self Mark $row [dict create thumb $opts(-thumb)]
    }

    # mark_p2p_state -chat -id -state declined|cancelled|failed|expired:
    # the offer's row will never get its file; the state is its fail_reason
    # and the attachment's p2p_state.
    method mark_p2p_state {args} {
        set args [$message RowArgs $args]
        array set opts {-chat "" -timestamp "" -state failed}
        array set opts $args
        set row [$store rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq ""} return
        $self Mark $row [dict create p2p_state $opts(-state)] -fail_reason $opts(-state)
    }

    # The message of $msgVar, a dict, may be the word of the sender's device
    # that a file which came straight from it was sent: then the row the offer
    # made takes it, and no second row is stored. 1 when it did.
    method merge {chatJid msgVar} {
        upvar 1 $msgVar msg
        lassign [$self Announced $chatJid $msg] ts share
        if {$ts eq ""} { return 0 }
        set row [$store rowAt $chatJid $ts]
        if {![$self MayAnnounce $row msg]} { return 0 }
        $self TakeAnnouncement $chatJid $ts $row $msg $share
        return 1
    }

    # Whose word it is: {ts share} of the row, the share {} when the message
    # names none, or "". The session is the share's <jinglepub/>, or, from a
    # device on OMEMO 0.3, whose element carries the body alone, the bare one
    # beside it. Only from the device the session was with: anyone else
    # naming its sid merges nothing.
    method Announced {chatJid msg} {
        set sid ""
        set pubFrom ""
        set share {}
        foreach att [dict getdef $msg attachments {}] {
            if {[catch {dict size $att}]} continue
            if {[dict getdef $att p2p 0] && [dict getdef $att url ""] eq ""} {
                set sid [dict getdef $att p2p_sid ""]
                set pubFrom [dict getdef $att p2p_from ""]
                set share $att
                break
            }
        }
        if {$sid eq "" && [llength [dict getdef $msg attachments {}]] == 0} {
            lassign [dict getdef $msg jinglepub {}] sid pubFrom
        }
        if {$sid eq ""} { return "" }
        set where [$client jinglefile RowForSid $sid]
        if {$where eq ""} { return "" }
        lassign $where rowChat ts peer
        if {$rowChat ne $chatJid} { return "" }
        set author [dict getdef $msg from_jid ""]
        if {[dict getdef $msg from_resource ""] ne ""} {
            append author /[dict get $msg from_resource]
        }
        if {$peer ne "" && [jid norm $author] ne [jid norm $peer]} { return "" }
        if {$pubFrom ne "" && $peer ne "" && [jid norm $pubFrom] ne [jid norm $peer]} { return "" }
        list $ts $share
    }

    # Whether it may be: a file that came encrypted takes no word in the
    # clear, and on 0.3 the marker stands outside the ciphertext, where a
    # server could put it beside any later message of the sender's. There the
    # words must be the fallback this file's row gives; any other message is
    # what it says, its marker taken off.
    method MayAnnounce {row msgVar} {
        upvar 1 $msgVar msg
        # A JET file's row takes only an encrypted announcement: one in the
        # clear (which anyone the peer's server lets speak as the peer could
        # write) would put its ids and its picture on an encrypted file.
        if {$row ne "" && [dict getdef $row encryption ""] eq "omemo"
                && [dict getdef $msg encryption ""] ne "omemo"} {
            return 0
        }
        if {[dict getdef $msg omemo_profiles ""] eq "legacy"} {
            set rowAtt [if {$row ne ""} {lindex [dict get $row attachments] 0}]
            set text [RawBody [dict getdef $msg raw_xml ""]]
            if {$rowAtt eq "" || [catch {dict size $rowAtt}]
                    || $text ne [p2p_fallback_body [dict getdef $rowAtt name ""]]} {
                set msg [WithoutP2pMarker $msg $text]
                return 0
            }
        }
        return 1
    }

    # What the row takes of it: the message's ids and its stanza; the picture
    # where the offer had none (a JET offer names none); a name said under the
    # encryption for one said beside it; the thread, for a row in none.
    method TakeAnnouncement {chatJid ts row msg share} {
        set attOpts {}
        set atts [if {$row ne ""} {dict get $row attachments}]
        set att [lindex $atts 0]
        set changed 0
        if {$att ne "" && [dict getdef $share thumb ""] ne "" && [dict getdef $att thumb ""] eq ""} {
            foreach k {thumb thumb_width thumb_height} {
                if {[dict exists $share $k]} { dict set att $k [dict get $share $k] }
            }
            set changed 1
        }
        # A JET file's name and type came in the session-initiate, in clear
        # (name_unauthenticated, jinglefile.tcl); the announcement sealed in
        # the envelope (OMEMO 2: the share is inside it) is the sender's own
        # word and replaces them.
        if {$att ne "" && [dict getdef $att name_unauthenticated 0]
                && [dict getdef $msg encryption ""] eq "omemo"
                && [dict getdef $msg omemo_profiles ""] ne "legacy"
                && [dict getdef $share name ""] ne ""} {
            dict set att name [dict get $share name]
            if {[dict getdef $share mime ""] ne ""} { dict set att mime [dict get $share mime] }
            dict set att name_unauthenticated 0
            set changed 1
        }
        if {$changed} { set attOpts [list -attachments [lreplace $atts 0 0 $att]] }
        # The file's XEP-0201 thread: a session-initiate carries none
        # (XEP-0234's <file/> has no place for it), the announcement does,
        # as the sender's row has it (Announce) -- a WebXDC app's
        # instance id among them. A row already in a thread keeps it.
        set threadOpts {}
        if {[dict getdef $msg thread ""] ne ""} {
            set threadOpts [list -thread [dict get $msg thread] \
                -thread_parent [dict getdef $msg thread_parent ""]]
        }
        $store setP2pRow $chatJid $ts \
            -server_id [dict getdef $msg server_id ""] \
            -origin_id [dict getdef $msg origin_id ""] \
            -raw_xml [dict getdef $msg raw_xml ""] {*}$attOpts {*}$threadOpts
        $message EmitMessagePatch $chatJid $ts
    }

    # retry_upload's declined file offered directly again: a new session
    # (jinglefile send), the row `uploading` until the contact accepts or
    # says no again (ReofferEnded).
    method reoffer {chatJid row att path} {
        if {![file isfile $path]} {
            error "retry_upload: the declined file is not on this device"
        }
        set target [$self target $chatJid [file size $path] 1]
        if {$target eq ""} {
            error "retry_upload: the contact declined the file, and no device of [jid bare $chatJid] can be offered it now"
        }
        set att [dict remove $att url]
        set oid [dict get $row own_id]
        set ts [dict get $row timestamp]
        set encMode [$message sealing raise $chatJid $oid $ts [dict getdef $row encryption ""] uploading]
        $store markUploading $chatJid $oid
        # Kept on the stored row while the offer runs: a restart that cuts
        # it off leaves the file declined (failStaleUploads), not an upload.
        $store setP2pRow $chatJid $ts -fail_reason declined
        $client emit message <Status> -jid $chatJid \
            -timestamp $ts -server_status uploading -fail_reason ""
        if {![$self offer $chatJid $oid $ts $target $path $att $encMode \
                [mymethod ReofferEnded $chatJid $oid $ts $att $encMode]]} {
            $self SendFailed $chatJid $oid $ts declined
            error "retry_upload: the direct transfer could not start"
        }
        return $ts
    }

    # The end of a declined file's new offer: announced once the contact
    # took it, as any direct send is; else the row is declined again,
    # whatever ended it -- a transport that failed, a cancel, a device gone
    # -- with those words beside it. Never an upload: the file would
    # reach the contact without their Accept.
    method ReofferEnded {chatJid oid ts att encMode outcome args} {
        if {$outcome eq "ok"} {
            lassign $args url sid peer
            $store clearFailReason $chatJid $ts
            $self Announce $chatJid $oid $ts $att $encMode $url $sid $peer
            return
        }
        set reason [lindex $args 0]
        if {$outcome eq "cancelled"} { set reason cancelled }
        $self SendFailed $chatJid $oid $ts declined \
            [if {$reason ni {declined decline ""}} {string cat $reason}]
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_directs { namespace path [list ::tacky_message {*}[namespace path]] }
