if 0 {
    XEP-0447 Stateless File Sharing, what happens to a row: several files as
    one album. tacky_message_albums, the message module's part `albums`.
    What a share says is content/sfs.tcl's.

    An album is one row here and, where the chat allows it, one
    announcement that names every file with no link, followed by a source
    message a file and the caption (followups.tcl). send_album chooses the
    form:
      album   in the clear, or where every device reads OMEMO 2 or OpenPGP:
              the announcement and the sources, sealed as the chat is
      files   a one-to-one chat with a device on OMEMO 0.3, which has no
              envelope for an announcement: one row, a message a file
      rows of their own (FileByFile), a message a file, the caption on the last:
              a room with such a device or one that cannot reference its
              messages, a file with no hash, a link that carries a key into
              a chat in the clear, a chat of another network's. In a room the
              files keep their order: one that is up first waits for the
              ones before it (turn)
      ask     a room that has not said whether it is encrypted, new here or
              its settings just changed (since 1.5-rc7): one row, nothing up;
              which of `album` and rows of their own it is, is chosen when
              the room has said (Choose). One that does not say fails the row
              after omemo's bound (lobby defer)

    The files go up one after another under the row's id, encrypted as the
    row is. Before each, and before the announcement, the chat is asked
    again (next): a room that has not said what it is, one that takes
    nothing in the clear, a chat encrypted since, require_encryption,
    OpenPGP chosen since. A row in the clear is not turned into a sealed
    one, for a file of it may be up already: it fails with a word. Only
    OpenPGP takes it over, while no file is up in the clear.

    The face:
      send_album ...             the wire method: the row's stamp
      next CHAT OID TS           the next file goes up, or the album goes out
                                 (a retry, a wait that ended)
      announcement ATTS ?ENC?    {body nodes more} of the announcement
      wire ATTS CAPTION          {body nodes} of a row of the older form, one
                                 message for all of it
      after OID PREV             OID's message goes after PREV's (send_file)
      turn CHAT OID TS CMD       1 while PREV's file is on its way: CMD then
      cancelTurn TS              a file that waits so is stopped

    Asked of the module, what decides: sealing mode, sealing mustEncrypt,
    sealing encryptsNow, sealing notOpenpgp, sealing stamp (what the chat is), writers refuse,
    RefuseRoomAddress. The rest: the stanza (compose wire, RetrySend,
    DeriveAddressing, shares sfs, shares thumb, replies target), the row
    (RowArgs, EmitMessagePatch), send_file.
}

