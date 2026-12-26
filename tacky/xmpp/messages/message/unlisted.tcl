if 0 {
    tacky_message_unlisted - events of rooms no list of our subscriptions
    names yet: the message module's part `unlisted`.

    MUC/Sub: a subscribed room's messages come to the account's archive as
    events. One of a channel made, or subscribed to from another device,
    while this one was away is read by the walk before the service has said
    what we are subscribed to. It waits here, in memory, until the service
    lists its room, and is let go when it lists its rooms without it; the
    room's own archive has it in any case.

      hold RESULT MESSAGE       1 when kept
      listed -jid ROOM ...      mucsub:<Subscribed>: filed, and told
      drop SERVICE ROOMS        the service's list: any other room of its goes

    Of the message module it asks RoomInfoFirst and CatchupPage.
}

tacky::type tacky_message_unlisted {
    option -client -readonly yes
    option -message -readonly yes

    variable client
    variable message

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
    }

    # The archive's id -> {room result}.
    variable Unlisted {}

    # Keeps the archived event $msgNode (in $resultNode) when it is a message
    # of a room we are not known to be subscribed to. UnlistedMax at most, a
    # quarter of that for rooms nothing here speaks for (mucsub Ask, which
    # also asks a service that no connect does).
    method hold {resultNode msgNode} {
        set from [xsearch $msgNode -get @from]
        if {![jid valid $from] || [jid resource $from] ne "" || [jid username $from] eq ""
                || ![llength [xsearch $msgNode event -ns http://jabber.org/protocol/pubsub#event \
                    items @node urn:xmpp:mucsub:nodes:messages]]} { return 0 }
        set room [jid norm $from]
        if {[catch {$client muc Subscribed $room} sub] || $sub} { return 0 }
        set ours [expr {![catch {$client mucsub Ask $room} known] && $known}]
        if {[dict size $Unlisted] >= ($ours ? $::tacky_message::UnlistedMax : $::tacky_message::UnlistedMax / 4)} { return 0 }
        dict set Unlisted [xsearch $resultNode -get @id] [list $room $resultNode]
        jlog debug "MAM: an event of $room, which our subscriptions do not list yet, is kept"
        return 1
    }

    # mucsub:<Subscribed>: what was kept of the room is filed as its page
    # would have, once its disco#info is in, and told as the walk tells it.
    method listed {args} {
        set room [dict get $args -jid]
        set nodes {}
        dict for {id held} $Unlisted {
            if {[lindex $held 0] ne $room} continue
            lappend nodes [lindex $held 1]
            dict unset Unlisted $id
        }
        if {[llength $nodes]} {
            $message RoomInfoFirst [mymethod File] [dict create messages $nodes complete 0]
        }
    }

    # The service $service has said which rooms we are subscribed to: of
    # any other room of its what was kept is not ours.
    method drop {service rooms} {
        dict for {id held} $Unlisted {
            set room [lindex $held 0]
            if {[jid domain $room] eq $service && $room ni $rooms} { dict unset Unlisted $id }
        }
    }

    method File {mamResult} {
        dict for {jid n} [lindex [$message CatchupPage $mamResult "" "" 0 "" 1] 0] {
            $client emit message <CatchupDone> -jid $jid -count $n
        }
    }
}
