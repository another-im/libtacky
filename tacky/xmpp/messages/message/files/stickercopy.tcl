if 0 {
    XEP-0449 Stickers, what happens to a row: the picture an encrypted
    sticker carries for a reader that knows no stickers.
    tacky_message_stickercopy, the message module's part `stickercopy`. What
    a sticker says is content/stickershare.tcl's.

    Such a reader draws an encrypted file's link in the message, and the
    sticker's own link would tell a server which sticker went. So the
    picture is fetched, encrypted under a key of its own and put up again,
    once a send; only an aesgcm:// link is ever taken for it, and with none
    the sticker goes with its name for words: it is never held back for its
    picture, nor sent unencrypted for it.

    The face:
      prepare CHAT OID ATT   makes the copy, then sends the row again
      made OID               1 once that is over
      copy OID               its link, "" when there is none
      forget OID             the row is done with

    Asked of the module: sealing uploadHideNow (how much of a name the slot hides),
    RetrySend.

    In memory alone: after a restart a sticker still pending has its copy
    made again.
}

tacky::type tacky_message_stickercopy {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    # own_id -> the aesgcm:// url of an encrypted sticker's fallback copy
    # (prepare), "" when its upload failed and the sticker
    # goes with its name for a body; StickerPrep holds the own_ids whose
    # upload is under way. Memory-only, as WiredNow: after a restart a
    # sticker still pending uploads its copy again.
    variable StickerFallbacks {}
    variable StickerPrep {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    method made {oid} { dict exists $StickerFallbacks $oid }
    method copy {oid} { dict get $StickerFallbacks $oid }
    method forget {oid} { dict unset StickerFallbacks $oid }

    # An encrypted sticker's fallback: what a reader
    # without XEP-0449 draws is a XEP-0454 share, an aesgcm:// url in the
    # encrypted body, as Conversations sends its own pictures -- the
    # sticker's own https url there would be a link to it, which no such
    # reader draws without an OOB beside it, and an OOB in the clear would
    # tell the server which sticker went. So the picture is uploaded again,
    # encrypted under a key of its own, once per send: the bytes from the
    # file module's copy when it holds one, else fetched from the sticker's
    # url. Then the row is sent (RetrySend), its body the aesgcm:// url, or
    # the sticker's name when no copy could be had or uploaded:
    # a sticker is never held back for its fallback.
    method prepare {chatJid oid att} {
        if {[dict exists $StickerPrep $oid]} return
        set url [dict get $att url]
        if {![regexp -nocase {^https?://} $url]} {
            $self Done $chatJid $oid "" ""
            return
        }
        dict set StickerPrep $oid 1
        # The copy keeps the picture's extension: an encrypted upload's slot
        # (upload_hidden_slot) keeps it, with the type, under a
        # random name when a device gets the message under OMEMO 0.3, whose
        # readers draw by the url's extension and the type served; under
        # OMEMO 2 alone it names neither (sealing uploadHide).
        set ext [string tolower [file extension [attachment_basename $url]]]
        if {$ext ni {.png .webp .gif .jpg .jpeg .avif}} {
            set ext [dict getdef {image/png .png image/webp .webp image/gif .gif
                image/jpeg .jpg image/avif .avif} [string tolower [dict getdef $att mime ""]] .png]
        }
        if {[catch {
            set dir [file join [$client cget -cache-dir] attachments sticker-out $oid]
            file delete -force $dir
            file mkdir $dir
        } err]} {
            jlog warn "sticker $oid: no room for its fallback copy ($err); sent with its name"
            $self Done $chatJid $oid "" ""
            return
        }
        set path [file join $dir sticker$ext]
        if {![catch {$client file plain_copy -url $url} held] && [file isfile $held]
                && ![catch {file copy -force $held $path}]} {
            $self PutUp $chatJid $oid $dir $path
            return
        }
        set owner [$client cget -owner]
        if {[catch {$owner transfer cget -backend} backend] || $backend ni {builtin host}} {
            # A backend that writes no files (the browser worker's) has no
            # copy to encrypt.
            $self Done $chatJid $oid $dir ""
            return
        }
        if {[catch {
            $owner transfer request -method GET -url $url -file $path \
                -max-bytes 4194304 -timeout 30000 \
                -acc [$client AccountKey] \
                -command [list apply {{self chatJid oid dir path token result} {
                    if {[dict get $result status] eq "ok"
                            && [dict get $result code] >= 200 && [dict get $result code] <= 299
                            && [file isfile $path] && [file size $path] > 0} {
                        $self PutUp $chatJid $oid $dir $path
                    } else {
                        jlog warn "sticker $oid: its picture could not be fetched; sent with its name"
                        $self Done $chatJid $oid $dir ""
                    }
                }} $self $chatJid $oid $dir $path]
        } err]} {
            jlog warn "sticker $oid: its picture could not be fetched ($err); sent with its name"
            $self Done $chatJid $oid $dir ""
        }
    }

    method PutUp {chatJid oid dir path} {
        $client file upload -path $path -encrypt 1 -hide [$message sealing uploadHideNow $chatJid] \
            -command [mymethod Done $chatJid $oid $dir] \
            -onerror [list apply {{self chatJid oid dir why} {
                jlog warn "sticker $oid: its encrypted copy was not uploaded ($why); sent with its name"
                $self Done $chatJid $oid $dir ""
            }} $self $chatJid $oid $dir]
    }

    # The fallback's end: $url the aesgcm:// copy, or "" for none. The row,
    # still pending, goes out now.
    method Done {chatJid oid dir url} {
        if {$dir ne ""} { catch {file delete -force $dir} }
        dict unset StickerPrep $oid
        dict set StickerFallbacks $oid [if {[is_aesgcm_url $url]} {string cat $url}]
        set row [$store rowByOwnId $chatJid $oid]
        if {$row eq ""} {
            dict unset StickerFallbacks $oid
            return
        }
        $message RetrySend [dict create chat_jid $chatJid body [dict get $row body] \
            own_id $oid encryption [dict get $row encryption] \
            reply_id [dict getdef $row reply_id ""] reply_to [dict getdef $row reply_to ""]]
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_stickercopy { namespace path [list ::tacky_message {*}[namespace path]] }
