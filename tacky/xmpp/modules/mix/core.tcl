# Part of the mix module tree (../mix.tcl): XEP-0369 MIX-CORE, version
# 0.14.6 (2020-12-01, Experimental), the wire shapes only. Builders answer a
# node dict (tacky/xmpp/node.tcl's `j`), parsers take one and answer a plain
# dict; nothing here sends, stores or checks who sent a stanza -- that is the
# module's, once there is one.
#
#   ::tacky::mix::join NODES ?NICK? ?NS?  -> <join xmlns=core><subscribe node/>..
#                                            <nick/></join> (NS: urn:xmpp:mix:
#                                            anon:0 for XEP-0404's join)
#   ::tacky::mix::parse_join NODE         -> {jid nodes nick}: the channel's
#                                            answer names our participant JID
#   ::tacky::mix::leave                   -> <leave xmlns=core/>
#   ::tacky::mix::update_subscription SUB UNSUB -> <update-subscription/>
#   ::tacky::mix::parse_update_subscription NODE -> {jid subscribe unsubscribe}
#   ::tacky::mix::setnick NICK            -> <setnick><nick/></setnick>
#   ::tacky::mix::parse_setnick NODE      -> the nick, "" when none
#   ::tacky::mix::create ?CHANNEL?        -> <create channel/>; no CHANNEL for
#                                            an ad-hoc channel the service names
#   ::tacky::mix::parse_create NODE       -> the channel's local name
#   ::tacky::mix::destroy CHANNEL         -> <destroy channel/>
#   ::tacky::mix::participant JID NICK    -> <participant><nick/><jid/></participant>
#   ::tacky::mix::parse_participant NODE  -> {jid nick}
#   ::tacky::mix::parse_participants ITEMS -> {id jid nick} per <item> of a
#                                            participants node's <items/>, the
#                                            retracted ones as {id retracted 1}
#   ::tacky::mix::parse_info ITEMS        -> {name description contact} from
#                                            the info node's form ({} when none)
#   ::tacky::mix::mix_sender NICK JID     -> the <mix><nick/><jid/></mix> a
#                                            channel adds to a message
#   ::tacky::mix::parse_mix_sender NODE ?STAMP? -> {nick jid} of a message's
#                                            <mix/> (mix_of), {} when it has none
#   ::tacky::mix::mix_of NODE ?STAMP?     -> the channel's own <mix/> node, ""
#                                            for none or an ambiguous one
#   ::tacky::mix::mix_namespaces NODE     -> the <mix/> namespaces a message
#                                            carries (core:0, core:1)
#   ::tacky::mix::proxy_jid ID CHANNEL ?RESOURCE? -> "ID#local@domain[/RESOURCE]"
#   ::tacky::mix::parse_proxy_jid JID     -> {id channel resource}, {} for a JID
#                                            that is not one

namespace eval ::tacky::mix {
    variable NS_CORE     urn:xmpp:mix:core:1
    # The namespace before it (0.13), still on ejabberd 26.09's messages.
    variable NS_CORE0    urn:xmpp:mix:core:0
    # The service's features (XEP-0369 §6.1, §7.3.1).
    variable FEATURE_CREATE     urn:xmpp:mix:core:1#create-channel
    variable FEATURE_SEARCHABLE urn:xmpp:mix:core:1#searchable
    # The channel's nodes (§5.2; presence is XEP-0403's, config, allowed and
    # banned XEP-0406's, jidmap XEP-0404's).
    variable NODE_MESSAGES     urn:xmpp:mix:nodes:messages
    variable NODE_PARTICIPANTS urn:xmpp:mix:nodes:participants
    variable NODE_INFO         urn:xmpp:mix:nodes:info
    variable NODE_PRESENCE     urn:xmpp:mix:nodes:presence
    variable NODE_CONFIG       urn:xmpp:mix:nodes:config
    variable NODE_ALLOWED      urn:xmpp:mix:nodes:allowed
    variable NODE_BANNED       urn:xmpp:mix:nodes:banned
    variable NODE_JIDMAP       urn:xmpp:mix:nodes:jidmap
    variable NS_PUBSUB         http://jabber.org/protocol/pubsub
    variable NS_PUBSUB_EVENT   http://jabber.org/protocol/pubsub#event
}

proc ::tacky::mix::join {nodes {nick ""} {ns ""}} {
    if {$ns eq ""} { set ns $::tacky::mix::NS_CORE }
    j join -ns $ns {
        foreach n $nodes { j subscribe -node $n }
        if {$nick ne ""} { j nick -body $nick }
    }
}

proc ::tacky::mix::parse_join {node} {
    dict create \
        jid   [xsearch $node -get @jid] \
        nodes [xsearch $node subscribe -gather @node] \
        nick  [xsearch $node nick -get body]
}

proc ::tacky::mix::leave {} {
    j leave -ns $::tacky::mix::NS_CORE
}

