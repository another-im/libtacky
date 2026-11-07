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
                $::_client.payment Retry $BOT_SESSION [lindex [pay_written message] end]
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
