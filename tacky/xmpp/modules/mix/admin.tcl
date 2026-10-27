# Part of the mix module tree (../mix.tcl): XEP-0406 MIX-ADMIN, version
# 0.3.1 (2022-03-22, Deferred), the wire shapes only. A channel's
# configuration is a form on its config node, who may join its allowed
# node and who may not its banned node, each item's id a JID.
#
#   ::tacky::mix::parse_config ITEMS      -> the config node's form (a
#                                            ::tacky::forms dict), {} when none
#   ::tacky::mix::parse_jid_list ITEMS    -> the ids of an allowed or banned
#                                            node's items, in order
#   ::tacky::mix::access_add NODE JID     -> <pubsub><publish node><item id/>..
#                                            a JID put on an allowed or banned node
#   ::tacky::mix::access_remove NODE JID  -> <pubsub><retract node><item id/>..
#                                            a JID taken off one

namespace eval ::tacky::mix {
    variable NS_ADMIN urn:xmpp:mix:admin:0
}

proc ::tacky::mix::parse_config {items} {
    set x [xsearch $items item x -ns jabber:x:data -get node]
    if {$x eq ""} { return {} }
    ::tacky::forms::parse $x
}

proc ::tacky::mix::parse_jid_list {items} {
    xsearch $items item -gather @id
}

proc ::tacky::mix::access_add {node jid} {
    j pubsub -ns $::tacky::mix::NS_PUBSUB {
        j publish -node $node {
            j item -id $jid
        }
    }
}

proc ::tacky::mix::access_remove {node jid} {
    j pubsub -ns $::tacky::mix::NS_PUBSUB {
        j retract -node $node {
            j item -id $jid
        }
    }
}
