if 0 {
    tacky_polls - polls in a chat. RESERVED: not implemented.

    No XEP covers polls; Tacky will carry them in a namespace of its own,
    urn:tacky:poll:0, with a plain-text body as the fallback a client
    without it shows. The API is reserved at 0.9.9-alpha6 (reserved.tcl);
    every method answers "not implemented: polls <method>
    (urn:tacky:poll:0; reserved in the API at 0.9.9-alpha6)" and does
    nothing else. No disco feature is advertised.

    What it will do: a poll is a message whose content type is `poll`
    (MessageContent.poll, a Poll); votes and the close are messages that
    name the poll's id, folded into it like reactions, and each change is
    announced as <Updated> with the whole poll.

    Tacky API:
        tacky polls send -acc $acc -jid $chat -question $q -options {a b ...} -multiple 0|1
            -> the poll message's id
        tacky polls vote -acc $acc -jid $chat -id $pollId -choices {0 2 ...}
            The option indexes chosen, replacing our earlier vote; empty
            withdraws it.
        tacky polls close -acc $acc -jid $chat -id $pollId
            Only the poll's author may close it.

    Events (reserved; nothing emits them yet):
        polls <Updated>  -jid $chat -poll $poll
}

snit::type tacky_polls {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod send {args} {
        tacky_not_implemented "polls send" urn:tacky:poll:0
    }

    tackymethod vote {args} {
        tacky_not_implemented "polls vote" urn:tacky:poll:0
    }

    tackymethod close {args} {
        tacky_not_implemented "polls close" urn:tacky:poll:0
    }

    # A poll changed: the whole poll, and its row's stamp.
    method Emit {chatJid ts poll} {
        $options(-client) emit polls <Updated> -jid $chatJid -timestamp $ts -poll $poll
    }
}
