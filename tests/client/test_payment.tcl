# Tests for XEP-0518 Payment Required as the payer (payment.tcl, with
# client.tcl's write and HandleStanza hooks and message.tcl's bounce): the
# specification's own examples refusing a message to a bot and a room's
# entry, the invoice held and told, the row failed payment-required, `pay`
# retrying the refused stanza with the proof, payment-pending and a second
# refusal, the receipt, a proactive invoice, and what is refused or ignored.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc romeo@shakespeare.lit
set NS_PAY urn:xmpp:payment:0
set ::payDir [file join [file dirname [info script]] fixtures messaging-xep]
set BOT newssummary@bots.shakespeare.lit
set BOT_SESSION a3f7c291-84d0-4b2e-9b1a-0f3e2d1c5678
set ROOM_SESSION c4a1f902-7d3b-4e8c-a510-2f9b0e6d3178

set pay_common [tacky_env -mock conn -account $acc -extra-setup {
    $::_client conn configure -bound-jid romeo@shakespeare.lit/orchard
    $::_client conn fire_ready 0
    $::_client omemo set_enabled -jid newssummary@bots.shakespeare.lit -value 0
    $::_client conn clear
    set ::pay_events {}
    foreach ev {InvoiceRequired PaymentPending Receipt} {
        tacky listen -tag pay$ev payment <$ev> [list apply {{name ev} {
            lappend ::pay_events [list $name {*}[dict remove $ev -acc]]
        }} $ev]
    }
}]

