# XEP-0446 File metadata element: what a <file/> says of a file, put on its
# attachment.

# What the <file/> of a share (XEP-0447's or SIMS's, $share) says of the
# file, on its attachment, in place of what the url had to tell.
proc MergeShareFile {att share} {
    # The sender's filename decides what is *displayed*, so it goes through
    # the same scrubbing a url-derived one does: a name with a bidi override
    # in it reads as a different extension than it has.
    set name [xsearch $share file name -get body]
    if {$name ne ""} {
        dict set att name [attachment_display_name $name]
        dict set att type [attachment_kind $name]
    }
    # The media type is better evidence than the filename, which a share
    # need not have, nor its url show: one at `https://host/AbCdEf` with
    # `image/png` is a picture, and the extension would make it a document.
    set mime [xsearch $share file media-type -get body]
    if {$mime ne ""} {
        dict set att mime $mime
        if {[string match "image/*" [string tolower $mime]]} { dict set att type image }
    }
    set size [attachment_size [xsearch $share file size -get body]]
    if {$size ne ""} { dict set att size $size }
    MergeFileMetadata $att [xsearch $share file -get node]
}

# XEP-0446's <date/>, <desc/>, <width/> and <height/> (the XEP-0234 <file/>
# of SIMS has the first two) on an attachment: the date as unix seconds, a
# description as text, the pixels as positive integers; anything else is
# left out, as a missing one is.
proc MergeFileMetadata {att fileNode} {
    if {$fileNode eq ""} { return $att }
    set stamp [string trim [xsearch $fileNode date -get body]]
    if {$stamp ne ""} {
        set us [ParseTimestamp $stamp]
        if {$us ne "" && $us > 0} { dict set att date [expr {$us / 1000000}] }
    }
    set desc [xsearch $fileNode desc -get body]
    if {$desc ne ""} { dict set att desc $desc }
    foreach key {width height} {
        set v [string trim [xsearch $fileNode $key -get body]]
        if {[::tacky::xmpp::isint $v] && $v > 0 && $v < 1000000} { dict set att $key $v }
    }
    # XEP-0446 before 0.2 (and XEP-0449's examples): <dimensions>WxH</...>.
    if {[regexp {^\s*(\d{1,6})x(\d{1,6})\s*$} [xsearch $fileNode dimensions -get body] -> w h]
            && $w > 0 && $h > 0} {
        if {[dict getdef $att width 0] == 0} { dict set att width [scan $w %d] }
        if {[dict getdef $att height 0] == 0} { dict set att height [scan $h %d] }
    }
    # https://ns.another.im/animation/0 (docs/protocol/animation-0.md): a GIF, or a
    # clip to be drawn as one -- playing at once, muted, looping -- such as
    # Telegram's (a silent MP4) through a gateway. Only a video or a GIF
    # picture is one; on anything else the hint is ignored.
    if {[llength [xsearch $fileNode animation -ns https://ns.another.im/animation/0]]} {
        set mime [string tolower [dict getdef $att mime ""]]
        if {[string match video/* $mime] || $mime eq "image/gif"} { dict set att kind animation }
    }
    return $att
}

# The running time and the kind a stanza states for a note or a clip.
#
# XEP-0446's <length/> is milliseconds; it becomes `duration`. The kind is
# what our own sends mean by it (`shares sfs`): an SFS share `inline` with an
# audio type is a voice note and one with a video type a video note, the
# things a reader plays in place. SIMS has no disposition, so there only
# audio with a length is a note -- the reading both clients already made of
# a length-bearing audio file from a client that marks nothing.
proc MergeMediaKind {att length disposition} {
    if {[::tacky::xmpp::isint $length] && $length > 0} {
        dict set att duration $length
    }
    if {[dict get $att kind] ne ""} { return $att }
    set mime [string tolower [dict get $att mime]]
    if {$disposition eq "inline"} {
        if {[string match "audio/*" $mime]} { dict set att kind voice }
        if {[string match "video/*" $mime]} { dict set att kind video_note }
    } elseif {[string match "audio/*" $mime] && [dict get $att duration] > 0} {
        dict set att kind voice
    }
    return $att
}

# A stated file <size/> (XEP-0234's, under SIMS or SFS) as a byte count the
# store's 64-bit column holds: plain digits, at most 2^63-1, else "" (the
# size not known). -1, 2^64 or a word are no size; XEP-0446 types it
# xs:unsignedLong, and a negative one is nothing a sender can mean.
proc attachment_size {v} {
    set v [string trim $v]
    if {![regexp {^[0-9]{1,19}$} $v] || $v > 9223372036854775807} { return "" }
    return [scan $v %lld]
}
