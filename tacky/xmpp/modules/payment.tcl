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
    payment-required, a refused join is the room's error; since 1.3.0 a
    refused IQ's caller waits for the paid retry instead, below); and every
    stanza we write passes through Outgoing, which keeps the last
    SENT_KEEP of them (in memory only) so a refusal finds what it refused:
    by its id (message, iq) or its to (presence).

    The invoice is held under its session (at most MAX_INVOICES, the oldest
    going first) with the stanza it refused and told as <InvoiceRequired>;
    the user pays out of band through one option's URI (Tacky never opens
    or parses it), and `pay` retries the stanza carrying
    <payment session><proof type/></payment>: a message row of ours
    through `message resend` (back to pending, the same id), a room join
    through `muc join` again, an IQ through iq.tcl again under its id (its
    one payload, the payment armed for it), anything else (another
    presence) written again as it went. An invoice `get_invoice` asked for
    refused nothing: `pay` arms it for the next message or available
    presence we send to its target (a join, a first message with a body or
    an encrypted payload: never a chat state, receipt or marker ahead of
    it). A retry answered type wait, reason payment-pending, is
    <PaymentPending> and goes again by itself after retry-after seconds
    (RETRY_MIN to RETRY_MAX), PENDING_MAX times running at most, then is
    <InvoiceRequired> again with that reason, for the user to `pay` again
    or dismiss; one refused again (verification-failed, payment-expired,
    ...) is <InvoiceRequired> again with the reason, under the new invoice
    when the service sent one; a <receipt/> naming a paid session, from the
    entity that issued it, is <Receipt> and ends it. Nothing is paid or
    retried unasked (XEP-0518 Client Behavior): only `pay` sends a proof.
    We advertise urn:xmpp:payment:0.

    Kept (since 1.3.0). Every held or paid invoice is written through to
    module_state (module payment, key inv/<session>: its fields, the
    refused stanza and the <payment/> as XML), read back at <Ready> or the
    first use (Load): a restart lists them again, `pay` takes them, and a
    pending retry is armed again for when it was due. The refused message's
    row (failed payment-required, message.tcl) is the user's handle on the
    same thing: an invoice whose row is gone or no longer failed so (sent
    again by hand, deleted) is dropped at the load. A lapsed invoice goes
    at the next look (Trim). What is not kept: Sent (a refusal after a
    restart names nothing we know) and Armed (a get_invoice payment not
    yet spent).

    An IQ's caller (since 1.3.0). A refusal of an IQ the host asked for
    (one sent while a host's call ran, iq.tcl -payable) that holds an
    invoice has iq.tcl withhold it from the request's handler (iq hold):
    the caller waits while the invoice is held, and the paid retry's
    answer -- result or error -- is its (OnIqAnswer); a retry refused
    again or answered payment-pending keeps it waiting. It waits no longer
    than its request's own timeout, which answers it with the refusal it
    was held on (the invoice stays for `pay`), and iq failAll and the iq
    module's end answer it the same; so do `dismiss`, a lapse or the bound.
    The library's own requests (disco, MAM paging, a room's disco#info) are
    never held: they hear the refusal at once, the invoice held beside it
    (FABLE-REVIEW M7). With nobody waiting (after a restart, an internal
    request, a caller answered at its timeout) the paid retry's result is
    <Receipt> (reference "", settled 0) and an error only logged.

    XEP-0158 (since 1.3.0, XEP-0518 §7). A CAPTCHA form with the field
    urn:xmpp:payment:0 and an <invoice/> beside its <x/> (captcha.tcl
    OfferPayment) is held as kind captcha under the challenge's id
    (<InvoiceRequired> -challenge), not kept in the store (a challenge
    lives on its stream). `pay` answers the form with the session in that
    field, its hidden fields and the <payment/> beside the form (captcha
    AnswerPaid); the challenge's other fields stay the host's, and its
    answer, cancel or expiry drops the invoice (ChallengeGone).

    Missing (WIP): invoices are not kept per language (xml:lang).

    Tacky API:
        tacky payment invoices -acc $acc                         -> list of Invoice
        tacky payment get_invoice -acc $acc -jid $entity -service $service ?-target $jid?
                                                                 -> Invoice
        tacky payment pay -acc $acc -session $s ?-proof_type $t? ?-proof $token?
        tacky payment dismiss -acc $acc -session $s

    Events:
        payment <InvoiceRequired> -session -purpose -expires -options -kind -target -reason -retry_after -challenge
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

tacky::type tacky_payment {
    option -client -readonly yes
    variable client

    # The stanzas we wrote, newest last: {kind id to stanza} each, at most
    # SENT_KEEP of them.
    variable Sent {}
    # session -> the held invoice: Invoice's fields (from kind target
    # session expires purpose description options challenge) and reason,
    # retry_after, stanza (what it refused, "" for get_invoice's and a
    # CAPTCHA's), state held|paid, at (when it was held or paid, seconds),
    # pending (payment-pending answers running), payment (the <payment/>
    # `pay` made, while paid), retry_at (when a pending retry is due, 0
    # for none); and, in memory alone, caller (the command an IQ's
    # requester waits on, taken from iq.tcl) and refusal (the error stanza
    # that refused it, the caller's answer should the invoice go unpaid).
    # Kept in module_state (module payment, key inv/<session>) as it
    # changes; loaded at the first use or <Ready> (Load).
    variable Invoices {}
    variable Loaded 0
    # One-shot payments for the next stanza out: {kind key node} each, kind
    # message (key its id), presence (key its full to), iq (key its id: a
    # retried IQ, whose payload iq.tcl writes alone) or any (key a bare
    # JID: get_invoice's target; the next message or available presence to
    # it, never an IQ such as a room's disco#info before a join).
    variable Armed {}
    # session -> the after id of a pending retry.
    variable Retries {}

    # Each kept stanza is the wire form, a file share or a ciphertext up to
    # the stream's bound: few are kept.
    typevariable SENT_KEEP 32
    typevariable MAX_INVOICES 64
    typevariable RETRY_MIN 5
    typevariable RETRY_MAX 86400
    # A paid session answered payment-pending this many times running is
    # held for the user again instead of retried once more.
    typevariable PENDING_MAX 8
    # A paid invoice no receipt or refusal followed is forgotten after this.
    typevariable PAID_KEEP 86400
    typevariable MODULE payment
    # The XEP-0158 form field a challenger offers a payment in (XEP-0518 §7).
    typevariable CAPTCHA_FIELD urn:xmpp:payment:0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client caps addFeature $::payreq::NS
        catch {$client bus subscribe $self <Ready> [mymethod OnReady]}
    }

    destructor {
        dict for {s id} $Retries { tacky::clock after cancel $id }
        catch {$client bus unsubscribe $self}
    }

    # --- the store -------------------------------------------------------

    # The held invoices from module_state, once: a restart lists them
    # again and `pay` takes them; a pending retry is armed again for when
    # it was due. A refused message whose row is gone or no longer failed
    # payment-required (sent again by hand, deleted) takes its invoice
    # with it: the row is what the user pays for.
    method Load {} {
        if {$Loaded} return
        if {[catch {
            set acc [$client account_id]
            set rows [[$client store] module_prefix $acc $MODULE inv/]
        } err]} {
            jlog debug "payment: the held invoices not read yet: $err"
            return
        }
        set Loaded 1
        set now [tacky::clock seconds]
        foreach {key bytes} $rows {
            set session [string range $key 4 end]
            if {[catch {
                set d [encoding convertfrom utf-8 $bytes]
                dict size $d
                foreach k {stanza payment} {
                    set x [dict getdef $d $k ""]
                    dict set d $k [expr {$x eq "" ? "" : [::tacky::core::xml::parse $x]}]
                }
                set d
            } inv] || [dict getdef $inv session ""] ne $session} {
                jlog warn "payment: a held invoice that does not read dropped: $inv" -session $session
                $self Forget $session
                continue
            }
            if {[dict exists $Invoices $session]} continue
            dict set inv caller ""
            dict set inv refusal ""
            if {![$self StillRefused $inv]} {
                jlog debug "payment: $session's message is no longer refused; its invoice dropped"
                $self Forget $session
                continue
            }
            dict set Invoices $session $inv
            if {[dict get $inv state] eq "paid" && [dict getdef $inv retry_at 0] > 0} {
                $self ScheduleRetry $session [expr {max(0, [dict get $inv retry_at] - $now)}]
            }
        }
        $self Trim
    }

    method OnReady {args} { $self Load }

    # Whether a message's invoice still has a row to pay for: one of ours
    # under its id, failed payment-required (held) or sent again (paid).
    # Anything else answers 1.
    method StillRefused {inv} {
        if {[dict get $inv kind] ne "message" || [dict get $inv stanza] eq ""} { return 1 }
        set row [$self RowOf [dict get $inv stanza]]
        if {$row eq ""} { return 0 }
        if {[dict get $inv state] eq "paid"} { return 1 }
        expr {[dict getdef $row server_status ""] eq "failed"
            && [dict getdef $row fail_reason ""] eq "payment-required"}
    }

    # The row of a message stanza of ours, {chat row} folded into the row
    # (key chat), or "".
    method RowOf {stanza} {
        set to [dict getdef [dict get $stanza attrs] to ""]
        set id [dict getdef [dict get $stanza attrs] id ""]
        set type [dict getdef [dict get $stanza attrs] type ""]
        if {$id eq "" || $to eq "" || ![$client has message]} { return "" }
        if {[catch {
            set chat [expr {$type eq "groupchat" ? "[jid norm [jid bare $to]]?join"
                : [$client message PeerChat $to $stanza]}]
            set row [$client message messagestore rowByOwnId $chat $id]
        }]} { return "" }
        if {$row eq ""} { return "" }
        dict set row chat $chat
        return $row
    }

    # Hold $inv under its session and write it through (a CAPTCHA's is not
    # written: the challenge lives on its stream alone).
    method Put {session inv} {
        dict set Invoices $session $inv
        if {[dict get $inv kind] eq "captcha"} return
        set d [dict remove $inv caller refusal]
        foreach k {stanza payment} {
            set n [dict getdef $d $k ""]
            # A stanza built here names no namespace: the stream's.
            if {$n ne "" && [dict getdef $n ns ""] eq ""} { dict set n ns jabber:client }
            dict set d $k [expr {$n eq "" ? "" : [::tacky::core::xml::write $n]}]
        }
        if {[catch {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] $MODULE inv/$session $d]]
        } err]} {
            jlog warn "payment: the invoice $session not kept: $err"
        }
    }

    # Let go of a held invoice; its IQ's caller, when one waits and
    # $answer, hears the refusal it was held on (after this call).
    method Drop {session {answer 1}} {
        if {![dict exists $Invoices $session]} { $self Forget $session; return }
        set inv [dict get $Invoices $session]
        dict unset Invoices $session
        $self Forget $session
        set caller [dict getdef $inv caller ""]
        if {$answer && [IsHeld $caller]} {
            tacky::clock after idle [list catch [list $client iq answerHeld [lindex $caller 1]]]
        } elseif {$answer && $caller ne "" && [dict getdef $inv refusal ""] ne ""} {
            tacky::clock after idle [list {*}$caller [dict get $inv refusal]]
        }
    }

    method Forget {session} {
        catch {
            [$client store] commit [list [::tacky::core::storage::op_module_delete \
                [$client account_id] $MODULE inv/$session]]
        }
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
                if {($akind eq $kind && $kind in {message iq} && $key eq [dict getdef $attrs id ""])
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
        if {[dict getdef $attrs type ""] ni {error result}
                && ($to ne "" || $kind eq "iq")} {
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
            if {$req ne ""} {
                $self Load
                $self OnRefused $stanza $req
            }
            return
        }
        if {[dict get $stanza tag] eq "message"} {
            foreach c [dict getdef $stanza children {}] {
                set r [payreq::receipt $c]
                if {$r ne ""} {
                    $self Load
                    $self OnReceipt $stanza $r
                }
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
            set toBare [expr {$sto eq "" ? [jid domain $ours] : [jid norm [jid bare $sto]]}]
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

    # The caller an IQ refusal answers, held in iq.tcl (iq hold) for the
    # retry to answer, as {iq-held KEY}: "" for another kind, for a request
    # nobody waits on, for one the library made itself (iq.tcl answers it
    # the refusal at once) and for our own retry's answer, taken off here,
    # whose caller the invoice holds (OnRefused holds it again).
    method TakeCaller {stanza} {
        if {[dict get $stanza tag] ne "iq"} { return "" }
        set h [$client iq peek $stanza]
        if {$h eq "" || $h eq "control::no-op"} { return "" }
        if {[lrange $h 0 end-1] eq [mymethod OnIqAnswer]} {
            $client iq take $stanza
            return ""
        }
        set key [$client iq hold $stanza]
        if {$key eq ""} { return "" }
        list iq-held $key
    }

    proc IsHeld {caller} {
        expr {[llength $caller] == 2 && [lindex $caller 0] eq "iq-held"}
    }

    # The caller of a paid retry: a held one taken back from iq.tcl (the
    # retry's own request and clock take over), "" when its time ran out.
    method Unhold {caller} {
        if {![IsHeld $caller]} { return $caller }
        $client iq unhold [lindex $caller 1]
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
        if {$target eq ""} { set target $from }
        set paid ""
        set p [lindex [xsearch $sentStanza payment -ns $::payreq::NS] 0]
        if {$p ne ""} { set paid [xsearch $p -get @session] }
        # The answer to a retry of ours, while it is paid (one held again
        # waits for the user's `pay`, whatever a late answer says).
        if {$paid ne "" && [dict exists $Invoices $paid]
                && [dict get $Invoices $paid state] eq "paid"} {
            set inv [dict get $Invoices $paid]
            set caller ""
            set h [$client iq peek $stanza]
            set own [expr {[lrange $h 0 end-1] eq [mymethod OnIqAnswer]}]
            set prior [dict getdef $inv caller ""]
            if {$own && $prior ne "" && ![IsHeld $prior]} {
                # The host's caller waits on, held on the retry's request
                # and clock.
                set key [$client iq hold $stanza $prior]
                if {$key ne ""} { set caller [list iq-held $key] }
            } else {
                set caller [$self TakeCaller $stanza]
                if {$caller eq ""} { set caller $prior }
            }
            dict set inv caller $caller
            dict set inv refusal $stanza
            if {[dict get $req type] eq "wait" && [dict get $req reason] eq "payment-pending"
                    && [dict getdef $inv pending 0] < $PENDING_MAX} {
                set after [dict get $req retry_after]
                dict set inv pending [expr {[dict getdef $inv pending 0] + 1}]
                dict set inv retry_at [expr {[tacky::clock seconds] + [Delay $after]}]
                $self Put $paid $inv
                $client emit payment <PaymentPending> -session $paid -retry_after $after
                $self ScheduleRetry $paid $after
                return
            }
            # Past PENDING_MAX the session is held again (reason
            # payment-pending) for the user to retry with `pay` or dismiss:
            # a service answering payment-pending forever does not make us
            # write the stanza every RETRY_MIN seconds for good.
            set new [dict get $req invoice]
            dict unset Invoices $paid
            $self Forget $paid
            if {$new eq ""} {
                # Refused with no fresh invoice: the old one is held again,
                # with the reason, for the user to pay or dismiss.
                set new [dict filter $inv key session expires purpose description options]
            }
            $self Hold $new $from [dict get $inv kind] [dict get $inv target] \
                $req [dict get $inv stanza] $caller $stanza [dict getdef $inv challenge ""]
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
        $self Hold $inv $from [dict get $stanza tag] $target $req $sentStanza \
            [$self TakeCaller $stanza] $stanza
    }

    method Hold {inv from kind target req stanza {caller ""} {refusal ""} {challenge ""}} {
        set session [dict get $inv session]
        # The same session refused again (a duplicate error): its caller,
        # when this refusal took none, waits on.
        if {[dict exists $Invoices $session]} {
            if {$caller eq ""} { set caller [dict getdef [dict get $Invoices $session] caller ""] }
            $self CancelRetry $session
            dict unset Invoices $session
        }
        set held [dict merge $inv [dict create from [jid norm [jid bare $from]] kind $kind \
            target $target reason [dict get $req reason] retry_after [dict get $req retry_after] \
            stanza $stanza state held at [tacky::clock seconds] challenge $challenge \
            pending 0 payment "" retry_at 0 caller $caller refusal $refusal]]
        if {[dict get $held reason] eq ""} { dict set held reason payment-required }
        $self Put $session $held
        $self Trim 0
        $client emit payment <InvoiceRequired> -session $session \
            -purpose [dict get $held purpose] -expires [dict get $held expires] \
            -options [dict get $held options] -kind $kind -target $target \
            -reason [dict get $held reason] -retry_after [dict get $held retry_after] \
            -challenge $challenge
    }

    # Lapsed invoices ($lapsed) and paid ones past PAID_KEEP go; then the
    # oldest past MAX_INVOICES. One just held stays even when lapsed, for
    # `pay` to say so.
    method Trim {{lapsed 1}} {
        set now [tacky::clock seconds]
        dict for {s inv} $Invoices {
            set exp [dict get $inv expires]
            if {($lapsed && $exp > 0 && $exp < $now && [dict get $inv state] eq "held")
                    || ([dict get $inv state] eq "paid" && $now - [dict get $inv at] > $PAID_KEEP)} {
                $self CancelRetry $s
                $self Drop $s
            }
        }
        while {[dict size $Invoices] > $MAX_INVOICES} {
            set s [lindex [dict keys $Invoices] 0]
            $self CancelRetry $s
            $self Drop $s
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
        $self CancelRetry $s
        $self Drop $s 0
        $client emit payment <Receipt> -session $s -reference [dict get $r reference] \
            -settled [dict get $r settled]
    }

    proc Delay {after} {
        if {![string is entier -strict $after]} { set after 0 }
        expr {min(max($after, $RETRY_MIN), $RETRY_MAX)}
    }

    method ScheduleRetry {session after} {
        set after [Delay $after]
        $self CancelRetry $session
        dict set Retries $session [tacky::clock after [expr {$after * 1000}] [mymethod Retry $session]]
    }

    method CancelRetry {session} {
        if {[dict exists $Retries $session]} {
            tacky::clock after cancel [dict get $Retries $session]
            dict unset Retries $session
        }
    }

    method Retry {session} {
        dict unset Retries $session
        if {![dict exists $Invoices $session]} return
        set inv [dict get $Invoices $session]
        if {[dict get $inv payment] eq ""} return
        dict set inv retry_at 0
        $self Put $session $inv
        $self Resend $inv [dict get $inv payment]
    }

    # Send the refused stanza of $inv again carrying $node (its <payment/>).
    method Resend {inv node} {
        set stanza [dict get $inv stanza]
        set session [dict get $inv session]
        set to [dict getdef [dict get $stanza attrs] to ""]
        set id [dict getdef [dict get $stanza attrs] id ""]
        switch -- [dict get $inv kind] {
            message {
                set row [$self RowOf $stanza]
                if {$row ne ""} {
                    lappend Armed [list message $id $node]
                    $client message resend -chat [dict get $row chat] -id [dict get $row id]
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
            iq {
                # Through iq.tcl again under its id, the payment armed for
                # it (a request carries one payload): its answer goes to
                # the caller the refusal was taken from (OnIqAnswer).
                set payload [lmap c [dict getdef $stanza children {}] {
                    if {[dict get $c tag] eq "payment" && [dict get $c ns] eq $::payreq::NS} continue
                    set c
                }]
                set type [dict getdef [dict get $stanza attrs] type get]
                if {[llength $payload] == 1 && $id ne "" && $type in {get set}} {
                    if {[dict exists $Invoices $session]} {
                        dict set Invoices $session caller \
                            [$self Unhold [dict getdef [dict get $Invoices $session] caller ""]]
                    }
                    lappend Armed [list iq $id $node]
                    $client iq request -type $type -to $to -id $id -payload [lindex $payload 0] \
                        -command [mymethod OnIqAnswer $session]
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

    # The answer to a paid IQ (or a CAPTCHA form answered with the
    # payment) that asked no payment again (a refusal asking one is
    # OnRefused's, which holds the caller on): the session ends, and the
    # caller hears the answer. With nobody waiting (a restart since, a
    # request nobody waited on) a result is <Receipt>, the service having
    # taken the payment; an error is only logged, the stanza's failure
    # being no invoice's.
    method OnIqAnswer {session stanza} {
        if {![dict exists $Invoices $session]} return
        set caller [$self Unhold [dict getdef [dict get $Invoices $session] caller ""]]
        $self CancelRetry $session
        $self Drop $session 0
        if {$caller ne ""} {
            {*}$caller $stanza
            return
        }
        if {[xsearch $stanza -get @type] eq "result"} {
            $client emit payment <Receipt> -session $session -reference "" -settled 0
        } else {
            jlog warn "payment: the paid retry of $session failed: [stanza_error_text $stanza]"
        }
    }

    # --- XEP-0158 (captcha.tcl) --------------------------------------------

    # A CAPTCHA challenge $id from $from whose form has the payment field
    # (XEP-0518 §7), the <invoice/> beside its <x/>: held as kind captcha
    # under the challenge, for `pay` to answer the form with the session.
    # The challenge's other fields stay the host's (captcha <Challenge>).
    method OfferChallenge {from id invNode} {
        set inv [payreq::invoice $invNode]
        if {$inv eq "" || [llength [dict get $inv options]] == 0} {
            jlog debug "payment: a CAPTCHA of $from with a payment field and no usable invoice"
            return
        }
        $self Load
        $self Hold $inv $from captcha $from {reason "" retry_after 0} "" "" "" $id
    }

    # The challenge $id is spent or gone (captcha.tcl): its invoice goes.
    method ChallengeGone {id} {
        dict for {s inv} $Invoices {
            if {[dict get $inv kind] eq "captcha" && [dict get $inv challenge] eq $id} {
                $self CancelRetry $s
                $self Drop $s 0
            }
        }
    }

    # --- the wire API ----------------------------------------------------

    method InvoiceDict {inv} {
        dict create session [dict get $inv session] from [dict get $inv from] \
            kind [dict get $inv kind] target [dict get $inv target] \
            expires [dict get $inv expires] purpose [dict get $inv purpose] \
            description [dict get $inv description] options [dict get $inv options] \
            challenge [dict getdef $inv challenge ""]
    }

    tackymethod invoices {args} {
        $self Load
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
        $self Load
        set held [dict merge $inv [dict create from [jid norm [jid bare $from]] kind "" \
            target [expr {$target ne "" ? $target : $jid}] reason "" retry_after 0 \
            stanza "" state held at [tacky::clock seconds] challenge "" pending 0 payment "" \
            retry_at 0 caller "" refusal ""]]
        $self Put [dict get $inv session] $held
        $self Trim 0
        if {$command ne ""} { {*}$command [$self InvoiceDict $held] }
    }

    tackymethod pay {args} {
        set opts [dict merge {-proof_type "" -proof ""} $args]
        set session [dict get $opts -session]
        $self Load
        if {![dict exists $Invoices $session] || [dict get $Invoices $session state] ne "held"} {
            error "payment pay: no invoice held under $session"
        }
        set inv [dict get $Invoices $session]
        if {[dict get $inv expires] > 0 && [dict get $inv expires] < [tacky::clock seconds]} {
            $self Drop $session
            error "payment pay: the invoice $session has expired; ask for a fresh one"
        }
        set node [payreq::payment $session [dict get $opts -proof_type] [dict get $opts -proof]]
        if {[dict get $inv kind] eq "captcha"} {
            # The form answered with the session in its payment field, the
            # proof beside the form; refused when the challenge is gone.
            if {![$client has captcha]
                    || ![$client captcha AnswerPaid [dict get $inv challenge] $CAPTCHA_FIELD \
                        $session $node [mymethod OnIqAnswer $session]]} {
                $self Drop $session 0
                error "payment pay: the CAPTCHA challenge of $session is gone (answered, cancelled or expired)"
            }
        }
        dict set inv state paid
        dict set inv at [tacky::clock seconds]
        dict set inv payment $node
        $self Put $session $inv
        if {[dict get $inv kind] eq "captcha"} { return "" }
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
        $self Load
        $self CancelRetry $session
        $self Drop $session
        set Armed [lmap a $Armed {
            if {[xsearch [lindex $a 2] -get @session] eq $session} continue
            set a
        }]
        return ""
    }
}
