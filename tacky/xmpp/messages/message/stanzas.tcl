# A <message/> as a tree, whatever is in it: a stored one parsed again, two
# copies compared, a child looked for.

# A stored stanza (raw_xml) as a node, or "" when it does not parse. It is
# written with the stream's default namespace left off, so it is read inside
# a jabber:client wrapper.
proc RawNode {xml} {
    if {$xml eq "" || [catch {::tacky::core::xml::parse \
            "<w xmlns='jabber:client'>$xml</w>"} wrap]} { return "" }
    lindex [dict getdef $wrap children {}] 0
}

# The <body/> of a row's stanza as it came (raw_xml: the decrypted form
# for OMEMO), before any fallback was cut from it; "" when there is none.
proc RawBody {xml} {
    set node [RawNode $xml]
    if {$node eq ""} { return "" }
    return [xsearch $node body -get body]
}

# Whether NODE has a child of one of TAGS, whatever its namespace: asked
# before a module is, of every archived message, whether it is one of its.
proc HasTag {node tags} {
    foreach c [dict getdef $node children {}] { if {[dict get $c tag] in $tags} { return 1 } }
    return 0
}

# A <message/> as a value two copies of it compare by (message.tcl
# SameStanza): its attributes, and its children less our server's <delay/>
# and the <stanza-id/> by our account ($me, a bare JID).
proc CanonicalStanza {node me} {
    if {$node eq ""} { return "" }
    set domain [string tolower [jid domain $me]]
    dict set node children [lmap c [dict getdef $node children {}] {
        switch -- [list [dict get $c ns] [dict get $c tag]] {
            {urn:xmpp:delay delay} {
                if {[string tolower [xsearch $c -get @from]] eq $domain} continue
            }
            {urn:xmpp:sid:0 stanza-id} {
                if {[jid valid [xsearch $c -get @by]] && [jid matches-bare [xsearch $c -get @by] $me]} continue
            }
        }
        set c
    }]
    CanonicalNode $node
}

proc CanonicalNode {node} {
    list [dict getdef $node ns ""] [dict get $node tag] \
        [lsort -stride 2 [dict getdef $node attrs {}]] [dict getdef $node body ""] \
        [lmap c [dict getdef $node children {}] {
            list [CanonicalNode $c] [dict getdef $c tail ""]
        }]
}
