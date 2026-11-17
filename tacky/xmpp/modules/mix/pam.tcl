# Part of the mix module tree (../mix.tcl): XEP-0405 MIX-PAM (Participant
# Server Requirements), version 0.5.3 (2022-07-15, Experimental), the wire
# shapes only. A client joins and leaves through its own server, which
# keeps the channel in the roster; a roster get that asks for it marks each
# channel with our participant id.
#
#   ::tacky::mix::client_join CHANNEL NODES ?NICK? -> <client-join channel>
#                                            <join .../></client-join>, sent to
#                                            our own bare JID
#   ::tacky::mix::parse_client_join NODE  -> {channel jid nodes nick} of a
#                                            <client-join/> (a request, or the
#                                            server's answer with our
#                                            participant JID)
#   ::tacky::mix::client_leave CHANNEL    -> <client-leave channel><leave/></client-leave>
#   ::tacky::mix::parse_client_leave NODE -> {channel left}: left 1 when the
#                                            answer carries the <leave/>
#   ::tacky::mix::roster_annotate         -> the <annotate xmlns=urn:xmpp:mix:
#                                            roster:0/> a roster get carries to
#                                            ask for the channel marks
#   ::tacky::mix::roster_channel ITEM     -> {participant_id ID} for a roster
#                                            <item/> that is a MIX channel,
#                                            {} for any other item

namespace eval ::tacky::mix {
    variable NS_PAM          urn:xmpp:mix:pam:2
    variable FEATURE_ARCHIVE urn:xmpp:mix:pam:2#archive
    variable NS_ROSTER       urn:xmpp:mix:roster:0
}

proc ::tacky::mix::client_join {channel nodes {nick ""}} {
    set inner [::tacky::mix::join $nodes $nick]
    j client-join -ns $::tacky::mix::NS_PAM -channel $channel {
        j #as-is $inner
    }
}

proc ::tacky::mix::parse_client_join {node} {
    set inner [xsearch $node join -ns $::tacky::mix::NS_CORE -get node]
    # ejabberd 26.09 answers <client-join xmlns=core:1><join/>, the join
    # in the parent's namespace.
    if {$inner eq ""} { set inner [xsearch $node join -get node] }
    set d [dict create channel [xsearch $node -get @channel] jid "" nodes {} nick ""]
    if {$inner ne ""} { set d [dict merge $d [parse_join $inner]] }
    return $d
}

proc ::tacky::mix::client_leave {channel} {
    j client-leave -ns $::tacky::mix::NS_PAM -channel $channel {
        j leave -ns $::tacky::mix::NS_CORE
    }
}

proc ::tacky::mix::parse_client_leave {node} {
    dict create channel [xsearch $node -get @channel] \
        left [expr {[xsearch $node leave -ns $::tacky::mix::NS_CORE -get node] ne ""}]
}

proc ::tacky::mix::roster_annotate {} {
    j annotate -ns $::tacky::mix::NS_ROSTER
}

proc ::tacky::mix::roster_channel {item} {
    set c [xsearch $item channel -ns $::tacky::mix::NS_ROSTER -get node]
    if {$c eq ""} { return {} }
    dict create participant_id [xsearch $c -get @participant-id]
}
