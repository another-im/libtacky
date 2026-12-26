# XEP-0066 Out of Band Data, in a message: a file named by its url alone.

# The files a message names so. An XEP-0483 meeting invitation's OOB
# fallback is the meeting's link, no file: its row keeps the body.
proc ExtractOobAttachments {msgNode} {
    set atts {}
    set meetingUris [MeetingUris $msgNode]
    xsearch $msgNode x -ns jabber:x:oob url -script u {
        set url [dict get $u body]
        if {[dict exists $meetingUris [string trim $url]]} continue
        if {[is_remote_attachment_url $url]} {
            lappend atts [attachment_dict $url]
            # As many as a share of any other kind has (share.tcl FILES_MAX).
            if {[llength $atts] >= 64} break
        }
    }
    return $atts
}

# Whether a message carries an XEP-0066 <x/> url ExtractOobAttachments takes
# as an attachment (a remote url that is no XEP-0483 meeting's link): the
# message whose body a <fallback for='jabber:x:oob'/> may mark.
proc HasOobAttachment {msgNode} {
    set urls [xsearch $msgNode x -ns jabber:x:oob url -gather body]
    if {![llength $urls]} { return 0 }
    set meetingUris [MeetingUris $msgNode]
    foreach url $urls {
        if {![dict exists $meetingUris [string trim $url]] && [is_remote_attachment_url $url]} { return 1 }
    }
    return 0
}
