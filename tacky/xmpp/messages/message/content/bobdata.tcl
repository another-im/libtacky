# XEP-0231 Bits of Binary, in a message: the <data/> it carries itself. What
# is asked of the sender is base/bob.tcl's.

# XEP-0231: the <data/> in this stanza with that content id, as {mime base64}.
# Only a <data/> whose bytes hash to its cid (::tacky::bob::check) counts:
# a stanza could otherwise carry any picture under a name that promises
# another. One <data/> of a cid, the first, is read, and once for all the
# message's files: $bobsVar is an array this fills, `index` the <data/>s by
# cid and `at,CID` a cid's answer.
proc BobData {msgNode cid bobsVar} {
    upvar 1 $bobsVar bobs
    if {![info exists bobs(index)]} {
        set index [dict create]
        foreach node [xsearch $msgNode data -ns urn:xmpp:bob] {
            set c [xsearch $node -get @cid]
            if {![dict exists $index $c]} { dict set index $c $node }
        }
        set bobs(index) $index
    }
    if {[info exists bobs(at,$cid)]} { return $bobs(at,$cid) }
    set bobs(at,$cid) {}
    if {[dict exists $bobs(index) $cid]} {
        set node [dict get $bobs(index) $cid]
        if {![catch {::tacky::bob::check $cid [xsearch $node -get body] [thumb_max_bytes]} bytes]} {
            set bobs(at,$cid) [list [xsearch $node -get @type] [binary encode base64 $bytes]]
        }
    }
    return $bobs(at,$cid)
}
