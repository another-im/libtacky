# Part of the mix module tree (../mix.tcl): XEP-0404 MIX-ANON (JID Hidden
# Channels), version 0.3.1 (2020-12-01, Deferred), the wire shapes only. A
# channel that hides real JIDs maps each participant to its JID on the
# jidmap node, readable by administrators; a participant states how its JID
# is shown through a preference form.
#
#   ::tacky::mix::parse_jidmap ITEMS      -> {id jid} per item of the jidmap
#                                            node's <items/>
#   ::tacky::mix::user_preference ?FORM?  -> <user-preference/>: empty asks for
#                                            the template, a FORM (a
#                                            ::tacky::forms dict) submits it
#   ::tacky::mix::parse_user_preference NODE -> the form it carries ({} when none)

namespace eval ::tacky::mix {
    variable NS_ANON urn:xmpp:mix:anon:0
}

proc ::tacky::mix::parse_jidmap {items} {
    set out {}
    foreach item [xsearch $items item] {
        lappend out [dict create id [xsearch $item -get @id] \
                         jid [xsearch $item participant jid -get body]]
    }
    return $out
}

proc ::tacky::mix::user_preference {{form ""}} {
    if {$form eq ""} {
        return [j user-preference -ns $::tacky::mix::NS_ANON]
    }
    set x [::tacky::forms::serialize $form]
    j user-preference -ns $::tacky::mix::NS_ANON {
        j #as-is $x
    }
}

proc ::tacky::mix::parse_user_preference {node} {
    set x [xsearch $node x -ns jabber:x:data -get node]
    if {$x eq ""} { return {} }
    ::tacky::forms::parse $x
}
