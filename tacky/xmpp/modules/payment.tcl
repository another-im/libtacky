if 0 {
    tacky_payment - XEP-0518 Payment Required. Reserved in the wire API at
    0.9.9-alpha6; nothing is implemented. The XEP is Experimental.

    What it will do: a service (a room charging an entry fee, a bot charging
    per message, a server asking an anti-spam deposit or a registration
    cost) answers a presence, message or IQ with an error of type auth
    carrying <payment-required xmlns='urn:xmpp:payment:0' reason retry-after/>
    and an <invoice session expires purpose> of <option label proof>URI</option>
    entries (each with an optional <qr/> payload). The refused stanza is
    held under the invoice's session and the host is told (<InvoiceRequired>);
    the user pays out of band through one option's URI, and `pay` retries
    the held stanza with <payment session><proof type>...</proof></payment>.
    A payment still settling answers type wait, reason payment-pending
    (<PaymentPending>, retried after retry-after); a <receipt session
    reference settled/> is announced (<Receipt>). `get_invoice` asks a
    service for an invoice before anything is refused (<get-invoice service
    target/>, an IQ get). Disco: urn:xmpp:payment:0,
    urn:xmpp:payment:0#invoice-request, urn:xmpp:payment:0#receipt.

    Tacky API (every method answers the error
    "not implemented: payment <method> (XEP-0518; reserved in the API at 0.9.9-alpha6)"
    through -onerror, or <MethodError> without one):
        tacky payment invoices -acc $acc                         -> list of Invoice
        tacky payment get_invoice -acc $acc -jid $entity -service $service ?-target $jid?
                                                                 -> Invoice
        tacky payment pay -acc $acc -session $s -proof_type $t -proof $token
        tacky payment dismiss -acc $acc -session $s

    Events (reserved; never emitted yet):
        tacky listen payment <InvoiceRequired> ;# -acc -session -purpose -expires -options -kind -target -reason -retry_after
        tacky listen payment <PaymentPending>  ;# -acc -session -retry_after
        tacky listen payment <Receipt>         ;# -acc -session -reference -settled

    A stub sends nothing, holds no stanza and advertises no disco feature.
}

snit::type tacky_payment {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod invoices {args} {
        tacky_not_implemented "payment invoices" XEP-0518
    }

    tackymethod get_invoice {args} {
        tacky_not_implemented "payment get_invoice" XEP-0518
    }

    tackymethod pay {args} {
        tacky_not_implemented "payment pay" XEP-0518
    }

    tackymethod dismiss {args} {
        tacky_not_implemented "payment dismiss" XEP-0518
    }
}
