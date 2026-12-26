# XEP-0424 Message Retraction, and XEP-0425 Moderated Message Retraction: the
# tombstone an archive keeps in a message's place.

# The tombstone an archive keeps in a retracted message's place, as
# {by B reason R stamp S} (S microseconds, "" when it gives none), or "":
# XEP-0424's <retracted xmlns='urn:xmpp:message-retract:1' stamp/>, with
# XEP-0425's <moderated by xmlns='urn:xmpp:message-moderate:1'/> and
# <reason/> inside for a room's moderation, and the legacy <moderated
# xmlns='urn:xmpp:message-moderate:0' by><retracted
# xmlns='urn:xmpp:message-retract:0'/><reason/></moderated>. The moderator
# and reason are a room's word alone (TombstoneModeration); a moderator
# that is no JID is none.
proc ArchiveTombstone {msgNode} {
    set by ""
    set reason ""
    set ret [lindex [xsearch $msgNode retracted -ns urn:xmpp:message-retract:1] 0]
    if {$ret ne ""} {
        set by [xsearch $ret moderated -ns urn:xmpp:message-moderate:1 -get @by]
        set reason [xsearch $ret reason -get body]
        set stamp [xsearch $ret -get @stamp]
    } else {
        set mod [lindex [xsearch $msgNode moderated -ns urn:xmpp:message-moderate:0] 0]
        if {$mod eq ""} { return "" }
        set old [lindex [xsearch $mod retracted -ns urn:xmpp:message-retract:0] 0]
        if {$old eq ""} { return "" }
        set by [xsearch $mod -get @by]
        set reason [xsearch $mod reason -get body]
        set stamp [xsearch $old -get @stamp]
    }
    if {$by ne "" && ![jid valid $by]} { set by "" }
    set us [expr {$stamp eq "" ? "" : [ParseTimestamp $stamp]}]
    dict create by [string range $by 0 3071] reason [string range $reason 0 1023] stamp $us
}

# {moderated_by reason} a tombstone leaves on the row: a room's word alone,
# as a live moderation's (ParseRetraction). A tombstone in a message's place
# keeps its author's room/nick as its from (Prosody's), which an occupant can
# send as well, so its moderator and reason are nobody's: the
# room's archived broadcast of the moderation, from the bare room JID, names
# them on the row (ApplyRetractVerdict fills a retracted row that names
# none). Only a tombstone from the bare room JID, moderated by one of the
# room's own occupants, names them itself. Nobody moderates a 1:1 or a PM.
proc TombstoneModeration {chatJid msgNode tomb} {
    if {![IsRoomChatJid $chatJid]} { return {"" ""} }
    set room [jid norm [regsub {\?join$} $chatJid {}]]
    set from [xsearch $msgNode -get @from]
    set by [dict get $tomb by]
    if {![jid valid $from] || [jid resource $from] ne "" || [jid norm $from] ne $room
            || $by eq "" || [jid norm [jid bare $by]] ne $room} {
        return {"" ""}
    }
    list $by [dict get $tomb reason]
}
