# The messaging skeletons of 1.1.6: the wire forms of XEP-0511 Link
# Metadata (linkmeta.tcl), XEP-0466 Ephemeral Messages (ephemeral.tcl),
# XEP-0377 Spam Reporting (blocking.tcl), XEP-0441 MAM Preferences
# (mam.tcl), XEP-0514 Emoji Markup (emojimarkup.tcl) and XEP-0518 Payment
# Required (payment.tcl), as pure procs that nothing calls yet. Each reads
# its specification's own examples (fixtures/messaging-xep/, the version in
# each file's first line) and what it builds reads back the same. The
# methods over them are stubs: test_stubs_messaging.tcl.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set ::skDir [file join [file dirname [info script]] fixtures messaging-xep]

# A fixture as the node the stream would hand over: its leading comment (the
# citation) dropped, and a root with no namespace of its own in jabber:client,
# the stream's default.
proc sk_fx {name} {
    set fd [open [file join $::skDir $name]]
    fconfigure $fd -encoding utf-8
    set t [read $fd]
    close $fd
    set t [string trim [string range $t [expr {[string first "-->" $t] + 3}] end]]
    if {![regexp {^<[^>]*xmlns=} $t]} {
        regsub {^<([A-Za-z-]+)} $t "<\\1 xmlns='jabber:client'" t
    }
    ::tacky::core::xml::parse $t
}

# A node through the writer and the reader, as it would cross the wire.
proc sk_wire {node} {
    ::tacky::core::xml::parse [::tacky::core::xml::write $node]
}

proc sk_child {node tag} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq $tag} { return $c }
    }
    return ""
}

proc sk_msg {children} {
    set m [j message -ns jabber:client -type chat -to bob@example.com]
    dict set m children $children
    return $m
}

# --- XEP-0511 Link Metadata ---------------------------------------------------

