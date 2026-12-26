# XEP-0358 Publishing Available Jingle Sessions: a file sent directly to a
# device, announced in the chat by the session it goes over.

# The source of a directly sent file's announcement: XEP-0358's
# <jinglepub/> as XEP-0447 §2.1 names it, `from` the full JID that
# initiated the session and `id` the session's sid, with the XEP-0234
# description it is a session of. Inside the share's <sources/> in a plain
# chat or the OMEMO 2 envelope; alone beside a legacy ciphertext.
proc jinglepub_node {share} {
    return [j jinglepub -ns urn:xmpp:jinglepub:1 -from [dict getdef $share p2p_from ""] \
            -id [dict getdef $share p2p_sid ""] {
        j description -ns urn:xmpp:jingle:apps:file-transfer:5
    }]
}

# {sid from} of a XEP-0447 share's or a message's own <jinglepub/> for a
# XEP-0234 session, or {}: one with no id, for another application, or
# whose from is no JID.
proc jinglepub_of {node} {
    if {$node eq ""} { return {} }
    foreach pub [xsearch $node jinglepub -ns urn:xmpp:jinglepub:1] {
        if {[llength [xsearch $pub description -ns urn:xmpp:jingle:apps:file-transfer:5]] == 0} continue
        set sid [xsearch $pub -get @id]
        if {$sid eq ""} continue
        set from [xsearch $pub -get @from]
        if {$from ne "" && ![jid valid $from]} continue
        return [list $sid $from]
    }
    return {}
}

# A message's own <jinglepub/> (XEP-0358 §2.1, beside a legacy OMEMO
# ciphertext: a direct file's announcement) as the `jinglepub {sid from}`
# its parsed dict carries for MergeP2pAnnouncement, or nothing.
proc ParsedJinglepub {msgNode} {
    set pub [jinglepub_of $msgNode]
    if {![llength $pub]} { return {} }
    return [list jinglepub $pub]
}

# A message whose direct-file marker is not the sender's word (a legacy
# OMEMO message that is no announcement, MergeP2pAnnouncement) without it:
# no session, no attachment without bytes, and, when that leaves it with
# no attachment, its text as it came ($text) in place of what a share's
# fallback cut.
proc WithoutP2pMarker {msg text} {
    dict unset msg jinglepub
    set atts [lmap a [dict getdef $msg attachments {}] {
        if {![catch {dict size $a}] && [dict getdef $a p2p 0] && [dict getdef $a url ""] eq ""} continue
        set a
    }]
    dict set msg attachments $atts
    if {![llength $atts] && [dict getdef $msg body ""] eq ""} { dict set msg body $text }
    return $msg
}

# The fallback body of the announcement: what a reader without XEP-0447
# (or, under the legacy OMEMO profile, every reader) sees. Nothing beyond
# what the share says (XEP-0447 §2.1): the name, and that the file is
# offered over a direct session rather than at a url.
proc p2p_fallback_body {name} {
    return "📎 $name (file offered directly)"
}

# Whether $body is the fallback body of the one direct file among
# $attachments that has no bytes here (p2p_fallback_body of its name): the
# announcement's own words, which its file row stands for. Older
# builds sent it under OMEMO 2 with no XEP-0428 <fallback/> inside the
# envelope, so the words are recognised instead.
proc IsP2pFallbackBody {attachments body} {
    if {[llength $attachments] != 1} { return 0 }
    set a [lindex $attachments 0]
    if {[catch {dict size $a}] || ![dict getdef $a p2p 0] || [dict getdef $a url ""] ne ""} {
        return 0
    }
    expr {[string trim $body] eq [p2p_fallback_body [dict getdef $a name ""]]}
}
