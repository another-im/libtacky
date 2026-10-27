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

    The skeleton (since 1.1.6), XEP-0518 version 0.1.0 (2026-08-25): the
    wire forms as pure procs over nodes, called by nothing yet.
        payreq::required stanza    -> what an error stanza's <payment-required/>
                                      says, {type auth|wait reason R
                                      retry_after S text T invoice I}, I the
                                      invoice's dict or ""; "" when the stanza
                                      is no payment error
        payreq::invoice node       -> an <invoice/> as {session S expires E
                                      purpose P description D options {O ..}},
                                      E seconds since the epoch (0 for none),
                                      each O {label L proof P uri U qr Q} (the
                                      fields of Invoice and PaymentOption);
                                      "" when node is no invoice or names no
                                      session
        payreq::invoice_node inv   -> the <invoice/> of such a dict
        payreq::payment session proof_type proof
                                   -> the <payment session><proof type/></payment>
                                      a retried stanza carries
        payreq::get_invoice service ?target?
                                   -> the <get-invoice service target/> of an IQ get
        payreq::receipt node       -> {session S reference R settled T} (a
                                      Receipt), "" when node is no receipt
}

namespace eval payreq {
    variable NS urn:xmpp:payment:0
    variable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    variable MAX_OPTIONS 16
}

# XEP-0082 DateTime as seconds, 0 for none or one that does not read.
proc payreq::Seconds {stamp} {
    set us [ParseTimestamp [string trim $stamp]]
    expr {$us eq "" ? 0 : $us / 1000000}
}

proc payreq::Child {node tag ns} {
    foreach c [dict getdef $node children {}] {
        if {[dict get $c tag] eq $tag && [dict get $c ns] eq $ns} { return $c }
    }
    return ""
}

proc payreq::invoice {node} {
    variable NS
    variable MAX_OPTIONS
    if {[dict get $node tag] ne "invoice" || [dict get $node ns] ne $NS} { return "" }
    set a [dict get $node attrs]
    set session [dict getdef $a session ""]
    if {$session eq ""} { return "" }
    set desc [Child $node description $NS]
    set inv [dict create session $session \
        expires [Seconds [dict getdef $a expires ""]] \
        purpose [dict getdef $a purpose ""] \
        description [expr {$desc eq "" ? "" : [string trim [dict get $desc body]]}] \
        options {}]
    foreach o [dict getdef $node children {}] {
        if {[dict get $o tag] ne "option" || [dict get $o ns] ne $NS} continue
        set qr [Child $o qr $NS]
        set oa [dict get $o attrs]
        dict lappend inv options [dict create label [dict getdef $oa label ""] \
            proof [dict getdef $oa proof ""] uri [string trim [dict get $o body]] \
            qr [expr {$qr eq "" ? "" : [dict get $qr body]}]]
        if {[llength [dict get $inv options]] >= $MAX_OPTIONS} break
    }
    return $inv
}

proc payreq::invoice_node {inv} {
    variable NS
    set node [j invoice -ns $NS -session [dict get $inv session]]
    if {[dict getdef $inv expires 0]} {
        dict set node attrs expires \
            [clock format [dict get $inv expires] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    }
    if {[dict getdef $inv purpose ""] ne ""} {
        dict set node attrs purpose [dict get $inv purpose]
    }
    if {[dict getdef $inv description ""] ne ""} {
        dict lappend node children [j description -ns $NS -body [dict get $inv description]]
    }
    foreach o [dict getdef $inv options {}] {
        set opt [j option -ns $NS -body [dict get $o uri]]
        foreach k {label proof} {
            if {[dict getdef $o $k ""] ne ""} { dict set opt attrs $k [dict get $o $k] }
        }
        if {[dict getdef $o qr ""] ne ""} {
            dict lappend opt children [j qr -ns $NS -body [dict get $o qr]]
        }
        dict lappend node children $opt
    }
    return $node
}

proc payreq::required {stanza} {
    variable NS
    variable NS_STANZAS
    if {[dict getdef [dict get $stanza attrs] type ""] ne "error"} { return "" }
    set err [Child $stanza error [dict get $stanza ns]]
    if {$err eq ""} { set err [Child $stanza error ""] }
    if {$err eq ""} { return "" }
    set pr [Child $err payment-required $NS]
    if {$pr eq ""} { return "" }
    set a [dict get $pr attrs]
    set retry [dict getdef $a retry-after ""]
    set text [Child $err text $NS_STANZAS]
    set inv [Child $err invoice $NS]
    dict create type [dict getdef [dict get $err attrs] type ""] \
        reason [dict getdef $a reason ""] \
        retry_after [expr {[string is digit -strict $retry] ? $retry : 0}] \
        text [expr {$text eq "" ? "" : [string trim [dict get $text body]]}] \
        invoice [expr {$inv eq "" ? "" : [payreq::invoice $inv]}]
}

proc payreq::payment {session proofType proof} {
    variable NS
    set p [j payment -ns $NS -session $session]
    dict lappend p children [j proof -ns $NS -type $proofType -body $proof]
    return $p
}

proc payreq::get_invoice {service {target ""}} {
    variable NS
    set g [j get-invoice -ns $NS -service $service]
    if {$target ne ""} { dict set g attrs target $target }
    return $g
}

proc payreq::receipt {node} {
    variable NS
    if {[dict get $node tag] ne "receipt" || [dict get $node ns] ne $NS} { return "" }
    set a [dict get $node attrs]
    if {[dict getdef $a session ""] eq ""} { return "" }
    dict create session [dict get $a session] reference [dict getdef $a reference ""] \
        settled [Seconds [dict getdef $a settled ""]]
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

    # Store hooks of the skeleton, empty and called by nothing: where an
    # implementation will hold a refused stanza under its invoice's session
    # (payreq::required on the bounce) and read a receipt off a message.
    method OnRefused {kind stanza} {}
    method OnReceipt {msgNode} {}
}
