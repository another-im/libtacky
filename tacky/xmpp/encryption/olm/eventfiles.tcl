if 0 {
    tacky_matrix_eventfiles - files, stickers and their pictures in lines of
    Megolm (megolm-0 6.2): the part `eventfiles`.

    Out: the bytes are encrypted under a key of their own into a file beside,
    that goes up as any upload does, and the line says where it is and how it
    is opened. A small picture goes with it the same way. The row is there
    from the start; the line is queued when the address is known.

    In: a line's file is fetched when the host asks (FetchFile), checked
    against its hash and opened (OpenFile); a picture small enough is
    fetched and shown by itself (TakeThumbs).

    The face:
      SendFile, SendSticker, Forward, RetryUpload   the sends
      FailFile, ContentOfRow the queue's: the file did not go; a row's content anew
      StickerContent, MediaContent   a file as a line says it
      FetchFile, OpenFile, TakeThumbs   fetched, opened, its picture shown

    What it holds to: nothing is written from a file that does not have the
    hash its line says; a picture is one by its bytes, whoever sent it.
}

tacky::type tacky_matrix_eventfiles {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -bridge -readonly yes
    option -ownevents -readonly yes
    option -sendqueue -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `sendqueue`.
    variable sendqueue
    # The part `ownevents`.
    variable ownevents
    # The part `bridge`.
    variable bridge

    variable TmpSeq 0
    # A row whose bytes are taken from a url, not from a file of the user's
    # (Fetched), {chat ts} -> the url, until it is up: for its retry.
    variable Sources {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set bridge $options(-bridge)
        set ownevents $options(-ownevents)
        set sendqueue $options(-sendqueue)
    }

    # message send_file on an encrypted Matrix chat (message.tcl routes it
    # here, as it routes a Telegram secret chat's to mtproto): the row first
    # (uploading, the local path on its attachment, as any share), then the
    # file -- and the thumbnail the host gave, when any -- AES-256-CTR
    # encrypted under a fresh key to a temporary file (the protocol
    # package's encrypt_file: the Matrix EncryptedFile), uploaded as plain
    # bytes to the account's own upload service, named by an mxc the gateway
    # mints for that url (<media-id/>), and sent as an m.image, m.file,
    # m.audio or m.video whose EncryptedFile rides inside the Megolm
    # plaintext (a job of kind file). The row's attachment url is the mxc
    # with the key, iv and hash in its fragment (media_url), which is how
    # this device and the account's others fetch it back (FetchFile); the
    # gateway never sees a key and the store holds ciphertext alone.
    method SendFile {args} {
        array set opts {-chat "" -path "" -url "" -name "" -size "" -mime "" -thumb "" -thumb-width 0
            -thumb-height 0 -kind "" -duration 0 -width 0 -height 0 -desc "" -thread "" -thread_parent ""
            -caption "" -reply_to_ts "" -mentions {} -require_encryption 0}
        array set opts $args
        set chat $opts(-chat)
        if {$opts(-path) eq ""} {
            return -code error -errorcode {MATRIX REFUSED file} \
                "a file without a path cannot be encrypted for a Matrix chat"
        }

        if {![file isfile $opts(-path)] || [file size $opts(-path)] == 0} {
            error "send_file: the file is empty or not readable: [file tail $opts(-path)]"
        }
        set att [ShareAttachment -path $opts(-path) -name $opts(-name) -mime $opts(-mime) \
            -thumb $opts(-thumb) -thumb-width $opts(-thumb-width) -thumb-height $opts(-thumb-height) \
            -kind $opts(-kind) -duration $opts(-duration) -width $opts(-width) \
            -height $opts(-height) -desc $opts(-desc)]
        if {$opts(-mime) ne ""} { dict set att mime $opts(-mime) }
        if {$opts(-name) ne ""} { dict set att name $opts(-name) }
        # A caption (send_file -caption, an album's last file) is Matrix's
        # own since 1.3.0 (MSC2530, spec v1.10): the file event's body, its
        # name the filename, and the row's body here; a reply goes on that
        # event. Until 1.2 it was a text of its own after the file.
        set caption [string trim $opts(-caption)]
        set mentions [$ownevents OwnMentions $chat [CaptionMentions $opts(-caption) $caption \
            [$ownevents Takes $chat $opts(-mentions)]]]
        set row [$ownevents OwnRow $chat $caption $opts(-reply_to_ts)]
        dict set row mentions $mentions
        set ts [dict get $row timestamp]
        dict set row server_status uploading
        dict set row attachments [list [dict replace $att url ""]]
        dict set row thread $opts(-thread)
        dict set row thread_parent $opts(-thread_parent)
        if {[string is true -strict $opts(-require_encryption)]} { $client message sealedonly mark $ts $chat }
        $client message messagestore store [list [dict remove $row reply_evid]]
        $client message HandleInsertion $chat [list $ts] 1
        # Its place in the chat's queue is taken now (the job waits for its
        # content), so what is sent after it follows it on the wire.
        $sendqueue Enqueue $chat [dict create kind file oid $ts content "" reply [dict get $row reply_evid]]
        $self FileJob $chat $ts $att $opts(-path)
        return $ts
    }

    # stickers send on an encrypted Matrix chat (message send's -sticker
    # {pack ID attachment ATT}, NAME the sticker's): an m.sticker event
    # whose picture is an EncryptedFile as any file's (the picture's bytes,
    # held here or fetched from its url once, encrypted and uploaded),
    # body the sticker's name, info its type, size and dimensions. The row
    # is a sticker row of ours (sticker 1, its pack), its attachment the
    # mxc once up, the local copy its path.
    method SendSticker {chat name sticker {sealedOnly 0}} {
        set att [dict get $sticker attachment]
        dict set att type image
        set row [$ownevents OwnRow $chat $name ""]
        set ts [dict get $row timestamp]
        dict set row server_status uploading
        dict set row attachments [list $att]
        dict set row sticker 1
        dict set row sticker_pack [dict getdef $sticker pack ""]
        if {$sealedOnly} { $client message sealedonly mark $ts $chat }
        $client message messagestore store [list [dict remove $row reply_evid]]
        $client message HandleInsertion $chat [list $ts] 1
        $sendqueue Enqueue $chat [dict create kind file oid $ts content "" etype m.sticker]
        $self Fetched $chat $ts $att [dict getdef $att url ""] "" m.sticker
        return $ts
    }

    # The bytes of URL for the file job of row TS (a sticker's picture, a
    # forwarded file): where the device holds them (file plain_copy), else
    # downloaded once; then encrypted and sent, called NAME where ATT has no
    # name, as a file job of event type ETYPE is. FileJob reads them before
    # it returns, so no copy in the clear is made of them for the send (up to
    # 1.5-rc3 one was, and stayed); the row has no path and shows by its
    # mxc, as on the account's other devices.
    method Fetched {chat ts att url name etype args} {
        dict set Sources [list $chat $ts] $url
        if {[catch {$client file plain_copy -url $url} held] || ![file isfile $held]} {
            if {[llength $args]} {
                $sendqueue FailFile $chat $ts "the file is not here"
            } elseif {[catch {$client file download -url $url \
                    -command [mymethod Fetched $chat $ts $att $url $name $etype done] \
                    -onerror [list $sendqueue FailFile $chat $ts]} err]} {
                $sendqueue FailFile $chat $ts "the file could not be fetched: $err"
            }
            return
        }
        if {$name ne "" && [dict getdef $att name ""] eq ""} { dict set att name [file tail $name] }
        if {[dict getdef $att size ""] eq ""} { dict set att size [file size $held] }
        $self FileJob $chat $ts $att $held $etype
    }

    # message forward into an encrypted Matrix chat (since 1.3.0; from any
    # chat but a private one): what was said goes as it is, as Element
    # forwards -- an m.text of the original's words, no quote header, no
    # m.relates_to -- and a file as a media event of its own (its bytes
    # encrypted and uploaded anew, the original's words its caption).
    # HEADER, message.tcl's forward header (who wrote it, when, its ids),
    # stays on our row alone: nothing of it goes on the wire. TEXT is the
    # original's body, SHARE its share ({} for none).
    method Forward {chat header text share {sealedOnly 0}} {
        if {[dict size $share]} {
            set url [dict get $share url]
            set text [string trim [string map [list $url ""] $text]]
            regsub -all -nocase {(?:aes(?:gcm|cbc)|mxc)://[^\s<>"']+#[0-9a-f]{64,}} $text "" text
            set text [string trim $text]
        }
        set row [$ownevents OwnRow $chat $text ""]
        set ts [dict get $row timestamp]
        dict set row forward $header
        if {$sealedOnly} { $client message sealedonly mark $ts $chat }
        if {![dict size $share]} {
            $client message messagestore store [list [dict remove $row reply_evid]]
            $client message HandleInsertion $chat [list $ts] 1
            $sendqueue Enqueue $chat [dict create kind message oid $ts body $text reply ""]
            return $ts
        }
        set path [dict getdef $share path ""]
        set att [dict replace $share url ""]
        dict set row server_status uploading
        dict set row attachments [list $att]
        $client message messagestore store [list [dict remove $row reply_evid]]
        $client message HandleInsertion $chat [list $ts] 1
        $sendqueue Enqueue $chat [dict create kind file oid $ts content "" reply ""]
        if {$path ne "" && [file isfile $path]} {
            $self FileJob $chat $ts $att $path
        } else {
            set name [dict getdef $share name ""]
            if {$name eq ""} { set name [file tail [lindex [split $url #?] 0]] }
            if {$name eq ""} { set name file }
            $self Fetched $chat $ts $att $url $name m.room.message
        }
        return $ts
    }

    # message retry_upload on a failed file of ours: the same row uploading
    # again from its local file, or as at first from where its bytes were
    # taken (Sources).
    method RetryUpload {chat ts} {
        set row [$client message messagestore rowAt $chat $ts]
        if {$row eq "" || [dict get $row server_status] ne "failed"} return
        set att [lindex [dict getdef $row attachments {}] 0]
        set path [dict getdef $att path ""]
        set here [expr {$path ne "" && [file isfile $path]}]
        set source [dict getdef $Sources [list $chat $ts] ""]
        if {!$here && $source eq ""} {
            error "retry_upload: the file is no longer here"
        }
        $client message messagestore markUploading $chat [dict get $row own_id]
        $client emit message <Status> -jid $chat -timestamp $ts -server_status uploading -fail_reason ""
        set etype [expr {[dict getdef $row sticker 0] ? "m.sticker" : "m.room.message"}]
        $sendqueue Enqueue $chat [dict create kind file oid $ts content "" etype $etype]
        if {$here} {
            $self FileJob $chat $ts $att $path $etype
        } else {
            $self Fetched $chat $ts $att $source "" $etype
        }
    }

    # The file at PATH encrypted and, with the thumbnail ATT carries when it
    # is small enough, uploaded: the thumbnail first.
    method FileJob {chat ts att path {etype m.room.message}} {
        if {[catch {$self EncryptToTemp $path} enc]} {
            $sendqueue FailFile $chat $ts "encrypt: $enc"
            return
        }
        lassign $enc tmp fileObj
        set job [dict create ts $ts att $att path $path tmp $tmp file $fileObj thumb "" thumb_url "" \
            etype $etype]
        lassign [thumb_data_parts [dict getdef $att thumb ""]] tMime tData
        if {$tData ne "" && ![catch {binary decode base64 $tData} tBytes] && [string length $tBytes] > 0
                && [string length $tBytes] <= $::tacky::xmpp::client::matrix::THUMB_MAX
                && ![catch {$self EncryptToTemp "" $tBytes} tenc]} {
            lassign $tenc ttmp tObj
            dict set job thumb [dict create tmp $ttmp file $tObj mime $tMime \
                w [dict getdef $att thumb_width 0] h [dict getdef $att thumb_height 0] \
                size [string length $tBytes]]
            set tok [$matrix Hold $job]
            $client file UploadSealed -id ${ts}t -path $ttmp -encrypt 0 \
                -command [list $matrix ViaTo [mymethod OnThumbUp $chat] $tok] -onerror [list $matrix ViaTo [mymethod OnThumbUp $chat] $tok ""]
            return
        }
        $self UploadMain $chat $job
    }

    # The thumbnail's upload over, well or not: the file goes without one
    # when it failed.
    method OnThumbUp {chat job url {why ""}} {
        file delete -- [dict get $job thumb tmp]
        if {$url eq ""} {
            jlog inform "matrix: a thumbnail was not uploaded ($why); the file goes without one"
            dict set job thumb ""
        } else {
            dict set job thumb_url $url
        }
        $self UploadMain $chat $job
    }

    method UploadMain {chat job} {
        set tok [$matrix Hold $job]
        $client file UploadSealed -id [dict get $job ts] -path [dict get $job tmp] -encrypt 0 \
            -command [list $matrix ViaTo [mymethod OnFileUp $chat] $tok] -onerror [list $matrix ViaTo [mymethod OnFileUpError $chat] $tok]
    }

    method OnFileUpError {chat job why} {
        file delete -- [dict get $job tmp]
        $sendqueue FailFile $chat [dict get $job ts] $why
    }

    # The ciphertext is up: the gateway names it, and the thumbnail's.
    method OnFileUp {chat job url} {
        file delete -- [dict get $job tmp]
        set ts [dict get $job ts]
        if {$url eq ""} {
            $sendqueue FailFile $chat $ts "upload failed"
            return
        }
        set asks [list [list main $url]]
        if {[dict get $job thumb_url] ne ""} { lappend asks [list thumb [dict get $job thumb_url]] }
        if {[$bridge claims $chat] ne "1"} {
            # Between XMPP accounts no gateway mints an mxc: the
            # EncryptedFile names the ciphertext's https url on our own
            # upload service (megolm-0 §6).
            set got [dict create]
            foreach a $asks { dict set got [lindex $a 0] [lindex $a 1] }
            $self QueueFile $chat $job $got
            return
        }
        $self MediaIds $chat $job $asks {}
    }

    # The bridge's address for each uploaded url in turn, then the job is
    # queued.
    method MediaIds {chat job asks got} {
        if {![llength $asks]} {
            $self QueueFile $chat $job $got
            return
        }
        lassign [lindex $asks 0] which url
        $bridge fileOut $url [list $matrix ViaTo [mymethod OnMediaId $chat] [$matrix Hold $job] [lrange $asks 1 end] $got $which]
    }

    method OnMediaId {chat job asks got which verdict address} {
        if {$verdict ne "ok"} {
            $sendqueue FailFile $chat [dict get $job ts] $address
            return
        }
        dict set got $which $address
        $self MediaIds $chat $job $asks $got
    }

    # The event's content made, the row uploaded (pending, its attachment
    # named by the mxc with its key), and the job queued behind the chat's.
    method QueueFile {chat job got} {
        set ts [dict get $job ts]
        dict unset Sources [list $chat $ts]
        set att [dict get $job att]
        set fileObj [::tacky::xmpp::matrix::jput [dict get $job file] url \
            [::tacky::xmpp::matrix::jstr [dict get $got main]]]
        set thumb ""
        set rowAtt [dict replace $att url [::tacky::xmpp::matrix::media_url [dict get $got main] $fileObj]]
        if {[dict exists $got thumb]} {
            set t [dict get $job thumb]
            set tObj [::tacky::xmpp::matrix::jput [dict get $t file] url \
                [::tacky::xmpp::matrix::jstr [dict get $got thumb]]]
            set thumb [dict create src $tObj w [dict get $t w] h [dict get $t h] \
                mime [dict get $t mime] size [dict get $t size]]
            dict set rowAtt thumb_url [::tacky::xmpp::matrix::media_url [dict get $got thumb] $tObj]
        }
        set row [$client message messagestore rowAt $chat $ts]
        set caption [if {$row ne ""} {string trim [dict get $row body]}]
        if {[dict get $job etype] eq "m.sticker"} {
            set content [$self StickerContent $rowAtt $fileObj]
        } else {
            set content [$self MediaContent $rowAtt $fileObj $thumb $caption]
        }
        # The row's body stays its caption, a sticker's its name
        # (markUploaded's body argument).
        $client message messagestore markUploaded $chat $ts $caption "" [list $rowAtt] matrix
        $client message EmitMessagePatch $chat $ts
        $client emit message <Status> -jid $chat -timestamp $ts -server_status pending
        $sendqueue FillFile $chat $ts $content
    }

    # The m.image/m.file/m.audio/m.video content of a row's attachment ATT
    # with its EncryptedFile SRC and THUMB ({src w h mime size} or "").
    # An m.sticker's content: the sticker's name, its picture SRC.
    method StickerContent {att src} {
        ::tacky::xmpp::matrix::sticker_content [dict getdef $att desc [dict getdef $att name ""]] \
            [dict getdef $att mime ""] [dict getdef $att size ""] [dict getdef $att width 0] \
            [dict getdef $att height 0] $src
    }

    method MediaContent {att src thumb {caption ""}} {
        ::tacky::xmpp::matrix::media_content [dict getdef $att type file] [dict get $att name] \
            [dict getdef $att mime ""] [dict getdef $att size ""] [dict getdef $att width 0] \
            [dict getdef $att height 0] [dict getdef $att duration 0] $src $thumb $caption
    }

    # A row's content again, from its attachment (a resend after a
    # reconnect: the key, iv and hash are the url's fragment; the
    # thumbnail's its thumb_url), "" when the attachment names no mxc.
    method ContentOfRow {row} {
        set att [lindex [dict getdef $row attachments {}] 0]
        if {$att eq ""} { return "" }
        set p [::tacky::xmpp::matrix::media_parse [dict getdef $att url ""]]
        if {$p eq "" || [dict get $p key] eq ""} { return "" }
        set src [::tacky::xmpp::matrix::encrypted_file [dict get $p mxc] [dict get $p key] \
            [dict get $p iv] [dict get $p sha256]]
        set thumb ""
        set tp [::tacky::xmpp::matrix::media_parse [dict getdef $att thumb_url ""]]
        if {$tp ne "" && [dict get $tp key] ne ""} {
            lassign [thumb_data_parts [dict getdef $att thumb ""]] tMime tData
            set thumb [dict create src [::tacky::xmpp::matrix::encrypted_file [dict get $tp mxc] \
                    [dict get $tp key] [dict get $tp iv] [dict get $tp sha256]] \
                w [dict getdef $att thumb_width 0] h [dict getdef $att thumb_height 0] \
                mime [if {$tMime ne ""} {string cat $tMime} else {string cat image/jpeg}] \
                size [expr {$tData ne "" ? [string length [binary decode base64 $tData]] : 0}]]
        }
        if {[dict getdef $row sticker 0]} { return [$self StickerContent $att $src] }
        $self MediaContent $att $src $thumb [string trim [dict get $row body]]
    }

    # {tmp fileObject}: the bytes (PATH's, or BYTES) encrypted whole under a
    # fresh key to a temporary file in the cache, the EncryptedFile object
    # without its url.
    method EncryptToTemp {path {bytes ""}} {
        if {$path ne ""} {
            set fh [open $path rb]
            try { set bytes [read $fh] } finally { close $fh }
        }
        set enc [::tacky::xmpp::matrix::encrypt_file $bytes]
        set tmp [file join [$client cget -cache-dir] attachments upload \
            "[tacky::clock microseconds][incr TmpSeq].mxc"]
        file mkdir [file dirname $tmp]
        set out [open $tmp wb]
        try { puts -nonewline $out [dict get $enc ciphertext] } finally { close $out }
        set fileObj [dict get $enc file]
        unset -nocomplain bytes enc
        return [list $tmp $fileObj]
    }

    # file.tcl's download of an mxc:// url: the gateway asked for the
    # re-hosted copy's url (<media-fetch/>: the ciphertext's for an
    # encrypted file, fetched as any download under the user's gates). CMD
    # hears {ok {url U key K iv I sha256 S size N}} (key, iv and sha256 ""
    # for a plain mxc) or {error TEXT}.
    method FetchFile {url cmd} {
        set p [::tacky::xmpp::matrix::media_parse $url]
        if {$p eq ""} {
            {*}$cmd error "not a Matrix media url"
            return
        }
        if {[string match https://* [dict get $p mxc]]} {
            # megolm/0's own form: the ciphertext is where the url says.
            {*}$cmd ok [dict create url [dict get $p mxc] key [dict get $p key] iv [dict get $p iv] \
                sha256 [dict get $p sha256] size 0]
            return
        }
        $bridge fileIn [dict get $p mxc] [list $matrix ViaTo [mymethod OnMediaFetched] [$matrix Hold $p] $cmd]
    }

    method OnMediaFetched {p cmd verdict answer} {
        if {$verdict ne "ok"} { {*}$cmd error $answer; return }
        lassign $answer url size
        {*}$cmd ok [dict create url $url key [dict get $p key] iv [dict get $p iv] \
            sha256 [dict get $p sha256] size $size]
    }

    # The downloaded ciphertext at PART checked against its hash and
    # decrypted: the plaintext (file.tcl keeps it as the at-rest mode says,
    # KeepOpened, and deletes PART).
    method OpenFile {part key iv sha256} {
        set fh [open $part rb]
        try { set ct [read $fh] } finally { close $fh }
        return [::tacky::xmpp::matrix::decrypt_file \
            [::tacky::xmpp::matrix::encrypted_file "" $key $iv $sha256] $ct]
    }

    # The thumbnail of a received media event (MediaShare's <thumbnail/>,
    # message.tcl FetchThumbnails): fetched by the library itself as an
    # automatic download of the chat's sender FROM (OCC its occupant id in
    # a room), so exactly the automatic-download rule of the chat's files
    # applies (file.tcl download -auto: the policy, the host rule, a gateway
    # fetch only for a Matrix chat's sender), the size that counts the
    # thumbnail's own, at most THUMB_FETCH_MAX:
    # thumbnail_info's size first, then the bytes received. The file is
    # checked against its hash and decrypted as any (OpenFile); its bytes
    # must be a PNG, JPEG or WebP picture by their own signature. It goes
    # on the row TARGETID of AUTHOR in CHAT, attachment IDX, as a data: URI
    # with INFO's width and height, once: a row with a thumbnail already (an
    # archive replay) is left alone. Anything else leaves no thumbnail and a
    # debug line; nothing reaches the user.
    method FetchThumb {chat from occ targetId author idx url info} {
        set max $::tacky::xmpp::client::matrix::THUMB_FETCH_MAX
        set size [dict getdef $info size ""]
        if {[string is entier -strict $size] && $size > $max} {
            jlog debug "matrix: a received thumbnail of $size bytes is over $max: not fetched"
            return
        }
        if {[$self RowThumbed $chat $targetId $author $idx]} return
        if {[catch {$client file DownloadCapped $max -url $url -auto 1 -from $from -occupant_id $occ \
                -command [mymethod OnThumbFetched $chat $targetId $author $idx $url $info] \
                -onerror [mymethod OnThumbRefused $url]} err]} {
            jlog debug "matrix: a received thumbnail was not fetched: $err"
        }
    }

    # ATTS with the Matrix thumbnails MergeThumbnail kept (thumb_mxc) taken
    # off -- their urls and keys never reach a row -- and each one's fetch
    # started once the row is stored (FetchThumb), for the row TARGETID of
    # AUTHOR that FROM sent (OCC its occupant id in a room); the first of
    # ATTS is the row's attachment BASE.
    method TakeThumbs {chat atts from occ targetId author {base 0}} {
        set out {}
        set idx $base
        foreach att $atts {
            if {[dict exists $att thumb_mxc]} {
                set url [dict get $att thumb_mxc]
                set info [dict get $att thumb_mxc_info]
                dict unset att thumb_mxc
                dict unset att thumb_mxc_info
                if {$targetId ne ""} {
                    tacky::clock after 0 [mymethod FetchThumb $chat $from $occ $targetId $author $idx $url $info]
                }
            }
            lappend out $att
            incr idx
        }
        return $out
    }

    # 1 when CHAT's row TARGETID of AUTHOR has a thumbnail on attachment IDX
    # already, or is not that author's.
    method RowThumbed {chat targetId author idx} {
        set row [$client message messagestore rowByTarget $chat $targetId]
        if {$row eq ""} { return 0 }
        if {[dict get $row from_jid] ne $author} { return 1 }
        set att [lindex [dict getdef $row attachments {}] $idx]
        expr {$att eq "" || [dict getdef $att thumb ""] ne ""}
    }

    method OnThumbRefused {url why} {
        jlog debug "matrix: a received thumbnail was not fetched: $why"
    }

    method OnThumbFetched {chat targetId author idx url info args} {
        # An automatic download the rule held back ends with nothing held.
        if {[catch {$client file read -url $url} bytes] || $bytes eq ""} {
            jlog debug "matrix: a received thumbnail was not fetched (held back or gone)"
            return
        }
        set max $::tacky::xmpp::client::matrix::THUMB_FETCH_MAX
        if {[string length $bytes] > $max} {
            jlog debug "matrix: a received thumbnail of [string length $bytes] bytes is over $max: dropped"
            return
        }
        set mime [ThumbSniff $bytes]
        if {$mime eq ""} {
            jlog debug "matrix: a received thumbnail is no PNG, JPEG or WebP picture: dropped"
            return
        }
        set data [thumb_data_uri $mime [binary encode base64 $bytes] $max]
        if {$data eq ""} return
        set row [$client message messagestore rowByTarget $chat $targetId]
        if {$row eq "" || [dict get $row from_jid] ne $author} return
        set atts [dict get $row attachments]
        if {$idx >= [llength $atts]} return
        set att [lindex $atts $idx]
        if {[dict getdef $att thumb ""] ne ""} return
        dict set att thumb $data
        foreach {k a} {width thumb_width height thumb_height} {
            set v [dict getdef $info $k ""]
            if {[string is entier -strict $v] && $v > 0} { dict set att $a $v }
        }
        $client message messagestore setP2pRow $chat [dict get $row timestamp] \
            -attachments [lreplace $atts $idx $idx $att]
        $client message EmitMessagePatch $chat [dict get $row timestamp]
    }

    # The type a picture's own bytes say: PNG, JPEG or WebP, "" for
    # anything else (the event's mimetype is never taken on its word).
    proc ThumbSniff {bytes} {
        if {[string range $bytes 0 7] eq "\x89PNG\r\n\x1a\n"} { return image/png }
        if {[string range $bytes 0 2] eq "\xff\xd8\xff"} { return image/jpeg }
        if {[string range $bytes 0 3] eq "RIFF" && [string range $bytes 8 11] eq "WEBP"} { return image/webp }
        return ""
    }
}
namespace eval ::tacky_matrix_eventfiles { namespace path [list ::tacky_matrix {*}[namespace path]] }
