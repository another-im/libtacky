# Part of the mix module tree (../mix.tcl): XEP-0407 MIX-MISC, version
# 0.1.2 (2020-11-03, Deferred), the wire shapes only: nick registration
# with a service, retraction, invitations.
#
#   ::tacky::mix::register_nick NICK      -> <register xmlns=misc><nick/></register>
#   ::tacky::mix::parse_register NODE     -> the nick, "" when none
#   ::tacky::mix::retract ID              -> <retract id xmlns=misc/>, a message
#                                            sent to the channel to retract ID
#   ::tacky::mix::parse_retract NODE      -> the id a message's <retract/> names,
#                                            "" when it has none
#   ::tacky::mix::parse_retracted NODE    -> {by time} of an archived message's
#                                            <retracted/> tombstone, {} when none
#   ::tacky::mix::invitation INV          -> <invitation><inviter/><invitee/>
#                                            <channel/><token/></invitation>
#                                            from a dict of those four
#   ::tacky::mix::parse_invitation NODE   -> {inviter invitee channel token} of
#                                            an <invitation/>, or of the one a
#                                            message, an <invite/> answer, a
#                                            join or an ack carries; {} when none
#   ::tacky::mix::invite_request INVITEE  -> <invite><invitee/></invite>, asked
#                                            of the channel
#   ::tacky::mix::invitation_ack VALUE INV -> <invitation-ack><value/>
#                                            <invitation/></invitation-ack>
#                                            (VALUE Joined, Declined or
#                                            Acknowledged)
#   ::tacky::mix::parse_invitation_ack NODE -> {value invitation}, {} when none

namespace eval ::tacky::mix {
    variable NS_MISC urn:xmpp:mix:misc:0
    variable FEATURE_NICK_REGISTER urn:xmpp:mix:misc:0#nick-register
}

proc ::tacky::mix::register_nick {nick} {
    j register -ns $::tacky::mix::NS_MISC {
        j nick -body $nick
    }
}

proc ::tacky::mix::parse_register {node} {
    xsearch $node nick -get body
}

proc ::tacky::mix::retract {id} {
    j retract -ns $::tacky::mix::NS_MISC -id $id
}

proc ::tacky::mix::parse_retract {node} {
    xsearch $node retract -ns $::tacky::mix::NS_MISC -get @id
}

proc ::tacky::mix::parse_retracted {node} {
    set r [xsearch $node retracted -ns $::tacky::mix::NS_MISC -get node]
    if {$r eq ""} { return {} }
    dict create by [xsearch $r -get @by] time [xsearch $r -get @time]
}

proc ::tacky::mix::invitation {inv {ns ""}} {
    set build [list j invitation]
    if {$ns ne ""} { lappend build -ns $ns }
    {*}$build {
        foreach k {inviter invitee channel token} {
            j $k -body [dict get $inv $k]
        }
    }
}

proc ::tacky::mix::parse_invitation {node} {
    if {[dict get $node tag] ne "invitation"} {
        set node [xsearch $node invitation -get node]
        if {$node eq ""} { return {} }
    }
    set out {}
    foreach k {inviter invitee channel token} {
        dict set out $k [xsearch $node $k -get body]
    }
    return $out
}

proc ::tacky::mix::invite_request {invitee} {
    j invite -ns $::tacky::mix::NS_MISC {
        j invitee -body $invitee
    }
}

proc ::tacky::mix::invitation_ack {value inv} {
    set i [invitation $inv]
    j invitation-ack -ns $::tacky::mix::NS_MISC {
        j value -body $value
        j #as-is $i
    }
}

proc ::tacky::mix::parse_invitation_ack {node} {
    if {[dict get $node tag] ne "invitation-ack"} {
        set node [xsearch $node invitation-ack -ns $::tacky::mix::NS_MISC -get node]
        if {$node eq ""} { return {} }
    }
    dict create value [xsearch $node value -get body] \
        invitation [parse_invitation $node]
}