tacky::type tacky_message_albums {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    # The stand-in body of an album's announcement in the clear
    # (announcement), %d its files.
    typevariable FallbackAlbumPlain "An album of %d files"

    # Of files that go one by one: own id -> the own id of the one before.
    variable Before {}
    # chat -> {own id {stamp command}}: those that are up and wait for it.
    variable Turns {}
    variable TurnLook ""

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
        foreach ev {<Status> <Deleted>} { $client bus subscribe $self message:$ev [mymethod OnRow] }
    }

    destructor {
        catch {$client bus unsubscribe $self}
        if {$TurnLook ne ""} { tacky::clock after cancel $TurnLook }
    }

    # send_album -chat CHAT -files LIST ?-caption TEXT? ?-reply_to_id ID?
    #            ?-thread T? ?-thread_parent P? ?-silent 0|1?
    # Several files as one album. Each element of LIST is what send_file
    # takes, as a dict without the dashes: path or url, name, size, mime,
    # thumb, thumb-width, thumb-height, kind, duration, width, height, and
    # (for a url) hash, the file's SHA-256 in base64.
    #
    # The form with an announcement (`album`) is N+2 messages:
    #   1. the announcement, the row's own: a <file-sharing id/> a file with
    #      its metadata, its SHA-256 and its thumbnail, and no link;
    #   2. once it is out, a source message a file (followups send): the link,
    #      attached to the announcement and naming the file's id. Its own id
    #      is an alias of the row, so a reaction to it lands there, and
    #      retracting the album retracts it;
    #   3. the caption, attached to the announcement.
    # Sealed, each is an OMEMO 2 or OpenPGP message; what a server can count
    # is N. Should a device on 0.3 turn up before the last file is up, it
    # gets the links and the caption, and an empty announcement.
    #
    # In a room the sources and the caption name the announcement's
    # stanza-id, so a room has to give those and keep an archive.
    #
    # Answers the album row's stamp (the last file's when they went one by
    # one as rows of their own).
    method send_album {args} {
        set args [$message RowArgs $args 0 -reply_to_id -reply_ts]
        array set opts {-chat "" -files {} -caption "" -thread "" -thread_parent "" \
            -silent 0 -reply_ts "" -mentions {} -require_encryption 0}
        array set opts $args
        CheckThreadParent opts
        set chatJid $opts(-chat)
        set silent [expr {[string is true -strict $opts(-silent)] && $opts(-silent)}]
        $message writers refuse $chatJid "an album"
        $message RefuseRoomAddress send_album $chatJid
        set sealedOnly [string is true -strict $opts(-require_encryption)]
        if {$sealedOnly && ![$message httpupload elsewhere $chatJid]} {
            $message sealedonly need send_album $chatJid
        }
        set files $opts(-files)
        if {[llength $files] < 2} {
            error "send_album: an album is two files or more"
        }
        foreach f $files {
            if {[dict getdef $f url ""] eq "" && [dict getdef $f path ""] eq ""} {
                error "send_album: a file names neither a path nor a url"
            }
            set path [dict getdef $f path ""]
            if {[dict getdef $f url ""] eq "" && [file isfile $path] && [file size $path] == 0} {
                error "send_album: the file is empty: [file tail $path]"
            }
            # A file's `animation` 1, as send_file's -animation.
            if {[AlbumAnimation $f] && [catch {AnimationMime $path [dict getdef $f url ""] \
                    [dict getdef $f name ""] [dict getdef $f mime ""] [dict getdef $f kind ""]} why]} {
                error "send_album: $why"
            }
        }
        lassign [$message DeriveAddressing $chatJid] msgType toJid fromJid fromRes
        set encMode [$message sealing uploadMode $chatJid $msgType]
        # Back in an open room that is only asked whether it still is one
        # (muc RejoinAsks): the album takes an open room's form, and waits;
        # it fails with a word should the room be private now (next).
        if {$encMode eq "omemo" && [IsRoomChatJid $chatJid]
                && ![catch {$client muc RejoinAsks [RoomOfChat $chatJid]} once] && $once
                && ![catch {$client omemo RoomRule [RoomOfChat $chatJid]} rule] && !$rule} {
            if {$sealedOnly} { $message sealedonly refuse send_album $chatJid }
            set encMode ""
        }
        set caption [string trim [XmlText $opts(-caption)]]
        set mentions [CaptionMentions $opts(-caption) $caption $opts(-mentions)]
        # Every file's SHA-256, now: a path is read here (its copy may be gone
        # once it is up), a url's is the host's.
        set hashes {}
        foreach f $files {
            set h ""
            if {[dict getdef $f url ""] eq ""} {
                catch {set h [sha256_file_b64 [dict get $f path]]}
            } elseif {[ValidSha256 [dict getdef $f hash ""]]} {
                set h [dict get $f hash]
            }
            lappend hashes $h
        }
        set room [IsRoomChatJid $chatJid]
        set apart [$message httpupload elsewhere $chatJid]
        # A room that has yet to say whether it is encrypted, and is under
        # OMEMO for that alone: the form is its word's to decide (Choose).
        set asks [expr {$room && !$apart && $encMode eq "omemo" && [$message lobby pending $chatJid]
            && ![catch {$client omemo RoomRule [RoomOfChat $chatJid]} rule] && !$rule}]
        # One row all the same for a one-to-one chat with a device on 0.3
        # (`files`). Not in a room: the caption there names the last file's
        # stanza-id, which only its own reflection brings.
        set byFile [expr {$encMode eq "omemo" && !$room && !$apart && ![$self Envelope $chatJid $encMode]}]
        if {!$byFile && !$asks && ($apart || ![$self OneAlbum $chatJid $encMode $files $hashes])} {
            return [$self FileByFile $files $hashes $caption $mentions $opts(-reply_ts) \
                [list -chat $chatJid -thread $opts(-thread) -thread_parent $opts(-thread_parent) \
                    -silent $silent -require_encryption $sealedOnly]]
        }
        set atts [lmap f $files h $hashes { FileAttachment $f $h }]
        set sentAt [tacky::clock microseconds]
        set oid [new_wire_id]
        if {$sealedOnly} { $message sealedonly mark $oid $chatJid }
        # A reply rides on the caption; with none, on the announcement.
        set replyId ""
        set replyTo ""
        set replyTs $opts(-reply_ts)
        if {$caption eq "" && $replyTs ne ""} {
            lassign [$message replies target $chatJid $replyTs] replyId replyTo
            set replyTs ""
        }
        set attach [dict create state wait form [expr {$asks ? "ask" : $byFile ? "files" : "album"}] \
            caption $caption reply_ts $replyTs silent $silent mentions $mentions]
        if {$sealedOnly} { dict set attach sealed_only 1 }
        if {$asks} { dict set attach files $files; dict set attach hashes $hashes }
        set msg [dict create \
            timestamp $sentAt chat_jid $chatJid \
            from_jid $fromJid from_resource $fromRes \
            body "" server_id "" own_id $oid origin_id $oid raw_xml "" \
            reply_id $replyId reply_to $replyTo \
            encryption $encMode attachments $atts attach $attach \
            thread $opts(-thread) thread_parent $opts(-thread_parent) \
            server_status uploading silent $silent]
        set ts [$message httpupload newRow $msg $encMode]
        $self next $chatJid $oid $ts
        return $ts
    }

    # Whether everything for the chat goes in an envelope that can hold an
    # album's announcement.
    method Envelope {chatJid encMode} {
        expr {$encMode eq "openpgp" || ($encMode eq "omemo" && [$client has omemo]
            && ![catch {$client omemo EnvelopeAlone $chatJid} alone] && $alone)}
    }

    # Whether the files go as one announced album. The announcement tells
    # their hashes and thumbnails: it goes in the clear only for files that
    # are in the clear too, so not for a link that carries a key, and sealed
    # only where every device reads an envelope that can hold it. A room has
    # to give what the sources and the caption name.
    method OneAlbum {chatJid encMode files hashes} {
        if {"" in $hashes} { return 0 }
        if {[IsRoomChatJid $chatJid]} {
            set room [RoomOfChat $chatJid]
            if {!([$client muc MayHave $room urn:xmpp:sid:0]
                    || [$client muc MayHave $room http://jabber.org/protocol/muc#stable_id])
                    || ![$client muc MayHave $room urn:xmpp:mam:2]} { return 0 }
        }
        if {$encMode ne ""} { return [$self Envelope $chatJid $encMode] }
        foreach f $files { if {[is_media_key_url [dict getdef $f url ""]]} { return 0 } }
        return 1
    }

    # One of send_album's files as the row's attachment.
    proc FileAttachment {f h} {
        set sargs {}
        foreach k {path url name size mime thumb thumb-width thumb-height \
                thumb-png kind duration width height} {
            if {[dict exists $f $k]} { lappend sargs -$k [dict get $f $k] }
        }
        set att [ShareAttachment {*}$sargs]
        if {[AlbumAnimation $f]} {
            dict set att kind animation
            dict set att mime [AnimationMime [dict getdef $f path ""] [dict getdef $f url ""] \
                [dict getdef $f name ""] [dict getdef $f mime ""] [dict getdef $f kind ""]]
        }
        dict set att url [dict getdef $f url ""]
        if {$h ne ""} { dict set att sha256 $h }
        return $att
    }

    # The room of an album that waited for its word (`ask`) has said what it
    # is: the row goes in the clear or stays sealed by that, as an album: 1.
    # Or 0: it is the first file's from here on, the others get rows of
    # their own.
    method Choose {chatJid oid ts row} {
        set enc [dict get $row encryption]
        if {$enc eq "omemo" && ![$message sealing mustEncrypt $chatJid]
                && ![catch {$client omemo IsEnabled $chatJid} on] && !$on} {
            set enc ""
            $message sealing stamp $chatJid $ts "" uploading -down openroom
        } else {
            $client emit message <Status> -jid $chatJid -timestamp $ts \
                -server_status uploading -fail_reason "" -encryption $enc
        }
        set attach [dict get $row attach]
        set files [dict get $attach files]
        set hashes [dict get $attach hashes]
        if {[$self OneAlbum $chatJid $enc $files $hashes]} {
            $store setAttach $chatJid $ts [dict replace [dict remove $attach files hashes] form album]
            return 1
        }
        set f [lindex $files 0]
        set att [FileAttachment $f [lindex $hashes 0]]
        $store setP2pRow $chatJid $ts -attachments [ShareAttachments [dict remove $att url] ""]
        $store setAttach $chatJid $ts ""
        $message EmitMessagePatch $chatJid $ts
        set url [dict get $att url]
        if {$url ne ""} {
            $message httpupload Arrived $chatJid $oid $ts $att $enc $url
        } else {
            $message httpupload begin $chatJid $oid $ts [dict get $f path] [dict remove $att url] $enc
        }
        lassign [RowThread $row] thread threadParent
        $self FileByFile [lrange $files 1 end] [lrange $hashes 1 end] [dict get $attach caption] \
            [dict get $attach mentions] [dict get $attach reply_ts] \
            [list -chat $chatJid -thread $thread -thread_parent $threadParent \
                -silent [dict get $attach silent] \
                -require_encryption [$message sealedonly held $oid]] [list $oid]
        return 0
    }

    # The message of OID, a file of an album that goes one by one, goes after
    # that of PREV, whose file may take longer to go up.
    method after {oid prev} { if {$prev ne ""} { dict set Before $oid $prev } }

    # OID's file is up: 1 when its message waits for the one before, CMD
    # running once that is out or failed.
    method turn {chatJid oid ts cmd} {
        if {![dict exists $Before $oid]} { return 0 }
        set prev [$store rowByOwnId $chatJid [dict get $Before $oid]]
        if {$prev ne "" && [dict get $prev server_status] eq "uploading"} {
            dict set Turns $chatJid $oid [list $ts $cmd]
            return 1
        }
        dict unset Before $oid
        return 0
    }

    # A row of ours went on, or is gone: what waits in its chat is looked at
    # once that is done (the message is written in the turn of its <Status>).
    method OnRow {args} {
        if {![dict exists $Turns [dict getdef $args -jid ""]] || $TurnLook ne ""
                || [dict getdef $args -server_status ""] eq "uploading"} return
        set TurnLook [tacky::clock after idle [mymethod LookAtTurns]]
    }

    method LookAtTurns {} {
        set TurnLook ""
        set waits $Turns
        set Turns {}
        foreach items [dict values $waits] {
            dict for {oid item} $items {
                if {[catch {{*}[lindex $item 1]} err]} { jlog error "message: a file whose turn it was: $err" }
            }
        }
    }

    # `file cancel` of a file that waits for its turn, by its row's stamp.
    method cancelTurn {id} {
        dict for {chatJid items} $Turns {
            dict for {oid item} $items {
                if {[lindex $item 0] ne $id} continue
                dict unset Turns $chatJid $oid
                $message httpupload fail $chatJid $oid $id cancelled
                return 1
            }
        }
        return 0
    }

    # The album as rows of their own, a message a file (send_file, each with
    # COMMON), in a room each after the one before (after; OIDS: a file's
    # that has its row already): the caption attached to the last, a reply on the caption, or on
    # the first file when there is none. The caption waits for every file's
    # message, not only the last's: each file goes up on its own, and an
    # earlier one that ends late would go after it. The last row's stamp.
    method FileByFile {files hashes caption mentions replyTs common {oids {}}} {
        set chatJid [dict get $common -chat]
        set n [llength $files]
        set i 0
        set ts ""
        set first [expr {![llength $oids]}]
        set ordered [expr {[IsRoomChatJid $chatJid] && ![$message httpupload elsewhere $chatJid]}]
        foreach f $files h $hashes {
            incr i
            set fargs $common
            dict for {k v} $f { if {$k ne "hash"} { lappend fargs -$k $v } }
            if {$h ne ""} { lappend fargs -hash $h }
            if {$ordered && [llength $oids]} { lappend fargs -after [lindex $oids end] }
            if {$i == $n && $caption ne ""} {
                lappend fargs -caption $caption -reply_ts $replyTs -mentions $mentions -caption_after $oids
            } elseif {$first && $i == 1 && $caption eq ""} {
                lappend fargs -reply_ts $replyTs
            }
            set ts [$message send_file {*}$fargs]
            set row [$store rowAt $chatJid $ts]
            if {$row ne ""} { lappend oids [dict get $row own_id] }
        }
        return $ts
    }

    # An album in the clear, none of its files up yet, whose contact was asked
    # about once more and shows OMEMO now: it goes encrypted, in the form
    # send_album gives one in such a chat. A room's is not turned: one that
    # became private meanwhile fails it (next).
    method encrypted {chatJid row} {
        if {[IsRoomChatJid $chatJid]} return
        if {[dict get $row encryption] ne "" || ![$message sealing encryptsNow $chatJid [dict get $row own_id]]} return
        foreach att [dict getdef $row attachments {}] { if {[dict getdef $att url ""] ne ""} return }
        if {[catch {$client omemo EnvelopeAlone $chatJid} alone] || !$alone} {
            $store setAttach $chatJid [dict get $row timestamp] [dict replace [dict get $row attach] form files]
        }
        $message sealing stamp $chatJid [dict get $row timestamp] omemo uploading
    }

    # The album's next file without a url goes up; with none left, the
    # album goes out.
    method next {chatJid oid ts} {
        set row [$store rowByOwnId $chatJid $oid]
        if {$row eq "" || [dict get $row server_status] ne "uploading"} return
        if {[$message sealedonly stops $oid $chatJid $ts]} return
        # As httpupload start: nothing goes up for a room that has not said its
        # mode yet, nor in the clear for one that takes nothing so.
        if {[$message httpupload rowWaits $chatJid $oid $ts [dict getdef $row encryption ""] album]} return
        if {[dict getdef [dict get $row attach] form ""] eq "ask"} {
            if {![$self Choose $chatJid $oid $ts $row]} return
            set row [$store rowByOwnId $chatJid $oid]
        }
        if {[dict getdef $row encryption ""] ne "omemo" && [$message sealing mustEncrypt $chatJid]} {
            $message httpupload fail $chatJid $oid $ts "the channel is encrypted; send the files again"
            return
        }
        # Nor for a chat encrypted since the album was made.
        if {[dict getdef $row encryption ""] eq "" && [$message sealing encryptsNow $chatJid $oid]} {
            $message httpupload fail $chatJid $oid $ts "the chat is encrypted now; send the files again"
            return
        }
        set atts [dict getdef $row attachments {}]
        # A chat set to OpenPGP since: under that, unless a file is up in the
        # clear already.
        if {[$message sealing notOpenpgp $chatJid [dict getdef $row encryption ""]]} {
            foreach att $atts {
                set url [dict getdef $att url ""]
                if {$url ne "" && ![is_media_key_url $url]} {
                    $message httpupload fail $chatJid $oid $ts "this chat is set to OpenPGP now; send the files again"
                    return
                }
            }
            $message sealing stamp $chatJid $ts openpgp uploading
            dict set row encryption openpgp
        }
        set i 0
        foreach att $atts {
            if {[dict getdef $att url ""] eq ""} {
                set enc [dict getdef $row encryption ""]
                $message httpupload put $ts $chatJid $enc [dict getdef $att path ""] [dict getdef $att name ""] \
                    [mymethod FileUp $chatJid $oid $ts $i] \
                    [mymethod FileFailed $chatJid $oid $ts $i]
                return
            }
            incr i
        }
        if {[$message sealedonly fails $oid $chatJid $ts [dict getdef $row encryption ""]]} return
        $self Send $chatJid $oid $ts
    }

    # One file of an album is up: its url goes on its attachment, and the
    # next one follows. A file that failed fails the row; retry_upload
    # takes it up again from the first file still without a url.
    method FileFailed {chatJid oid ts i err} {
        $self FileUp $chatJid $oid $ts $i "" $err
    }

    method FileUp {chatJid oid ts i url {text ""}} {
        if {$url eq ""} {
            $message httpupload fail $chatJid $oid $ts $text
            return
        }
        set row [$store rowByOwnId $chatJid $oid]
        if {$row eq ""} return
        set atts [dict getdef $row attachments {}]
        lset atts $i [dict replace [lindex $atts $i] url $url]
        $store setP2pRow $chatJid $ts -attachments $atts
        $message EmitMessagePatch $chatJid $ts
        $self next $chatJid $oid $ts
    }

    # Every file is up: the album's announcement goes out (the desktop's
    # form, announcement; an older row the one-message form,
    # wire), and the row turns pending as any upload's does. The
    # sources and the caption follow it (followups written, followups send).
    # An album sealed in OMEMO 2 envelopes (encryption `omemo`)
    # goes as an OMEMO single file does once it is up:
    # RetrySend builds the announcement (compose row, announcement) and
    # encrypts it, the row pending until the keys are there.
    method Send {chatJid oid ts} {
        set row [$store rowByOwnId $chatJid $oid]
        if {$row eq ""} return
        set atts [dict getdef $row attachments {}]
        set caption [dict get $row body]
        lassign [$message DeriveAddressing $chatJid] msgType toJid
        lassign [RowThread $row] thread threadParent
        set out [dict create chat $chatJid to $toJid type $msgType id $oid \
            reply_id [dict get $row reply_id] reply_to [dict get $row reply_to] \
            thread $thread thread_parent $threadParent]
        if {[dict getdef [dict get $row attach] form ""] eq "files"} {
            # File by file (send_album's `files`): the row's own message is
            # the first file's, as send_file's in an OMEMO chat (httpupload Arrived):
            # its url the body, sealed by RetrySend (compose row takes the
            # first attachment as the share of an encrypted row). The other
            # files and the caption follow it (followups written, followups send).
            set first [lindex $atts 0]
            set url [dict get $first url]
            set enc [dict get $row encryption]
            $message httpupload isUp $chatJid $oid $ts $url \
                [$message compose record [dict replace $out body $url enc $enc share $first]] \
                $atts $enc
            $message RetrySend [dict create chat_jid $chatJid body $url \
                own_id $oid encryption $enc reply_id [dict get $row reply_id] \
                reply_to [dict get $row reply_to]]
            return
        }
        if {[Encrypts [set enc [dict get $row encryption]]]} {
            lassign [$self announcement $atts $enc] body extra more
            $message httpupload isUp $chatJid $oid $ts $caption \
                [$message compose record [dict replace $out body $body enc $enc extra $extra {*}$more]] \
                $atts $enc
            $message RetrySend [dict create chat_jid $chatJid body $caption \
                own_id $oid encryption $enc reply_id [dict get $row reply_id] \
                reply_to [dict get $row reply_to]]
            return
        }
        set more {}
        if {[dict getdef [dict get $row attach] form ""] eq "album"} {
            lassign [$self announcement $atts] body extra more
        } else {
            lassign [$self wire $atts $caption] body extra
        }
        set stanza [dict get [$message compose wire \
            [dict replace $out body $body enc "" extra $extra {*}$more]] stanza]
        $message httpupload isUp $chatJid $oid $ts $caption $stanza $atts ""
        $message httpupload write $chatJid $oid $stanza
    }

    # The announcement of an album, {body nodes more} for
    # compose wire. In the clear its body is a stand-in that names an
    # album of N files, marked whole as the shares' fallback: some servers
    # archive only what has a body. Sealed its body is empty and not left
    # out, since readers of ours take an OMEMO 2 envelope with none for a
    # signal; the fallback body beside the ciphertext says an album came.
    method announcement {atts {encMode ""}} {
        set nodes {}
        set cids {}
        foreach att $atts {
            lappend nodes [$message shares sfs $att "" 0 1]
            lassign [$message shares thumb $att] cid tMime tData
            if {$cid ne "" && $cid ni $cids} {
                lappend cids $cid
                lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
            }
        }
        if {[Encrypts $encMode]} {
            return [list "" $nodes [dict create fallback_body [format \
                $::xmpp::client::omemo::FALLBACK_ALBUM [llength $atts]]]]
        }
        lappend nodes [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]
        return [list [format $FallbackAlbumPlain [llength $atts]] \
            $nodes [dict create outside [list [j store -ns urn:xmpp:hints]]]]
    }

    # What an album of the older form put on the wire beside what
    # compose wire adds for any send, as {body nodes}: the stand-in
    # body (the caption, a blank line, every url on a line of its own), a
    # <file-sharing/> per file with its source and its thumbnail's bytes
    # (XEP-0231), and the XEP-0428 range over the urls. RetrySend rebuilds
    # it from such a row.
    method wire {atts caption} {
        set urls [join [lmap a $atts { dict get $a url }] \n]
        if {$caption ne ""} {
            set body "$caption\n\n$urls"
            set start [expr {[string length $caption] + 2}]
        } else {
            set body $urls
            set start 0
        }
        set end [string length $body]
        set nodes {}
        set cids {}
        foreach att $atts {
            lappend nodes [$message shares sfs $att]
            lassign [$message shares thumb $att] cid tMime tData
            if {$cid ne "" && $cid ni $cids} {
                lappend cids $cid
                lappend nodes [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
            }
        }
        lappend nodes [expr {$start == 0
            ? [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]
            : [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 {
                  j body -start $start -end $end
              }]}]
        return [list $body $nodes]
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_albums { namespace path [list ::tacky_message {*}[namespace path]] }
