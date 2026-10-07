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
}
