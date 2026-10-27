# Part of the mix module tree (../mix.tcl): XEP-0403 MIX-PRESENCE, version
# 0.3.2 (2020-12-01, Deferred), the wire shapes only.
#
#   ::tacky::mix::presence_mix JID NICK   -> the <mix xmlns=presence><jid/><nick/>
#                                            </mix> a channel puts in a presence
#   ::tacky::mix::parse_presence NODE     -> what a channel's <presence/> says:
#                                            {participant channel resource jid
#                                             nick type show status}; {} when it
#                                            carries no <mix/> of this namespace
#   ::tacky::mix::parse_presence_items ITEMS -> the presence node's <items/>,
#                                            one parse_presence dict per item
#                                            (its id the participant's full
#                                            proxy JID)

namespace eval ::tacky::mix {
    variable NS_PRESENCE urn:xmpp:mix:presence:0
}

proc ::tacky::mix::presence_mix {jid nick} {
    j mix -ns $::tacky::mix::NS_PRESENCE {
        if {$jid ne ""} { j jid -body $jid }
        if {$nick ne ""} { j nick -body $nick }
    }
}

proc ::tacky::mix::parse_presence {node {from ""}} {
    set m [xsearch $node mix -ns $::tacky::mix::NS_PRESENCE -get node]
    if {$m eq ""} { return {} }
    if {$from eq ""} { set from [xsearch $node -get @from] }
    set proxy [parse_proxy_jid $from]
    set type [xsearch $node -get @type]
    if {$type eq ""} { set type available }
    dict create \
        participant [expr {$proxy eq "" ? "" : [dict get $proxy id]}] \
        channel     [expr {$proxy eq "" ? "" : [dict get $proxy channel]}] \
        resource    [expr {$proxy eq "" ? "" : [dict get $proxy resource]}] \
        jid    [xsearch $m jid -get body] \
        nick   [xsearch $m nick -get body] \
        type   $type \
        show   [xsearch $node show -get body] \
        status [xsearch $node status -get body]
}

proc ::tacky::mix::parse_presence_items {items} {
    set out {}
    foreach item [xsearch $items item] {
        set p [xsearch $item presence -get node]
        if {$p eq ""} continue
        set d [parse_presence $p [xsearch $item -get @id]]
        if {$d ne ""} { lappend out $d }
    }
    return $out
}
