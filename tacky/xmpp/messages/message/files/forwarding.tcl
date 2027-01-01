if 0 {
    XEP-0297 Stanza Forwarding, what happens to a row: a message of any chat
    sent on to another, with who wrote it and when. tacky_message_forwarding,
    the message module's part `forwarding`. The element, and the header read
    off one received, are content/forwards.tcl's.

    What is written follows the target chat's encryption, never the
    original's. Under an encryption the whole wrapper is inside. In the
    clear nothing that holds a media key goes out: an encrypted file is
    opened here and put up again unencrypted, and its link, key and all, is
    taken out of the words (One; a host asks its user first). While such a
    file goes up its row is `uploading` and later sends to the chat wait
    behind it. At each step the chat is asked again whether it still takes a
    file in the clear (httpupload clearStops): encrypted by now, the file
    goes up encrypted instead.

    The face:
      forward -chat CHAT -id ID -to CHAT ?-files PLACES? ?-require_encryption 1?   the wire method:
                                   the forwarded row's stamp
      wire CHAT HEADER BODY SHARE ENC   {body nodes}: how one goes out, for
                                   a row sent again too
      fileUp ...                   the file put up again is up: its message
      retry CHAT OID TS ATT ROW    1 when the row is a forward whose file,
                                   not kept here, is had from the original again

    A header is a dict, kept on the row (`forward`):
      name, from, date        the original's author and time, s
      peer                    the chat it was written to, when known
      orig_id, orig_sid, orig_by   its ids
      src_chat, src_ts        where it is on this device; never on the wire
    Of one received (ForwardHeader) all of it is the forwarder's word.
    Into a room whose members do not see each other's addresses the author's
    does not go: a name does (Shown).

    Asked of the module, what decides: sealing mode, sealing notOpenpgp (the
    target's encryption), RefuseSecret, RefuseRoomAddress, PrivateChat (may
    it go there at all), WriterOf, CarrierOf (whose chat the target is),
    strangers knowsRoom (Shown), lobby written (written while a room had not
    said what it is). The rest: the line's order (FlushHeld, Hold, HeldBefore), the row
    (RowArgs, HandleInsertion), the stanza (compose wire,
    DeriveAddressing, AuthorIn, shares sfs, shares thumb, shares withHash).
}

