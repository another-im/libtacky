# XEP-0264 Jingle Content Thumbnails: a share's small picture, put on its
# attachment.

# Put the stanza's XEP-0264 thumbnail on an attachment, if it has one we can
# use. Left alone otherwise: a missing thumbnail is the normal case, and the
# host derives one after downloading, from the bytes `file read` hands it.
# The first 8 thumbnails of a file are looked at; $bobsVar is an array the
# message's files share, in which BobData keeps what it has read.
proc MergeThumbnail {msgNode ms att bobsVar} {
    upvar 1 $bobsVar bobs
    set thumbs [lrange [xsearch $ms file thumbnail -ns urn:xmpp:thumbs:1] 0 7]
    if {![llength $thumbs]} { return $att }
    # A received Matrix event's thumbnail (eventsin.tcl MediaShare: its
    # mxc:// or megolm+https:// url, the key in the fragment), taken only
    # from a node the matrix module made, never off the wire: kept for
    # FetchThumbnails, which has the library fetch it (matrix FetchThumb)
    # and never puts the url on the row.
    if {[dict exists $msgNode matrix_decrypted] || [dict exists $msgNode matrix_media]} {
        foreach t $thumbs {
            set u [xsearch $t -get @uri]
            if {![is_mxc_url $u]} continue
            set info [dict create mime [xsearch $t -get @media-type]]
            foreach a {size width height} { dict set info $a [xsearch $t -get @$a] }
            dict set att thumb_mxc $u
            dict set att thumb_mxc_info $info
            break
        }
    }
    # A `cid:` whose bytes the stanza carries first, else an
    # inline `data:` picture of at most 16 KiB -- what anotherim-desktop
    # sends, and only that; the largest of several, as a share of ours
    # names a small PNG for Dino before its own (shares sfs) -- else the
    # first `cid:`, to fetch.
    set pick ""
    set inline ""
    set inlineLen 0
    foreach t $thumbs {
        set u [xsearch $t -get @uri]
        if {[string match "cid:*" $u]} {
            if {$pick eq ""} { set pick $t }
            if {[lindex [BobData $msgNode [string range $u 4 end] bobs] 1] ne ""} {
                set pick $t
                set inline ""
                break
            }
        } elseif {[regexp {^data:(image/(?:png|jpeg|webp));base64,([A-Za-z0-9+/]+={0,2})$} $u -> dMime dData]
                && [string length $dData] <= 21848
                && [string length $dData] > $inlineLen} {
            set inline [thumb_data_uri $dMime $dData]
            set inlineLen [string length $dData]
            set inlineNode $t
        }
    }
    if {$inline ne "" && ($pick eq "" || [lindex [BobData $msgNode \
            [string range [xsearch $pick -get @uri] 4 end] bobs] 1] eq "")} {
        dict set att thumb $inline
        return [ThumbnailSize $att $inlineNode]
    }
    if {$pick eq ""} { return $att }
    set uri [xsearch $pick -get @uri]
    set mime [xsearch $pick -get @media-type]
    # Only a `cid:` is resolved, and only from this stanza (see file.tcl):
    # an http(s) thumbnail would be a second request to the sender's host,
    # made on render, which is exactly what having a thumbnail is meant to
    # avoid.
    if {![string match "cid:*" $uri]} { return $att }
    set cid [string range $uri 4 end]
    lassign [BobData $msgNode $cid bobs] bobMime b64
    if {$b64 eq ""} {
        # Not inlined (or not what its cid says): the cid is kept for
        # ParseMessage to fetch from the sender when it may (FetchThumbnails).
        if {[::tacky::bob::valid $cid]} {
            dict set att thumb_cid $cid
            dict set att thumb_cid_type $mime
            set att [ThumbnailSize $att $pick]
        }
        return $att
    }
    if {$mime eq ""} { set mime $bobMime }
    set data [thumb_data_uri $mime $b64]
    if {$data eq ""} { return $att }
    dict set att thumb $data
    return [ThumbnailSize $att $pick]
}

# The size a <thumbnail/> states, its own and not the picture's.
proc ThumbnailSize {att node} {
    foreach {attr key} {@width thumb_width @height thumb_height} {
        set v [xsearch $node -get $attr]
        if {[::tacky::xmpp::isint $v] && $v > 0} { dict set att $key $v }
    }
    return $att
}
