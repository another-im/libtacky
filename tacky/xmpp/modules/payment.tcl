if 0 {
    tacky_payment - XEP-0518 Payment Required (0.1.0, Experimental), as the
    payer, since 1.2.0 (reserved in the wire API at 0.9.9-alpha6, a
    skeleton in 1.1.6).

    A service that charges (a room's entry fee, a bot's per-message
    charge, an anti-spam deposit, a registration cost) answers a message,
    presence or IQ of ours with an error of type auth carrying
    <payment-required xmlns='urn:xmpp:payment:0'/> and an <invoice/> of
    payment options. client.tcl hands every error stanza and every message
    carrying a <receipt/> here (Observe) before its own handling, which
    goes on as before (a refused message's row fails with fail_reason
    payment-required, a refused join is the room's error); and every
    stanza we write passes through Outgoing, which keeps the last
    SENT_KEEP of them (in memory only) so a refusal finds what it refused:
    by its id (message, iq) or its to (presence).

    The invoice is held under its session (at most MAX_INVOICES) with the
    stanza it refused and told as <InvoiceRequired>; the user pays out of
    band through one option's URI (Tacky never opens or parses it), and
    `pay` retries the stanza carrying <payment session><proof type/></payment>:
    a message row of ours through `message resend` (back to pending, the
    same id), a room join through `muc join` again, anything else (another
    presence, an IQ) written again as it went. An invoice `get_invoice`
    asked for refused nothing: `pay` arms it for the next message or
    available presence we send to its target (a join, a first message
    with a body or an encrypted payload: never a chat state, receipt or
    marker ahead of it). A retry answered type wait, reason
    payment-pending, is <PaymentPending> and goes again by itself after
    retry-after seconds (RETRY_MIN to RETRY_MAX), PENDING_MAX times
    running at most, then is <InvoiceRequired> again with that reason, for
    the user to `pay` again or dismiss; one refused again (verification-failed,
    payment-expired, ...) is <InvoiceRequired> again with the reason, under
    the new invoice when the service sent one; a <receipt/> naming a paid
    session, from the entity that issued it, is <Receipt> and ends it.
    Nothing is paid or retried unasked (XEP-0518 Client Behavior): only
    `pay` sends a proof. We advertise urn:xmpp:payment:0.

    Missing (WIP): invoices live in memory (a restart forgets them); an
    IQ's retry is written again and its answer reaches no caller (only a
    second refusal is seen); XEP-0158's payment field in a CAPTCHA form is
    not read; invoices are not kept per language (xml:lang).

    Tacky API:
        tacky payment invoices -acc $acc                         -> list of Invoice
        tacky payment get_invoice -acc $acc -jid $entity -service $service ?-target $jid?
                                                                 -> Invoice
        tacky payment pay -acc $acc -session $s ?-proof_type $t? ?-proof $token?
        tacky payment dismiss -acc $acc -session $s

    Events:
        payment <InvoiceRequired> -session -purpose -expires -options -kind -target -reason -retry_after
        payment <PaymentPending>  -session -retry_after
        payment <Receipt>         -session -reference -settled

    The wire forms, pure procs over nodes (since 1.1.6):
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
                                      a retried stanza carries (no <proof/>
                                      when proof_type is "")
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
    if {$proofType ne ""} {
        dict lappend p children [j proof -ns $NS -type $proofType -body $proof]
    }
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
    variable client

    # The stanzas we wrote, newest last: {kind id to stanza} each, at most
    # SENT_KEEP of them.
    variable Sent {}
    # session -> the held invoice: Invoice's fields (from kind target
    # session expires purpose description options) and reason,
    # retry_after, stanza (what it refused, "" for get_invoice's), state
    # held|paid, at (when it was held or paid, seconds).
    variable Invoices {}
    # One-shot payments for the next stanza out: {kind key node} each, kind
    # message (key its id), presence (key its full to) or any (key a bare
    # JID: get_invoice's target; the next message or available presence to
    # it, never an IQ such as a room's disco#info before a join).
    variable Armed {}
    # session -> the after id of a pending retry.
    variable Retries {}

    # Each kept stanza is the wire form, a file share or a ciphertext up to
    # the stream's bound: few are kept.
    typevariable SENT_KEEP 32
    typevariable MAX_INVOICES 32
    typevariable RETRY_MIN 5
    typevariable RETRY_MAX 86400
    # A paid session answered payment-pending this many times running is
    # held for the user again instead of retried once more.
    typevariable PENDING_MAX 8
    # A paid invoice no receipt or refusal followed is forgotten after this.
    typevariable PAID_KEEP 86400

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client caps addFeature $::payreq::NS
    }

    destructor {
        dict for {s id} $Retries { after cancel $id }
    }

    # --- the client's hooks ------------------------------------------------

    # A message the user wrote (a body or an encrypted payload), as
    # client.tcl's CarriesContent: a chat state, receipt or marker to the
    # target goes before the first message and must not spend the payment.
    proc CarriesContent {stanza} {
        foreach c [dict getdef $stanza children {}] {
            if {[dict get $c tag] in {body encrypted}} { return 1 }
        }
        return 0
    }

    # Every stanza we write (client.tcl write): kept for a refusal to find,
    # and given a payment armed for it. Answers the stanza to write.
    method Outgoing {stanza} {
        set kind [dict get $stanza tag]
        if {$kind ni {message presence iq}} { return $stanza }
        set attrs [dict get $stanza attrs]
        set to [dict getdef $attrs to ""]
        if {[llength $Armed]} {
            set i 0
            foreach a $Armed {
                lassign $a akind key node
                if {($akind eq $kind && $kind eq "message" && $key eq [dict getdef $attrs id ""])
                        || ($akind eq $kind && $kind eq "presence" && $to ne ""
                            && [jid norm $to] eq $key)
                        || ($akind eq "any" && $kind ne "iq" && $to ne ""
                            && [jid norm [jid bare $to]] eq $key
                            && [dict getdef $attrs type ""] ni {error result}
                            && ($kind ne "presence" || [dict getdef $attrs type ""] eq "")
                            && ($kind ne "message" || [CarriesContent $stanza]))} {
                    if {[xsearch $stanza payment -ns $::payreq::NS] eq ""} {
                        dict lappend stanza children $node
                    }
                    set Armed [lreplace $Armed $i $i]
                    break
                }
                incr i
            }
        }
        if {$to ne "" && [dict getdef $attrs type ""] ni {error result}} {
            lappend Sent [list $kind [dict getdef $attrs id ""] $to $stanza]
            if {[llength $Sent] > $SENT_KEEP} { set Sent [lrange $Sent end-[expr {$SENT_KEEP - 1}] end] }
        }
        return $stanza
    }

    # Every error stanza and every message with a <receipt/> (client.tcl
    # HandleStanza), before its own handling, which goes on whatever this
    # does.
    method Observe {stanza} {
        set type [dict getdef [dict get $stanza attrs] type ""]
        if {$type eq "error"} {
            set req [payreq::required $stanza]
            if {$req ne ""} { $self OnRefused $stanza $req }
            return
        }
        if {[dict get $stanza tag] eq "message"} {
            foreach c [dict getdef $stanza children {}] {
                set r [payreq::receipt $c]
                if {$r ne ""} { $self OnReceipt $stanza $r }
            }
        }
    }

    # What we sent that $stanza (an error) answers: by its id for a message
    # or an IQ, from the entity we sent it to; for a presence, the newest to
    # the same JID (a presence error need not echo our id). "" when none.
    method Refused {stanza} {
        set kind [dict get $stanza tag]
        set attrs [dict get $stanza attrs]
        set id [dict getdef $attrs id ""]
        set from [dict getdef $attrs from ""]
        set fromBare [expr {$from eq "" ? "" : [jid norm [jid bare $from]]}]
        set ours [jid norm [jid bare [$client cget -jid]]]
        foreach s [lreverse $Sent] {
            lassign $s skind sid sto sstanza
            if {$skind ne $kind} continue
            set toBare [jid norm [jid bare $sto]]
            # An error from our own server (no from, or its domain, or our
            # bare JID) may answer anything we sent; else it must come from
            # where it went.
            set fromOk [expr {$fromBare eq "" || $fromBare eq $toBare
                || $fromBare eq $ours || $fromBare eq [jid domain $ours]}]
            if {!$fromOk} continue
            if {$kind eq "presence"} {
                if {$id ne "" && $sid ne "" && $id ne $sid} continue
                return $s
            }
            if {$id ne "" && $id eq $sid} { return $s }
        }
        return ""
    }

    method OnRefused {stanza req} {
        # Only a refusal of something we sent: an error naming nothing of
        # ours is anyone's to forge, and would ask the user to pay for it.
        set sent [$self Refused $stanza]
        if {$sent eq ""} {
            jlog debug "payment: a payment error answering nothing we sent ignored"
            return
        }
        lassign $sent - - target sentStanza
        set from [dict getdef [dict get $stanza attrs] from ""]
        if {$from eq ""} { set from [jid domain [jid bare [$client cget -jid]]] }
        set paid ""
        set p [lindex [xsearch $sentStanza payment -ns $::payreq::NS] 0]
        if {$p ne ""} { set paid [xsearch $p -get @session] }
        # The answer to a retry of ours, while it is paid (one held again
        # waits for the user's `pay`, whatever a late answer says).
        if {$paid ne "" && [dict exists $Invoices $paid]
                && [dict get $Invoices $paid state] eq "paid"} {
            set inv [dict get $Invoices $paid]
            if {[dict get $req type] eq "wait" && [dict get $req reason] eq "payment-pending"
                    && [dict getdef $inv pending 0] < $PENDING_MAX} {
                set after [dict get $req retry_after]
                dict set Invoices $paid pending [expr {[dict getdef $inv pending 0] + 1}]
                $client emit payment <PaymentPending> -session $paid -retry_after $after
                $self ScheduleRetry $paid $sentStanza $after
                return
            }
            # Past PENDING_MAX the session is held again (reason
            # payment-pending) for the user to retry with `pay` or dismiss:
            # a service answering payment-pending forever does not make us
            # write the stanza every RETRY_MIN seconds for good.
            set new [dict get $req invoice]
            dict unset Invoices $paid
            if {$new eq ""} {
                # Refused with no fresh invoice: the old one is held again,
                # with the reason, for the user to pay or dismiss.
                set new [dict filter $inv key session expires purpose description options]
            }
            $self Hold $new $from [dict get $inv kind] [dict get $inv target] \
                $req [dict get $inv stanza]
            return
        }
        set inv [dict get $req invoice]
        if {$inv eq ""} {
            jlog debug "payment: $from asked a payment and sent no invoice"
            return
        }
        if {[llength [dict get $inv options]] == 0} {
            jlog debug "payment: an invoice of $from with no option ignored"
            return
        }
        $self Hold $inv $from [dict get $stanza tag] $target $req $sentStanza
    }

    method Hold {inv from kind target req stanza} {
        set session [dict get $inv session]
        set held [dict merge $inv [dict create from [jid norm [jid bare $from]] kind $kind \
            target $target reason [dict get $req reason] retry_after [dict get $req retry_after] \
            stanza $stanza state held at [clock seconds]]]
        if {[dict get $held reason] eq ""} { dict set held reason payment-required }
        dict set Invoices $session $held
        $self Trim 0
        $client emit payment <InvoiceRequired> -session $session \
            -purpose [dict get $held purpose] -expires [dict get $held expires] \
            -options [dict get $held options] -kind $kind -target $target \
            -reason [dict get $held reason] -retry_after [dict get $held retry_after]
    }

    # Lapsed invoices ($lapsed) and paid ones past PAID_KEEP go; then the
    # oldest past MAX_INVOICES. One just held stays even when lapsed, for
    # `pay` to say so.
    method Trim {{lapsed 1}} {
        set now [clock seconds]
        dict for {s inv} $Invoices {
            set exp [dict get $inv expires]
            if {($lapsed && $exp > 0 && $exp < $now && [dict get $inv state] eq "held")
                    || ([dict get $inv state] eq "paid" && $now - [dict get $inv at] > $PAID_KEEP)} {
                dict unset Invoices $s
            }
        }
        while {[dict size $Invoices] > $MAX_INVOICES} {
            set Invoices [dict remove $Invoices [lindex [dict keys $Invoices] 0]]
        }
    }

    method OnReceipt {stanza r} {
        set s [dict get $r session]
        if {![dict exists $Invoices $s]} return
        set inv [dict get $Invoices $s]
        set from [dict getdef [dict get $stanza attrs] from ""]
        if {$from eq "" || [jid norm [jid bare $from]] ne [dict get $inv from]} {
            jlog debug "payment: a receipt for $s from $from, not its issuer, ignored"
            return
        }
        dict unset Invoices $s
        $self CancelRetry $s
        $client emit payment <Receipt> -session $s -reference [dict get $r reference] \
            -settled [dict get $r settled]
    }

    method ScheduleRetry {session stanza after} {
        if {![string is entier -strict $after]} { set after 0 }
        set after [expr {min(max($after, $RETRY_MIN), $RETRY_MAX)}]
        $self CancelRetry $session
        dict set Retries $session [after [expr {$after * 1000}] [mymethod Retry $session $stanza]]
    }

    method CancelRetry {session} {
        if {[dict exists $Retries $session]} {
            after cancel [dict get $Retries $session]
            dict unset Retries $session
        }
    }

    method Retry {session stanza} {
        dict unset Retries $session
        if {![dict exists $Invoices $session]} return
        $self Resend [dict get $Invoices $session] \
            [lindex [xsearch $stanza payment -ns $::payreq::NS] 0]
    }

    # Send the refused stanza of $inv again carrying $node (its <payment/>).
    method Resend {inv node} {
        set stanza [dict get $inv stanza]
        set to [dict getdef [dict get $stanza attrs] to ""]
        switch -- [dict get $inv kind] {
            message {
                set id [dict getdef [dict get $stanza attrs] id ""]
                set type [dict getdef [dict get $stanza attrs] type ""]
                set chat [expr {$type eq "groupchat" ? "[jid norm [jid bare $to]]?join"
                    : [$client message PeerChat $to $stanza]}]
                set row ""
                if {$id ne ""} {
                    catch {set row [$client message messagestore rowByOwnId $chat $id]}
                }
                if {$row ne ""} {
                    lappend Armed [list message $id $node]
                    $client message resend -chat $chat -timestamp [dict get $row timestamp]
                    return
                }
            }
            presence {
                if {[xsearch $stanza x -ns http://jabber.org/protocol/muc] ne ""
                        && [jid resource $to] ne ""} {
                    lappend Armed [list presence [jid norm $to] $node]
                    $client muc join -jid [jid bare $to] -nick [jid resource $to]
                    return
                }
            }
        }
        set out $stanza
        set out [dict replace $out children [lmap c [dict getdef $out children {}] {
            if {[dict get $c tag] eq "payment" && [dict get $c ns] eq $::payreq::NS} continue
            set c
        }]]
        dict lappend out children $node
        $client write $out
    }

    # --- the wire API ----------------------------------------------------

    method InvoiceDict {inv} {
        dict create session [dict get $inv session] from [dict get $inv from] \
            kind [dict get $inv kind] target [dict get $inv target] \
            expires [dict get $inv expires] purpose [dict get $inv purpose] \
            description [dict get $inv description] options [dict get $inv options]
    }

    tackymethod invoices {args} {
        $self Trim
        set out {}
        dict for {s inv} $Invoices {
            if {[dict get $inv state] eq "held"} { lappend out [$self InvoiceDict $inv] }
        }
        return $out
    }

    method get_invoice {args} {
        set opts [dict merge {-target "" -command "" -onerror ""} $args]
        dict set opts -onerror [tacky_onerror $client payment get_invoice \
                [dict get $opts -command] [dict get $opts -onerror]]
        set jid [dict get $opts -jid]
        if {![jid valid $jid]} { error "payment get_invoice: no JID: $jid" }
        set service [string trim [dict get $opts -service]]
        if {$service eq ""} { error "payment get_invoice: -service is required" }
        set target [dict get $opts -target]
        if {$target ne "" && ![jid valid $target]} { error "payment get_invoice: no JID: $target" }
        # Only to an entity that says it takes the request (XEP-0518 4.4):
        # its disco#info first, shared with the other modules that ask.
        ::tacky::disco::ask $client $jid [mymethod OnInvoiceDisco $jid $service $target \
            [dict get $opts -command] [dict get $opts -onerror]]
        return
    }

    method OnInvoiceDisco {jid service target command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {$onerror ne ""} { {*}$onerror [stanza_error_text $stanza] }
            return
        }
        set features [xsearch $stanza query feature -gather @var]
        if {"$::payreq::NS#invoice-request" ni $features} {
            if {$onerror ne ""} { {*}$onerror "the entity takes no invoice requests" }
            return
        }
        $client iq request -type get -to $jid -payload [payreq::get_invoice $service $target] \
            -command [mymethod OnInvoice $jid $target $command $onerror]
    }

    method OnInvoice {jid target command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {$onerror ne ""} { {*}$onerror [stanza_error_text $stanza] }
            return
        }
        set inv ""
        foreach c [dict getdef $stanza children {}] {
            set inv [payreq::invoice $c]
            if {$inv ne ""} break
        }
        if {$inv eq "" || [llength [dict get $inv options]] == 0} {
            if {$onerror ne ""} { {*}$onerror "the service answered no invoice" }
            return
        }
        set from [xsearch $stanza -get @from]
        if {$from eq ""} { set from $jid }
        set held [dict merge $inv [dict create from [jid norm [jid bare $from]] kind "" \
            target [expr {$target ne "" ? $target : $jid}] reason "" retry_after 0 \
            stanza "" state held at [clock seconds]]]
        dict set Invoices [dict get $inv session] $held
        $self Trim 0
        if {$command ne ""} { {*}$command [$self InvoiceDict $held] }
    }

    tackymethod pay {args} {
        set opts [dict merge {-proof_type "" -proof ""} $args]
        set session [dict get $opts -session]
        if {![dict exists $Invoices $session] || [dict get $Invoices $session state] ne "held"} {
            error "payment pay: no invoice held under $session"
        }
        set inv [dict get $Invoices $session]
        if {[dict get $inv expires] > 0 && [dict get $inv expires] < [clock seconds]} {
            dict unset Invoices $session
            error "payment pay: the invoice $session has expired; ask for a fresh one"
        }
        set node [payreq::payment $session [dict get $opts -proof_type] [dict get $opts -proof]]
        dict set inv state paid
        dict set inv at [clock seconds]
        dict set Invoices $session $inv
        if {[dict get $inv stanza] eq ""} {
            # Asked for ahead (get_invoice): the next stanza to its target
            # carries the payment.
            lappend Armed [list any [jid norm [jid bare [dict get $inv target]]] $node]
            return ""
        }
        $self Resend $inv $node
        return ""
    }

    tackymethod dismiss {args} {
        set session [dict get $args -session]
        $self CancelRetry $session
        dict unset Invoices $session
        set Armed [lmap a $Armed {
            if {[xsearch [lindex $a 2] -get @session] eq $session} continue
            set a
        }]
        return ""
    }
}