tacky::type tacky_message_forwarding {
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

    # forward -chat $chatJid -id $id -to $targetChat
    # (The row's header also keeps where the original is here, `src_chat`
    # and `src_ts`, for a view to go back to it; neither goes on the wire.)
    # Send the message at $ts in $chatJid to $targetChat as an XEP-0297
    # forward: the original inside <forwarded/> with a <delay/> saying when it
    # was written, a "Forwarded from" stand-in body (XEP-0428) for a reader
    # without XEP-0297, and the original's share, when it has one, exactly as
    # send_file would send it -- the OOB <x/>, SIMS and XEP-0447 beside the
    # body, the upload url reused, since an HTTP upload url is good for anyone
    # who holds it. Stored in the target chat with the forward header and the
    # attachments, so every view shows it the same way.
    #
    # Goes through compose wire like every other send, so the target
    # chat's encryption decides the wire and the receipts and markers are
    # asked for. Into an OMEMO chat the <forwarded/> rides inside the
    # envelope with the body and the share: nothing of the original -- not
    # its text, not its author, not its picture -- is on the wire in the
    # clear, and a reader without OMEMO sees the generic warning body.
    #
    # Encrypted media going into a chat that is not encrypted is the one case
    # the url cannot be reused: an aesgcm:// url carries the media key in its
    # fragment, and a cleartext OOB would hand that key to the server. The
    # file is uploaded again in the clear instead (fileUp), the
    # way a fresh send_file of it would be: our own file where we still have
    # it, else a plaintext copy of the download, fetched first when it is not
    # on this device yet (Fetched). The original's body, which for
    # such a share is the aesgcm:// url itself, goes neither on the wire nor
    # on the row (ForwardPlainBody). A host asks its user before it forwards
    # so: the file goes out readable by the server.
    method forward {args} {
        set args [$message RowArgs $args]
        array set opts $args
        # Into a chat of another network's the forward is that module's, from
        # any chat but a secret one. Out of one it stays refused: the file's
        # key rides in its link.
        set carrier [$message writers other $opts(-to)]
        if {$carrier ne ""} {
            set private [$message writers private $opts(-chat)]
            if {$private ne ""} { $client $private RefuseWrite forwarding }
        } else {
            $message writers refuse $opts(-chat) "forwarding"
            $message writers refuse $opts(-to) "forwarding"
            $message RefuseRoomAddress forward $opts(-to)
        }
        set row [$store rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq ""} { error "no such message" }
        set sealedOnly [expr {[string is true -strict [dict getdef $args -require_encryption 0]]}]
        if {$carrier ne "" && [$message writers of $opts(-to)] eq ""} { set sealedOnly 0 }
        if {$sealedOnly} { $message sealedonly need forward $opts(-to) }
        set target   $opts(-to)
        set origBody [dict get $row body]
        set origFrom [dict get $row from_jid]
        # The original's ids go on the inner message:
        # its own id, and in a room the room's
        # stanza-id, so a gateway can forward it natively.
        set origId [dict get $row origin_id]
        if {$origId eq ""} { set origId [dict get $row own_id] }
        if {$origId eq ""} { set origId [dict get $row server_id] }
        set origSid ""
        set origBy ""
        if {[IsRoomChatJid $opts(-chat)] && [dict get $row server_id] ne ""} {
            set origSid [dict get $row server_id]
            regsub {\?join$} $opts(-chat) {} origBy
        }
        set header [dict create \
            name [$self NameOf $opts(-chat) $origFrom] \
            from [NormalizeAuthorJid $opts(-chat) $origFrom] \
            date [expr {[dict get $row timestamp] / 1000000}] peer "" id "" \
            orig_id $origId orig_sid $origSid orig_by $origBy \
            src_chat $opts(-chat) src_ts [dict get $row timestamp]]
        # A forward of a forward names the original's author, date and ids,
        # not whoever forwarded it last (OfForward).
        set header [$self OfForward $row $header]
        # Words of our own go into a room's chat under our address there.
        set author [$message AuthorIn $target [dict get $header from]]
        if {$author ne [dict get $header from]} {
            dict set header from $author
            dict set header name [jid resource $author]
        }
        # A file's caption is the row's words when one is attached to it
        # (XEP-0367, folded by FoldCaption; or ours still waiting to go),
        # as the view shows it (messagestore RowToDict): the row's own body
        # is then the share's url or nothing.
        set caption [$store captionText $opts(-chat) $row]
        if {$caption ne ""} { set origBody $caption }
        # An album, one row holding several files: one forward per file, in
        # their order,
        # the caption with the last, as send_album sends one file by one.
        # The original's ids go with the first only, so a gateway forwarding
        # natively forwards the original once; and they name the album's
        # first file, so when that one does not go (not chosen, or no url
        # yet) they go with none.
        # -files: only the files at those 0-based
        # places of the row's attachments (Message.content.attachments) go,
        # in the row's order, each once; an empty list, a place out of
        # range or a file with nothing to share yet (no url) is an error
        # before anything is sent.
        # The caption still goes with the last; with none, the row's body
        # loses every file's url, so a file left behind is not named by
        # the words of one that goes.
        if {[info exists opts(-files)]} {
            set shares [ForwardShares [dict replace $row attachments \
                [ChosenAttachments $row $opts(-files) forward]]]
            set first [expr {0 in [lmap i $opts(-files) { expr {$i + 0} }]}]
            if {$caption eq ""} {
                set origBody [WithoutAttachmentUrls $origBody [dict get $row attachments]]
            }
        } else {
            set shares [ForwardShares $row]
            set first [expr {![llength $shares]
                || [dict getdef [lindex [dict get $row attachments] 0] url ""] ne ""}]
        }
        if {$carrier eq ""} {
            set shares [lmap share $shares { $message shares withHash $opts(-chat) $row $share }]
        }
        if {!$first} { set header [dict replace $header orig_id "" orig_sid "" orig_by ""] }
        if {[llength $shares] < 2} {
            return [$self One $target $header $origBody \
                [lindex $shares 0] $carrier $sealedOnly]
        }
        set n [llength $shares]
        set i 0
        set ts ""
        foreach share $shares {
            incr i
            set ts [$self One $target $header \
                [if {$i == $n} {string cat $origBody}] $share $carrier $sealedOnly]
            set header [dict replace $header orig_id "" orig_sid "" orig_by ""]
        }
        return $ts
    }

    # One forward of `forward`: $origBody with $share (a ForwardShares
    # element, or {} for none) under $header, into $target. Answers the
    # forwarded row's stamp. $sealedOnly: encrypted or not at all, so never a
    # file put up again in the clear, and it waits for the word of a contact
    # asked about once more.
    method One {target header origBody share carrier {sealedOnly 0}} {
        if {$carrier ne ""} {
            return [$client $carrier Forward $target $header $origBody $share {*}[if {$sealedOnly} {list 1}]]
        }
        set sentAt [tacky::clock microseconds]
        set oid [new_wire_id]
        lassign [$message DeriveAddressing $target] msgType toJid fromJid fromRes
        set encMode [$message sealing [expr {$sealedOnly ? "mode" : "uploadMode"}] $target $msgType]
        if {$sealedOnly} {
            if {![Encrypts $encMode]} { $message sealedonly refuse forward $target }
            $message sealedonly mark $oid $target
        }
        # The row says what the readers are told.
        set header [$self Shown $target $header]

        # Nothing that holds a media key goes out where the wire is not
        # encrypted: the original's body is the aesgcm:// url itself for a
        # XEP-0454 share (and may name one among its words), and a forward
        # carries that body inside <forwarded/> and keeps it on the row. In
        # the clear what is left of it is the caption, the url gone; a share
        # with no words has none, and its fresh url stands in (Nodes).
        if {![Encrypts $encMode]} {
            set origBody [ForwardPlainBody $origBody \
                [if {[dict size $share] > 0} {dict get $share url}]]
        }

        if {[dict size $share] > 0 && ![Encrypts $encMode] \
                && [is_media_key_url [dict get $share url]]} {
            return [$self Anew $target $sentAt $oid $fromJid $fromRes $header $origBody $share]
        }
        # With no key in it, it waits as a line does for a contact asked about
        # once more; one with a file to put up again, before that (PutUp).
        if {$encMode eq "" && [$message sealing asksFirst $target]} {
            set encMode [$message sealing mode $target $msgType]
        }

        lassign [$self wire $target $header $origBody $share $encMode] wireBody extra
        set oobUrl [if {[dict size $share] > 0 && $encMode eq ""} {dict get $share url}]
        set out [dict create chat $target to $toJid type $msgType id $oid enc $encMode \
            body $wireBody oob $oobUrl share $share extra $extra]
        set built {stanza "" record "" leftOut {} profiles {}}
        set status pending
        set failReason ""
        # Behind an earlier send to the chat still held off the wire (Held),
        # it waits for it: forwards of several leave in their order, and a
        # comment on them last.
        $message FlushHeld $target
        set behind [$message HeldBefore $target $sentAt $oid]
        try {
            if {!$behind} { set built [$message compose wire $out] }
        } trap TACKY_OMEMO_NOT_READY {emsg} {
            # Parked like a send: RetrySend rebuilds the wrapper from the row.
            jlog debug "forward $target: OMEMO not ready ($emsg), parking pending oid=$oid"
        } trap TACKY_OMEMO_TERMINAL {emsg eopts} {
            jlog debug "forward $target: OMEMO terminal ($emsg), marking failed oid=$oid"
            set status failed
            set failReason [TerminalReason $eopts]
        }
        set stanza [dict get $built stanza]
        set msg [dict create timestamp $sentAt chat_jid $target \
            from_jid $fromJid from_resource $fromRes \
            body $origBody server_id "" own_id $oid origin_id $oid \
            raw_xml [if {$stanza ne ""} {::tacky::core::xml::write [dict get $built record]}] \
            server_status $status \
            encryption $encMode fail_reason $failReason \
            omemo_profiles [dict get $built profiles] omemo_left_out [dict get $built leftOut] \
            forward $header]
        if {[dict size $share] > 0} {
            dict set msg attachments [list $share]
        }
        $message lobby written $target $oid $encMode
        set inserted [dict get [$store store [list $msg]] inserted]
        $message HandleInsertion $target $inserted 1
        if {$stanza eq "" && $status eq "pending"} {
            $message Hold $target $oid [lindex $inserted 0]
        }
        if {$stanza ne ""} {
            $message httpupload write $target $oid $stanza
        }
        # The forwarded row's stamp, as send answers its own.
        return [lindex $inserted 0]
    }

    # An encrypted file forwarded into a chat in the clear: its row, and the
    # file put up again unencrypted. Its key never travels.
    method Anew {target sentAt oid fromJid fromRes header origBody share} {
        # The bytes go up again in the clear, from our own file where
        # the share is ours, else from the download -- which is
        # ciphertext at rest, so a plaintext scratch
        # copy is made of it (Fetched). One not downloaded yet
        # is fetched and opened first, as a tap on it would. The key
        # never travels in clear.
        set path [dict get $share path]
        if {$path ne "" && ![file isfile $path]} { set path "" }
        # The same optimistic row send_file leaves while its bytes go up:
        # `uploading`, the url empty, the local path for the view to draw.
        set att [dict replace $share url ""]
        set msg [dict create timestamp $sentAt chat_jid $target \
            from_jid $fromJid from_resource $fromRes \
            body $origBody server_id "" own_id $oid origin_id $oid raw_xml "" \
            encryption "" attachments [ShareAttachments $att ""] \
            server_status uploading forward $header]
        $message FlushHeld $target
        set inserted [dict get [$store store [list $msg]] inserted]
        set ts [lindex $inserted 0]
        $message HandleInsertion $target $inserted 1
        # Later sends to the chat wait for it (Held), as it would for
        # an earlier one held: it goes when its file is up.
        $message Hold $target $oid $ts
        $self Bytes $target $oid $ts $path $att $header $origBody [dict get $share url]
        return $ts
    }

    # The file of a forward into the clear, from PATH or else from URL, the
    # original's, goes up. A host that moves files itself (the page) is asked
    # for both ways: <UploadNeeded> with `source` the original's link, key and
    # all, for the host alone; `uploaded` goes on with the row (fileUp).
    method Bytes {target oid ts path att header origBody url} {
        if {![$message directs hostUploads]} {
            if {[$message httpupload clearStops $target $oid $ts $att \
                    [mymethod Bytes $target $oid $ts $path $att $header $origBody $url]]} return
            $client emit message <UploadNeeded> -jid $target -chat $target \
                -timestamp $ts -path $path -source $url
            return
        }
        if {$path ne ""} {
            $self PutUp $target $oid $ts $path $att $header $origBody
            return
        }
        set downloaded [expr {![catch {$client file describe -url $url} d]
            && [dict getdef $d downloaded 0]}]
        if {$downloaded} {
            $self Fetched $target $oid $ts $att $header $origBody $url ""
        } else {
            $client file download -url $url \
                -command [mymethod Fetched $target $oid $ts $att $header $origBody $url] \
                -onerror [mymethod CopyFailed $target $oid $ts]
        }
    }

    # A failed one again, its file not kept here (ATT names no path): from the
    # original, while that is here with its link.
    method retry {target oid ts att row} {
        set header [dict getdef $row forward ""]
        if {$header eq ""} { return 0 }
        set url [$self SourceUrl $header $att]
        if {$url eq ""} { return 0 }
        $message httpupload isUploading $target $oid $ts
        $message Hold $target $oid $ts
        $self Bytes $target $oid $ts "" [dict remove $att url] $header [dict get $row body] $url
        return 1
    }

    # The link of the original's file that ATT is: by its hash, else by its
    # name and size.
    method SourceUrl {header att} {
        set row [$store rowAt [dict getdef $header src_chat ""] [dict getdef $header src_ts 0]]
        if {$row eq ""} { return "" }
        set hash [dict getdef $att sha256 ""]
        foreach share [ForwardShares $row] {
            set theirs [dict getdef $share sha256 ""]
            if {$hash ne "" && $theirs ne "" ? $hash eq $theirs
                    : [dict get $share name] eq [dict getdef $att name ""]
                        && [dict get $share size] eq [dict getdef $att size ""]} {
                return [dict get $share url]
            }
        }
        return ""
    }

    # Our own file of a forward into the clear goes up.
    method PutUp {target oid ts path att header origBody} {
        if {[$message httpupload clearStops $target $oid $ts [dict replace $att path $path] \
                [mymethod PutUp $target $oid $ts $path $att $header $origBody]]} return
        $message httpupload put $ts $target "" $path [dict getdef $att name ""] \
            [mymethod fileUp $target $oid $ts $att $header $origBody] \
            [mymethod PutFailed $target $oid $ts ""]
    }

    # The share of a forward into the clear is on disk (it was, or its
    # download just ended): a plaintext copy of it goes up, named as the
    # share is -- the cache keeps it under its hash, and the url the
    # reader sees ends in the name. The copy goes once the upload ends.
    method Fetched {target oid ts att header origBody url args} {
        if {[$message httpupload clearStops $target $oid $ts $att \
                [mymethod Fetched $target $oid $ts $att $header $origBody $url]]} return
        if {[catch {$client file plain_copy -url $url} plain] || ![file isfile $plain]} {
            set why [if {[info exists plain] && $plain ne ""} {string cat $plain} else {string cat "file is not on disk"}]
            $self CopyFailed $target $oid $ts $why
            return
        }
        set name [file tail [dict getdef $att name ""]]
        if {$name eq "" || $name in {. ..}} { set name [file tail $plain] }
        set dir [file join [file dirname $plain] forward-$oid]
        set copy [file join $dir $name]
        if {[catch {
            file mkdir $dir
            file copy -force -- $plain $copy
        } err]} {
            catch {file delete -force -- $dir}
            $self CopyFailed $target $oid $ts $err
            return
        }
        # The hash the download took, for a share whose own was not known.
        if {[dict getdef $att sha256 ""] eq ""} {
            set pairs [$client file ForwardHashes $url ""]
            if {[llength $pairs]} { dict set att sha256 [lindex $pairs 0 1] }
        }
        $message httpupload put $ts $target "" $copy "" \
            [mymethod CopyUp $dir $target $oid $ts $att $header $origBody] \
            [mymethod PutFailed $target $oid $ts $dir]
    }

    method CopyUp {dir target oid ts att header origBody url} {
        catch {file delete -force -- $dir}
        $self fileUp $target $oid $ts $att $header $origBody $url
    }

    # The share could not be had in the clear (the download failed, the
    # file module has no copy): the row fails rather than stay `uploading`.
    method CopyFailed {target oid ts err} {
        jlog warn "forward to $target: no plaintext copy of the share: $err"
        $message httpupload fail $target $oid $ts "no plain copy of the file to send: $err"
    }

    method PutFailed {target oid ts dir err} {
        if {$dir ne ""} { catch {file delete -force -- $dir} }
        $message httpupload fail $target $oid $ts $err
    }

    # The second half of a forward whose media had to go up again (see
    # forward): the fresh cleartext url takes the aesgcm:// one's place in the
    # share, and the stanza is the one the forward would have sent at once had
    # the url been reusable. Mirrors httpupload Arrived's plaintext branch.
    method fileUp {target oid ts att header origBody url} {
        if {$url eq ""} {
            $message httpupload fail $target $oid $ts
            return
        }
        if {[$message sealing notOpenpgp $target ""]} {
            $message httpupload fail $target $oid $ts "this chat is set to OpenPGP now; forward it again"
            return
        }
        if {[$message httpupload clearStops $target $oid $ts $att \
                [mymethod fileUp $target $oid $ts $att $header $origBody $url]]} return
        # A host's, put up encrypted for a chat that is not: its link is a key.
        if {[is_media_key_url $url]} {
            $message httpupload fail $target $oid $ts "the chat is not encrypted, and the file went up encrypted; forward it again"
            return
        }
        set share [dict replace $att url $url]
        lassign [$message DeriveAddressing $target] msgType toJid
        lassign [$self wire $target $header $origBody $share ""] wireBody extra
        set stanza [dict get [$message compose wire [dict create chat $target to $toJid type $msgType \
            id $oid enc "" body $wireBody oob $url share $share extra $extra]] stanza]
        # The row keeps the forward's own words, as a forward whose url is
        # reused stores them; the url alone stands in only when it has none.
        $message httpupload isUp $target $oid $ts \
            [if {$origBody ne ""} {string cat $origBody} else {string cat $url}] \
            $stanza \
            [ShareAttachments $att $url] ""
        # Behind an earlier send still held, it stays held (pending now,
        # rebuilt by RetrySend from the row) and goes after it.
        if {[$message HeldBefore $target $ts $oid]} {
            $message Hold $target $oid $ts
            $message FlushHeld $target
            return
        }
        $message httpupload write $target $oid $stanza
        $message FlushHeld $target
    }

    # What a forward puts on the wire beyond what compose wire adds for
    # any send: the body and the content nodes, as {body nodes}. The body is
    # the share's url when there is one -- as send_file sends it, so a reader
    # of none of SIMS, XEP-0447 or XEP-0297 still gets a link -- and otherwise
    # the "Forwarded from" line followed by the original's words, the line
    # alone marked as stand-in (XEP-0428 with a range).
    # RetrySend rebuilds both from the stored row, which is why they are read
    # off the header rather than the original row.
    #
    # A share that was uploaded in the clear, going into an OMEMO chat, is
    # described here as well: its url carries no key, so shares sealed
    # has nothing to put inside the envelope for it, and compose wire
    # puts no OOB and no SIMS beside a ciphertext. It is still the message's
    # content, so it goes inside with the wrapper as XEP-0447 with the url as
    # its source, and the reader gets the name, the size and the thumbnail
    # the way it would from a share sent in the clear.
    method wire {target header origBody share encMode} {
        # Again: a row stored before 1.5.0, or while the room was another.
        set header [$self Shown $target $header]
        set fbEnd 0
        if {[dict size $share] > 0} {
            set body [dict get $share url]
        } else {
            # Dino's form (anotherim-desktop d571538): a stand-in line, a
            # blank line, then the original's words, with XEP-0428 naming
            # only the stand-in line. A reader of XEP-0297 drops the line and
            # draws its own header over the words; one without it reads the
            # whole. A whole-body fallback here left such a Dino reader with
            # nothing to show, since it takes the words from the outer body.
            set who [dict get $header name]
            if {$who eq ""} { set who [dict get $header from] }
            set prefix "\u21aa Forwarded from $who\n\n"
            set body $prefix$origBody
            set fbEnd [string length $prefix]
        }
        set nodes [ForwardNodes $header $origBody $share $fbEnd]
        if {[Encrypts $encMode] && [dict size $share] > 0 \
                && ![is_media_key_url [dict get $share url]]} {
            set described [list [$message shares sfs $share]]
            lassign [$message shares thumb $share] cid tMime tData
            if {$cid ne ""} {
                lappend described [j data -ns urn:xmpp:bob -cid $cid -type $tMime -body $tData]
            }
            set nodes [list {*}$described {*}$nodes]
        }
        return [list $body $nodes]
    }

    # $header as the readers of $target may see it. In a room (or a private
    # chat in one) that has not said that its members see each other's JIDs,
    # a person's JID stays out (XEP-0297 7, and XEP-0045's semi-anonymous
    # room): the inner message has no `from` and names the author by a
    # XEP-0172 <nick/>, which every libtacky since 1.1.5 reads. A room's
    # occupant (room/nick) is no such address and stays. The original's id
    # goes only when a room gave it: a gateway's names its contact
    # (tg-<peer>-<id>), whoever wrote the message. (Telegram's rooms at
    # tackygram, which makes its network's own forward of `from` and id, are
    # non-anonymous: both go there.)
    method Shown {target header} {
        if {![IsMucChatJid $target]} { return $header }
        set room [jid norm [jid bare [regsub {\?join$} $target {}]]]
        if {![catch {$client muc ShowsRealJids $room} shows] && $shows} { return $header }
        set from [dict get $header from]
        set bare [if {$from ne ""} {jid norm [jid bare $from]}]
        if {[dict getdef $header orig_by ""] eq ""} {
            set header [dict replace $header orig_id "" orig_sid ""]
        }
        if {[string match */* $from] || $bare eq $room
                || ($bare ne "" && [$message strangers knowsRoom $bare])} { return $header }
        dict replace $header from "" name [ForwardNameShown [dict get $header name] $bare]
    }

    # The header a forward of $row goes out with when $row is itself a
    # forward: the one it came with, so the original's author, its date, the
    # chat it went to and its ids travel on, and one <forwarded/> carries them -- a reader shows one level.
    # Its `src_chat` and `src_ts` are where the original is here when the
    # earlier forward was ours, else the forward's row itself. A row with no
    # header keeps $header, the one naming the row's own sender.
    method OfForward {row header} {
        set fw [dict getdef $row forward ""]
        if {$fw eq "" || [catch {dict size $fw}]} { return $header }
        set from [dict getdef $fw from ""]
        set name [dict getdef $fw name ""]
        if {$from eq "" && $name eq ""} { return $header }
        if {$name eq "" && $from ne "" && ![string match */* $from]} {
            catch {set name [$client roster nameOf $from]}
        }
        set date [dict getdef $fw date 0]
        if {![string is entier -strict $date] || $date <= 0} { set date [dict get $header date] }
        set srcChat [dict getdef $fw src_chat ""]
        set srcTs [dict getdef $fw src_ts 0]
        if {$srcChat eq ""} {
            set srcChat [dict get $header src_chat]
            set srcTs [dict get $header src_ts]
        }
        dict create name $name from $from date $date \
            peer [dict getdef $fw peer ""] id "" \
            orig_id [dict getdef $fw orig_id ""] orig_sid [dict getdef $fw orig_sid ""] \
            orig_by [dict getdef $fw orig_by ""] \
            src_chat $srcChat src_ts $srcTs
    }

    # The name a forward header shows for the original's author: a room
    # participant's nick, a contact's roster name, "" when neither is known
    # (a view then shows the address). Our own 1:1 rows have no roster entry
    # and stay "", which is the address a peer knows us by anyway.
    method NameOf {chatJid fromJid} {
        if {[IsMucChatJid $chatJid]} { return [jid resource $fromJid] }
        return [$client roster nameOf [jid bare $fromJid]]
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_forwarding { namespace path [list ::tacky_message {*}[namespace path]] }
