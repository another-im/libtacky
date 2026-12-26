# Part of the xmpp package (xmpp.tcl): the node dict and `j`.
#
# The node dict and the builder that makes one. Nothing here reads or writes
# XML.
#
# It used to: this file was `xmpprw` ("read/write"), an expat reader over tdom
# and a serialiser to go with it, written when Tcl owned the socket and the
# stream. It does not: since Phase 2 Rust owns the socket, TLS and the XML
# stream (ROBOTS.md 7.3; SASL and the state machine too, until 2026-10-07,
# when the session came back to Tcl over the stream core), so a stanza
# reaches Tcl as a node and leaves as a node -- the session's `send` takes the
# dict (tacky/xmpp/session over tacky::core::stream) and Rust does the writing.
#
# The last two callers that still held text were the XML a stanza *carries*
# rather than the stanza itself: an OMEMO SCE envelope out of a decrypted
# payload, and a bookmark's <extensions/> blob kept verbatim for another
# client. The envelope goes through `tacky::core::xml::parse` / `tacky::core::xml::write`
# now (the package tacky::core, ext/core), over the same minidom the wire uses; the bookmark keeps the node it
# arrived as, because a row is a Tcl value already. With those gone the reader,
# the serialiser, `xesc`, `xname` and the tdom dependency went too.
#
# A node is a dict: {tag message body {} tail {} children {} ns {} attrs
# {id 12}}. `ns` is separate from the attributes, and nothing carries a prefix:
# prefixes belong to the serialiser, and the serialiser is Rust's.
#
#   j $tag ?key val ...? ?script?   Build a node dict (nestable DSL)
#     Keys: -ns $uri                  set the namespace
#           -body $text               set the text content
#           -attr $val                set an attribute
#           @attr $val                same, for names shadowed by the above
#     The trailing script adds children by calling j again.
#   j #as-is $node                  Insert a pre-built node dict as a child
#
# Example:
#   set stanza [j iq -type set -to draugr.de {
#       j query -ns urn:xmpp:mam:2 {
#           j x -ns jabber:x:data -type submit {
#               j field -var FORM_TYPE -type hidden {
#                   j value -body urn:xmpp:mam:2
#               }
#           }
#       }
#   }]
#
# Querying a node is `xsearch` (tacky/xmpp/base/xsearch.tcl), which is a
# search over these dicts and stays in Tcl.

namespace eval ::jab {}

proc j {tag args} {
    upvar ___jStore store

    set IamMain [expr {![info exists store]}]
    # Clear the accumulator however we leave, or an error here leaves the
    # caller's frame poisoned and every later j call in it returns nothing.
    try {
        if {$tag eq "#as-is"} {
            set node [lindex $args 0]
            if {[llength $args] != 1 || ![dict exists $node tag]} {
                error "Usage: j #as-is \$node"
            }

            lappend store /as-is $node
        } else {
            set haveScript [expr {[llength $args] % 2 > 0}]

            set opts $args
            if {$haveScript} {
                set opts [lrange $args 0 end-1]
            }
            lappend store $tag $opts
            if {$haveScript} {
                uplevel [lindex $args end]
            }
            lappend store /end {}

        }
        if {!$IamMain} {
            return
        }
        # This does the same as the XmppStringReader does to prevent duplicating
        set NodeList {}

        foreach {tag data} $store {
            switch -- $tag {
                /as-is {
                    # data is the ready-made child (not surrounded by a list)
                    set node $data

                    set parent [lpop NodeList end]
                    dict lappend parent children $node
                    lappend NodeList $parent

                }
                /end {
                    set node [lpop NodeList end]
                    if {[llength $NodeList] > 0} {
                        set parent [lpop NodeList end]
                        dict lappend parent children $node
                        lappend NodeList $parent
                    }
                }
                default {
                    set node {body {} tail {} children {} ns {} attrs {}}
                    dict set node tag $tag
                    foreach {k v} $data {
                        switch -exact -- $k {
                            -ns {
                                dict set node ns $v
                            }
                            -body {
                                dict set node body $v
                            }
                            default {
                                # Anything else prefixed with - or @ is an attribute;
                                # @ is the escape hatch for names shadowed above.
                                if {[string length $k] < 2 ||
                                    [string index $k 0] ni {- @}} {
                                    error "j $tag: unknown option \"$k\""
                                }
                                dict set node attrs [string range $k 1 end] $v
                            }
                        }
                    }

                    lappend NodeList $node
                }
            }
        }

        set node
    } finally {
        if {$IamMain && [info exists store]} {
            set store {}
            uplevel unset ___jStore
        }
    }
}