proc ::tacky::mix::update_subscription {subscribe unsubscribe} {
    j update-subscription -ns $::tacky::mix::NS_CORE {
        foreach n $subscribe { j subscribe -node $n }
        foreach n $unsubscribe { j unsubscribe -node $n }
    }
}

proc ::tacky::mix::parse_update_subscription {node} {
    dict create \
        jid         [xsearch $node -get @jid] \
        subscribe   [xsearch $node subscribe -gather @node] \
        unsubscribe [xsearch $node unsubscribe -gather @node]
}

proc ::tacky::mix::setnick {nick} {
    j setnick -ns $::tacky::mix::NS_CORE {
        j nick -body $nick
    }
}

proc ::tacky::mix::parse_setnick {node} {
    xsearch $node nick -get body
}

proc ::tacky::mix::create {{channel ""}} {
    if {$channel eq ""} {
        return [j create -ns $::tacky::mix::NS_CORE]
    }
    j create -ns $::tacky::mix::NS_CORE -channel $channel
}

proc ::tacky::mix::parse_create {node} {
    xsearch $node -get @channel
}

proc ::tacky::mix::destroy {channel} {
    j destroy -ns $::tacky::mix::NS_CORE -channel $channel
}

proc ::tacky::mix::participant {jid nick} {
    j participant -ns $::tacky::mix::NS_CORE {
        if {$nick ne ""} { j nick -body $nick }
        if {$jid ne ""} { j jid -body $jid }
    }
}

proc ::tacky::mix::parse_participant {node} {
    dict create jid [xsearch $node jid -get body] nick [xsearch $node nick -get body]
}

proc ::tacky::mix::parse_participants {items} {
    set out {}
    foreach child [dict get $items children] {
        switch -- [dict get $child tag] {
            item {
                set p [xsearch $child participant -get node]
                if {$p eq ""} continue
                lappend out [dict merge [dict create id [xsearch $child -get @id]] \
                                 [parse_participant $p]]
            }
            retract {
                lappend out [dict create id [xsearch $child -get @id] retracted 1]
            }
        }
    }
    return $out
}

proc ::tacky::mix::parse_info {items} {
    set x [xsearch $items item x -ns jabber:x:data -get node]
    if {$x eq ""} { return {} }
    set form [::tacky::forms::parse $x]
    set out [dict create name "" description "" contact {}]
    foreach f [dict get $form fields] {
        set v [dict get $f value]
        switch -- [dict get $f var] {
            Name        { dict set out name [lindex $v 0] }
            Description { dict set out description [lindex $v 0] }
            Contact     { dict set out contact $v }
        }
    }
    return $out
}

proc ::tacky::mix::mix_sender {nick jid} {
    j mix -ns $::tacky::mix::NS_CORE {
        if {$nick ne ""} { j nick -body $nick }
        if {$jid ne ""} { j jid -body $jid }
    }
}

proc ::tacky::mix::parse_mix_sender {node {stamp ""}} {
    set m [::tacky::mix::mix_of $node $stamp]
    if {$m eq ""} { return {} }
    dict create nick [xsearch $m nick -get body] jid [xsearch $m jid -get body]
}

# The <mix/> the channel stamped on a message, "" when it has none or the
# stamp is ambiguous. A channel adds its own <mix/> to every message it
# relays, but a sender can put one of its own in the other namespace that
# survives the stamp (ejabberd 26.09's mod_mix replaces by name and
# namespace, and stamps urn:xmpp:mix:core:0), so the sender's nick, JID
# and <submission-id/> could otherwise be anyone's. STAMP is the namespace
# the channel is known to stamp in (mix.tcl learns it from a message
# carrying one namespace alone): only that one is read. With STAMP "" the
# core:0 one is the channel's when there is one (ejabberd as it is today),
# else the core:1 one. Two <mix/> in the namespace read is no stamp to go
# by: "".
proc ::tacky::mix::mix_of {node {stamp ""}} {
    if {$stamp ne ""} {
        set ms [xsearch $node mix -ns $stamp]
    } else {
        set ms [xsearch $node mix -ns $::tacky::mix::NS_CORE0]
        if {![llength $ms]} { set ms [xsearch $node mix -ns $::tacky::mix::NS_CORE] }
    }
    if {[llength $ms] != 1} { return "" }
    lindex $ms 0
}

proc ::tacky::mix::mix_namespaces {node} {
    set out {}
    foreach ns [list $::tacky::mix::NS_CORE0 $::tacky::mix::NS_CORE] {
        if {[llength [xsearch $node mix -ns $ns]]} { lappend out $ns }
    }
    return $out
}

proc ::tacky::mix::proxy_jid {id channel {resource ""}} {
    set j "$id#$channel"
    if {$resource ne ""} { append j / $resource }
    return $j
}

proc ::tacky::mix::parse_proxy_jid {jid} {
    if {![regexp {^([^#@/]+)#([^@/]+@[^/]+)(?:/(.+))?$} $jid -> id channel resource]} {
        return {}
    }
    dict create id $id channel $channel resource $resource
}
