if 0 {
    tacky_mux_memberevents - a MUX room's own word on who joined, left or took
    another nick, as the notice it makes: the mux module's part `memberevents`.

    The face:
      Notice EVENT ROOM STANZA   the notice dict of a room message's <event/>;
                                 {own 1} for one of ours, "" for none
}

tacky::type tacky_mux_memberevents {
    option -client -readonly yes
    option -mux -readonly yes

    variable client
    variable mux

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set mux $options(-mux)
    }

    # A MUX room (mux.tcl IsMuxRoom: its disco#info advertises
    # https://ns.another.im/mux/0 and names the JID its own room) keeps
    # who joined, left or took another nick as a groupchat message in its
    # lobby's archive, from the member's occupant JID, with no body and
    # an <event xmlns='https://ns.another.im/mux/0' type='joined|left|nick'/>
    # (the service's members.tcl; `nick` carries the old one in
    # <previous/>), sent live on MUC/Sub's system node and to the lobby's
    # occupants. The service refuses that element in any member's stanza
    # (its FORBIDDEN_NS), so in a MUX room's own chat it is the service's
    # word; anywhere else, or beside a body, it is a member's message and
    # nothing of the kind. The membership notice it makes (muc_membership,
    # joined, left or renamed) is a row with the event's stanza-id, so the
    # live copy and the archive's are one. Our own is none: the host shows
    # our own join its own way.
    #
    # Answers "" for a stanza that is no such event, {own 1} for one of
    # ours, else the notice dict.
    method Notice {ev roomJid stanza} {
        if {[xsearch $stanza -get @type] ne "groupchat"} { return "" }
        if {[catch {jid norm [jid bare $roomJid]} roomJid]} { return "" }
        set from [xsearch $stanza -get @from]
        if {![jid valid $from] || [jid norm [jid bare $from]] ne $roomJid} { return "" }
        set nick [jid resource $from]
        if {$nick eq ""} { return "" }
        if {![$mux IsMuxRoom $roomJid]} { return "" }
        switch -- [xsearch $ev -get @type] {
            joined { set kind joined }
            left { set kind left }
            nick { set kind renamed }
            default { return "" }
        }
        set occ [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        set real [$client muc SenderRealJid $roomJid $nick $occ]
        if {$occ ne ""} {
            set mine {}
            catch {lappend mine [$mux OwnOccupantId $roomJid]}
            catch {lappend mine [$client muc my_occupant_id -jid $roomJid]}
            if {$occ in $mine} { return [dict create own 1] }
        }
        if {$real ne "" && [$client muc IsOwn $real]} { return [dict create own 1] }
        if {$kind eq "renamed"} {
            # The member's occupant JID is the new nick; the old one is
            # the service's <previous/>. Named by the nicks alone.
            set old [string trim [xsearch $ev previous -ns https://ns.another.im/mux/0 -get body]]
            if {$old eq "" || $old eq $nick} { return "" }
            return [dict create type muc_membership kind renamed nick $old jid $real new_nick $nick]
        }
        set notice [dict create type muc_membership kind $kind nick $nick jid $real]
        set name [$client muc AbsentName $real $nick]
        if {$name ne ""} { dict set notice name $name }
        return $notice
    }
}
