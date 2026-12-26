# XEP-0367 Message Attaching: words that name an earlier message as theirs,
# read. Our captions and what else follows a file of ours are written by
# files/followups.tcl.

# The id of the message $msgNode's words are attached to, or "": they are a
# caption of its files, anotherim-desktop's form, kept as a row of their own
# and folded into the one the id names once it is the same author's
# (message.tcl FoldCaption). Not those of a message that brings a file, nor
# <sources/> for one (late sources, ParseLateSources). A XEP-0428 fallback
# for urn:xmpp:sfs:0 over the words, which builds before 1.4.0-beta2 and the
# desktop send, hides nothing: with no share of its own there is nothing it
# stands in for.
proc CaptionOf {msgNode body attachments} {
    set node [lindex [xsearch $msgNode attach-to -ns urn:xmpp:message-attaching:1] 0]
    if {$node eq "" || [llength $attachments] || [string trim $body] eq ""
            || [llength [xsearch $msgNode sources -ns urn:xmpp:sfs:0]]} { return "" }
    string range [xsearch $node -get @id] 0 255
}
