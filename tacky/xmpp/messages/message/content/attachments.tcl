# A row's attachments, whichever XEP brought them: which of a message's forms
# is taken, the dict each makes, the one a host's own file makes, and what a
# row says of them (its caption, its media kinds). The forms themselves:
# sfs.tcl, sims.tcl, oob.tcl.

# Derive the attachment list for an incoming <message>. An attachment is
# signalled by an XEP-0066 Out-of-Band <x><url/></x> child (what
# Conversations/Dino/Gajim send for XEP-0363 shares). A plaintext body that
# merely *is* a URL is just a link, not an attachment, so it is left as text.
#
# XEP-0454 (OMEMO media) is the exception: the encrypted share has no OOB (the
# aesgcm:// URL carries the key and so lives only in the OMEMO body), so a body
# that is itself an aesgcm:// URL is recognised as the attachment.
# Returns a (possibly empty) Tcl list of attachment dicts.
proc ExtractAttachments {msgNode body} {
    # XEP-0447 first: the envelope with the most in it -- metadata, a
    # thumbnail, and under XEP-0448 the key -- and a sender that speaks it
    # repeats the same url in SIMS or OOB for older readers, so taking it
    # instead of them loses nothing.
    set atts [ExtractSfsAttachments $msgNode $body]
    if {[llength $atts] > 0} { return $atts }
    # XEP-0385 next, and instead of the OOB rather than beside it: a sender
    # that speaks SIMS puts the same url in both, and the SIMS one carries the
    # name, the size, the media type and -- the reason to prefer it -- a
    # thumbnail we can draw without fetching anything.
    set atts [ExtractSimsAttachments $msgNode $body]
    if {[llength $atts] > 0} { return $atts }
    set atts [ExtractOobAttachments $msgNode]
    if {[llength $atts] == 0 && [is_aesgcm_url [string trim $body]]} {
        lappend atts [attachment_dict [string trim $body]]
    }
    return $atts
}

# A received attachment has no `path`: only our own send sets one.
#
# `thumb` is a `data:` URI when the message carried a XEP-0264 thumbnail, so a
# client renders it with no request and no decoding of its own. The two sizes
# beside it are the *thumbnail's* own, as XEP-0264 defines them -- not the
# original's, which the stanza never states. They still give a view the aspect
# ratio to reserve a box with, which is the thing it actually needs.
proc attachment_dict {url} {
    set name [attachment_url_name $url]
    # The media type is guessed from the name, as it is for an outgoing share
    # (`ShareAttachment`), rather than left empty for a plain XEP-0066 one:
    # empty is what a client has to hand a blob, and a browser handed an
    # `application/octet-stream` image offers to save it instead of showing it.
    # SIMS overwrites this with the type its sender actually stated.
    dict create url $url path "" type [attachment_kind $url] \
        name $name size "" mime [attachment_mime $name] \
        thumb "" thumb_width 0 thumb_height 0 kind "" duration 0 \
        date 0 desc "" width 0 height 0
}

# Display text for a message with attachments: the body, emptied when it is
# just the (OOB-duplicated) attachment URL, kept when it carries real text.
proc attachment_caption {body attachments} {
    set trimmed [string trim $body]
    foreach att $attachments {
        if {$trimmed eq [dict get $att url]} { return "" }
    }
    # A body that is one aesgcm:// url beside an attachment is the share's
    # stand-in, never words: an older forward of an OMEMO file into the
    # clear carried the original's aesgcm:// body inside its <forwarded/>
    # while the share went up again under a fresh url, and such a row is
    # not to show its key as text.
    if {[llength $attachments] > 0 && [is_media_key_url $trimmed]
            && ![regexp {\s} $trimmed]} {
        return ""
    }
    return $body
}

