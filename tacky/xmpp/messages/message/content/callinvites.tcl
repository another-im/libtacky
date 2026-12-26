# XEP-0482 Call Invites: a group call's, a voice channel's and a one-to-one
# call's; and the links of the meetings XEP-0483 puts in the same element.

# An XEP-0482 invite to a Muji call (urn:xmpp:call-invites:0 <invite> with
# a <muji room/>), as {kind call room R id I video 0|1}, or "". An invite
# to a direct Jingle session is a one-to-one call's, not ours.
proc ParseCallInvite {msgNode} {
    set inv [lindex [xsearch $msgNode invite -ns urn:xmpp:call-invites:0] 0]
    if {$inv eq ""} { return "" }
    set video [expr {[xsearch $inv -get @video] in {true 1}}]
    # "Come to voice": a MUX voice channel's <voice channel/>
    # (the MUX service's mux-voice-0), a call row naming the channel with
    # `voice` 1, joined through muxvoice (groupcall join).
    set ch [xsearch $inv voice -ns https://ns.another.im/mux/voice/0 -get @channel]
    if {$ch ne ""} {
        set raw $ch
        if {[catch {::tacky::InvitedRoom $raw} ch] || [jid resource $raw] ne "" || [jid username $ch] eq ""} { return "" }
        return [dict create kind call room $ch id [xsearch $inv -get @id] \
            video $video voice 1]
    }
    set room [xsearch $inv muji -ns urn:xmpp:jingle:muji:0 -get @room]
    if {$room eq ""} {
        # An invite to a direct Jingle session (XEP-0482
        # section 3.2.1): <jingle sid/> and the JID the session-initiate
        # will come from, the sender when it names none. A 1:1 call, with
        # no room; its sid what the session will carry (calls OnInviteRing).
        set jn [lindex [xsearch $inv jingle -ns urn:xmpp:call-invites:0] 0]
        if {$jn eq ""} { return "" }
        set sid [xsearch $jn -get @sid]
        if {![regexp {^[A-Za-z0-9._~:@+=/-]{1,128}$} $sid]} { return "" }
        set peer [xsearch $jn -get @jid]
        if {$peer ne "" && [jid resource $peer] eq ""} { return "" }
        set from [xsearch $msgNode -get @from]
        if {$peer eq ""} { set peer $from }
        if {$peer eq "" || ![jid valid $peer]} { return "" }
        # The jid is the inviter's word: only one of the inviter's own
        # resources is taken, so the session's peer is the account the
        # stranger rule judged and <Incoming> names. An
        # invite naming another account is no call invite.
        if {$from eq "" || ![jid valid $from] || ![jid matches-bare $peer $from]} { return "" }
        return [dict create kind call room "" id [xsearch $inv -get @id] \
            video $video sid $sid peer $peer jingle_jid [xsearch $jn -get @jid]]
    }
    if {[catch {::tacky::InvitedRoom $room} room] || [jid username $room] eq ""} { return "" }
    dict create kind call room $room id [xsearch $inv -get @id] \
        video $video
}

proc CallBody {call own} {
    set what [expr {[dict get $call video] ? "video call" : "call"}]
    if {[dict getdef $call room ""] eq ""} {
        # A direct Jingle session's invite: no group.
        return [expr {$own ? "You started a $what" : [string totitle $what 0 0]}]
    }
    return [expr {$own ? "You started a group $what" : "Group $what"}]
}

# The links of the message's XEP-0483 meeting invitations, as a dict's keys.
proc MeetingUris {msgNode} {
    set out [dict create]
    foreach uri [xsearch $msgNode invite -ns urn:xmpp:call-invites:0 \
            external -ns urn:xmpp:call-invites:0 -gather @uri] { dict set out $uri 1 }
    return $out
}
