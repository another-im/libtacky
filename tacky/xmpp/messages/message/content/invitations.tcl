# XEP-0249 Direct MUC Invitations, and beside them the ones a room relays
# (XEP-0045 7.8.2): one row either way.

# A group chat invitation carried by a <message> (message.tcl, "Invites"),
# as {kind room room R inviter I reason T password P relayed 0|1}, or "".
#   mediated  XEP-0045 7.8.2: the room relays it, so the stanza is from the
#             room's bare JID and <x muc#user><invite from=.../> names who
#             asked -- the room's word (relayed 1);
#   direct    XEP-0249: <x jabber:x:conference jid=.../> from the inviter.
# A relayed one often carries both; the mediated reading wins, since the
# direct element's sender there is the room. `inviter` is a bare JID, ""
# when the room does not say or names the inviter by occupant JID (7.8.2
# allows that; its bare JID is the room's own). `decline_to` is the address
# a decline names, the inviter as the room gave it: the occupant JID kept
# whole, a real JID bare (muc decline_invite).
proc ParseInvite {msgNode} {
    set from [xsearch $msgNode -get @from]
    # Neither kind is a room's traffic: an occupant posting one to the room
    # invites nobody in particular, and its sender is the room's bare JID.
    if {![jid valid $from] || [xsearch $msgNode -get @type] eq "groupchat"} { return "" }
    set mucX [lindex [xsearch $msgNode x -ns http://jabber.org/protocol/muc#user] 0]
    set inviteNode [expr {$mucX eq "" ? "" : [lindex [xsearch $mucX invite] 0]}]
    if {$inviteNode ne "" && [jid resource $from] eq ""} {
        set room $from
        set inviter [xsearch $inviteNode -get @from]
        set reason [xsearch $inviteNode reason -get body]
        set password [xsearch $mucX password -get body]
        set relayed 1
    } else {
        set confX [lindex [xsearch $msgNode x -ns jabber:x:conference] 0]
        if {$confX eq ""} { return "" }
        # The sender's word, no server's.
        if {[catch {::tacky::InvitedRoom [xsearch $confX -get @jid]} room]
                || [jid resource [xsearch $confX -get @jid]] ne ""} { return "" }
        set inviter $from
        set reason [xsearch $confX -get @reason]
        set password [xsearch $confX -get @password]
        set relayed 0
    }
    if {![jid valid $room] || [jid username $room] eq ""
            || [jid resource $room] ne "" || [jid query $room] ne ""} { return "" }
    set declineTo ""
    if {[jid valid $inviter]} {
        set bare [jid norm [jid bare $inviter]]
        if {$relayed && $bare eq [jid norm $room] && [jid resource $inviter] ne ""} {
            # An occupant of the room: a decline to the room's bare JID
            # would be addressed to the room itself and reach nobody.
            set declineTo [jid norm $inviter]
            set inviter ""
        } else {
            set inviter $bare
            set declineTo $bare
        }
    } else {
        set inviter ""
    }
    dict create kind room room [jid norm $room] inviter $inviter \
        reason $reason password $password relayed $relayed decline_to $declineTo
}

# The text of an invite's row, whatever body it came with,
# worded like the bodies servers put on the ones they relay, without what
# they add (a room password). Ours (ownId set) names no inviter.
proc InviteBody {invite ownId} {
    set room [dict get $invite room]
    set inviter [dict get $invite inviter]
    if {$ownId ne "" || $inviter eq ""} {
        return "Invitation to the room $room"
    }
    return "$inviter invites you to the room $room"
}

# A room invite's stanza as it is kept (raw_xml, the XML view):
# as it came, but for the room's password -- a XEP-0249 <x/>'s password
# attribute, a mediated invite's <password/> and, where a server wrote it
# into the body (ejabberd: "..., the password is 'P'"), its words there --
# each "[hidden]". The password to join by stays in the row's invite.
proc RedactInvitePassword {node password} {
    set hidden {[hidden]}
    set kids {}
    foreach c [dict getdef $node children {}] {
        set tag [dict get $c tag]
        set ns [dict get $c ns]
        if {$tag eq "x" && $ns eq "jabber:x:conference"} {
            set attrs [dict getdef $c attrs {}]
            if {[dict getdef $attrs password ""] ne ""} {
                dict set attrs password $hidden
                dict set c attrs $attrs
            }
        } elseif {$tag eq "x" && $ns eq "http://jabber.org/protocol/muc#user"} {
            set inner {}
            foreach g [dict getdef $c children {}] {
                if {[dict get $g tag] eq "password" && [dict getdef $g body ""] ne ""} {
                    dict set g body $hidden
                }
                lappend inner $g
            }
            dict set c children $inner
        } elseif {$tag eq "body" && $password ne ""} {
            dict set c body [string map [list $password $hidden] [dict getdef $c body ""]]
        }
        lappend kids $c
    }
    dict set node children $kids
    return $node
}