# The media-kinds set a message row carries (the store's
# `media` column): a space-separated, ordered set of `image video audio
# file webxdc link`. Each attachment contributes one kind, read from its
# mime first (image/*, video/*, audio/*), then its `kind` (a video note is
# video, a voice note audio), then its `type`, and `file` for
# anything else; a XEP-0491 app (application/webxdc+zip, or a .xdc) is a
# `file` and a `webxdc` both; the body contributes `link` when it names an http(s) URL
# that is not one of the message's own attachment URLs (an OOB-duplicated
# body is the share, not a link). '' for a text-only message.
proc media_kinds {attachments body} {
    set found {}
    set urls {}
    foreach att $attachments {
        if {[catch {dict size $att}]} continue
        set mime [string tolower [dict getdef $att mime ""]]
        set kind [dict getdef $att kind ""]
        set url  [dict getdef $att url ""]
        if {$url ne ""} { lappend urls $url }
        if {[string match image/* $mime]} {
            set k image
        } elseif {[string match video/* $mime] || $kind eq "video_note"} {
            set k video
        } elseif {[string match audio/* $mime] || $kind eq "voice"} {
            set k audio
        } elseif {[dict getdef $att type ""] eq "image"} {
            set k image
        } else {
            set k file
        }
        dict set found $k 1
        if {$k eq "file" && [llength [info commands ::webxdc::is_app_attachment]]
                && [::webxdc::is_app_attachment $att]} { dict set found webxdc 1 }
    }
    foreach link [body_links $body] {
        if {$link ni $urls} { dict set found link 1; break }
    }
    set out {}
    foreach k {image video audio file webxdc link} {
        if {[dict exists $found $k]} { lappend out $k }
    }
    return [join $out " "]
}

# The first of a message's files as notify <Notify> and <Sealed> say it, for
# a notice in the reader's language: -file_kind picture, video, voice,
# audio or file, and with a stated running time -file_duration in
# milliseconds; {} for no file.
proc notice_file {attachments} {
    set att [lindex $attachments 0]
    if {$att eq "" || [catch {dict size $att}]} { return {} }
    set word [lindex [split [media_kinds [list $att] ""]] 0]
    set kind [dict getdef {image picture video video audio audio} $word file]
    if {$kind eq "audio" && [dict getdef $att kind ""] eq "voice"} { set kind voice }
    set out [list -file_kind $kind]
    set ms [dict getdef $att duration 0]
    if {$kind in {video voice audio} && [string is entier -strict $ms] && $ms > 0 && $ms <= 0x7fffffff} {
        lappend out -file_duration $ms
    }
    return $out
}

# Everything about an outgoing share except its url, which does not exist
# until the bytes are on a server.
#
# Two kinds of caller, and the difference between them is the whole reason
# this is a value passed along rather than a path read twice. One hands over a
# local `-path` and lets the file module do the upload: name, size and type
# are read off the file. The other did the upload itself -- a browser holds a
# `File`, not a path, and has an HTTP client of its own -- and says what it
# knows, the url standing in for anything it left out.
proc ShareAttachment {args} {
    array set opts {-path "" -name "" -size "" -mime "" -url "" \
        -thumb "" -thumb-width 0 -thumb-height 0 -thumb-png "" -kind "" -duration 0 \
        -width 0 -height 0 -desc ""}
    array set opts $args
    # A thumbnail only ever comes from the caller: it is made from the file,
    # and the one caller holding a file we never see is the one that uploads
    # its own bytes. `thumb_data_uri` is not applied here -- the caller passes
    # a `data:` URI or nothing, and `compose wire` checks it before it
    # can reach a wire.
    set thumb [dict create thumb $opts(-thumb) \
        thumb_width $opts(-thumb-width) thumb_height $opts(-thumb-height) \
        kind $opts(-kind) duration $opts(-duration)]
    # The host's small PNG beside it (since 1.3.0), kept on the row for a
    # retry; shares sfs checks it (thumb_png_parts) and names it first.
    if {$opts(-thumb-png) ne ""} { dict set thumb thumb_png $opts(-thumb-png) }
    # XEP-0446's other metadata: the pixels of the original (the host's to
    # say, as Tacky decodes no picture), a description, the file's date, and
    # the XEP-0447 id a later <sources/> names.
    foreach {key opt} {width -width height -height} {
        set v $opts($opt)
        dict set thumb $key [expr {[::tacky::xmpp::isint $v] && $v > 0 ? $v : 0}]
    }
    dict set thumb desc $opts(-desc)
    dict set thumb sfs_id [sfs_new_id]
    set path $opts(-path)
    dict set thumb date [expr {$path ne "" && [file isfile $path] ? [file mtime $path] : 0}]
    if {$path ne ""} {
        # The user's name for the file, not the one the host keeps its
        # bytes under.
        set name [attachment_file_name $opts(-name)]
        if {$name eq ""} { set name [file tail $path] }
        # The kind and type by the path's extension, else the name's, else
        # the host's -mime: a file downloaded from an
        # encrypted upload is kept under a name with no extension, its url
        # having none (upload_hidden_slot).
        set kind [attachment_kind $path]
        if {$kind eq "file"} { set kind [attachment_kind $name] }
        set mime [attachment_mime $path]
        if {$mime eq "application/octet-stream"} { set mime [attachment_mime $name] }
        if {$mime eq "application/octet-stream" && [string trim $opts(-mime)] ne ""} {
            set mime [string tolower [string trim $opts(-mime)]]
        }
        return [dict merge $thumb [dict create path $path \
            type $kind \
            name $name \
            size [expr {[file isfile $path] ? [file size $path] : ""}] \
            mime $mime]]
    }
    set name $opts(-name)
    if {$name eq ""} { set name [attachment_url_name $opts(-url)] }
    set mime $opts(-mime)
    if {$mime eq ""} { set mime [attachment_mime $name] }
    return [dict merge $thumb [dict create path "" \
        type [attachment_kind $name] \
        name $name size $opts(-size) mime $mime]]
}

# The single-element list a message row carries. `url` is empty while an
# upload is still in flight, which is what marks the row `uploading` to a
# client reading it.
proc ShareAttachments {att url} {
    return [list [dict replace $att url $url]]
}

# The attachments of $row at the 0-based places $files names (a host's
# choice of the files of Message.content.attachments), in the row's order,
# each once. An empty list, a place that is no integer or is out of range,
# or (for a forward) a chosen file with no url yet is an error naming
# $what, so a call fails before it does anything.
proc ChosenAttachments {row files what} {
    set atts [dict getdef $row attachments {}]
    if {![llength $files]} { error "$what: -files names no file" }
    set picked {}
    foreach i $files {
        if {![string is entier -strict $i] || $i < 0 || $i >= [llength $atts]} {
            error "$what: no file $i in the message (it has [llength $atts])"
        }
        dict set picked [expr {$i + 0}] 1
    }
    set out {}
    set n 0
    foreach att $atts {
        if {[dict exists $picked $n]} {
            if {$what eq "forward" && [dict getdef $att url ""] eq ""} {
                error "$what: file $n of the message has nothing to share yet"
            }
            lappend out $att
        }
        incr n
    }
    return $out
}

# $body without the url of any of $atts, trimmed; "" when nothing else
# is left.
proc WithoutAttachmentUrls {body atts} {
    set map {}
    foreach att $atts {
        set u [dict getdef $att url ""]
        if {$u ne ""} { lappend map $u "" }
    }
    if {![llength $map]} { return $body }
    set out [string map $map $body]
    if {$out eq $body} { return $body }
    return [string trim $out]
}

# Whether $h is a SHA-256 in base64 (XEP-0300): 32 bytes.
proc ValidSha256 {h} {
    if {$h eq "" || ![regexp {^[A-Za-z0-9+/]{43}=$} $h]} { return 0 }
    return 1
}
