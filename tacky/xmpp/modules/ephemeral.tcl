if 0 {
    tacky_ephemeral - XEP-0466 Ephemeral Messages. RESERVED: not implemented.

    The API is reserved at 0.9.9-alpha6 (reserved.tcl); every method answers
    "not implemented: ephemeral <method> (XEP-0466; reserved in the API at
    0.9.9-alpha6)" and does nothing else. No disco feature is advertised.

    What it will do: keep a per-chat disappearing-messages timer, agreed
    with the peer (or the room) as XEP-0466 describes; a message sent while
    a timer runs carries its expiry, and a row whose expiry passes is
    deleted here and announced as `message <Expired>`. The message row's
    `expires_at` field is reserved for that stamp and left unset today.

    Tacky API:
        tacky ephemeral set_timer -acc $acc -jid $chat -seconds $n
            n seconds after it is sent (or read), a message disappears;
            0 turns the timer off.
        tacky ephemeral get_timer -acc $acc -jid $chat
            -> the chat's timer in seconds, 0 for off

    Events (reserved; nothing emits them yet):
        ephemeral <TimerChanged>  -jid $chat -seconds $n -by $who
        message <Expired>         -jid $chat -id $id

    The skeleton (since 1.1.6), XEP-0466 version 0.1.0 (2022-05-17): the
    wire form as pure procs over message nodes, called by nothing yet.
        ephemeral::node seconds      -> <ephemeral xmlns='urn:xmpp:ephemeral:0'
                                        timer='seconds'/>
        ephemeral::parse msgNode     -> the timer in seconds of the message's
                                        <ephemeral/>, "" when it has none or
                                        its timer is not an xs:unsignedInt
        ephemeral::negotiation msgNode
                                     -> 1 when the message is an implicit
                                        timer negotiation (an <ephemeral/> and
                                        no <body/>, section 3.2), else 0
    The opt-out <i-want-out/> of section 3.3 has no namespace in the spec
    (a TODO there) and is neither built nor read.
}

namespace eval ephemeral {
    variable NS urn:xmpp:ephemeral:0
    # xs:unsignedInt's upper bound.
    variable MAX_TIMER 4294967295
}

# The <ephemeral/> a message carries while a timer runs; SECONDS a
# non-negative integer no larger than an xs:unsignedInt.
proc ephemeral::node {seconds} {
    variable NS
    variable MAX_TIMER
    if {![string is entier -strict $seconds] || $seconds < 0 || $seconds > $MAX_TIMER} {
        error "ephemeral timer must be an unsigned int: $seconds"
    }
    j ephemeral -ns $NS -timer [expr {$seconds}]
}

# The timer a message's <ephemeral/> names, "" when it has none (or one
# whose timer is missing or not an xs:unsignedInt).
proc ephemeral::parse {msgNode} {
    variable NS
    variable MAX_TIMER
    foreach child [dict getdef $msgNode children {}] {
        if {[dict get $child tag] ne "ephemeral" || [dict get $child ns] ne $NS} continue
        set t [dict getdef [dict get $child attrs] timer ""]
        if {![regexp {^[0-9]+$} $t] || $t > $MAX_TIMER} { return "" }
        return [expr {$t}]
    }
    return ""
}

# An implicit negotiation: a timer and no body (XEP-0466 3.2; it carries
# XEP-0334's <store/> so offline clients see it).
proc ephemeral::negotiation {msgNode} {
    if {[ephemeral::parse $msgNode] eq ""} { return 0 }
    foreach child [dict getdef $msgNode children {}] {
        if {[dict get $child tag] eq "body"} { return 0 }
    }
    return 1
}

snit::type tacky_ephemeral {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod set_timer {args} {
        tacky_not_implemented "ephemeral set_timer" XEP-0466
    }

    tackymethod get_timer {args} {
        tacky_not_implemented "ephemeral get_timer" XEP-0466
    }

    # Store hooks of the skeleton (since 1.1.6), empty and called by nothing:
    # where an implementation will read a received message's timer (keep the
    # chat's agreed timer, stamp the row's expires_at once it is displayed)
    # and drop a row whose expiry passed.
    method OnMessage {chat msgNode} {}
    method Expire {chat id} {}
}
