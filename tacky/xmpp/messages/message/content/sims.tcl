# XEP-0385 Stateless Inline Media Sharing (SIMS): read into an attachment.

# The files a message shares so: a <reference> carrying the file's metadata,
# its XEP-0264 <thumbnail/> and the <sources> it can be had from.
#
# Only sources we would fetch count, and a share with none is not an
# attachment: a `<reference>` naming a file:// path or a bare filename is a
# description of something we cannot get, and leaving it in the row would send
# it down the download path.
proc ExtractSimsAttachments {msgNode {body ""}} {
    set atts {}
    set body [string trim $body]
    xsearch $msgNode reference -ns urn:xmpp:reference:0 \
            media-sharing -ns urn:xmpp:sims:1 -script ms {
        set url ""
        foreach candidate [xsearch $ms sources reference -gather @uri] {
            if {[is_remote_attachment_url $candidate]} {
                set url $candidate
                break
            }
        }
        # A SIMS with no <sources/> at all is our own share beside a legacy
        # ciphertext (compose.tcl ShareBeside, shares simsBare):
        # its source is the aesgcm:// body the ratchet covered, never a
        # source a server wrote beside it (outside.tcl's legacyShare drops
        # any). Its <length/> is then ours too, which only a note carries,
        # so the note reads as inline.
        set sourceless [expr {[llength [xsearch $ms sources]] == 0
            && ([is_aesgcm_url $body] || [is_remote_attachment_url $body])}]
        if {$url eq "" && $sourceless} { set url $body }
        if {$url eq ""} continue
        set att [attachment_dict $url]
        set att [MergeShareFile $att $ms]
        set hashes [hash_nodes [xsearch $ms file -get node]]
        if {[llength $hashes]} { dict set att hashes $hashes }
        set length [xsearch $ms file length -get body]
        set disposition [expr {$sourceless && [::tacky::xmpp::isint $length]
            && $length > 0 ? "inline" : ""}]
        set att [MergeMediaKind $att $length $disposition]
        # Stood beside a 0.3 ciphertext (outside.tcl legacyShare).
        if {[dict exists $ms outside]} { dict set att outside 1 }
        lappend atts [MergeThumbnail $msgNode $ms $att bobs]
    }
    return $atts
}