test skeleton-linkmeta-reads-the-specs-example \
    {the example's rdf:Description reads as its IRI and every OpenGraph property, the four images in order} \
    -body {
        set d [lindex [linkmeta::parse [sk_fx xep0511-ex1.xml]] 0]
        list [dict get $d about] [dict get $d title] [dict get $d url] \
            [llength [dict get $d images]] [lindex [dict get $d images] 3] \
            [dict get $d alt] [dict get $d type] [dict get $d site_name] [dict get $d video]
    } -result {https://the.link.example.com/what-was-linked-to {The Best Webpage} https://example.com/canonical-url/for/what-was-linked-to 4 data:image/jpeg,... {Alt text for the social media image} website {Example Website} https://videos.example.com/video-embed.html}

test skeleton-linkmeta-built-description-reads-back-the-same \
    {a description built from what the example read, with a language, crosses the wire and reads back unchanged} \
    -body {
        set d [lindex [linkmeta::parse [sk_fx xep0511-ex1.xml]] 0]
        dict set d lang en
        set back [lindex [linkmeta::parse [sk_wire [sk_msg [list [linkmeta::description $d]]]]] 0]
        expr {$back eq $d}
    } -result 1

test skeleton-linkmeta-shows-only-an-attached-data-image \
    {the LinkMetadata of the example takes the data: image and never a URL the sender named; with none, no image} \
    -body {
        set d [lindex [linkmeta::parse [sk_fx xep0511-ex1.xml]] 0]
        set lm [linkmeta::to_link_metadata $d]
        dict set d images {https://link.to.example.com/image.png}
        list [dict get $lm image] [dict get $lm site] [dict get [linkmeta::to_link_metadata $d] image]
    } -result {data:image/jpeg,... {Example Website} {}}

test skeleton-linkmeta-skips-a-description-with-no-about \
    {an rdf:Description naming no IRI is not a preview} \
    -body {
        set d [j Description -ns http://www.w3.org/1999/02/22-rdf-syntax-ns#]
        dict lappend d children [j title -ns https://ogp.me/ns# -body T]
        list [linkmeta::parse [sk_msg [list $d]]] [catch {linkmeta::description {title T}}]
    } -result {{} 1}

# --- XEP-0466 Ephemeral Messages ----------------------------------------------

test skeleton-ephemeral-reads-the-specs-examples \
    {Peter's message carries a week's timer and a body; Rosa's bodiless one is an implicit negotiation of five days} \
    -body {
        set a [sk_fx xep0466-ex2.xml]
        set b [sk_fx xep0466-ex3.xml]
        list [ephemeral::parse $a] [ephemeral::negotiation $a] \
            [ephemeral::parse $b] [ephemeral::negotiation $b]
    } -result {604800 0 432000 1}

test skeleton-ephemeral-built-timer-reads-back \
    {the <ephemeral/> built for a timer crosses the wire and reads back as that timer} \
    -body {
        ephemeral::parse [sk_wire [sk_msg [list [ephemeral::node 432000]]]]
    } -result 432000

test skeleton-ephemeral-refuses-a-timer-that-is-no-unsigned-int \
    {a negative, a non-numeric or an oversized timer is neither built nor read; a message with none has none} \
    -body {
        set bad {}
        foreach t {-1 abc 4294967296} {
            lappend bad [catch {ephemeral::node $t}]
            lappend bad [ephemeral::parse [sk_msg [list [j ephemeral -ns urn:xmpp:ephemeral:0 -timer $t]]]]
        }
        list $bad [ephemeral::parse [sk_msg {}]]
    } -result {{1 {} 1 {} 1 {}} {}}

# --- XEP-0377 Spam Reporting --------------------------------------------------

test skeleton-reporting-reads-the-specs-payloads \
    {the basic, texted and opted-in reports read as their reason, text, language and opt-ins} \
    -body {
        set a [reporting::parse [sk_fx xep0377-basic.xml]]
        set b [reporting::parse [sk_fx xep0377-text.xml]]
        set c [reporting::parse [sk_fx xep0377-optin.xml]]
        list [dict get $a reason] [dict get $a text] \
            [dict get $b text] [dict get $b lang] \
            [dict get $c report_origin] [dict get $c third_party] [dict get $b third_party]
    } -result {spam {} {Never came trouble to my house like this.} en 1 1 0}

test skeleton-reporting-reads-the-stanza-ids-of-a-block \
    {the block item's report carries both stanza ids, stamped by the reported JID} \
    -body {
        set item [sk_child [sk_child [sk_fx xep0377-ids.xml] block] item]
        set r [reporting::parse [sk_child $item report]]
        list [dict get $item attrs jid] [dict get $r ids]
    } -result {romeo@example.net {{by romeo@example.net id 28482-98726-73623} {by romeo@example.net id 38383-38018-18385}}}

test skeleton-reporting-built-report-reads-back-the-same \
    {a report built from what the example read (ids, text, opt-ins) and put in a block item crosses the wire and reads back unchanged} \
    -body {
        set item [sk_child [sk_child [sk_fx xep0377-ids.xml] block] item]
        set r [reporting::parse [sk_child $item report]]
        set built [reporting::node spam -text [dict get $r text] -lang en \
            -ids [lmap i [dict get $r ids] {dict get $i id}] -by romeo@example.net \
            -report_origin 1 -third_party 1]
        set back [sk_wire [reporting::item romeo@example.net $built]]
        set r2 [reporting::parse [sk_child $back report]]
        dict set r lang en
        dict set r report_origin 1
        dict set r third_party 1
        list [dict get $back attrs jid] [expr {$r2 eq $r}]
    } -result {romeo@example.net 1}

test skeleton-reporting-names-only-the-xeps-reasons \
    {abuse is urn:xmpp:reporting:abuse; another reason is refused; a report naming none is not read} \
    -body {
        list [dict get [reporting::node abuse] attrs reason] [catch {reporting::node rude}] \
            [reporting::parse [j report -ns urn:xmpp:reporting:1]]
    } -result {urn:xmpp:reporting:abuse 1 {}}

# --- XEP-0441 MAM Preferences --------------------------------------------------

test skeleton-mamprefs-reads-the-specs-answers \
    {the server's first answer is roster with empty lists; the set lists romeo always and montague never} \
    -body {
        list [mamprefs::parse [sk_child [sk_fx xep0441-result.xml] prefs]] \
            [mamprefs::parse [sk_child [sk_fx xep0441-set.xml] prefs]]
    } -result {{default roster always {} never {}} {default roster always romeo@montague.lit never montague@montague.lit}}

test skeleton-mamprefs-built-prefs-read-back-the-same \
    {the <prefs/> built from the example's set crosses the wire and reads back unchanged; the get's is empty} \
    -body {
        set p [mamprefs::parse [sk_child [sk_fx xep0441-set.xml] prefs]]
        set back [mamprefs::parse [sk_wire [mamprefs::node [dict get $p default] \
            [dict get $p always] [dict get $p never]]]]
        set q [mamprefs::query]
        list [expr {$back eq $p}] [dict get $q tag] [dict get $q ns] [dict get $q children] [dict get $q attrs]
    } -result {1 prefs urn:xmpp:mam:2 {} {}}

test skeleton-mamprefs-refuses-an-unknown-default \
    {a default other than always, never or roster is neither built nor read} \
    -body {
        list [catch {mamprefs::node sometimes {} {}}] \
            [mamprefs::parse [j prefs -ns urn:xmpp:mam:2 -default sometimes]]
    } -result {1 {}}

# --- XEP-0514 Emoji Markup ------------------------------------------------------

test skeleton-emojimarkup-reads-the-specs-examples \
    {the first example's one emoji and the second's two read as their spans, names and hashes, each matched to its own file} \
    -body {
        set one [emojimarkup::parse [sk_fx xep0514-ex1.xml]]
        set two [emojimarkup::parse [sk_fx xep0514-ex2.xml]]
        set e [lindex $one 0]
        list [llength $one] [dict get $e begin] [dict get $e end] [dict get $e name] \
            [dict get $e hashes] [dict get $e file name] [dict get $e file height] \
            [lmap x $two {list [dict get $x begin] [dict get $x end] [dict get $x name] [file tail [dict get $x file url]]}]
    } -result {1 42 43 pondering {sha3-256 ENeyvkxcfv8dmL4HBrF3JU1OX1BfpNV3YbhlEb20ReU=} pondering 64 {{34 44 laughing laughing.png} {69 80 pondering pondering.png}}}

test skeleton-emojimarkup-built-markup-reads-back-the-same \
    {the markup and the files built from what the second example read cross the wire and read back unchanged} \
    -body {
        set m [sk_fx xep0514-ex2.xml]
        set read [emojimarkup::parse $m]
        set kids [list [j body -ns jabber:client -body [xsearch $m body -get body]] \
            [emojimarkup::markup $read]]
        foreach e $read { lappend kids [emojimarkup::file_sharing [dict get $e file]] }
        expr {[emojimarkup::parse [sk_wire [sk_msg $kids]]] eq $read}
    } -result 1

test skeleton-emojimarkup-inserts-at-an-empty-span-and-refuses-a-hashless-one \
    {start equal to end is an insertion and reads back, with no file matching it; an emoji with no hash is neither built nor read} \
    -body {
        set e [dict create begin 5 end 5 name x hashes {sha-256 AAAA}]
        set back [emojimarkup::parse [sk_wire [sk_msg [list [emojimarkup::markup [list $e]]]]]]
        set hashless [j markup -ns urn:xmpp:markup:0]
        set span [j span -ns urn:xmpp:markup:0 -start 0 -end 1]
        dict lappend span children [j emoji -ns urn:xmpp:markup:emoji:0 -name y]
        dict lappend hashless children $span
        list $back [catch {emojimarkup::markup {{begin 0 end 1 name y hashes {}}}}] \
            [emojimarkup::parse [sk_msg [list $hashless]]]
    } -result {{{begin 5 end 5 name x hashes {sha-256 AAAA} file {}}} 1 {}}

test skeleton-emojimarkup-is-no-style-to-the-markup-reader \
    {the message module's XEP-0394 reader makes nothing of an emoji span, so a received custom emoji shows as its fallback text as in 1.1.5} \
    -body {
        set m [sk_fx xep0514-ex2.xml]
        content::parse_markup $m [xsearch $m body -get body] {}
    } -result {}

# --- XEP-0518 Payment Required ---------------------------------------------------

test skeleton-payment-reads-the-rooms-refusal \
    {the MUC service's error reads as auth with the invoice: its session, expiry, purpose, description and three options, the SEPA one with its QR payload} \
    -body {
        set r [payreq::required [sk_fx xep0518-presence-error.xml]]
        set inv [dict get $r invoice]
        set o [lindex [dict get $inv options] 0]
        list [dict get $r type] [dict get $r reason] [dict get $r text] \
            [dict get $inv session] \
            [clock format [dict get $inv expires] -format %Y-%m-%dT%H:%M:%SZ -gmt 1] \
            [dict get $inv purpose] [string range [dict get $inv description] 0 20] \
            [llength [dict get $inv options]] [dict get $o label] [dict get $o proof] \
            [string range [dict get $o uri] 0 21] [lindex [split [dict get $o qr] \n] 0] \
            [dict get [lindex [dict get $inv options] 2] qr]
    } -result {auth {} {An entry fee of EUR 5.00 is required to join this room.} c4a1f902-7d3b-4e8c-a510-2f9b0e6d3178 2026-04-19T14:00:00Z {Premium room monthly entry} {Pay once per calendar} 3 {Bank transfer (SEPA)} reference payto://iban/DE0220040 BCD {}}

test skeleton-payment-reads-a-pending-payment-and-a-bots-refusal \
    {settling is wait, payment-pending, retry after an hour, no invoice; the bot's message error carries two Lightning options} \
    -body {
        set p [payreq::required [sk_fx xep0518-pending.xml]]
        set b [payreq::required [sk_fx xep0518-message-error.xml]]
        list [dict get $p type] [dict get $p reason] [dict get $p retry_after] [dict get $p invoice] \
            [dict get $b type] [lmap o [dict get $b invoice options] {dict get $o proof}]
    } -result {wait payment-pending 3600 {} auth {preimage preimage}}

test skeleton-payment-builds-the-retry-and-the-invoice-request \
    {the <payment/> proof and the <get-invoice/> built read as the examples' own} \
    -body {
        set ex [sk_child [sk_fx xep0518-retry.xml] payment]
        set built [sk_wire [payreq::payment a3f7c291-84d0-4b2e-9b1a-0f3e2d1c5678 preimage \
            a8f3e1d2b4c9078564fae012cc3d99a1b5e7d0f3a2c81496057832bd7e4f0c1a]]
        set gex [sk_child [sk_fx xep0518-get-invoice.xml] get-invoice]
        set g [sk_wire [payreq::get_invoice muc-entry upperroom@conference.shakespeare.lit]]
        list [dict get $built attrs] [dict get $ex attrs] \
            [string equal [dict get [sk_child $built proof] body] [dict get [sk_child $ex proof] body]] \
            [dict get [sk_child $built proof] attrs] \
            [expr {[lsort -stride 2 [dict get $g attrs]] eq [lsort -stride 2 [dict get $gex attrs]]}]
    } -result {{session a3f7c291-84d0-4b2e-9b1a-0f3e2d1c5678} {session a3f7c291-84d0-4b2e-9b1a-0f3e2d1c5678} 1 {type preimage} 1}

test skeleton-payment-built-invoice-reads-back-the-same \
    {the invoice of the service's IQ answer and of the room's refusal, built again from what was read, cross the wire and read back unchanged} \
    -body {
        set a [payreq::invoice [sk_child [sk_fx xep0518-invoice-result.xml] invoice]]
        set err [sk_child [sk_fx xep0518-presence-error.xml] error]
        set b [payreq::invoice [sk_child $err invoice]]
        list [expr {[payreq::invoice [sk_wire [payreq::invoice_node $a]]] eq $a}] \
            [expr {[payreq::invoice [sk_wire [payreq::invoice_node $b]]] eq $b}] \
            [dict get $a session]
    } -result {1 1 3c91b2e4-6f07-4a2d-b839-5e0f17d9c823}

test skeleton-payment-reads-the-receipt-and-nothing-else \
    {the bot's receipt reads as its session, reference and settlement; a plain message is no payment error, an invoice with no session none} \
    -body {
        set r [payreq::receipt [sk_child [sk_fx xep0518-receipt.xml] receipt]]
        list [dict get $r session] [string range [dict get $r reference] 0 7] \
            [clock format [dict get $r settled] -format %Y-%m-%dT%H:%M:%SZ -gmt 1] \
            [payreq::required [sk_fx xep0518-retry.xml]] \
            [payreq::invoice [j invoice -ns urn:xmpp:payment:0]]
    } -result {a3f7c291-84d0-4b2e-9b1a-0f3e2d1c5678 a8f3e1d2 2026-03-20T09:01:14Z {} {}}