# A fixture as the stream hands it over, its id replaced by $id when given
# and its namespace jabber:client; the examples' invoices expired in 2026,
# so they are moved to 2099 unless $expired.
proc pay_fx {name {id ""} {expired 0}} {
    set fd [open [file join $::payDir $name]]
    fconfigure $fd -encoding utf-8
    set t [read $fd]
    close $fd
    set t [string trim [string range $t [expr {[string first "-->" $t] + 3}] end]]
    regsub {^<([A-Za-z-]+)} $t "<\\1 xmlns='jabber:client'" t
    if {$id ne ""} { regsub {id='[^']*'} $t "id='$id'" t }
    if {!$expired} { regsub -all {expires='2026-} $t {expires='2099-} t }
    ::tacky::core::xml::parse $t
}
proc pay_written {tag} {
    lmap s [$::_client conn get_written] { if {[dict get $s tag] ne $tag} continue; set s }
}
proc pay_row {chat} {
    lindex [dict get [$::_client message messagestore get latest $chat] messages] end
}
proc pay_names {} { lmap e $::pay_events { lindex $e 0 } }
proc pay_event {name key} {
    foreach e $::pay_events {
        if {[lindex $e 0] eq $name} { return [dict get [lrange $e 1 end] $key] }
    }
    return ""
}

# Answer get_invoice's disco#info (the last IQ written) with FEATURES, by
# default the invoice request's, and answer the get-invoice IQ that follows
# (or "" when none went out).
proc pay_disco_answer {{features {urn:xmpp:payment:0#invoice-request}}} {
    set d [lindex [pay_written iq] end]
    $::_client conn feed [j iq -type result -id [xsearch $d -get @id] -from [xsearch $d -get @to] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category component -type generic
            foreach f $features { j feature -var $f }
        }
    }]
    update
    set iq [lindex [pay_written iq] end]
    if {[xsearch $iq get-invoice -ns $::NS_PAY] eq ""} { return "" }
    return $iq
}

# Send the bot the example's query and feed its refusal back under our id.
proc pay_bot_refuses {{expired 0}} {
    tacky message send -acc $::acc -chat $::BOT -body "Summarize today's news from Verona."
    set m [lindex [pay_written message] end]
    set id [xsearch $m -get @id]
    $::_client conn feed [pay_fx xep0518-message-error.xml $id $expired]
    update
    return $id
}

test payment-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused get_invoice is an error <MethodError> naming the method and the account, never silence} \
    {*}$pay_common -body {
        set ::pay_got NONE
        set me [method_errors {
            tacky payment get_invoice -acc $acc -jid conference.shakespeare.lit -service muc-entry \
                -target upperroom@conference.shakespeare.lit -command {apply {{r} { set ::pay_got $r }}}
            set iq [pay_disco_answer]
            $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] -from conference.shakespeare.lit {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update
        }]
        set e [lindex $me 0]
        list $::pay_got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result [list NONE 1 payment get_invoice $acc]

test payment-a-refused-message-holds-the-invoice-and-tells-it \
    {the bot's refusal of our message is <InvoiceRequired> with its session, purpose, expiry and both options, kind message and the bot as target; the row fails payment-required; invoices lists it} \
    {*}$pay_common -body {
        pay_bot_refuses
        set inv [lindex [tacky payment invoices -acc $acc] 0]
        list [pay_names] [pay_event InvoiceRequired -session] [pay_event InvoiceRequired -kind] \
            [pay_event InvoiceRequired -target] [pay_event InvoiceRequired -purpose] \
            [pay_event InvoiceRequired -expires] [pay_event InvoiceRequired -reason] \
            [lmap o [pay_event InvoiceRequired -options] { dict get $o proof }] \
            [dict get [pay_row $BOT] server_status] [dict get [pay_row $BOT] fail_reason] \
            [dict get $inv session] [dict get $inv from] [llength [dict get $inv options]]
    } -result [list InvoiceRequired $BOT_SESSION message $BOT {Per-query fee} \
        [clock scan 2099-03-19T14:20:00Z -format %Y-%m-%dT%H:%M:%SZ -gmt 1] payment-required \
        {preimage preimage} failed payment-required $BOT_SESSION $BOT 2]

test payment-pay-sends-the-message-again-with-the-proof \
    {pay retries the refused message under its id carrying <payment session><proof type/></payment>, and the row is pending again; the invoice is no longer listed as unpaid} \
    {*}$pay_common -body {
        set id [pay_bot_refuses]
        $::_client conn clear
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof a8f3e1d2
        set m [lindex [pay_written message] end]
        list [xsearch $m -get @id] [expr {[xsearch $m -get @id] eq $id}] [xsearch $m body -get body] \
            [xsearch $m payment -ns $NS_PAY -get @session] \
            [xsearch $m payment -ns $NS_PAY proof -ns $NS_PAY -get @type] \
            [xsearch $m payment -ns $NS_PAY proof -ns $NS_PAY -get body] \
            [dict get [pay_row $BOT] server_status] [tacky payment invoices -acc $acc]
    } -match glob -result [list * 1 {Summarize today's news from Verona.} $BOT_SESSION preimage a8f3e1d2 pending {}]

test payment-a-receipt-from-the-issuer-ends-the-invoice \
    {the bot's answer carrying the example's <receipt/> is <Receipt> with its reference and settlement; one naming the session from anyone else is ignored} \
    {*}$pay_common -body {
        pay_bot_refuses
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof a8f3e1d2
        set forged [pay_fx xep0518-receipt.xml]
        dict set forged attrs from mallory@evil.example/x
        $::_client conn feed $forged
        update
        set before [pay_names]
        $::_client conn feed [pay_fx xep0518-receipt.xml]
        update
        list $before [pay_names] [pay_event Receipt -session] [pay_event Receipt -reference] \
            [pay_event Receipt -settled]
    } -result [list InvoiceRequired {InvoiceRequired Receipt} $BOT_SESSION \
        a8f3e1d2b4c9078564fae012cc3d99a1b5e7d0f3a2c81496057832bd7e4f0c1a \
        [clock scan 2026-03-20T09:01:14Z -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]

test payment-payment-pending-is-told-and-retried-by-itself \
    {a paid retry answered type wait, reason payment-pending, is <PaymentPending> with retry-after, and a retry is armed; dismiss cancels it} \
    {*}$pay_common -body {
        set id [pay_bot_refuses]
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof x
        set pending [pay_fx xep0518-pending.xml $id]
        dict set pending tag message
        dict set pending attrs from $BOT
        dict set pending attrs id $id
        $::_client conn feed $pending
        update
        set armed [dict size [set [$::_client.payment info vars Retries]]]
        tacky payment dismiss -acc $acc -session $BOT_SESSION
        list [pay_names] [pay_event PaymentPending -retry_after] $armed \
            [dict size [set [$::_client.payment info vars Retries]]]
    } -result {{InvoiceRequired PaymentPending} 3600 1 0}

test payment-a-pending-retry-goes-again-after-its-delay \
    {once retry-after passes (5 s at least) the message goes again with the same payment} \
    {*}$pay_common -body {
        set id [pay_bot_refuses]
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof x
        set n [llength [pay_written message]]
        set ::tacky_payment::RETRY_MIN 0
        $::_client conn feed [j message -type error -id $id -from $BOT {
            j error -type wait {
                j payment-required -ns $::NS_PAY -reason payment-pending -retry-after 0
            }
        }]
        update
        after 50 { set ::pay_wait 1 }
        vwait ::pay_wait
        set ::tacky_payment::RETRY_MIN 5
        set m [lindex [pay_written message] end]
        list [expr {[llength [pay_written message]] - $n}] [xsearch $m -get @id] \
            [xsearch $m payment -ns $NS_PAY -get @session]
    } -match glob -result [list 1 * $BOT_SESSION]

test payment-payment-pending-forever-is-held-for-the-user-again \
    {a service answering every paid retry payment-pending is retried PENDING_MAX times, then the invoice is <InvoiceRequired> again (reason payment-pending) and nothing more is armed (audit 2026-11-02 W3-3)} \
    {*}$pay_common -body {
        set id [pay_bot_refuses]
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof x
        set pending [j message -type error -id $id -from $BOT {
            j error -type wait {
                j payment-required -ns $::NS_PAY -reason payment-pending -retry-after 60
            }
        }]
        set ::pay_events {}
        for {set i 0} {$i < 12} {incr i} {
            $::_client conn feed $pending
            update
            # The retry the timer would make, at once.
            set r [set [$::_client.payment info vars Retries]]
            if {[dict exists $r $BOT_SESSION]} {
                after cancel [dict get $r $BOT_SESSION]
                $::_client.payment Retry $BOT_SESSION
                update
            }
        }
        list [llength [lsearch -all [pay_names] PaymentPending]] [lindex [pay_names] end] \
            [pay_event InvoiceRequired -reason] \
            [dict size [set [$::_client.payment info vars Retries]]] \
            [lmap i [tacky payment invoices -acc $acc] { dict get $i session }]
    } -result [list 8 InvoiceRequired payment-pending 0 $BOT_SESSION]

test payment-a-chat-state-does-not-spend-an-armed-payment \
    {a payment armed by get_invoice for a bot rides the first message with a body, not a chat state sent to the bot before it (audit 2026-11-02 W3-2)} \
    {*}$pay_common -body {
        set ::pay_got ""
        tacky payment get_invoice -acc $acc -jid conference.shakespeare.lit -service message -target $BOT \
            -command {apply {{r} { set ::pay_got $r }}}
        set iq [pay_disco_answer]
        $::_client conn feed [pay_fx xep0518-invoice-result.xml [xsearch $iq -get @id]]
        update
        set s [dict get $::pay_got session]
        tacky payment pay -acc $acc -session $s -proof_type preimage -proof p1
        $::_client conn clear
        $::_client write [j message -to $BOT -type chat -id cs1 {
            j composing -ns http://jabber.org/protocol/chatstates
        }]
        tacky message send -acc $acc -chat $BOT -body "Summarize."
        lmap m [pay_written message] { xsearch $m payment -ns $::NS_PAY -get @session }
    } -match glob -result [list {} 3c91b2e4-*]

test payment-refused-again-with-a-new-invoice-holds-the-new-one \
    {a paid retry refused verification-failed with a fresh invoice is <InvoiceRequired> again under the new session and that reason; the old session is gone} \
    {*}$pay_common -body {
        set id [pay_bot_refuses]
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof bad
        set err [pay_fx xep0518-message-error.xml $id]
        set err [string map [list $BOT_SESSION fresh-session-1 \
            "<payment-required xmlns='urn:xmpp:payment:0'/>" \
            "<payment-required xmlns='urn:xmpp:payment:0' reason='verification-failed'/>"] \
            [::tacky::core::xml::write $err]]
        $::_client conn feed [::tacky::core::xml::parse $err]
        update
        list [pay_names] [lmap e $::pay_events { dict get [lrange $e 1 end] -session }] \
            [lindex [lmap e $::pay_events { dict get [lrange $e 1 end] -reason }] end] \
            [lmap i [tacky payment invoices -acc $acc] { dict get $i session }]
    } -result [list {InvoiceRequired InvoiceRequired} [list $BOT_SESSION fresh-session-1] verification-failed fresh-session-1]

test payment-a-refused-room-join-is-paid-by-joining-again \
    {the room's refusal of our join (the example's presence error) is held as kind presence; pay sends the join presence again with <x muc/> and the payment} \
    {*}$pay_common -body {
        $::_client muc join -jid upperroom@conference.shakespeare.lit -nick Romeo
        $::_client conn feed [pay_fx xep0518-presence-error.xml]
        update
        set kind [pay_event InvoiceRequired -kind]
        $::_client conn clear
        tacky payment pay -acc $acc -session $ROOM_SESSION -proof_type reference -proof NOTPROVIDED20260419DE02
        set p [lindex [pay_written presence] end]
        list $kind [pay_event InvoiceRequired -target] [xsearch $p -get @to] \
            [llength [xsearch $p x -ns http://jabber.org/protocol/muc]] \
            [xsearch $p payment -ns $NS_PAY -get @session] \
            [xsearch $p payment -ns $NS_PAY proof -ns $NS_PAY -get body]
    } -result [list presence upperroom@conference.shakespeare.lit/Romeo upperroom@conference.shakespeare.lit/Romeo 1 $ROOM_SESSION NOTPROVIDED20260419DE02]

test payment-get-invoice-asks-and-pay-arms-the-next-stanza \
    {get_invoice sends the example's IQ get and answers the service's invoice; pay on it puts the payment on the next presence to the room, and on nothing after} \
    {*}$pay_common -body {
        set ::pay_got ""
        tacky payment get_invoice -acc $acc -jid conference.shakespeare.lit -service muc-entry \
            -target upperroom@conference.shakespeare.lit \
            -command {apply {{r} { set ::pay_got $r }}} -onerror {apply {{e} { set ::pay_got [list error $e] }}}
        set iq [pay_disco_answer]
        set q [list [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [xsearch $iq get-invoice -ns $NS_PAY -get @service] [xsearch $iq get-invoice -ns $NS_PAY -get @target]]
        set res [pay_fx xep0518-invoice-result.xml [xsearch $iq -get @id]]
        $::_client conn feed $res
        update
        set s [dict get $::pay_got session]
        tacky payment pay -acc $acc -session $s -proof_type preimage -proof p1
        $::_client muc join -jid upperroom@conference.shakespeare.lit -nick Romeo
        $::_client muc join -jid other@conference.shakespeare.lit -nick Romeo
        set ps [pay_written presence]
        list $q $s [dict get $::pay_got target] [dict get $::pay_got kind] \
            [llength [dict get $::pay_got options]] \
            [lmap p $ps { xsearch $p payment -ns $::NS_PAY -get @session }]
    } -result {{get conference.shakespeare.lit muc-entry upperroom@conference.shakespeare.lit} 3c91b2e4-6f07-4a2d-b839-5e0f17d9c823 upperroom@conference.shakespeare.lit {} 2 {3c91b2e4-6f07-4a2d-b839-5e0f17d9c823 {}}}

test payment-get-invoice-refused-reaches-onerror \
    {a service without proactive invoices answers feature-not-implemented, passed on with its text} \
    {*}$pay_common -body {
        set ::pay_got ""
        tacky payment get_invoice -acc $acc -jid bots.shakespeare.lit -service message \
            -command {apply {{r} { set ::pay_got ok }}} -onerror {apply {{e} { set ::pay_got [list error $e] }}}
        set iq [pay_disco_answer]
        $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] -from bots.shakespeare.lit {
            j error -type cancel {
                j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "No invoices here"
            }
        }]
        update
        set ::pay_got
    } -result {error {No invoices here}}

test payment-get-invoice-asks-only-an-entity-advertising-it \
    {M5: get_invoice asks the entity's disco#info first and sends <get-invoice/> only when it advertises urn:xmpp:payment:0#invoice-request; otherwise -onerror says so and no request goes out (XEP-0518 4.4)} \
    {*}$pay_common -body {
        set ::pay_got ""
        tacky payment get_invoice -acc $acc -jid bots.shakespeare.lit -service message \
            -command {apply {{r} { set ::pay_got ok }}} -onerror {apply {{e} { set ::pay_got [list error $e] }}}
        set first [lindex [pay_written iq] end]
        set iq [pay_disco_answer {urn:xmpp:payment:0}]
        list [xsearch $first query -ns http://jabber.org/protocol/disco#info -get ns] $iq $::pay_got \
            [llength [lmap q [pay_written iq] { if {[xsearch $q get-invoice -ns $::NS_PAY] eq ""} continue; set q }]]
    } -result {http://jabber.org/protocol/disco#info {} {error {the entity takes no invoice requests}} 0}

test payment-an-unsolicited-payment-error-is-ignored \
    {a payment error naming nothing we sent (another id, or from an entity we never wrote to) holds nothing and tells nothing} \
    {*}$pay_common -body {
        tacky message send -acc $acc -chat $BOT -body hi
        set id [xsearch [lindex [pay_written message] end] -get @id]
        $::_client conn feed [pay_fx xep0518-message-error.xml not-ours]
        set forged [pay_fx xep0518-message-error.xml $id]
        dict set forged attrs from mallory@evil.example
        $::_client conn feed $forged
        update
        list $::pay_events [tacky payment invoices -acc $acc]
    } -result {{} {}}

test payment-pay-refuses-an-unknown-or-expired-session \
    {pay with a session nobody issued is an error; so is one whose invoice expired, which is then dropped} \
    {*}$pay_common -body {
        set c1 [catch {tacky payment pay -acc $acc -session nope} e1]
        pay_bot_refuses 1
        set c2 [catch {tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof x} e2]
        list $c1 $e1 $c2 $e2 [tacky payment invoices -acc $acc]
    } -result [list 1 {payment pay: no invoice held under nope} 1 "payment pay: the invoice $BOT_SESSION has expired; ask for a fresh one" {}]

test payment-an-error-with-no-invoice-holds-nothing \
    {a <payment-required/> without an <invoice/> (or with no option) is not held} \
    {*}$pay_common -body {
        tacky message send -acc $acc -chat $BOT -body hi
        set id [xsearch [lindex [pay_written message] end] -get @id]
        $::_client conn feed [j message -type error -id $id -from $BOT {
            j error -type auth { j payment-required -ns $::NS_PAY }
        }]
        update
        list $::pay_events [dict get [pay_row $BOT] fail_reason]
    } -result {{} payment-required}

test payment-we-advertise-the-payer-feature \
    {our disco features name urn:xmpp:payment:0, and neither of the service-side ones} \
    {*}$pay_common -body {
        set f [dict get [$::_client caps own] features]
        list [expr {"urn:xmpp:payment:0" in $f}] [expr {"urn:xmpp:payment:0#invoice-request" in $f}] \
            [expr {"urn:xmpp:payment:0#receipt" in $f}]
    } -result {1 0 0}

test payment-the-wire-answers-invoices-typed \
    {invoices as tacky::core::wire serialises them: expires a number, options an array of objects} \
    {*}$pay_common -body {
        pay_bot_refuses
        set j [::tacky::core::wire::jsonify convert payment/invoices [tacky payment invoices -acc $acc] string]
        list [string match {*"expires":4077613200,*} $j] [string match {*"options":\[\{"label":*} $j]
    } -result {1 1}

# -- Since 1.3.0: held invoices kept in the store, an IQ's caller answered by
# the paid retry, XEP-0158's payment field --

# What a restart leaves: the module's memory emptied (the store kept), as a
# new client over the same account's store starts.
proc pay_restart {} {
    set p $::_client.payment
    dict for {s id} [set [$p info vars Retries]] { after cancel $id }
    set [$p info vars Retries] {}
    set [$p info vars Invoices] {}
    set [$p info vars Sent] {}
    set [$p info vars Armed] {}
    set [$p info vars Loaded] 0
}
proc pay_stored {} {
    lsort [dict keys [[$::_client store] module_prefix [$::_client account_id] payment inv/]]
}

# The example's refusal of a message, as the refusal of the IQ we sent ($iq).
proc pay_iq_refusal {iq} {
    set e [pay_fx xep0518-message-error.xml [xsearch $iq -get @id]]
    dict set e tag iq
    dict set e attrs from [xsearch $iq -get @to]
    dict set e children [lmap c [dict get $e children] {
        if {[dict get $c tag] eq "body"} continue
        set c
    }]
    return $e
}

# Ask the bot something by IQ, the caller's answers going to ::pay_iq_got:
# as the host's request (-payable 1, what a host's call sends), unless
# ARGS say otherwise.
proc pay_ask_bot {args} {
    set ::pay_iq_got {}
    $::_client iq request -type set -to $::BOT -payload [j query -ns urn:example:summary {
        j topic -body Verona
    }] -command {apply {{s} { lappend ::pay_iq_got [xsearch $s -get @type] }}} -payable 1 {*}$args
    lindex [pay_written iq] end
}

test payment-a-held-invoice-outlives-a-restart \
    {the refused message's invoice is in the store; after a restart invoices lists it again and pay sends the message again with the proof} \
    {*}$pay_common -body {
        set id [pay_bot_refuses]
        set stored [pay_stored]
        pay_restart
        set listed [lmap i [tacky payment invoices -acc $acc] { dict get $i session }]
        $::_client conn clear
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof a8f3e1d2
        set m [lindex [pay_written message] end]
        list $stored $listed [expr {[xsearch $m -get @id] eq $id}] \
            [xsearch $m payment -ns $NS_PAY -get @session] [dict get [pay_row $BOT] server_status]
    } -result [list [list inv/$BOT_SESSION] [list $BOT_SESSION] 1 $BOT_SESSION pending]

test payment-a-message-sent-again-by-hand-takes-its-invoice-at-restart \
    {a refused message the user sent again without paying is no longer failed payment-required: after a restart its invoice is not listed and is gone from the store} \
    {*}$pay_common -body {
        pay_bot_refuses
        set row [pay_row $BOT]
        tacky message resend -acc $acc -chat $BOT -id [row_id $acc $BOT [dict get $row timestamp]]
        pay_restart
        list [tacky payment invoices -acc $acc] [pay_stored]
    } -result {{} {}}

test payment-dismiss-and-a-receipt-clear-the-store \
    {a dismissed invoice and one a receipt ended are no longer in the store} \
    {*}$pay_common -body {
        pay_bot_refuses
        tacky payment dismiss -acc $acc -session $BOT_SESSION
        set a [pay_stored]
        pay_bot_refuses
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof a8f3e1d2
        set b [pay_stored]
        $::_client conn feed [pay_fx xep0518-receipt.xml]
        update
        list $a $b [pay_stored]
    } -result [list {} [list inv/$BOT_SESSION] {}]

test payment-at-most-64-invoices-are-held \
    {past 64 held invoices the oldest goes, from memory and from the store} \
    {*}$pay_common -body {
        set inv [payreq::invoice [lindex [xsearch [pay_fx xep0518-message-error.xml] error invoice] 0]]
        for {set i 0} {$i < 70} {incr i} {
            dict set inv session s-[format %02d $i]
            $::_client.payment Hold $inv $BOT "" $BOT {reason "" retry_after 0} ""
        }
        set s [pay_stored]
        list [llength [tacky payment invoices -acc $acc]] [llength $s] [lindex $s 0]
    } -result {64 64 inv/s-06}

test payment-a-pending-retry-is-armed-again-after-a-restart \
    {a paid message answered payment-pending is retried after a restart too, the payment kept with it} \
    {*}$pay_common -body {
        set id [pay_bot_refuses]
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof x
        $::_client conn feed [j message -type error -id $id -from $BOT {
            j error -type wait {
                j payment-required -ns $::NS_PAY -reason payment-pending -retry-after 60
            }
        }]
        update
        pay_restart
        tacky payment invoices -acc $acc
        set armed [dict keys [set [$::_client.payment info vars Retries]]]
        after cancel [dict get [set [$::_client.payment info vars Retries]] $BOT_SESSION]
        $::_client conn clear
        $::_client.payment Retry $BOT_SESSION
        set m [lindex [pay_written message] end]
        list $armed [expr {[xsearch $m -get @id] eq $id}] \
            [xsearch $m payment -ns $NS_PAY proof -ns $NS_PAY -get body]
    } -result [list [list $BOT_SESSION] 1 x]

test payment-a-refused-iq-waits-and-its-paid-retry-answers-the-caller \
    {an IQ refused with an invoice is <InvoiceRequired> kind iq and its caller hears nothing yet; pay asks it again under its id with the payload and the payment, and the result reaches the caller} \
    {*}$pay_common -body {
        set iq [pay_ask_bot]
        $::_client conn feed [pay_iq_refusal $iq]
        update
        set before $::pay_iq_got
        $::_client conn clear
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof a8f3e1d2
        set r [lindex [pay_written iq] end]
        $::_client conn feed [j iq -type result -id [xsearch $r -get @id] -from $BOT]
        update
        list [pay_event InvoiceRequired -kind] $before \
            [expr {[xsearch $r -get @id] eq [xsearch $iq -get @id]}] [xsearch $r -get @type] \
            [xsearch $r query -ns urn:example:summary topic -get body] \
            [xsearch $r payment -ns $NS_PAY -get @session] $::pay_iq_got [tacky payment invoices -acc $acc]
    } -result [list iq {} 1 set Verona $BOT_SESSION result {}]

test payment-a-paid-iq-refused-again-keeps-its-caller-waiting \
    {a paid IQ refused verification-failed is held again, its caller still waiting; the second pay's error answer reaches the caller once} \
    {*}$pay_common -body {
        set iq [pay_ask_bot]
        $::_client conn feed [pay_iq_refusal $iq]
        update
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof bad
        set again [::tacky::core::xml::write [pay_iq_refusal $iq]]
        set again [string map [list "<payment-required xmlns='urn:xmpp:payment:0'/>" \
            "<payment-required xmlns='urn:xmpp:payment:0' reason='verification-failed'/>"] $again]
        $::_client conn feed [::tacky::core::xml::parse $again]
        update
        set mid $::pay_iq_got
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof good
        $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] -from $BOT {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        list $mid [lindex [lmap e $::pay_events { dict get [lrange $e 1 end] -reason }] end] $::pay_iq_got
    } -result {{} verification-failed error}

test payment-dismissing-an-iq-invoice-answers-its-caller-with-the-refusal \
    {dismiss on a refused IQ's invoice gives its caller the refusal it was held on} \
    {*}$pay_common -body {
        set iq [pay_ask_bot]
        $::_client conn feed [pay_iq_refusal $iq]
        update
        tacky payment dismiss -acc $acc -session $BOT_SESSION
        update
        set ::pay_iq_got
    } -result error

test payment-the-librarys-own-iq-hears-the-refusal-at-once \
    {an IQ the library sent itself (no host call running: a disco, a MAM page) refused with an invoice is answered with the refusal at once, as in 1.2; the invoice is held, and its paid retry's result is <Receipt> (FABLE-REVIEW M7)} \
    {*}$pay_common -body {
        set iq [pay_ask_bot -payable 0]
        $::_client conn feed [pay_iq_refusal $iq]
        update
        set at_once $::pay_iq_got
        $::_client conn clear
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof a8f3e1d2
        set r [lindex [pay_written iq] end]
        $::_client conn feed [j iq -type result -id [xsearch $r -get @id] -from $BOT]
        update
        list $at_once [pay_names] $::pay_iq_got
    } -result {error {InvoiceRequired Receipt} error}

test payment-a-held-iq-caller-hears-the-refusal-at-its-timeout \
    {a host's IQ refused with an invoice that is not paid within the request's own timeout is answered then with the refusal; the invoice stays for pay, whose retry's result is then <Receipt> (FABLE-REVIEW M7)} \
    {*}$pay_common -body {
        set iq [pay_ask_bot -timeout 30]
        $::_client conn feed [pay_iq_refusal $iq]
        update
        set before $::pay_iq_got
        set ::pay_wait 0
        after 300 { set ::pay_wait 1 }
        vwait ::pay_wait
        set at_timeout $::pay_iq_got
        set listed [lmap i [tacky payment invoices -acc $acc] { dict get $i session }]
        $::_client conn clear
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof a8f3e1d2
        set r [lindex [pay_written iq] end]
        $::_client conn feed [j iq -type result -id [xsearch $r -get @id] -from $BOT]
        update
        list $before $at_timeout $listed [pay_names] $::pay_iq_got
    } -result [list {} error [list $BOT_SESSION] {InvoiceRequired Receipt} error]

test payment-failall-answers-a-held-iq-caller \
    {iq failAll (the account disabled or closed) answers a held IQ's caller with the refusal it was held on (FABLE-REVIEW M7)} \
    {*}$pay_common -body {
        set iq [pay_ask_bot]
        $::_client conn feed [pay_iq_refusal $iq]
        update
        set before $::pay_iq_got
        $::_client iq failAll "account closed"
        list $before $::pay_iq_got
    } -result {{} error}

test payment-a-paid-iq-refused-again-is-held-on-the-retrys-clock \
    {a paid retry refused again holds the host's caller on the retry's request: its timeout answers the caller with the new refusal (FABLE-REVIEW M7)} \
    {*}$pay_common -body {
        set iq [pay_ask_bot]
        $::_client conn feed [pay_iq_refusal $iq]
        update
        set iqm $::_client.iq
        set saved [$iqm cget -default-timeout]
        $iqm configure -default-timeout 30
        try {
            tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof bad
        } finally {
            $iqm configure -default-timeout $saved
        }
        set again [::tacky::core::xml::write [pay_iq_refusal $iq]]
        set again [string map [list "<payment-required xmlns='urn:xmpp:payment:0'/>" \
            "<payment-required xmlns='urn:xmpp:payment:0' reason='verification-failed'/>"] $again]
        $::_client conn feed [::tacky::core::xml::parse $again]
        update
        set mid $::pay_iq_got
        set ::pay_wait 0
        after 300 { set ::pay_wait 1 }
        vwait ::pay_wait
        list $mid $::pay_iq_got
    } -result {{} error}

test payment-a-paid-iq-after-a-restart-is-a-receipt \
    {after a restart nobody waits on the refused IQ: pay asks it again and its result is <Receipt> for the session} \
    {*}$pay_common -body {
        set iq [pay_ask_bot]
        $::_client conn feed [pay_iq_refusal $iq]
        update
        pay_restart
        $::_client conn clear
        tacky payment pay -acc $acc -session $BOT_SESSION -proof_type preimage -proof a8f3e1d2
        set r [lindex [pay_written iq] end]
        $::_client conn feed [j iq -type result -id [xsearch $r -get @id] -from $BOT]
        update
        list [pay_names] [pay_event Receipt -session] [pay_event Receipt -reference] $::pay_iq_got
    } -result [list {InvoiceRequired Receipt} $BOT_SESSION {} {}]

# XEP-0518 §7's example, its <x/> inside XEP-0158's <captcha/> (the
# example leaves the wrapper out, which XEP-0158 4.1 asks for) and its
# challenge field repeating the message's id (3.3); the invoice beside it.
proc pay_captcha {} {
    set m [pay_fx xep0518-captcha.xml challenge-abc-123]
    set x ""
    set rest {}
    foreach c [dict get $m children] {
        if {[dict get $c tag] eq "x"} { set x $c } else { lappend rest $c }
    }
    dict set m children [list [j captcha -ns urn:xmpp:captcha { j #as-is $x }] {*}$rest]
    $::_client conn feed $m
    update
}
set CAPTCHA_SESSION 9d4e2c01-5b8f-4a3e-b796-0f1e28d7c589

test payment-a-captcha-with-a-payment-field-is-an-invoice-pay-answers \
    {the example's challenge from our server is <Challenge> and <InvoiceRequired> kind captcha naming the challenge; pay answers the form with the session in the payment field, the hidden fields, no answer field and the <payment/> beside the form; the result is <Receipt>} \
    {*}$pay_common -body {
        set ::pay_ch ""
        tacky listen -tag payCh captcha <Challenge> {apply {{ev} { set ::pay_ch [dict get $ev -id] }}}
        pay_captcha
        set listed [lmap i [tacky payment invoices -acc $acc] { list [dict get $i kind] [dict get $i challenge] }]
        $::_client conn clear
        tacky payment pay -acc $acc -session $CAPTCHA_SESSION -proof_type reference -proof R1
        set r [lindex [pay_written iq] end]
        set fields {}
        foreach f [xsearch $r captcha -ns urn:xmpp:captcha x -ns jabber:x:data field] {
            lappend fields [xsearch $f -get @var] [xsearch $f value -get body]
        }
        set paid [xsearch $r captcha -ns urn:xmpp:captcha payment -ns $NS_PAY proof -ns $NS_PAY -get body]
        $::_client conn feed [j iq -type result -id [xsearch $r -get @id] -from security.shakespeare.lit]
        update
        list $::pay_ch [pay_event InvoiceRequired -kind] [pay_event InvoiceRequired -challenge] \
            [pay_event InvoiceRequired -target] $listed [xsearch $r -get @to] $fields $paid \
            [pay_names] [pay_stored]
    } -result [list challenge-abc-123 captcha challenge-abc-123 security.shakespeare.lit \
        {{captcha challenge-abc-123}} security.shakespeare.lit \
        [list FORM_TYPE urn:xmpp:captcha challenge challenge-abc-123 urn:xmpp:payment:0 $CAPTCHA_SESSION] \
        R1 {InvoiceRequired Receipt} {}]

test payment-a-captcha-answered-by-hand-takes-its-invoice \
    {the host answering the challenge's fields itself drops its invoice, and pay on it is then an error} \
    {*}$pay_common -body {
        pay_captcha
        tacky captcha answer -acc $acc -id challenge-abc-123 -values {ocr x} \
            -command {apply {{r} {}}} -onerror {apply {{e} {}}}
        set c [catch {tacky payment pay -acc $acc -session $CAPTCHA_SESSION -proof_type reference -proof R1} e]
        list [tacky payment invoices -acc $acc] $c $e
    } -result [list {} 1 "payment pay: no invoice held under $CAPTCHA_SESSION"]

test payment-a-captcha-without-the-payment-field-holds-no-invoice \
    {an invoice beside a form that has no urn:xmpp:payment:0 field is not read} \
    {*}$pay_common -body {
        set m [pay_fx xep0518-captcha.xml challenge-abc-123]
        set x ""
        set rest {}
        foreach c [dict get $m children] {
            if {[dict get $c tag] eq "x"} { set x $c } else { lappend rest $c }
        }
        dict set x children [lmap f [dict get $x children] {
            if {[dict getdef [dict get $f attrs] var ""] eq "urn:xmpp:payment:0"} continue
            set f
        }]
        dict set m children [list [j captcha -ns urn:xmpp:captcha { j #as-is $x }] {*}$rest]
        $::_client conn feed $m
        update
        list [pay_names] [tacky payment invoices -acc $acc]
    } -result {{} {}}
