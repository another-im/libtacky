# tacky_matrix's megolm/0 side (tacky/xmpp/encryption/olm/matrix.tcl,
# docs/protocol/megolm-0.md): Olm and Megolm between XMPP accounts with no
# gateway, on megolm_fixture.tcl -- juliet's devices c and e, romeo's d, a
# PEP service per account and messages between bare JIDs.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::megolmfixture

set ::mgx::common [::mgx::makeEnv]
# The same with servers that have megolm-0 §4.1's claim service.
set ::mgx::makeEnvClaim [::mgx::makeEnv {set ::mgx::ClaimService 1}]

# ---- the device and its item (megolm-0 §1, §2) ---------------------------------

test megolm-device-ids-are-the-computed-ones \
    {the user id is the JID's, the device id the hash of the bare JID, the resource and the Ed25519 key} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set own [c matrix own_keys]
        list [dict get $own mxid] \
            [expr {[dict get $own device_id] eq [::mgx::G device_id juliet@capulet.lit balcony [dict get $own ed25519]]}] \
            [regexp {^[A-Z2-7]{16}$} [dict get $own device_id]]
    } -result {@juliet:capulet.lit 1 1}

test megolm-publishes-the-device-item \
    {at <Ready> the node holds one item, its id the device id, with the signed device keys and a signed fallback key, published open with max_items max} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set dev [::mgx::dev c]
        set items [::mgx::items $::mgx::JULIET $::mgx::NS]
        set devItems [lmap i $items { if {[xsearch $i -get @id] eq "cross-signing"} continue; set i }]
        set item [lindex $devItems 0]
        set d [xsearch $item device -ns $::mgx::NS -get node]
        set got [::mgx::G check_device $::mgx::JULIET [xsearch $item -get @id] [xsearch $d -get @id] [xsearch $d keys -get body]]
        set fb [::mgx::G check_fallback [::mgx::mxid c] $dev [dict get $got ed25519] [xsearch $d fallback -get body]]
        set pub [lindex [::mgx::wrote c pubsub] 0]
        set opts {}
        foreach p [::mgx::wrote c pubsub] {
            if {[xsearch $p pubsub publish -get @node] ne $::mgx::NS} continue
            xsearch $p pubsub publish-options x field -script f {
                dict set opts [xsearch $f -get @var] [xsearch $f value -get body]
            }
        }
        list [llength $devItems] [expr {[dict get $got device_id] eq $dev}] [string match signed_curve25519:* [dict get $fb id]] \
            [dict getdef $opts pubsub#access_model ""] [dict getdef $opts pubsub#max_items ""] \
            [expr {"$::mgx::NS+notify" in [dict get [c caps own] features]}] [expr {$::mgx::NS in [dict get [c caps own] features]}]
    } -result {1 1 1 open max 1 1}

test megolm-a-reconnect-publishes-nothing-new \
    {the item is published once: a second <Ready> with the same keys writes no publish of the node} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set ::mgx::Wire {}
        set ::mgx::Up {}
        ::mgx::up c
        lmap p [::mgx::wrote c pubsub] {
            if {[xsearch $p pubsub publish -get @node] ne $::mgx::NS} continue
            xsearch $p pubsub publish item -get @id
        }
    } -result {}

test megolm-a-new-device-publishes-behind-its-omemo-lists \
    {at a first sign-in neither the device item nor the one-time keys go out before both OMEMO lists, and both do behind them} \
    {*}$::mgx::makeEnvClaim -body {
        ::mgx::up c
        set order [lmap p [::mgx::wrote c pubsub] {
            switch -glob -- [xsearch $p pubsub publish -get @node] {
                https://ns.another.im/megolm/* { string cat megolm }
                urn:xmpp:omemo:2:devices - eu.siacs.conversations.axolotl.devicelist { string cat list }
                default continue
            }
        }]
        list [lrange $order 0 1] [expr {"megolm" in $order}] [expr {"list" in [lrange $order 2 end]}] \
            [llength [::mgx::items $::mgx::JULIET $::mgx::NS]] \
            [expr {[llength [::mgx::items $::mgx::JULIET $::mgx::NS#otk]] > 0}]
    } -result {{list list} 1 0 1 1}

test megolm-two-devices-of-one-account-see-each-other \
    {c and e each publish their item; each lists the other as a device of our own user} \
    {*}$::mgx::common -body {
        ::mgx::up {c e}
        list [expr {[::mgx::dev c] ne [::mgx::dev e]}] \
            [lsort [lmap d [c matrix devices -mxid [::mgx::mxid c]] { dict get $d device_id }]] \
            [expr {[lsort [lmap d [e matrix devices -mxid [::mgx::mxid e]] { dict get $d device_id }]]
                eq [lsort [list [::mgx::dev c] [::mgx::dev e]]]}]
    } -match glob -result {1 {* *} 1}

# ---- a 1:1 chat (megolm-0 §3..§7) ---------------------------------------------------

test megolm-state-of-a-chat-that-is-none \
    {matrix state of a contact: not encrypted, the two members, can_encrypt once romeo's node is read} \
    {*}$::mgx::common -body {
        ::mgx::up
        c matrix state -jid $::mgx::ROMEO
        ::mgx::pump
        set st [c matrix state -jid $::mgx::ROMEO]
        list [dict get $st encrypted] [dict get $st gateway] [dict get $st can_encrypt] [dict get $st reason] \
            [lsort [lmap m [dict get $st members] { dict get $m mxid }]] \
            [lmap m [dict get $st members] { llength [dict get $m devices] }] [c matrix entryOf $::mgx::ROMEO]
    } -result {0 0 1 {} {@juliet:capulet.lit @romeo:montague.lit} {2 1} {}}

test megolm-set-encrypted-needs-a-device \
    {with romeo never up his node is empty: the chat is not turned on, the host is told so by <State> encrypted 0 once his node was read, and a send goes the ordinary way} \
    {*}$::mgx::common -body {
        ::mgx::up {c e}
        set ::_emitted {}
        c matrix set_encrypted -jid $::mgx::ROMEO
        ::mgx::pump
        list [dict get [c matrix state -jid $::mgx::ROMEO] encrypted] [c matrix Routes $::mgx::ROMEO] \
            [dict get [c matrix state -jid $::mgx::ROMEO] reason] \
            [lmap ev [::mgx::events matrix <State>] { if {[dict get $ev -jid] ne $::mgx::ROMEO} continue; dict get $ev -encrypted }]
    } -result {0 0 no_devices 0}

test megolm-a-dm-both-ways \
    {set_encrypted, then a send: the room key in <to-device/> messages to the bare JIDs, the event in the megolm/0 namespace with the EME hint, no gateway iq; romeo reads it as juliet's Megolm row; his chat, whose OMEMO is on, stays OMEMO and is offered the switch (since 1.3.0, FR13 C1: <MegolmOffer>, state megolm_offer); once he switches, his answer comes back} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set ts [c message send -chat $::mgx::ROMEO -body "wherefore"]
        ::mgx::pump
        set tds [::mgx::wrote c to-device $::mgx::NS]
        set evs [::mgx::wrote c event $::mgx::NS]
        set ev [lindex $evs 0]
        set row [lindex [::mgx::rows d $::mgx::JULIET] 0]
        set offers [lmap o [::mgx::events matrix <MegolmOffer>] {
            if {[dict get $o -jid] ne $::mgx::JULIET} continue
            dict get $o -sender
        }]
        set offered [list [d matrix IsMegolm $::mgx::JULIET] [dict get [d matrix state -jid $::mgx::JULIET] megolm_offer] $offers]
        ::mgx::on d
        d message send -chat $::mgx::JULIET -body "here"
        ::mgx::pump
        list [lsort -unique [lmap t $tds { xsearch $t -get @to }]] \
            [lsort -unique [lmap t $tds { xsearch $t to-device -get @type }]] \
            [llength $evs] [xsearch $ev -get @to] [xsearch $ev -get @type] \
            [xsearch $ev encryption -ns urn:xmpp:eme:0 -get @namespace] \
            [expr {[xsearch $ev origin-id -ns urn:xmpp:sid:0 -get @id] eq [xsearch $ev -get @id]}] \
            [dict get $row body] [dict get $row encryption] \
            [dict get [d matrix entryOf $::mgx::JULIET] encrypted] \
            [::mgx::bodies c $::mgx::ROMEO] [dict get [lindex [::mgx::rows c $::mgx::ROMEO] 1] encryption] \
            [llength [::mgx::wrote c device https://ns.another.im/matrix-e2e/0]] $offered \
            [dict get [d matrix state -jid $::mgx::JULIET] megolm_offer]
    } -result [list {juliet@capulet.lit romeo@montague.lit} m.room.encrypted 1 romeo@montague.lit chat \
        https://ns.another.im/megolm/0 1 wherefore matrix 1 {wherefore here} matrix 0 \
        {0 1 juliet@capulet.lit} 0]

test megolm-our-other-device-reads-the-carbon \
    {e gets the room key through the to-device message to our own bare JID and reads c's send as our own row; romeo's answer reaches both; e's chat, OMEMO, is offered the switch, not switched (since 1.3.0)} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "from the balcony"
        ::mgx::pump
        ::mgx::on d
        d message send -chat $::mgx::JULIET -body "from the garden"
        ::mgx::pump
        set row [lindex [::mgx::rows e $::mgx::ROMEO] 0]
        list [::mgx::bodies e $::mgx::ROMEO] [dict get $row encryption] \
            [expr {[dict get $row sender_fp] eq [dict get [c matrix own_keys] ed25519]}] \
            [e matrix IsMegolm $::mgx::ROMEO] [dict get [e matrix state -jid $::mgx::ROMEO] megolm_offer]
    } -result {{{from the balcony} {from the garden}} matrix 1 0 1}

test megolm-the-plaintext-names-its-stanza \
    {an event put under another origin-id is refused: its plaintext names the id it was written for} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "once"
        ::mgx::pump
        set ev [lindex [::mgx::wrote c event $::mgx::NS] 0]
        set kids [lmap k [dict get $ev children] {
            if {[dict get $k tag] eq "origin-id"} { j origin-id -ns urn:xmpp:sid:0 -id forged-1 } else { set k }
        }]
        d conn feed [dict replace $ev children $kids attrs [dict merge [dict get $ev attrs] \
            [dict create id forged-1 from [::mgx::full c]]]]
        ::mgx::pump
        ::mgx::bodies d $::mgx::JULIET
    } -result {once}

test megolm-a-stranger-cannot-turn-a-chat-on \
    {an <event/> that opens nowhere leaves the chat as it was: not Megolm, sends ordinary} \
    {*}$::mgx::common -body {
        ::mgx::up
        d conn feed [j message -from [::mgx::full c] -to $::mgx::ROMEO -type chat -id x1 {
            j body -body "Encrypted message"
            j event -ns $::mgx::NS -type m.room.encrypted -body {{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"AAAA","device_id":"X","session_id":"nope","ciphertext":"AAAA"}}
            j origin-id -ns urn:xmpp:sid:0 -id x1
        }]
        ::mgx::pump
        list [d matrix Routes $::mgx::JULIET] [d matrix IsMegolm $::mgx::JULIET]
    } -result {0 0}

# Since 1.3.0 (FR13 C1): a received Megolm event never takes a chat out of
# OMEMO; the switch is the user's (set_encrypted).
proc ::mgx::offers {jid} {
    lmap o [::mgx::events matrix <MegolmOffer>] {
        if {[dict get $o -jid] ne $jid} continue
        dict get $o -sender
    }
}

test megolm-an-event-in-an-omemo-chat-is-offered-once \
    {two Megolm messages into romeo's chat with juliet, whose OMEMO is on: both read, the chat stays OMEMO, <MegolmOffer> told once} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "one"
        ::mgx::pump
        c message send -chat $::mgx::ROMEO -body "two"
        ::mgx::pump
        list [::mgx::bodies d $::mgx::JULIET] [d matrix IsMegolm $::mgx::JULIET] [d omemo IsEnabled $::mgx::JULIET] \
            [::mgx::offers $::mgx::JULIET]
    } -result {{one two} 0 1 juliet@capulet.lit}

test megolm-an-event-in-a-chat-without-omemo-turns-it-on \
    {romeo switched OMEMO off in his chat with juliet: her first Megolm message turns it Megolm (megolm-0 §5.1), with no offer} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        d omemo set_enabled -jid $::mgx::JULIET -value 0
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "plainly"
        ::mgx::pump
        list [::mgx::bodies d $::mgx::JULIET] [d matrix IsMegolm $::mgx::JULIET] \
            [dict get [d matrix state -jid $::mgx::JULIET] megolm_offer] [::mgx::offers $::mgx::JULIET]
    } -result {plainly 1 0 {}}

# Since 1.3.0 (FR13 C3): once the user verified a member, the member's
# devices not verified get no room key (m.room_key.withheld m.unverified),
# as OMEMO trusts nobody blind after a verification.
test megolm-a-verified-users-unverified-device-gets-no-key \
    {romeo verified juliet's balcony device by hand: his send withholds the key from her tomb device (m.unverified, <KeyWithheld>, attention 1); verified too, it gets the key at the next send} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on d
        d matrix trust -mxid [::mgx::mxid c] -device [::mgx::dev c] -trust verified
        set ::_emitted {}
        d message send -chat $::mgx::JULIET -body "for the balcony"
        ::mgx::pump
        set held [lmap ev [::mgx::events matrix <KeyWithheld>] {
            list [dict get $ev -jid] [expr {[dict get $ev -mxid] eq [::mgx::mxid c]}] \
                [expr {[dict get $ev -devices] eq [list [::mgx::dev e]]}]
        }]
        set codes [lsort -unique [lmap t [::mgx::wrote d to-device $::mgx::NS] { xsearch $t to-device -get @type }]]
        set out [list $held [dict get [d matrix state -jid $::mgx::JULIET] attention] \
            [::mgx::bodies c $::mgx::ROMEO] [llength [::mgx::bodies e $::mgx::ROMEO]] \
            [expr {[lindex [::mgx::bodies e $::mgx::ROMEO] 0] ne "for the balcony"}] [expr {"m.room_key.withheld" in $codes}]]
        d matrix trust -mxid [::mgx::mxid e] -device [::mgx::dev e] -trust verified
        d message send -chat $::mgx::JULIET -body "for the tomb"
        ::mgx::pump
        lappend out [lindex [::mgx::bodies e $::mgx::ROMEO] end] [dict get [d matrix state -jid $::mgx::JULIET] attention] \
            [llength [::mgx::events matrix <KeyWithheld>]]
    } -result {{{juliet@capulet.lit 1 1}} 1 {{for the balcony}} 1 1 1 {for the tomb} 0 1}

test megolm-an-unverified-user-gets-every-device-the-key \
    {with nobody of juliet's verified, romeo's send gives the key to both her devices and withholds nothing} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on d
        set ::_emitted {}
        d message send -chat $::mgx::JULIET -body "for both"
        ::mgx::pump
        list [::mgx::bodies c $::mgx::ROMEO] [::mgx::bodies e $::mgx::ROMEO] [llength [::mgx::events matrix <KeyWithheld>]] \
            [dict get [d matrix state -jid $::mgx::JULIET] attention]
    } -result {{{for both}} {{for both}} 0 0}

test megolm-a-new-device-of-our-own-is-told \
    {since 1.3.0 (FR13 C3): a device that joins our own cross-signed account, not signed by it, is <NewDevice> on the device that holds the seeds} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        ::mgx::on
        set ::_emitted {}
        ::mgx::up e
        c matrix QueryOwn
        ::mgx::pump
        lsort -unique [lmap ev [::mgx::events matrix <NewDevice>] {
            if {[dict get $ev -device] ne [::mgx::dev e]} continue
            dict get $ev -mxid
        }]
    } -result {@juliet:capulet.lit}

# ---- one-time keys (megolm-0 §4) ------------------------------------------------------

test megolm-live-claims-are-bounded-in-all \
    {since 1.3.0 (FR13 C7): fresh keys to live claims are CLAIM_ALL_PER_MIN a minute in all, whoever asks: an asker past that, a new one too, gets the fallback key} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set keep $::tacky::xmpp::client::matrix::CLAIM_ALL_PER_MIN
        set ::tacky::xmpp::client::matrix::CLAIM_ALL_PER_MIN 3
        set out {}
        for {set i 0} {$i < 5} {incr i} {
            c conn clear
            c conn feed [j iq -type get -from asker$i@elsewhere.lit/r -to [::mgx::full c] -id cl$i {
                j claim -ns $::mgx::NS { j key -device [::mgx::dev c] }
            }]
            update
            set r [lindex [lmap s [c conn get_written] { if {[xsearch $s -get @id] ne "cl$i"} continue; set s }] 0]
            lappend out [xsearch $r claim key -get @fallback]
        }
        set ::tacky::xmpp::client::matrix::CLAIM_ALL_PER_MIN $keep
        set out
    } -result {0 0 0 1 1}

test megolm-a-live-claim-brings-a-fresh-key \
    {no claim service: the server answers service-unavailable once, then the claim goes to the device's full JID, which answers a key it never published (fallback 0)} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "claimed"
        ::mgx::pump
        set live {}
        foreach w $::mgx::Wire {
            lassign $w who s
            if {$who ne "d" || [xsearch $s -get @type] ne "result"} continue
            foreach k [xsearch $s claim key] { lappend live [xsearch $k -get @fallback] }
        }
        # (The ids are counters per kind and may be equal: the keys differ.)
        set fbKey ""
        foreach i [::mgx::items $::mgx::ROMEO $::mgx::NS] {
            if {[xsearch $i -get @id] ne [::mgx::dev d]} continue
            set fb [::mgx::M jparse [xsearch $i device fallback -get body]]
            set fbKey [::mgx::M jval $fb [lindex [::mgx::M jkeys $fb] 0] key]
        }
        set liveKey ""
        foreach w $::mgx::Wire {
            lassign $w who s
            if {$who ne "d" || [xsearch $s -get @type] ne "result"} continue
            foreach k [xsearch $s claim key] { set liveKey [::mgx::M jval [::mgx::M jparse [xsearch $k -get body]] key] }
        }
        list $live [expr {$fbKey ne "" && $liveKey ne "" && $liveKey ne $fbKey}] [::mgx::bodies d $::mgx::JULIET] \
            [llength [lsort -unique [lmap x $::mgx::Claims { lindex $x 1 }]]]
    } -result {0 1 claimed 2}

test megolm-the-fallback-key-reaches-an-offline-device \
    {romeo published and went away: the session is made with his fallback key, the key and the event wait in his archive, and he reads the message when he is back} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        ::mgx::down d
        c message send -chat $::mgx::ROMEO -body "while you were out"
        ::mgx::pump
        set before [::mgx::bodies d $::mgx::JULIET]
        lappend ::mgx::Up d
        ::mgx::replay d
        list $before [::mgx::bodies d $::mgx::JULIET]
    } -result {{} {{while you were out}}}

# The answers C gave the claims whose ids match PAT: fallback of each.
proc ::mgx::claimed {pat} {
    lmap w $::mgx::Wire {
        lassign $w who s
        if {$who ne "c" || [xsearch $s -get @type] ne "result" || ![string match $pat [xsearch $s -get @id]]} continue
        xsearch $s claim key -get @fallback
    }
}
# A claim for CL's key by somebody who never writes.
proc ::mgx::ask2 {cl} {
    $cl conn feed [j iq -type get -from nobody@elsewhere.lit/r -to [full $cl] -id idle {
        j claim -ns $::mgx::NS { j key -device [dev $cl] }
    }]
    pump
}
proc ::mgx::ask {from id} {
    c conn feed [j iq -type get -from $from -to [::mgx::full c] -id $id {
        j claim -ns $::mgx::NS { j key -device [::mgx::dev c] }
    }]
}

test megolm-live-keys-not-used-are-bounded \
    {keys handed out to live claims and used by no message are CLAIM_OPEN_EACH to one account and CLAIM_OPEN in all in a day, whatever a minute lets through and over a restart: past that the fallback key; a day later there are fresh ones again} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set C ::tacky::xmpp::client::matrix
        set keep {}
        foreach {v n} {CLAIM_OPEN 5 CLAIM_OPEN_EACH 3} { dict set keep $v [set ${C}::$v]; set ${C}::$v $n }
        try {
            for {set i 0} {$i < 4} {incr i} { ::mgx::ask one@elsewhere.lit/r$i a$i }
            for {set i 0} {$i < 3} {incr i} { ::mgx::ask two@elsewhere.lit/r b$i }
            ::mgx::pump
            # What the store kept is what a restart reads.
            set kept [dict size [[c store] module_get [c account_id] matrix live]]
            set st [lindex [c.matrix.rows info vars St] 0]
            dict set $st live [dict map {k e} [dict get [set $st] live] { list [expr {[lindex $e 0] - 86400001}] [lindex $e 1] }]
            ::mgx::ask one@elsewhere.lit/r c0
            ::mgx::pump
            list [::mgx::claimed a*] [::mgx::claimed b*] $kept [::mgx::claimed c*]
        } finally {
            dict for {v n} $keep { set ${C}::$v $n }
        }
    } -result {{0 0 0 1} {0 0 1} 5 0}

test megolm-a-live-key-used-counts-no-more \
    {the key a live claim got stands among those handed out until the message made with it comes} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set before [dict size [d matrix Get live {}]]
        ::mgx::ask2 d
        set asked [dict size [d matrix Get live {}]]
        c message send -chat $::mgx::ROMEO -body "uses one"
        ::mgx::pump
        list $before $asked [dict size [d matrix Get live {}]] [::mgx::bodies d $::mgx::JULIET]
    } -result {0 1 1 {{uses one}}}

test megolm-a-live-claims-answer-is-held-to-the-device \
    {the answer of a live claim is taken only while the device is the asked resource's by its keys: one whose key was changed or that was blocked while the claim was out gives no fresh key, the fallback is used} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set m [::mgx::mxid d]
        set dev [::mgx::dev d]
        set full [::mgx::full d]
        set rec [c matrix Get device/$m/$dev]
        set acc [::tacky::olm account new]
        ::tacky::olm account generate_one_time_keys $acc 1
        set asked {}
        mock_rename ::tacky_matrix_claims OnClaim OnClaim.real
        mock_proc ::tacky_matrix_claims OnClaim {how tok m d verdict answer} { lappend ::mgx_verdicts $verdict }
        set ::mgx_verdicts {}
        try {
            set ok [j iq -type result -from $full -id x]
            c matrix OnClaimLive $full 1 $m $dev ok $ok
            c matrix OnClaimLive $full 1 $m $dev ok [j iq -type result -from $::mgx::ROMEO/other -id x]
            set st [lindex [c.matrix.rows info vars St] 0]
            dict set $st device/$m/$dev [dict replace $rec trust blocked]
            c matrix OnClaimLive $full 1 $m $dev ok $ok
            dict set $st device/$m/$dev [dict replace $rec ed25519 [dict get [::tacky::olm account identity $acc] ed25519]]
            c matrix OnClaimLive $full 1 $m $dev ok $ok
            dict set $st device/$m/$dev $rec
        } finally {
            mock_rename ::tacky_matrix_claims OnClaim {}
            mock_rename ::tacky_matrix_claims OnClaim.real OnClaim
        }
        set ::mgx_verdicts
    } -result {ok refused refused refused}

test megolm-a-claim-for-another-device-is-missing \
    {a live claim naming a device that is not the one asked answers <missing/>, never a key} \
    {*}$::mgx::common -body {
        ::mgx::up
        c conn feed [j iq -type get -id q1 -from [::mgx::full d] -to [::mgx::full c] {
            j claim -ns $::mgx::NS { j key -device AAAAAAAAAAAAAAAA }
        }]
        ::mgx::pump
        set a [lindex [lmap w $::mgx::Wire { lassign $w who s; if {$who ne "c" || [xsearch $s -get @id] ne "q1"} continue; set s }] 0]
        list [xsearch $a -get @type] [xsearch $a claim missing -get @device] [llength [xsearch $a claim key]]
    } -result {result AAAAAAAAAAAAAAAA 0}

test megolm-live-claims-are-rate-limited \
    {the eleventh claim of one account in a minute gets the fallback key} \
    {*}$::mgx::common -body {
        ::mgx::up
        set dev [::mgx::dev c]
        for {set i 0} {$i < 11} {incr i} {
            c conn feed [j iq -type get -id r$i -from [::mgx::full d] -to [::mgx::full c] {
                j claim -ns $::mgx::NS { j key -device $dev }
            }]
        }
        ::mgx::pump
        set fl {}
        foreach w $::mgx::Wire {
            lassign $w who s
            if {$who ne "c" || ![string match r* [xsearch $s -get @id]]} continue
            lappend fl [xsearch $s claim key -get @fallback]
        }
        list [llength $fl] [lrange $fl 0 9] [lindex $fl 10]
    } -result {11 {0 0 0 0 0 0 0 0 0 0} 1}

# ---- to-device (megolm-0 §3) -------------------------------------------------------------

test megolm-a-to-device-copy-is-taken-once \
    {the archive's copy of a to-device message taken live changes nothing, and one from a room or to another account is not taken} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "one"
        ::mgx::pump
        set seq [d matrix Get seq 0]
        ::mgx::replay d
        set again [d matrix Get seq 0]
        set td [lindex [lmap s [dict get $::mgx::Archive $::mgx::ROMEO] { if {[xsearch $s to-device -get node] eq ""} continue; set s }] 0]
        d conn feed [dict replace $td attrs [dict merge [dict get $td attrs] [dict create type groupchat from room@muc.example/juliet id g1]]]
        d conn feed [dict replace $td attrs [dict merge [dict get $td attrs] [dict create to someone@else.example id g2]]]
        ::mgx::pump
        list [expr {$seq > 0}] [expr {$again == $seq}] [expr {[d matrix Get seq 0] == $seq}] [::mgx::bodies d $::mgx::JULIET]
    } -result {1 1 1 one}

# ---- edits, reactions, retractions (megolm-0 §6) ------------------------------------------

test megolm-an-edit-names-the-event-by-its-origin-id \
    {our edit is an m.replace of "$" and the message's origin-id; romeo's row and our other device's are corrected, the old text a revision} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set ts [c message send -chat $::mgx::ROMEO -body "frist"]
        ::mgx::pump
        c message edit -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $ts] -body "first"
        ::mgx::pump
        set row [lindex [::mgx::rows d $::mgx::JULIET] 0]
        list [::mgx::bodies c $::mgx::ROMEO] [::mgx::bodies d $::mgx::JULIET] [::mgx::bodies e $::mgx::ROMEO] \
            [expr {[dict get $row edited_ts] != 0}] \
            [lmap r [d message revisions -chat $::mgx::JULIET -id [row_id_of d $::mgx::JULIET [dict get $row timestamp]]] { dict get $r body }]
    } -result {first first first 1 {frist first}}

test megolm-a-reaction-and-its-taking-back \
    {a reaction is an m.reaction inside Megolm, on the row of every device; taken back by an m.room.redaction inside Megolm} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set ts [c message send -chat $::mgx::ROMEO -body "react to me"]
        ::mgx::pump
        set drow [lindex [::mgx::rows d $::mgx::JULIET] 0]
        d message react -chat $::mgx::JULIET -id [row_id_of d $::mgx::JULIET [dict get $drow timestamp]] -emoji 👍
        ::mgx::pump
        set erow [lindex [::mgx::rows e $::mgx::ROMEO] 0]
        set out [list [dict keys [c message messagestore reactionsForMessage $::mgx::ROMEO $ts]] \
            [dict keys [e message messagestore reactionsForMessage $::mgx::ROMEO [dict get $erow timestamp]]] \
            [dict keys [d message messagestore reactionsForMessage $::mgx::JULIET [dict get $drow timestamp]]]]
        d message react -chat $::mgx::JULIET -id [row_id_of d $::mgx::JULIET [dict get $drow timestamp]] -emoji 👍
        ::mgx::pump
        lappend out [dict keys [c message messagestore reactionsForMessage $::mgx::ROMEO $ts]] \
            [dict keys [d message messagestore reactionsForMessage $::mgx::JULIET [dict get $drow timestamp]]] \
            [llength [::mgx::wrote d redact]] [llength [::mgx::bodies c $::mgx::ROMEO]]
    } -result {👍 👍 👍 {} {} 0 1}

test megolm-a-retraction-rides-inside-megolm \
    {message retract: an m.room.redaction event, no iq; the row retracted on every device with its text kept as a revision; romeo cannot retract juliet's message} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set ts [c message send -chat $::mgx::ROMEO -body "take it back"]
        ::mgx::pump
        set drow [lindex [::mgx::rows d $::mgx::JULIET] 0]
        # romeo's device forges a redaction of juliet's event: refused.
        d matrix NativeRedact $::mgx::JULIET "\$[dict get [lindex [::mgx::rows c $::mgx::ROMEO] 0] own_id]"
        ::mgx::pump
        set forged [dict get [lindex [::mgx::rows c $::mgx::ROMEO] 0] retracted]
        c message retract -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $ts]
        ::mgx::pump
        set drow [lindex [::mgx::rows d $::mgx::JULIET] 0]
        set erow [lindex [::mgx::rows e $::mgx::ROMEO] 0]
        list $forged [dict get [lindex [::mgx::rows c $::mgx::ROMEO] 0] retracted] [dict get $drow retracted] \
            [dict get $erow retracted] [llength [::mgx::rows d $::mgx::JULIET]] \
            [expr {"take it back" in [lmap r [d message revisions -chat $::mgx::JULIET -id [row_id_of d $::mgx::JULIET [dict get $drow timestamp]]] { dict get $r body }]}] \
            [llength [::mgx::wrote c redact]]
    } -result {0 1 1 1 1 1 0}

test megolm-a-retraction-that-does-not-go-leaves-the-row \
    {message retract whose event cannot go (or not yet): the row stands, told as <EditRefused>, and nothing says it was taken back} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set ts [c message send -chat $::mgx::ROMEO -body "stays"]
        ::mgx::pump
        set ::_emitted {}
        mock_rename ::tacky_matrix_sendqueue Plan Plan.real
        mock_proc ::tacky_matrix_sendqueue Plan {chat job} { $self Done $chat $job "no way" }
        try {
            c message retract -chat $::mgx::ROMEO -id [row_id_of c $::mgx::ROMEO $ts]
            ::mgx::pump
        } finally {
            mock_rename ::tacky_matrix_sendqueue Plan {}
            mock_rename ::tacky_matrix_sendqueue Plan.real Plan
        }
        set row [lindex [::mgx::rows c $::mgx::ROMEO] 0]
        list [dict get $row retracted] [dict get $row body] [lmap e [::mgx::events message <EditRefused>] {
            list [dict get $e -change] [dict get $e -error]
        }]
    } -result {0 stays {{retract {no way}}}}

test megolm-a-chat-once-megolm-never-goes-plain \
    {with romeo's devices gone from his node the send still is Megolm (to nobody of his), never a plain body} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        dict unset ::mgx::Pep $::mgx::ROMEO
        ::mgx::notify $::mgx::ROMEO $::mgx::NS {} [list [::mgx::dev d]]
        ::mgx::pump
        set ::mgx::Wire {}
        c message send -chat $::mgx::ROMEO -body "still sealed"
        ::mgx::pump
        set plain 0
        foreach w $::mgx::Wire {
            lassign $w who s
            if {$who eq "c" && [dict get $s tag] eq "message" && [xsearch $s body -get body] eq "still sealed"} { set plain 1 }
        }
        list $plain [llength [::mgx::wrote c event $::mgx::NS]] [c matrix Routes $::mgx::ROMEO]
    } -result {0 1 1}

test megolm-a-chat-of-megolm-with-the-module-off-takes-nothing-in-the-clear \
    {olm_enabled 0 in a build with Olm: send, send_file, edit and react in a chat that was Megolm's are refused {MESSAGE CARRIER_OFF matrix} and nothing leaves; a chat beside it goes on; on again, the chat is Megolm's as before} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set ts [c message send -chat $::mgx::ROMEO -body "sealed"]
        ::mgx::pump
        [c cget -owner] setting set -key olm_enabled -value 0
        c matrix OnSetting olm_enabled 0
        set ::mgx::Wire {}
        set path [makeFile "x" off.txt]
        set id [row_id_of c $::mgx::ROMEO $ts]
        set out {}
        foreach call {
            {c message send -chat $::mgx::ROMEO -body "in the clear"}
            {c message send_file -chat $::mgx::ROMEO -path $path -mime text/plain}
            {c message edit -chat $::mgx::ROMEO -id $id -body "in the clear"}
            {c message react -chat $::mgx::ROMEO -id $id -emoji x}
        } {
            lappend out [expr {[catch $call err o] ? [dict get $o -errorcode] : "went"}]
        }
        ::mgx::pump
        set left [llength [lmap w $::mgx::Wire { if {[lindex $w 0] ne "c" || [dict get [lindex $w 1] tag] ne "message"} continue; set w }]]
        c message send -chat nurse@capulet.lit -body "plain as ever"
        [c cget -owner] setting set -key olm_enabled -value 1
        c matrix OnSetting olm_enabled 1
        ::mgx::pump
        c message send -chat $::mgx::ROMEO -body "sealed again"
        ::mgx::pump
        list [lsort -unique $out] $left [::mgx::bodies d $::mgx::JULIET]
    } -result {{{MESSAGE CARRIER_OFF matrix}} 0 {sealed {sealed again}}}

test megolm-one-chat-one-mode \
    {turning Megolm on switches the chat's OMEMO off} \
    {*}$::mgx::common -body {
        ::mgx::up
        c omemo set_enabled -jid $::mgx::ROMEO -value 1
        set before [c omemo is_enabled -jid $::mgx::ROMEO]
        ::mgx::on
        list $before [c omemo is_enabled -jid $::mgx::ROMEO]
    } -result {1 0}

# ---- rooms (megolm-0 §5, §7) ----------------------------------------------------------------

test megolm-a-room-is-a-megolm-room-of-its-members \
    {a members-only, non-anonymous room: set_encrypted, then a groupchat event in megolm/0 that the other member and our other device read; the room id is the hash of its JID; the keys go to the members' bare JIDs, never to the room; romeo's room, OMEMO, is offered the switch, not switched (since 1.3.0, FR13 C1)} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c e d} { ::mgx::join $cl $::mgx::ROOM }
        c matrix set_encrypted -jid $::mgx::ROOM
        ::mgx::pump
        c message send -chat $::mgx::ROOM?join -body "under the trees"
        ::mgx::pump
        set st [c matrix state -jid $::mgx::ROOM]
        set ev [lindex [::mgx::wrote c event $::mgx::NS] 0]
        list [dict get $st encrypted] [dict get $st direct] \
            [expr {[dict get $st room_id] eq [::mgx::G room_id $::mgx::ROOM]}] \
            [xsearch $ev -get @type] [xsearch $ev -get @to] \
            [lsort -unique [lmap t [::mgx::wrote c to-device $::mgx::NS] { xsearch $t -get @to }]] \
            [::mgx::bodies d $::mgx::ROOM?join] [::mgx::bodies e $::mgx::ROOM?join] [::mgx::bodies c $::mgx::ROOM?join] \
            [dict get [lindex [::mgx::rows d $::mgx::ROOM?join] 0] encryption] [d matrix IsMegolm $::mgx::ROOM?join] \
            [dict get [d matrix state -jid $::mgx::ROOM] megolm_offer]
    } -result [list 1 0 1 groupchat orchard@rooms.capulet.lit {juliet@capulet.lit romeo@montague.lit} \
        {{under the trees}} {{under the trees}} {{under the trees}} matrix 0 1]

test megolm-the-sign-of-a-mention \
    {a room's Megolm message says in the clear whether it names somebody (hints-0.md): 0 for plain words, 1 for a mention, for a reply; none in a one-to-one chat} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c e d} { ::mgx::join $cl $::mgx::ROOM }
        c matrix set_encrypted -jid $::mgx::ROOM
        c matrix set_encrypted -jid $::mgx::ROMEO
        ::mgx::pump
        set chat $::mgx::ROOM?join
        set ts [c message send -chat $chat -body plain]
        ::mgx::pump
        c message send -chat $chat -body "@romeo hi" -mentions [list [dict create begin 0 end 6 uri xmpp:$::mgx::ROMEO]]
        ::mgx::pump
        c message send -chat $chat -body yes -reply_to_id [row_id_of c $chat $ts]
        ::mgx::pump
        c message send -chat $::mgx::ROMEO -body alone
        ::mgx::pump
        lmap ev [::mgx::wrote c event $::mgx::NS] {
            list [xsearch $ev -get @type] [xsearch $ev mention -ns https://ns.another.im/hints/0 -get @any]
        }
    } -result {{groupchat 0} {groupchat 1} {groupchat 1} {chat {}}}

test megolm-a-mention-goes-inside-the-event \
    {a mention in a Megolm chat between XMPP accounts is on the sender's row, inside the event and not outside it, and on the reader's row, which it names; a correction moves it with its words; a file's caption has it; one that is no range of the text is refused} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c e d} { ::mgx::join $cl $::mgx::ROOM }
        c matrix set_encrypted -jid $::mgx::ROOM
        ::mgx::pump
        set chat $::mgx::ROOM?join
        set last {{cl} { set r [lindex [::mgx::rows $cl $::mgx::ROOM?join] end]
            list [lmap m [dict get $r mentions] { list [string range [dict get $r body] [dict get $m begin] [dict get $m end]-1] [dict get $m uri] }] \
                [dict get $r mentions_me] }}
        set who [dict create begin 3 end 9 uri xmpp:$::mgx::ROOM/romeo-d]
        set ts [c message send -chat $chat -body "hi @romeo there" -mentions [list $who]]
        ::mgx::pump
        set out [list [apply $last c] [apply $last d] [apply $last e]]
        c message edit -chat $chat -id [row_id_of c $chat $ts] -body "oh, hi @romeo there"
        ::mgx::pump
        lappend out [apply $last c] [apply $last d]
        lappend out [catch {c message send -chat $chat -body "hi" -mentions [list [dict create begin 0 end 9 uri xmpp:$::mgx::ROOM/romeo-d]]}]
        c message send_file -chat $chat -path [makeFile "words" note.txt] -mime text/plain -caption "  @romeo read" \
            -mentions [list [dict create begin 2 end 8 uri xmpp:$::mgx::ROOM/romeo-d]]
        ::mgx::pump
        lappend out [apply $last c] [apply $last d]
        lappend out [llength [concat [::mgx::wrote c reference urn:xmpp:reference:0] [::mgx::wrote c mention urn:xmpp:mentions:0]]]
    } -result [string map [list R [list [list [list @romeo xmpp:$::mgx::ROOM/romeo-d]]]] {{R 0} {R 1} {R 0} {R 0} {R 1} 1 {R 0} {R 1} 0}]

test megolm-a-mention-in-an-event-whose-key-comes-late \
    {the row of an event that waited for its key names whom the event names once it opens} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c e d} { ::mgx::join $cl $::mgx::ROOM }
        c matrix set_encrypted -jid $::mgx::ROOM
        ::mgx::pump
        set chat $::mgx::ROOM?join
        c message send -chat $chat -body first
        ::mgx::pump
        set st [lindex [d.matrix.rows info vars St] 0]
        set k [lindex [d matrix Keys megolm_in/*] 0]
        set rec [d matrix Get $k]
        dict unset $st $k
        c message send -chat $chat -body "@romeo late" -mentions [list [dict create begin 0 end 6 uri xmpp:$::mgx::ROOM/romeo-d]]
        ::mgx::pump
        set row [lindex [::mgx::rows d $chat] end]
        set out [list [dict get $row unreadable] [dict get $row mentions_me]]
        dict set $st $k $rec
        d matrix DecryptInPlace $chat [dict get $row origin_id]
        set row [lindex [::mgx::rows d $chat] end]
        lappend out [dict get $row body] [dict get $row mentions_me] [llength [dict get $row mentions]]
    } -result {matrix_key 0 {@romeo late} 1 1}

test megolm-a-peers-mentions-are-held-to-the-rules \
    {a Megolm content's mentions are a peer's word: a place past the text, an address that is none and a wrong kind are left out, more than 64 are not read; Matrix's m.mentions alone names people with no place, a peer's odd shapes nothing} \
    {*}$::mgx::common -body {
        ::mgx::up
        set F $::tacky::xmpp::client::matrix::F_MENTIONS
        set jm [::mgx::mxid d]
        set kids {{json body} {
            lmap k [c matrix MentionKids [::mgx::M jparse $json] $body] { list [dict get $k tag] [dict filter [dict get $k attrs] key begin end uri jid mentions] }
        }}
        set many [join [lrepeat 80 "{\"begin\":0,\"end\":2,\"uri\":\"xmpp:a@b.lit\"}"] ,]
        list [apply $kids "{\"$F\":\[{\"begin\":0,\"end\":99,\"uri\":\"xmpp:a@b.lit\"},{\"begin\":0,\"end\":2,\"uri\":\"http://x/\"},{\"begin\":0,\"end\":2,\"uri\":\"xmpp:a@b.lit\",\"kind\":\"hat\"},7,{\"begin\":0,\"end\":2,\"uri\":\"xmpp:a@b.lit\"}\]}" "hi all"] \
            [llength [apply $kids "{\"$F\":\[$many\]}" "hi all"]] \
            [apply $kids "{\"m.mentions\":{\"user_ids\":\[\"$jm\",5,\"x\"\],\"room\":true}}" "hi all"] \
            [apply $kids "{\"m.mentions\":\"all\",\"$F\":{\"begin\":1}}" "hi all"]
    } -result [list {{reference {begin 0 end 2 uri xmpp:a@b.lit}}} 64 \
        [list [list mention [list jid $::mgx::ROMEO]] {mention {mentions urn:xmpp:mentions:0#channel}}] {}]

test megolm-a-room-authors-by-its-occupant-list \
    {since 1.3.0 (FR13 C6): the author of a room's event is whom the room's presence showed behind the nick, not the <x muc#user><item jid/> the stanza carries: romeo naming juliet there is still romeo} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c e d} { ::mgx::join $cl $::mgx::ROOM }
        set forged [j message -from $::mgx::ROOM/romeo-d -to [::mgx::full e] -type groupchat -id f1 {
            j x -ns http://jabber.org/protocol/muc#user { j item -jid [::mgx::full c] }
        }]
        set plain [j message -from $::mgx::ROOM/romeo-d -to [::mgx::full e] -type groupchat -id f2]
        list [e matrix NativeAuthor $forged $::mgx::ROOM?join] [e matrix NativeAuthor $plain $::mgx::ROOM?join]
    } -result {@romeo:montague.lit @romeo:montague.lit}

test megolm-a-send-right-after-the-join-waits-for-the-member-list \
    {since 1.3.0-rc9: a message written into a Megolm room at once after the join, its member lists asked and not answered yet, is not failed: it waits, and goes to the members once the lists come (romeo reads it); a room that never answers fails the send NATIVE_WAIT_MS after} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c e d} { ::mgx::join $cl $::mgx::ROOM }
        c matrix set_encrypted -jid $::mgx::ROOM
        ::mgx::pump
        c muc leave -jid $::mgx::ROOM
        ::mgx::pump
        set ::mgx::HoldAdmin 1
        ::mgx::join c $::mgx::ROOM
        set list [dict get [c muc MemberList $::mgx::ROOM] list]
        c message send -chat $::mgx::ROOM?join -body "the first words"
        ::mgx::pump
        set before [list [::mgx::bodies d $::mgx::ROOM?join] \
            [lmap r [::mgx::rows c $::mgx::ROOM?join] { dict get $r server_status }]]
        ::mgx::releaseAdmin
        ::mgx::pump
        after 1200 {set ::mgx::_w 1}
        vwait ::mgx::_w
        ::mgx::pump
        set after [list [::mgx::bodies d $::mgx::ROOM?join] \
            [lmap r [::mgx::rows c $::mgx::ROOM?join] { dict get $r encryption }]]
        # Never answered: the send fails once the wait is over.
        set keep [set ::tacky::xmpp::client::matrix::NATIVE_WAIT_MS]
        set ::tacky::xmpp::client::matrix::NATIVE_WAIT_MS 300
        c muc leave -jid $::mgx::ROOM
        ::mgx::pump
        set ::mgx::HoldAdmin 1
        ::mgx::join c $::mgx::ROOM
        # The room's members as asked for the first send are stale now.
        set [lindex [c.matrix.chatrooms info vars Fresh] 0] {}
        c message send -chat $::mgx::ROOM?join -body "into the silence"
        ::mgx::pump
        after 1500 {set ::mgx::_w 1}
        vwait ::mgx::_w
        ::mgx::pump
        set ::tacky::xmpp::client::matrix::NATIVE_WAIT_MS $keep
        set last [lindex [::mgx::rows c $::mgx::ROOM?join] end]
        list $list $before $after [dict get $last body] [dict get $last server_status] \
            [lsearch -exact [::mgx::bodies d $::mgx::ROOM?join] "into the silence"]
    } -result {pending {{} pending} {{{the first words}} matrix} {into the silence} failed -1}

test megolm-a-line-to-a-room-that-is-away-waits-for-the-join \
    {since 1.5.0 (seen on a rig): the rooms' service is not back after a server restart; a line written into a Megolm room waits past NATIVE_WAIT_MS, which counts from the join; the service back, the next line joins the room at once and both are read, once, in order} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c e d} { ::mgx::join $cl $::mgx::ROOM }
        c matrix set_encrypted -jid $::mgx::ROOM
        c bookmarks item -jid $::mgx::ROOM -autojoin 1 -nick juliet-c
        ::mgx::pump
        set keep [list $::tacky::xmpp::client::matrix::NATIVE_WAIT_MS $::tacky_bookmarks::JoinAgainMs]
        set ::tacky::xmpp::client::matrix::NATIVE_WAIT_MS 300
        set ::tacky_bookmarks::JoinAgainMs 0
        try {
            set ::mgx::RoomsAway 1
            dict unset ::mgx::Rooms $::mgx::ROOM occupants c
            ::mgx::relink c
            set [lindex [c.matrix.chatrooms info vars Fresh] 0] {}
            c message send -chat $::mgx::ROOM?join -body "into the gap"
            ::mgx::pump
            after 1500 {set ::mgx::_w 1}
            vwait ::mgx::_w
            ::mgx::pump
            set held [lmap r [::mgx::rows c $::mgx::ROOM?join] { dict get $r server_status }]
            set ::mgx::RoomsAway 0
            c message send -chat $::mgx::ROOM?join -body "and after"
            ::mgx::pump
            after 1200 {set ::mgx::_w 1}
            vwait ::mgx::_w
            ::mgx::pump
        } finally {
            lassign $keep ::tacky::xmpp::client::matrix::NATIVE_WAIT_MS ::tacky_bookmarks::JoinAgainMs
        }
        list $held [::mgx::bodies d $::mgx::ROOM?join] \
            [lmap r [::mgx::rows c $::mgx::ROOM?join] { dict get $r server_status }]
    } -result {pending {{into the gap} {and after}} {{} {}}}

test megolm-no-megolm-in-a-semi-anonymous-room \
    {a room that hides its occupants' JIDs or is open cannot be turned on, and says why} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::LOBBY [dict create $::mgx::JULIET owner] $::mgx::OPEN
        ::mgx::join c $::mgx::LOBBY
        list [::mgx::code {c matrix set_encrypted -jid $::mgx::LOBBY}] \
            [dict get [c matrix state -jid $::mgx::LOBBY] can_encrypt] [dict get [c matrix state -jid $::mgx::LOBBY] reason]
    } -result {{MATRIX ANONYMOUS_ROOM} 0 anonymous_room}

test megolm-the-members-we-knew-stay-while-a-room-does-not-say \
    {a Megolm room joined again whose member lists are asked and not answered yet has the members we knew, and our session of it stands; when they come without romeo, he is none and the session ends} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c d} { ::mgx::join $cl $::mgx::ROOM }
        c matrix set_encrypted -jid $::mgx::ROOM
        ::mgx::pump
        c message send -chat $::mgx::ROOM?join -body one
        ::mgx::pump
        set now {{} {
            set k [lindex [c matrix Keys room/*] 0]
            list [lsort [dict keys [dict get [c matrix Get $k] members]]] \
                [dict getdef [c matrix Get megolm_out/[string range $k 5 end]] members_changed 0]
        }}
        set out [list [apply $now]]
        foreach cl {d c} { $cl muc leave -jid $::mgx::ROOM }
        ::mgx::pump
        set ::mgx::HoldAdmin 1
        ::mgx::join c $::mgx::ROOM
        c matrix state -jid $::mgx::ROOM
        c message send -chat $::mgx::ROOM?join -body two
        ::mgx::pump
        lappend out [dict get [c muc MemberList $::mgx::ROOM] list] [apply $now]
        dict set ::mgx::Rooms $::mgx::ROOM members [dict create $::mgx::JULIET owner]
        ::mgx::releaseAdmin
        ::mgx::pump
        lappend out [apply $now]
    } -result {{{@juliet:capulet.lit @romeo:montague.lit} 0} pending {{@juliet:capulet.lit @romeo:montague.lit} 0} {@juliet:capulet.lit 1}}

test megolm-an-event-does-not-turn-a-mux-channel \
    {a Megolm line comes in a room: where the room is a MUX channel, whose mode is its item's, the line is read and the chat's mode stays; in one that is none, the next line turns the chat Megolm} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c d} { ::mgx::join $cl $::mgx::ROOM }
        c matrix set_encrypted -jid $::mgx::ROOM
        d omemo set_enabled -jid $::mgx::ROOM -value 0
        ::mgx::pump
        set out {}
        foreach channel {general ""} {
            mock_rename ::tacky_mux ChannelOf ChannelOf.real
            mock_proc ::tacky_mux ChannelOf {jid} [list return $channel]
            try {
                c message send -chat $::mgx::ROOM?join -body line
                ::mgx::pump
            } finally { mock_rename ::tacky_mux ChannelOf {}; mock_rename ::tacky_mux ChannelOf.real ChannelOf }
            lappend out [lindex [::mgx::bodies d $::mgx::ROOM?join] end] [d matrix IsMegolm $::mgx::ROOM?join]
        }
        set out
    } -result {line 0 line 1}

test megolm-no-megolm-in-an-open-room \
    {a room that shows its occupants' JIDs but lets anybody in cannot be turned on, and says why} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::LOBBY [dict create $::mgx::JULIET owner $::mgx::ROMEO member] \
            {http://jabber.org/protocol/muc muc_open muc_nonanonymous muc_persistent urn:xmpp:occupant-id:0}
        ::mgx::join c $::mgx::LOBBY
        set code [::mgx::code {c matrix set_encrypted -jid $::mgx::LOBBY}]
        ::mgx::pump
        list $code [dict get [c matrix state -jid $::mgx::LOBBY] can_encrypt] [dict get [c matrix state -jid $::mgx::LOBBY] reason]
    } -result {{MATRIX OPEN_ROOM} 0 open_room}

test megolm-a-member-removed-reads-nothing-after \
    {romeo is removed from the room: our next send is under a new session he gets no key of; fed the stanza all the same he cannot open it} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
        foreach cl {c d} { ::mgx::join $cl $::mgx::ROOM }
        c matrix set_encrypted -jid $::mgx::ROOM
        ::mgx::pump
        c message send -chat $::mgx::ROOM?join -body "for both"
        ::mgx::pump
        set sid1 [::mgx::M jval [::mgx::M jparse [xsearch [lindex [::mgx::wrote c event $::mgx::NS] end] event -get body]] session_id]
        ::mgx::affiliate $::mgx::ROOM $::mgx::ROMEO none
        set ::mgx::Wire {}
        c message send -chat $::mgx::ROOM?join -body "after he left"
        ::mgx::pump
        set sid2 [::mgx::M jval [::mgx::M jparse [xsearch [lindex [::mgx::wrote c event $::mgx::NS] end] event -get body]] session_id]
        set toRomeo [llength [lmap t [::mgx::wrote c to-device $::mgx::NS] { if {[xsearch $t -get @to] ne $::mgx::ROMEO} continue; set t }]]
        d conn feed [lindex [dict get $::mgx::Rooms $::mgx::ROOM log] end]
        ::mgx::pump
        list [expr {$sid1 ne $sid2}] $toRomeo [::mgx::bodies d $::mgx::ROOM?join] \
            [lsort [lmap m [c matrix members -jid $::mgx::ROOM] { dict get $m mxid }]]
    } -match glob -result {1 0 {{for both}*} @juliet:capulet.lit}

test megolm-a-newcomer-reads-nothing-from-before \
    {romeo becomes a member after two messages: he gets the session at its current index, opens what follows and neither of the two before, whatever backlog he is handed} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner]
        ::mgx::join c $::mgx::ROOM
        # Alone in the room: on by our own word once romeo is a member; the
        # two first messages go while he is none.
        ::mgx::affiliate $::mgx::ROOM $::mgx::ROMEO member
        c matrix set_encrypted -jid $::mgx::ROOM
        ::mgx::pump
        ::mgx::affiliate $::mgx::ROOM $::mgx::ROMEO none
        c message send -chat $::mgx::ROOM?join -body "before one"
        c message send -chat $::mgx::ROOM?join -body "before two"
        ::mgx::pump
        ::mgx::affiliate $::mgx::ROOM $::mgx::ROMEO member
        ::mgx::join d $::mgx::ROOM
        c message send -chat $::mgx::ROOM?join -body "welcome"
        ::mgx::pump
        ::mgx::backlog d $::mgx::ROOM
        set rows [::mgx::rows d $::mgx::ROOM?join]
        list [lmap r $rows { if {[dict get $r unreadable] ne ""} continue; dict get $r body }] \
            [llength [lmap r $rows { if {[dict get $r unreadable] eq ""} continue; set r }]]
    } -result {welcome 2}

# ---- trust (megolm-0 §8) -------------------------------------------------------------------

proc ::mgx::sasOf {cl} {
    set out ""
    foreach e $::_emitted {
        if {[lindex $e 0] ne "matrix" || [lindex $e 1] ne "<Sas>"} continue
        set d [lrange $e 2 end]
        if {[dict getdef $d -acc ""] eq [::mgx::bare $cl]} { set out $d }
    }
    return $out
}
proc ::mgx::trustOf {cl mxid dev} {
    foreach d [$cl matrix devices -mxid $mxid] {
        if {[dict get $d device_id] eq $dev} { return [dict get $d trust] }
    }
    return ""
}

test megolm-sas-between-two-accounts \
    {verify_user to romeo's device over to-device messages: he accepts, the same seven emoji on both sides, both match: each device verified on the other, <DeviceTrust> told} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        c matrix state -jid $::mgx::ROMEO
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        set s [c matrix verify_user -mxid [::mgx::mxid d] -device [::mgx::dev d]]
        ::mgx::pump
        set theirs [::mgx::sasOf d]
        d matrix sas_accept -txn [dict get $theirs -txn]
        ::mgx::pump
        set a [::mgx::sasOf c]
        set b [::mgx::sasOf d]
        set out [list [dict get $a -stage] [dict get $b -stage] \
            [expr {[llength [dict get $a -emoji]] == 7 && [dict get $a -emoji] eq [dict get $b -emoji]}]]
        c matrix sas_match -txn [dict get $a -txn]
        d matrix sas_match -txn [dict get $b -txn]
        ::mgx::pump
        lappend out [dict get [::mgx::sasOf c] -stage] [dict get [::mgx::sasOf d] -stage] \
            [::mgx::trustOf c [::mgx::mxid d] [::mgx::dev d]] [::mgx::trustOf d [::mgx::mxid c] [::mgx::dev c]] \
            [expr {[llength [::mgx::events matrix <DeviceTrust>]] >= 2}] \
            [llength [::mgx::wrote c to-device https://ns.another.im/matrix-e2e/0]]
    } -result {keys keys 1 done done verified verified 1 0}

test megolm-sas-in-a-megolm-chat \
    {in a Megolm 1:1, verify_user -mxid alone runs the verification as events of the chat: romeo accepts, the same emoji on both, both match, each device verified on the other; both sides name it by the request's event id} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body hello
        ::mgx::pump
        ::mgx::on d
        set s [c matrix verify_user -mxid [::mgx::mxid d]]
        ::mgx::pump
        set theirs [::mgx::sasOf d]
        d matrix sas_accept -txn [dict get $theirs -txn]
        ::mgx::pump
        set a [::mgx::sasOf c]
        set b [::mgx::sasOf d]
        set out [list [dict get $a -stage] [dict get $b -stage] [dict getdef $a -reason ""] [dict getdef $b -reason ""] \
            [expr {[llength [dict get $a -emoji]] == 7 && [dict get $a -emoji] eq [dict get $b -emoji]}]]
        c matrix sas_match -txn [dict get $a -txn]
        d matrix sas_match -txn [dict get $b -txn]
        ::mgx::pump
        lappend out [dict get [::mgx::sasOf c] -stage] [dict get [::mgx::sasOf d] -stage] \
            [::mgx::trustOf c [::mgx::mxid d] [::mgx::dev d]] [::mgx::trustOf d [::mgx::mxid c] [::mgx::dev c]] \
            [expr {[dict get [::mgx::sasOf c] -txn] ne ""}] [string match {$*} [dict get [::mgx::sasOf d] -txn]]
    } -result {keys keys {} {} 1 done done verified verified 1 1}

test megolm-verify-user-without-a-device-picks-the-one-here \
    {from a 1:1 chat that is not Megolm, verify_user -mxid alone goes to the peer's device that is online} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        c matrix state -jid $::mgx::ROMEO
        ::mgx::pump
        set s [c matrix verify_user -mxid [::mgx::mxid d]]
        ::mgx::pump
        list [dict get $s device] [expr {[dict get $s device] eq [::mgx::dev d]}] [dict get [::mgx::sasOf d] -stage]
    } -match glob -result {* 1 requested}

# Juliet's <Sas> events by device: {client {txn stage reason emoji} ...},
# the last each client emitted (c and e are one account: -acc is the same,
# so they are told apart by the device the event names on romeo's side
# and by what each holds).
proc ::mgx::sasHeld {cl key} {
    if {[catch {$cl matrix SasView $key} v]} { return "" }
    list [dict get $v stage] [dict get $v reason] [llength [dict get $v emoji]]
}
proc ::mgx::sasKeys {cl} {
    dict keys [set [lsearch -inline [$cl.matrix.verification info vars] *::Sas]]
}

test megolm-sas-a-request-answered-on-another-device-ends-there \
    {in a Megolm 1:1 both of juliet's devices take romeo's request in; c accepts: e never takes romeo's start as its own (no accept, no emoji of its own), it ends m.accepted on c's ready, sending nothing; c and romeo reach the same seven emoji} \
    {*}$::mgx::common -body {
        ::mgx::up {c e d}
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body hello
        ::mgx::pump
        ::mgx::on d
        d message send -chat $::mgx::JULIET -body hi
        ::mgx::pump
        set s [d matrix verify_user -mxid [::mgx::mxid c]]
        ::mgx::pump
        set key [lindex [::mgx::sasKeys c] end]
        set out [list [::mgx::sasHeld c $key] [::mgx::sasHeld e $key]]
        set before [llength [::mgx::wrote e message]]
        c matrix sas_accept -txn $key
        ::mgx::pump
        set dv [d matrix SasView [dict get $s txn]]
        set cv [c matrix SasView $key]
        lappend out [::mgx::sasHeld c $key] [::mgx::sasHeld e $key] [dict get $dv stage] \
            [expr {[dict get $dv emoji] eq [dict get $cv emoji]}] \
            [expr {[llength [::mgx::wrote e message]] - $before}]
    } -result {{requested {} 0} {requested {} 0} {keys {} 7} {cancelled m.accepted 0} keys 1 0}

test megolm-sas-a-request-declined-on-another-device-ends-there \
    {juliet's c declines romeo's in-chat request (sas_cancel): romeo hears m.user, and e, which took the request in too, ends with the same code} \
    {*}$::mgx::common -body {
        ::mgx::up {c e d}
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body hello
        ::mgx::pump
        ::mgx::on d
        d message send -chat $::mgx::JULIET -body hi
        ::mgx::pump
        set s [d matrix verify_user -mxid [::mgx::mxid c]]
        ::mgx::pump
        set key [lindex [::mgx::sasKeys c] end]
        c matrix sas_cancel -txn $key
        ::mgx::pump
        set dv [d matrix SasView [dict get $s txn]]
        list [dict get $dv stage] [dict get $dv reason] [::mgx::sasHeld e $key]
    } -result {cancelled m.user {cancelled m.user 0}}

test megolm-sas-a-to-device-request-declined-reaches-the-requester \
    {romeo's to-device request to c, declined there (sas_cancel): romeo's own verification leaves its wait, cancelled m.user, <Sas> told} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        set s [d matrix verify_user -mxid [::mgx::mxid c] -device [::mgx::dev c]]
        ::mgx::pump
        set txn [dict get $s txn]
        set out [list [lindex [::mgx::sasHeld c $txn] 0]]
        set ::_emitted {}
        c matrix sas_cancel -txn $txn
        ::mgx::pump
        set told [lmap e [::mgx::events matrix <Sas>] {
            if {[dict get $e -acc] ne $::mgx::ROMEO} continue
            list [dict get $e -stage] [dict get $e -reason]
        }]
        lappend out [::mgx::sasHeld d $txn] [lindex $told end]
    } -result {requested {cancelled m.user 0} {cancelled m.user}}

test megolm-sas-a-request-nobody-answers-times-out-at-the-requester \
    {ten minutes after romeo's request with no answer, romeo's verification is cancelled m.timeout, <Sas> told, and c hears the cancel} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        set s [d matrix verify_user -mxid [::mgx::mxid c] -device [::mgx::dev c]]
        ::mgx::pump
        set txn [dict get $s txn]
        set ::_emitted {}
        d matrix Tick [expr {[clock milliseconds] + 9 * 60000}]
        set early [lindex [::mgx::sasHeld d $txn] 0]
        d matrix Tick [expr {[clock milliseconds] + 10 * 60000 + 1000}]
        ::mgx::pump
        # Romeo's is let go in the same tick (over and past its time), once told.
        set told [lmap e [::mgx::events matrix <Sas>] {
            if {[dict get $e -acc] ne $::mgx::ROMEO} continue
            list [dict get $e -txn] [dict get $e -stage] [dict get $e -reason]
        }]
        list $early [expr {$told eq [list [list $txn cancelled m.timeout]]}] [::mgx::sasHeld c $txn]
    } -result {requested 1 {cancelled m.timeout 0}}

test megolm-sas-a-stale-request-from-the-archive-is-not-taken \
    {a to-device request whose timestamp is an hour old (read again from the archive at a catch-up), or ten minutes ahead, opens no verification; one of now does} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        set dev [::mgx::dev c]
        set n 0
        foreach ago [list 3600000 -600000 0] {
            set txn stale[incr n]
            set body [::mgx::M jtext [::mgx::M jobj from_device [::mgx::M jstr [::mgx::dev d]] \
                methods [::mgx::M jarr [::mgx::M jstr m.sas.v1]] \
                timestamp [::mgx::M jint [expr {[clock milliseconds] - $ago}]] transaction_id [::mgx::M jstr $txn]]]
            c conn feed [j message -from [::mgx::full d] -to $::mgx::JULIET -type chat -id td$n {
                j to-device -ns $::mgx::NS -type m.key.verification.request -txn td$n {
                    j device -id $dev -body $body
                }
            }]
            ::mgx::pump
        }
        lsort [::mgx::sasKeys c]
    } -result {stale3}

test megolm-sas-an-answer-that-cannot-go-ends-the-verification \
    {romeo's in-chat request reaches e, whose own 1:1 with romeo is not Megolm: e's accept cannot go into the chat, so e's verification ends cancelled (m.user, not sent) instead of waiting for ever} \
    {*}$::mgx::common -body {
        ::mgx::up {c e d}
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body hello
        ::mgx::pump
        ::mgx::on d
        d message send -chat $::mgx::JULIET -body hi
        ::mgx::pump
        set s [d matrix verify_user -mxid [::mgx::mxid c]]
        ::mgx::pump
        set key [lindex [::mgx::sasKeys e] end]
        set st [dict remove [e matrix state -jid $::mgx::ROMEO] members]
        e matrix sas_accept -txn $key
        ::mgx::pump
        set v [e matrix SasView $key]
        list [dict get $st encrypted] [dict get $v stage] [dict get $v reason]
    } -result {0 cancelled m.user}

test megolm-the-device-item-carries-the-omemo-binding \
    {the item names our OMEMO device with both signatures; romeo, holding our OMEMO key, reports the device bound} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        set item ""
        foreach i [::mgx::items $::mgx::JULIET $::mgx::NS] { if {[xsearch $i -get @id] eq [::mgx::dev c]} { set item $i } }
        set o [xsearch $item device omemo -get node]
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        set view [lindex [lmap x [d matrix devices -mxid [::mgx::mxid c]] { if {[dict get $x device_id] ne [::mgx::dev c]} continue; set x }] 0]
        list [expr {[xsearch $o -get @device] eq [c omemo VoiceDevice]}] [expr {[xsearch $o -get @sig] ne ""}] \
            [expr {[xsearch $o -get @ed-sig] ne ""}] [expr {[dict get $view omemo_device] == [c omemo VoiceDevice]}] \
            [dict get $view bound] [dict get $view trust]
    } -result {1 1 1 1 1 unverified}

test megolm-one-trust-decision-both-ways \
    {romeo verifies juliet's OMEMO device: her Megolm device is verified with it; juliet verifies romeo's Megolm device by hand: his OMEMO device is trusted; a blocked OMEMO device blocks the Megolm one} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        d matrix state -jid $::mgx::JULIET
        c matrix state -jid $::mgx::ROMEO
        ::mgx::pump
        set jdev [c omemo VoiceDevice]
        set rdev [d omemo VoiceDevice]
        d omemo trust -jid $::mgx::JULIET -device $jdev -state trusted
        ::mgx::pump
        set out [list [::mgx::trustOf d [::mgx::mxid c] [::mgx::dev c]]]
        c matrix trust -mxid [::mgx::mxid d] -device [::mgx::dev d] -trust verified
        ::mgx::pump
        lappend out [dict get [c omemo Row $::mgx::ROMEO $rdev] trust]
        d omemo trust -jid $::mgx::JULIET -device $jdev -state untrusted
        ::mgx::pump
        lappend out [::mgx::trustOf d [::mgx::mxid c] [::mgx::dev c]]
    } -result {verified trusted blocked}

# An own OMEMO device is trusted only through a comparison (OWN_VERIFY,
# since 1.4.0; pte_seal OwnDeviceVerified): a bare `matrix trust ...
# verified` on a device of our own Matrix user stays on the Megolm side,
# while a SAS or a cross-signing chain still crosses, and a block too.
proc ::mgx::ownBound {} {
    ::mgx::up {c e}
    c matrix devices -mxid [::mgx::mxid c]
    c matrix BindingsOf [::mgx::mxid c]
    ::mgx::pump
    foreach x [c matrix devices -mxid [::mgx::mxid c]] {
        if {[dict get $x device_id] eq [::mgx::dev e]} { return [dict get $x bound] }
    }
    return ""
}
proc ::mgx::ownOmemo {} {
    set edev [e omemo VoiceDevice]
    set hd [c omemo handle]
    list [dict get [c omemo Row $::mgx::JULIET $edev] trust] \
        [::tacky_pte_seal::OwnDeviceVerified $hd $::mgx::JULIET $edev] [c history Verified $hd $edev]
}

test megolm-a-tap-on-an-own-device-does-not-trust-its-omemo-device \
    {juliet taps her other device verified (matrix trust): the Megolm device is verified, its bound OMEMO device stays undecided, is no verified own device for pte_seal and is not one history answers; a binding judged again later (OMEMO's trust told) leaves it so} \
    {*}$::mgx::common -body {
        set bound [::mgx::ownBound]
        c matrix trust -mxid [::mgx::mxid e] -device [::mgx::dev e] -trust verified
        ::mgx::pump
        set out [list $bound [::mgx::trustOf c [::mgx::mxid e] [::mgx::dev e]] {*}[::mgx::ownOmemo]]
        c matrix OnOmemoTrust $::mgx::JULIET
        ::mgx::pump
        lappend out {*}[::mgx::ownOmemo]
    } -result {1 verified undecided 0 0 undecided 0 0}

# c's view of e's Megolm device: {trust compared}, and whether it is asked for
# the keys of older lines.
proc ::mgx::ownSeen {} {
    foreach x [c matrix devices -mxid [mxid c]] {
        if {[dict get $x device_id] eq [dev e]} {
            return [list [dict get $x trust] [dict get $x compared] [llength [c.matrix.keysin KeyHolders]]]
        }
    }
}

test megolm-a-comparison-in-omemo-makes-a-device-marked-by-hand-a-compared-one \
    {juliet marks her other device as trusted: it is asked for no older keys; she compares the codes in the verify window (OMEMO's comparison): it is one whose codes were compared, and is asked; she takes the OMEMO trust back: neither} \
    {*}$::mgx::common -body {
        ::mgx::ownBound
        c matrix trust -mxid [::mgx::mxid e] -device [::mgx::dev e] -trust verified
        ::mgx::pump
        set out [list [::mgx::ownSeen]]
        foreach t {trusted undecided} {
            c omemo SetTrust -jid $::mgx::JULIET -device [e omemo VoiceDevice] -state $t
            ::mgx::pump
            lappend out [::mgx::ownSeen]
        }
        set out
    } -result {{verified 0 0} {verified 1 1} {unverified 0 0}}

test megolm-a-key-the-user-compared-trusts-the-omemo-device-bound-to-it \
    {the host says that juliet compared the Ed25519 key of her other device: the bound OMEMO device is trusted with it, as after a SAS} \
    {*}$::mgx::common -body {
        ::mgx::ownBound
        c matrix trust -mxid [::mgx::mxid e] -device [::mgx::dev e] -trust verified \
            -compared_key [dict get [e matrix Get device/[::mgx::mxid e]/[::mgx::dev e]] ed25519]
        ::mgx::pump
        list [::mgx::ownSeen] {*}[::mgx::ownOmemo]
    } -result {{verified 1 1} trusted 1 1}

test megolm-an-omemo-trust-from-before-1.4.0-is-not-taken-for-a-comparison \
    {a store of 1.3.10: juliet's other device was trusted in OMEMO while a tap could do that, and its Megolm device with it. It stays trusted, for new lines; it is asked for no older keys and the row of the store is not read as a comparison; its codes compared now, it is} \
    {*}$::mgx::common -body {
        ::mgx::ownBound
        set odev [e omemo VoiceDevice]
        c omemo SetTrust -jid $::mgx::JULIET -device $odev -state trusted
        ::mgx::pump
        # As that store has it: the last list of 1.3.10 holds the decision.
        c setting set -key omemo.trust_sync_ts -value [dict get [c omemo DecisionOf $::mgx::JULIET $odev] ts]
        set k device/[::mgx::mxid e]/[::mgx::dev e]
        c matrix Put $k [dict replace [c matrix Get $k] trust verified verified_by omemo]
        set out [list [llength [c.matrix.keysin KeyHolders]]]
        ::mgx::reconnect c
        ::mgx::pump
        lappend out [::mgx::ownSeen] {*}[::mgx::ownOmemo]
        c omemo SetTrust -jid $::mgx::JULIET -device $odev -state trusted
        ::mgx::pump
        lappend out [::mgx::ownSeen]
    } -result {0 {verified 0 0} trusted 1 1 {verified 1 1}}

test megolm-an-omemo-comparison-of-an-older-store-counts-at-the-next-start \
    {a store of 1.4: the Megolm device is verified by its OMEMO device, whose codes were compared; the row says no more than that, and counts once the binding is judged at the next session} \
    {*}$::mgx::common -body {
        ::mgx::ownBound
        c omemo SetTrust -jid $::mgx::JULIET -device [e omemo VoiceDevice] -state trusted
        ::mgx::pump
        set k device/[::mgx::mxid e]/[::mgx::dev e]
        c matrix Put $k [dict replace [c matrix Get $k] verified_by omemo]
        set out [llength [c.matrix.keysin KeyHolders]]
        ::mgx::reconnect c
        ::mgx::pump
        lappend out [llength [c.matrix.keysin KeyHolders]]
    } -result {0 1}

test megolm-a-trust-word-omemo-does-not-take-is-logged \
    {omemo throws at a block of the device: the block stands here, and the log says that the OMEMO device did not follow} \
    {*}$::mgx::common -body {
        ::mgx::ownBound
        mock_rename ::tacky_omemo MegolmBlocked MegolmBlocked.real
        mock_proc ::tacky_omemo MegolmBlocked {args} { error "no such row" }
        set ::mgx::Said {}
        set was [jlog cget -logproc]
        jlog configure -logproc {apply {{opts} { lappend ::mgx::Said [dict get $opts -text] }}}
        try {
            c matrix trust -mxid [::mgx::mxid e] -device [::mgx::dev e] -trust blocked
        } finally {
            jlog configure -logproc $was
            mock_rename ::tacky_omemo MegolmBlocked {}
            mock_rename ::tacky_omemo MegolmBlocked.real MegolmBlocked
        }
        list [::mgx::trustOf c [::mgx::mxid e] [::mgx::dev e]] \
            [llength [lsearch -all $::mgx::Said "*did not follow (MegolmBlocked): no such row*"]]
    } -result {blocked 1}

test megolm-a-tap-on-an-own-device-stored-before-1.4.0-does-not-cross-later \
    {a manual verification of an own Megolm device already in the store (an older version's tap) never crosses when the binding is judged again} \
    {*}$::mgx::common -body {
        ::mgx::ownBound
        set k device/[::mgx::mxid e]/[::mgx::dev e]
        set d [c matrix Get $k]
        dict set d trust verified
        dict set d verified_by manual
        c matrix Put $k $d
        c matrix BindingsOf [::mgx::mxid c]
        ::mgx::pump
        ::mgx::ownOmemo
    } -result {undecided 0 0}

test megolm-a-sas-or-a-chain-on-an-own-device-trusts-its-omemo-device \
    {an own Megolm device verified by a SAS, and one verified through the cross-signing chain, cross to the bound OMEMO device as before; a block crosses too} \
    {*}$::mgx::common -body {
        ::mgx::ownBound
        set k device/[::mgx::mxid e]/[::mgx::dev e]
        set out {}
        foreach by {sas master} {
            set d [c matrix Get $k]
            dict set d trust verified
            dict set d verified_by $by
            c matrix Put $k $d
            c matrix BindingsOf [::mgx::mxid c]
            ::mgx::pump
            lappend out {*}[::mgx::ownOmemo]
            dict set d trust unverified
            dict set d verified_by ""
            c matrix Put $k $d
            c omemo SetTrust -jid $::mgx::JULIET -device [e omemo VoiceDevice] -state undecided
            ::mgx::pump
        }
        c matrix trust -mxid [::mgx::mxid e] -device [::mgx::dev e] -trust blocked
        ::mgx::pump
        lappend out [lindex [::mgx::ownOmemo] 0]
    } -result {trusted 1 1 trusted 1 1 untrusted}

test megolm-a-forged-binding-binds-nothing \
    {an item whose <omemo/> names juliet's OMEMO device under signatures that are not hers is no binding: verifying that OMEMO device verifies nothing of the forged Megolm device} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        set jdev [c omemo VoiceDevice]
        # A second "device" of juliet's, made here, claiming her OMEMO device.
        set acc [::tacky::olm account new]
        set ed [dict get [::tacky::olm account identity $acc] ed25519]
        set id [::mgx::G device_id $::mgx::JULIET evil $ed]
        set keys [::mgx::M jtext [::mgx::M device_keys $acc [::mgx::mxid c] $id]]
        set real ""
        foreach i [::mgx::items $::mgx::JULIET $::mgx::NS] { if {[xsearch $i -get @id] eq [::mgx::dev c]} { set real [xsearch $i device omemo -get node] } }
        dict set ::mgx::Pep $::mgx::JULIET $::mgx::NS $id [j item -id $id {
            j device -ns $::mgx::NS -id $id {
                j keys -body $keys
                j omemo -device $jdev -sig [xsearch $real -get @sig] -ed-sig [xsearch $real -get @ed-sig]
            }
        }]
        ::mgx::notify $::mgx::JULIET $::mgx::NS {}
        ::mgx::pump
        d omemo trust -jid $::mgx::JULIET -device $jdev -state trusted
        ::mgx::pump
        set view [lindex [lmap x [d matrix devices -mxid [::mgx::mxid c]] { if {[dict get $x device_id] ne $id} continue; set x }] 0]
        list [dict get $view bound] [dict get $view trust] [::mgx::trustOf d [::mgx::mxid c] [::mgx::dev c]]
    } -result {0 unverified verified}

test megolm-a-binding-signed-by-the-megolm-device-alone-binds-nothing \
    {a device of juliet's account says it is bound to her OMEMO device and signs that itself; the OMEMO device never signed it (its signature is another's binding's): no binding, and verifying the OMEMO device verifies nothing of it} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        set jdev [c omemo VoiceDevice]
        set acc [::tacky::olm account new]
        set id [::mgx::G device_id $::mgx::JULIET evil [dict get [::tacky::olm account identity $acc] ed25519]]
        set keys [::mgx::M jtext [::mgx::M device_keys $acc [::mgx::mxid c] $id]]
        set real ""
        foreach i [::mgx::items $::mgx::JULIET $::mgx::NS] { if {[xsearch $i -get @id] eq [::mgx::dev c]} { set real [xsearch $i device omemo -get node] } }
        set mine [::tacky::olm account sign $acc \
            [::mgx::G binding_ed_bytes $::mgx::JULIET $jdev [d omemo MegolmIdentityOf $::mgx::JULIET $jdev]]]
        dict set ::mgx::Pep $::mgx::JULIET $::mgx::NS $id [j item -id $id {
            j device -ns $::mgx::NS -id $id {
                j keys -body $keys
                j omemo -device $jdev -sig [xsearch $real -get @sig] -ed-sig $mine
            }
        }]
        ::mgx::notify $::mgx::JULIET $::mgx::NS {}
        ::mgx::pump
        d omemo trust -jid $::mgx::JULIET -device $jdev -state trusted
        ::mgx::pump
        set view [lindex [lmap x [d matrix devices -mxid [::mgx::mxid c]] { if {[dict get $x device_id] ne $id} continue; set x }] 0]
        list [dict get $view omemo_device] [dict get $view bound] [dict get $view trust]
    } -match glob -result {[1-9]* 0 unverified}

test megolm-a-binding-signed-by-the-omemo-device-alone-binds-nothing \
    {juliet's item as she wrote it, her OMEMO device's signature true, but with another key's in place of her Megolm device's own: no binding, and verifying the OMEMO device verifies nothing of the Megolm one} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set id [::mgx::dev c]
        set jdev [c omemo VoiceDevice]
        set real ""
        foreach i [::mgx::items $::mgx::JULIET $::mgx::NS] { if {[xsearch $i -get @id] eq $id} { set real $i } }
        set other [::tacky::olm account sign [::tacky::olm account new] "no word of hers"]
        dict set ::mgx::Pep $::mgx::JULIET $::mgx::NS $id [j item -id $id {
            j device -ns $::mgx::NS -id $id {
                j keys -body [xsearch $real device keys -get body]
                j omemo -device $jdev -sig [xsearch $real device omemo -get @sig] -ed-sig $other
            }
        }]
        ::mgx::up d
        d matrix state -jid $::mgx::JULIET
        ::mgx::pump
        d omemo trust -jid $::mgx::JULIET -device $jdev -state trusted
        ::mgx::pump
        set view [lindex [lmap x [d matrix devices -mxid [::mgx::mxid c]] { if {[dict get $x device_id] ne $id} continue; set x }] 0]
        list [expr {[dict get $view omemo_device] == $jdev}] [dict get $view bound] [dict get $view trust] \
            [d.matrix.devicetrust BoundTo [::mgx::mxid c] $id]
    } -result {1 0 unverified {}}

test megolm-a-users-master-key-verified-by-emoji-unblocks-nothing \
    {a comparison that proved romeo's master key verifies his devices that the key vouches for, but one that is blocked stays so, and one it does not vouch for as it was} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set m [::mgx::mxid d]
        c matrix Put user/$m {verified 0 master MASTER master_json {}}
        foreach {dev ssk trust} {GOOD 1 unverified BLOCKED 1 blocked ALONE 0 unverified} {
            c matrix Put device/$m/$dev [dict create ed25519 E$dev curve25519 C$dev signed_by_ssk $ssk trust $trust verified_by ""]
        }
        set v [lindex [c.matrix.verification info vars Sas] 0]
        dict set $v t1 [dict create key t1 mxid $m chat "" applied 0 s [dict create txn t1 stage done s "" \
            them [dict create user $m device NONE] verified ed25519:MASTER their_keys {ed25519:MASTER MASTER}]]
        c.matrix.verification SasApply t1
        set out [list [dict get [c matrix Get user/$m] verified]]
        foreach dev {GOOD BLOCKED ALONE} { lappend out [dict get [c matrix Get device/$m/$dev] trust] }
        dict unset $v t1
        set out
    } -result {1 verified blocked unverified}

test megolm-a-master-key-named-but-not-proved-verifies-nobody \
    {a comparison that names romeo's master key while its MACs were over another key under that name verifies neither romeo nor his devices} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set m [::mgx::mxid d]
        c matrix Put user/$m {verified 0 master MASTER master_json {}}
        c matrix Put device/$m/GOOD [dict create ed25519 E curve25519 C signed_by_ssk 1 trust unverified verified_by ""]
        set v [lindex [c.matrix.verification info vars Sas] 0]
        set out {}
        foreach proved {OTHER MASTER} {
            dict set $v t1 [dict create key t1 mxid $m chat "" applied 0 s [dict create txn t1 stage done s "" \
                them [dict create user $m device NONE] verified ed25519:MASTER their_keys [dict create ed25519:MASTER $proved]]]
            c.matrix.verification SasApply t1
            lappend out [dict get [c matrix Get user/$m] verified] [dict get [c matrix Get device/$m/GOOD] trust]
        }
        dict unset $v t1
        set out
    } -result {0 unverified 1 verified}

test megolm-a-user-verified-on-another-device-unblocks-nothing \
    {our other device verified romeo's master key (the sync store's entry): his devices that the key vouches for are verified here, but one that is blocked stays so; an entry of another master key than the one here verifies nothing} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set m [::mgx::mxid d]
        set out {}
        foreach master {OTHER MASTER} {
            c matrix Put user/$m {verified 0 master MASTER master_json {}}
            foreach {dev ssk trust} {GOOD 1 unverified BLOCKED 1 blocked ALONE 0 unverified} {
                c matrix Put device/$m/$dev [dict create ed25519 E$dev curve25519 C$dev signed_by_ssk $ssk trust $trust verified_by ""]
            }
            c.matrix.secrets TakeVerified [dict create $m [dict create master $master signed "" ts [clock microseconds]]]
            lappend out [dict get [c matrix Get user/$m] verified]
            foreach dev {GOOD BLOCKED ALONE} { lappend out [dict get [c matrix Get device/$m/$dev] trust] }
        }
        set out
    } -result {0 unverified blocked unverified 1 verified blocked unverified}

# ---- the server's claim (megolm-0 §4.1) ---------------------------------------------------

test megolm-no-pool-without-a-claim-service \
    {a server that advertises no claim service gets no one-time-key pool} \
    {*}$::mgx::common -body {
        ::mgx::up {c d}
        llength [::mgx::items $::mgx::JULIET $::mgx::NS#otk]
    } -result 0

test megolm-the-pool-and-the-servers-claim \
    {the server advertises megolm/0#claim: each device keeps fifty signed one-time keys in the pool node, one item per key named device.key; a peer's claim to the bare JID takes one (the item gone) and the session opens, with the device offline} \
    {*}$::mgx::makeEnvClaim -body {
        set was $::tacky::xmpp::client::matrix::POOL_PAUSE_MS
        set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS 0
        ::mgx::up {c d}
        ::mgx::pump
        set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS $was
        set mine [lmap i [::mgx::items $::mgx::ROMEO $::mgx::NS#otk] { xsearch $i -get @id }]
        set k [xsearch [lindex [::mgx::items $::mgx::ROMEO $::mgx::NS#otk] 0] key -get node]
        set ok [expr {![catch {::mgx::M check_key_object [::mgx::M jparse [xsearch $k -get body]] [::mgx::mxid d] [::mgx::dev d] \
            [dict get [d matrix own_keys] ed25519]}]}]
        ::mgx::on
        ::mgx::down d
        c message send -chat $::mgx::ROMEO -body "claimed from the pool"
        ::mgx::pump
        set left [llength [::mgx::items $::mgx::ROMEO $::mgx::NS#otk]]
        lappend ::mgx::Up d
        ::mgx::replay d
        list [llength $mine] [lsort -unique [lmap m $mine { string match [::mgx::dev d].* $m }]] $ok $left \
            [::mgx::bodies d $::mgx::JULIET]
    } -result {50 1 1 49 {{claimed from the pool}}}

test megolm-the-pool-is-filled-a-few-keys-at-a-time \
    {at sign-in a device puts POOL_BATCH keys in the pool, not fifty at once, and the next few only after POOL_PAUSE_MS: the stream is not held up behind a hundred kilobytes of keys} \
    {*}$::mgx::makeEnvClaim -body {
        set was $::tacky::xmpp::client::matrix::POOL_PAUSE_MS
        set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS 150
        ::mgx::up {d}
        set first [llength [::mgx::items $::mgx::ROMEO $::mgx::NS#otk]]
        after 250 {set ::mgx_waited 1}; vwait ::mgx_waited
        ::mgx::pump
        set second [llength [::mgx::items $::mgx::ROMEO $::mgx::NS#otk]]
        set ::tacky::xmpp::client::matrix::POOL_PAUSE_MS $was
        list $first $second
    } -result {5 10}

test megolm-the-pool-counted-between-two-rounds-leaves-one-timer \
    {our disco#info read again while the pool waits for its next few counts it then, and the wait it was in is over: one timer runs, not two, the first of them no one's to cancel when the client goes} \
    {*}$::mgx::makeEnvClaim -body {
        ::mgx::up {d}
        d matrix PoolCheck
        ::mgx::pump
        llength [lmap id [after info] {
            if {[lindex [lindex [after info $id] 0] end] ne "PoolCheck"} continue
            set id
        }]
    } -result 1

test megolm-a-crash-while-publishing-gives-no-key-id-twice \
    {the account is stored before its pool keys go out: a device read back from its store after a publish nobody answered makes keys with other ids} \
    {*}$::mgx::makeEnvClaim -body {
        ::mgx::up {c}
        # The next few of the filling, not the first: a sign-in stores the
        # account for its device item too. Stopped where the keys are written
        # and the server has not read them.
        c matrix PoolCheck
        set sent {}
        for {set i 0} {$i < 40} {incr i} {
            update
            foreach s [c conn get_written] {
                if {[xsearch $s pubsub publish -get @node] ne "$::mgx::NS#otk"} continue
                set id [xsearch $s pubsub publish item -get @id]
                lappend sent [string range $id [string first . $id]+1 end]
            }
            if {[llength $sent]} break
            ::mgx::pump 1
        }
        set acc [::tacky::olm account from_bytes [[c store] module_get [c account_id] matrix olm_account]]
        ::tacky::olm account generate_one_time_keys $acc 5
        set next [dict keys [::tacky::olm account one_time_keys $acc]]
        list [llength $sent] [llength $next] [llength [lmap id $next { if {$id ni $sent} continue; set id }]]
    } -result {5 5 0}

# ---- files (megolm-0 §6) ------------------------------------------------------------------

test megolm-a-file-is-an-encrypted-file-on-our-own-upload-service \
    {send_file in a Megolm chat with no gateway: the ciphertext (not the bytes) PUT on our upload service, an m.file whose EncryptedFile names that https url, no gateway iq; our row and romeo's name it as megolm+https with the key in the fragment; romeo fetches and decrypts the same bytes, and a tampered ciphertext fails its hash} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set bytes [string repeat "Romeo, Romeo! " 300]
        set path [::mgx::mkfile letter.txt $bytes]
        set ts [c message send_file -chat $::mgx::ROMEO -path $path -mime text/plain]
        ::mgx::pump
        set urls [array names ::mgx::Blobs]
        set get [lindex $urls 0]
        set row [lindex [::mgx::rows c $::mgx::ROMEO] 0]
        set att [lindex [dict get $row attachments] 0]
        set drow [lindex [::mgx::rows d $::mgx::JULIET] 0]
        set datt [lindex [dict getdef $drow attachments {}] 0]
        set out [list [llength $urls] [expr {$::mgx::Blobs($get) ne $bytes}] \
            [expr {[string length $::mgx::Blobs($get)] == [string length $bytes]}] \
            [regexp {^megolm\+https://upload\.capulet\.lit/get/[^#]+#[0-9a-f]{160}$} [dict get $att url]] \
            [dict get $row encryption] [dict get $att name] \
            [expr {[dict getdef $datt url ""] eq [dict get $att url]}] [dict get $drow encryption] \
            [llength [::mgx::wrote c media-id]]]
        lappend out [expr {[::mgx::fetchBytes d [dict get $datt url]] eq $bytes}]
        # The ciphertext changed on the server: e's fetch fails its hash.
        set ::mgx::Blobs($get) [string replace $::mgx::Blobs($get) 0 0 [if {[string index $::mgx::Blobs($get) 0] eq "X"} {string cat Y} else {string cat X}]]
        set erow [lindex [::mgx::rows e $::mgx::ROMEO] 0]
        lappend out [string match "failed: *" [::mgx::fetchBytes e [dict get [lindex [dict get $erow attachments] 0] url]]]
    } -result {1 1 1 1 matrix letter.txt 1 matrix 0 1 1}

# A tiny PNG's bytes (signature, IHDR, filler), and its data: URI.
proc ::mgx::png {n} { return "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR[string repeat \x07 $n]" }
proc ::mgx::pngUri {n} { return "data:image/png;base64,[binary encode base64 [::mgx::png $n]]" }

test megolm-a-received-image-gets-its-thumbnail \
    {send_file of a picture with the host's thumbnail in a Megolm chat: the thumbnail goes as its own encrypted file (thumbnail_file); our other device (the upload on its own server) gets it on the row as a data: URI with its size, fetched under the automatic-download rule; romeo's device, on another server, does not, as it would not fetch the file: attachment_autofetch_foreign 0 (the default) keeps another server's files, and with 1 such a fetch must be public-only, which only the builtin transfer backend keeps (this suite's host backend refuses it)} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set path [::mgx::mkfile balcony.png [string repeat "picture bytes " 400]]
        set uri [::mgx::pngUri 200]
        c message send_file -chat $::mgx::ROMEO -path $path -mime image/png -width 640 -height 480 \
            -thumb $uri -thumb-width 64 -thumb-height 48
        ::mgx::pump
        set eatt [lindex [dict get [lindex [::mgx::rows e $::mgx::ROMEO] end] attachments] 0]
        set datt [lindex [dict get [lindex [::mgx::rows d $::mgx::JULIET] end] attachments] 0]
        set out [list [expr {[dict getdef $eatt thumb ""] eq $uri}] [dict getdef $eatt thumb_width ""] \
            [dict getdef $eatt thumb_height ""] [dict getdef $datt thumb ""]]
        [c cget -owner] setting set -key attachment_autofetch_foreign -value 1
        set path2 [::mgx::mkfile orchard.png [string repeat "more picture " 400]]
        c message send_file -chat $::mgx::ROMEO -path $path2 -mime image/png -thumb $uri -thumb-width 64 -thumb-height 48
        ::mgx::pump
        [c cget -owner] setting set -key attachment_autofetch_foreign -value ""
        set datt2 [lindex [dict get [lindex [::mgx::rows d $::mgx::JULIET] end] attachments] 0]
        lappend out [dict get $datt2 name] [expr {[dict getdef $datt2 thumb ""] eq $uri}]
    } -result {1 64 48 {} orchard.png 0}

proc ::mgx::gets {} {
    llength [lmap e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
        if {[dict get [lrange $e 2 end] -method] ne "GET"} continue
        set e
    }]
}

test megolm-a-received-thumbnail-once-and-under-the-rule \
    {our other device has the thumbnail once: an archive replay of the event starts no second GET and the row keeps it; with attachment_autofetch never no thumbnail is fetched (no GET at all), as the file would not be; a thumbnail that is no picture by its bytes is dropped} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set uri [::mgx::pngUri 90]
        c message send_file -chat $::mgx::ROMEO -path [::mgx::mkfile one.png [string repeat "one " 300]] \
            -mime image/png -thumb $uri -thumb-width 40 -thumb-height 30
        ::mgx::pump
        set g0 [::mgx::gets]
        ::mgx::replay e
        set att [lindex [dict get [lindex [::mgx::rows e $::mgx::ROMEO] end] attachments] 0]
        set out [list [expr {[::mgx::gets] - $g0}] [expr {[dict getdef $att thumb ""] eq $uri}]]
        [c cget -owner] setting set -key attachment_autofetch -value never
        set g1 [::mgx::gets]
        c message send_file -chat $::mgx::ROMEO -path [::mgx::mkfile two.png [string repeat "two " 300]] \
            -mime image/png -thumb $uri -thumb-width 40 -thumb-height 30
        ::mgx::pump
        [c cget -owner] setting set -key attachment_autofetch -value ""
        set att [lindex [dict get [lindex [::mgx::rows e $::mgx::ROMEO] end] attachments] 0]
        lappend out [dict get $att name] [dict getdef $att thumb ""] [expr {[::mgx::gets] - $g1}]
        set g2 [::mgx::gets]
        c message send_file -chat $::mgx::ROMEO -path [::mgx::mkfile three.png [string repeat "three " 300]] \
            -mime image/png -thumb "data:image/png;base64,[binary encode base64 [string repeat {not a picture } 20]]"
        ::mgx::pump
        set att [lindex [dict get [lindex [::mgx::rows e $::mgx::ROMEO] end] attachments] 0]
        lappend out [dict get $att name] [dict getdef $att thumb ""] [expr {[::mgx::gets] - $g2}]
    } -result {0 1 two.png {} 0 three.png {} 1}

# The browser worker's shape: -transfer memory, the page moving sealed files.
set ::mgx::browser [::mgx::makeEnv {} {-transfer memory -transfer-sealed 1}]

test megolm-a-file-from-a-browser-worker \
    {under -transfer memory -transfer-sealed 1 (the browser worker) send_file in a Megolm chat goes as on any backend: the host is handed the ciphertext's path for the PUT (never the bytes, never the key) and romeo's device the path its GET writes; romeo decrypts the same bytes; a plain https file is still refused at once there, and the page's uploads stay its own (HostUploads 0)} \
    {*}$::mgx::browser -body {
        ::mgx::up
        ::mgx::on
        set bytes [string repeat "O happy dagger! " 200]
        set path [::mgx::mkfile dagger.txt $bytes]
        set ts [c message send_file -chat $::mgx::ROMEO -path $path -mime text/plain]
        ::mgx::pump
        set evs [lmap e $::_emitted {
            if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
            lrange $e 2 end
        }]
        set put [lindex [lsearch -all -inline -index 3 $evs PUT] 0]
        set get [lindex [::mgx::rows c $::mgx::ROMEO] 0]
        set att [lindex [dict get $get attachments] 0]
        set drow [lindex [::mgx::rows d $::mgx::JULIET] 0]
        set datt [lindex [dict getdef $drow attachments {}] 0]
        set blob $::mgx::Blobs([string map {/put/ /get/} [dict get $put -url]])
        set out [list [dict get $get server_status] [expr {$blob ne $bytes}] \
            [expr {[string first $bytes $blob] < 0}] [string match *.mxc [dict get $put -path]] \
            [expr {[string first [lindex [split [dict get $att url] #] 1] [join $evs]] < 0}] \
            [regexp {^megolm\+https://} [dict get $datt url]]]
        set n [llength $evs]
        lappend out [expr {[::mgx::fetchBytes d [dict get $datt url]] eq $bytes}]
        set gets [lsearch -all -inline -index 3 [lmap e $::_emitted {
            if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
            lrange $e 2 end
        }] GET]
        lappend out [llength $gets] [string match *.part [dict get [lindex $gets 0] -path]]
        # A picture with its thumbnail: our other device (its upload on its
        # own server) fetches the thumbnail itself, as a sealed GET like any
        # other, and has it on the row.
        set uri [::mgx::pngUri 150]
        c message send_file -chat $::mgx::ROMEO -path [::mgx::mkfile pic.png [string repeat P 3000]] \
            -mime image/png -thumb $uri -thumb-width 32 -thumb-height 24
        ::mgx::pump
        set tatt [lindex [dict get [lindex [::mgx::rows e $::mgx::ROMEO] end] attachments] 0]
        set ::mgx::thumbOk [expr {[dict getdef $tatt thumb ""] eq $uri}]
        # The key never crosses to the host: no <Transfer> (the PUT's or the
        # GET's) carries a fragment or any 160-hex run (iv, key and hash).
        set all [lmap e $::_emitted {
            if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
            lrange $e 2 end
        }]
        lappend out [llength [lmap e $all { if {[string first # [dict get $e -url]] >= 0} { set e } else continue }]] \
            [regexp -nocase {[0-9a-f]{160}} [join $all]] [expr {[string first [lindex [split [dict get $datt url] #] 1] [join $all]] < 0}] \
            $::mgx::thumbOk
        lappend out [::mgx::fetchBytes d https://upload.capulet.lit/get/plain.txt] \
            [c message HostUploads]
    } -result {{} 1 1 1 1 1 1 1 1 0 0 1 1 {failed: download: no transfer backend} 0}

# ---- migration from matrix-e2e/0 (megolm-0 §11) -------------------------------------------

test megolm-a-store-of-the-protocol-before-keeps-its-keys-and-sessions \
    {an account row as matrix-e2e/0 left it (a drawn ten-letter device id, registered with a gateway): at the next connect the device id is the computed one, the Olm account, its Olm sessions and the Megolm sessions are the same, the item is published under the new id and the chat goes on} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "before"
        ::mgx::pump
        set ed [dict get [c matrix own_keys] ed25519]
        set olm [c matrix Keys olm/*]
        set megolm [c matrix Keys megolm_in/*]
        set new [::mgx::dev c]
        # The row as the old code kept it.
        set a [c matrix Get account]
        c matrix Put account [dict merge $a [dict create device_id OLDDEVICEX registered 1 gw mx.example pep_hash ""]]
        set ::mgx::Up [lsearch -all -inline -not -exact $::mgx::Up c]
        c conn fire_disconnect gone
        ::mgx::up c
        d message send -chat $::mgx::JULIET -body "after"
        ::mgx::pump
        list [expr {[::mgx::dev c] eq $new}] [expr {[dict get [c matrix own_keys] ed25519] eq $ed}] \
            [expr {[c matrix Keys olm/*] eq $olm}] [expr {[lmap k $megolm { if {$k in [c matrix Keys megolm_in/*]} continue; set k }] eq {}}] \
            [expr {"OLDDEVICEX" in [c matrix A retired]}] [::mgx::bodies c $::mgx::ROMEO] \
            [llength [::mgx::wrote c device https://ns.another.im/matrix-e2e/0]]
    } -result {1 1 1 1 1 {before after} 0}

test megolm-the-old-namespace-is-never-written-nor-taken-from-an-account \
    {nothing goes out under matrix-e2e/0, and an <event/> of that namespace from an XMPP account is no Megolm event (it was a gateway's protocol: only stored stanzas of a gateway chat are read under it)} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "kept"
        ::mgx::pump
        set ev [lindex [::mgx::wrote c event $::mgx::NS] 0]
        set old [dict replace $ev attrs [dict merge [dict get $ev attrs] [dict create from [::mgx::full c]]] \
            children [lmap k [dict get $ev children] {
                if {[dict get $k tag] eq "event"} { dict set k ns https://ns.another.im/matrix-e2e/0 }
                set k
            }]]
        list [d matrix Sealed $old] \
            [llength [lmap w $::mgx::Wire { lassign $w who s; if {[xsearch $s event -ns https://ns.another.im/matrix-e2e/0 -get node] eq ""} continue; set s }]]
    } -result {0 0}

test megolm-a-to-device-for-an-id-the-device-had-before-is-taken \
    {romeo's device was away and came back under another resource, so under another device id with the same keys (megolm-0 §1.2): the room key sent to the id it had is still its own, taken from the archive, and the message reads} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        ::mgx::down d
        c message send -chat $::mgx::ROMEO -body "to the id you had"
        ::mgx::pump
        # The device's id as it was when the key was sent is now a retired
        # one: what the archive holds names it.
        set was [::mgx::dev d]
        d matrix Put account [dict merge [d matrix Get account] [dict create device_id NEWIDNEWIDNEWIDX \
            retired [list $was]]]
        lappend ::mgx::Up d
        foreach s [dict get $::mgx::Archive $::mgx::ROMEO] { d conn feed $s }
        ::mgx::pump
        list [expr {[d matrix OwnDevice] ne $was}] [::mgx::bodies d $::mgx::JULIET]
    } -result {1 {{to the id you had}}}

# What opens a live event fails (message.tcl Unopened): an error in the opener,
# not a missing key.
foreach {what chat from} [list a-chat $::mgx::ROMEO $::mgx::JULIET a-room $::mgx::ROOM?join $::mgx::ROOM?join] {
    test megolm-an-event-whose-opener-fails-is-filed-and-opened-later-in-$what \
        "the opener of a live event raises: the message has its row, and says that it is not opened; once the opener works it is read in place ($what)" \
        {*}$::mgx::common -body [string map [list @CHAT@ $chat @FROM@ $from] {
            ::mgx::up
            if {[string match *join @CHAT@]} {
                ::mgx::room $::mgx::ROOM [dict create $::mgx::JULIET owner $::mgx::ROMEO member]
                foreach cl {c e d} { ::mgx::join $cl $::mgx::ROOM }
                c matrix set_encrypted -jid $::mgx::ROOM
                ::mgx::pump
            } else { ::mgx::on }
            c message send -chat @CHAT@ -body "first"
            ::mgx::pump
            mock_rename ::tacky_matrix_eventsin Open Open.real
            mock_proc ::tacky_matrix_eventsin Open {args} { error "a fault of ours" }
            c message send -chat @CHAT@ -body "second"
            catch {::mgx::pump}
            mock_rename ::tacky_matrix_eventsin Open {}
            mock_rename ::tacky_matrix_eventsin Open.real Open
            ::mgx::pump
            set out [list [::mgx::bodies d @FROM@]]
            d message ReadKeyWaits
            ::tacky_messagestore TakeFaults
            lappend out [::mgx::bodies d @FROM@]
        }] -result {{first {Message not opened yet: something went wrong here}} {first second}}
}

# ---- the archive's id of a line --------------------------------------------

# $script with juliet's server keeping an archive: ::mgx::Kept, the lines
# romeo's device wrote (the first is A1), each brought to c with the
# archive's <stanza-id/> where ::mgx::Stamped is 1. ::mgx::Walk 1: the walk
# is given them too, not only a question by its id; ::mgx::Named: the
# questions by an id.
proc ::mgx::archived {script} {
    set ::mgx::Kept {}
    set ::mgx::Stamped 0
    set ::mgx::Walk 0
    set ::mgx::Named {}
    rename ::mgx::iq ::mgx::iqPlain
    rename ::mgx::message ::mgx::messagePlain
    proc ::mgx::iq {cl s} {
        set info http://jabber.org/protocol/disco#info
        if {$cl eq "c" && [xsearch $s query -ns urn:xmpp:mam:2] ne "" && [xsearch $s -get @type] eq "set"} {
            set ids ""
            foreach f [xsearch [lindex [xsearch $s query -ns urn:xmpp:mam:2] 0] x field] {
                if {[xsearch $f -get @var] eq "ids"} { set ids [xsearch $f value -get body] }
            }
            if {$ids ne ""} { lappend ::mgx::Named $ids }
            set n 0
            set out {}
            foreach {at m} $::mgx::Kept {
                incr n
                if {$ids eq "" ? !$::mgx::Walk : $ids ne "A$n"} continue
                lappend out [j result -ns urn:xmpp:mam:2 -id A$n {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp [FormatTimestampISO $at]
                        j #as-is $m
                    }
                }]
            }
            tacky_mam_answer $s $out true ::c
        } elseif {[xsearch $s query -ns $info] ne "" && [xsearch $s -get @to] eq [bare $cl]} {
            answer $cl $s result [j query -ns $info {
                j identity -category pubsub -type pep
                j identity -category account -type registered
                foreach f {urn:xmpp:mam:2 urn:xmpp:mam:2#extended urn:xmpp:sid:0
                        http://jabber.org/protocol/pubsub#publish-options
                        http://jabber.org/protocol/pubsub#config-node-max} { j feature -var $f }
            }]
        } else {
            iqPlain $cl $s
        }
    }
    proc ::mgx::message {cl s} {
        if {$cl ne "d" || [xsearch $s body] eq ""} { return [messagePlain $cl $s] }
        set s [dict replace $s attrs [dict merge [dict get $s attrs] [dict create from [full d]]]]
        lappend ::mgx::Kept [tacky::clock microseconds] $s
        if {$::mgx::Stamped} {
            dict lappend s children [j stanza-id -ns urn:xmpp:sid:0 -by $::mgx::JULIET \
                -id A[expr {[llength $::mgx::Kept] / 2}]]
        }
        c conn feed $s
    }
    try {
        uplevel 1 $script
    } finally {
        foreach p {iq message} {
            rename ::mgx::$p {}
            rename ::mgx::${p}Plain ::mgx::$p
        }
    }
}
# c's rows of romeo's chat as {body archive's-id}, and its unread count.
proc ::mgx::named {} {
    list [lmap r [rows c $::mgx::ROMEO] { list [dict get $r body] [dict get $r server_id] }] \
        [dict get [c message messagestore unreadTally $::mgx::ROMEO] unread]
}
# Another device of juliet's has read up to the archive's $sid.
proc ::mgx::readTo {sid} {
    c conn feed [j message -from $::mgx::JULIET -to [full c] -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mds:displayed:0 {
                j item -id $::mgx::ROMEO {
                    j displayed -ns urn:xmpp:mds:displayed:0 {
                        j stanza-id -ns urn:xmpp:sid:0 -by $::mgx::JULIET -id $sid
                    }
                }
            }
        }
    }]
    pump
}

test megolm-a-read-mark-finds-a-line-with-no-archive-id \
    {a line stored with no archive id, read on another device: the archive is asked for the one the mark names, the line takes it and is read, and nothing is asked again at the next start} \
    {*}$::mgx::common -body {
        ::mgx::archived {
            ::mgx::up
            ::mgx::on
            ::mgx::on d
            d message send -chat $::mgx::JULIET -body "here"
            ::mgx::pump
            set r [list [::mgx::named]]
            ::mgx::readTo A1
            lappend r [::mgx::named] $::mgx::Named
            ::mgx::reconnect c
            ::mgx::readTo A1
            lappend r $::mgx::Named
        }
    } -result {{{{here {}}} 1} {{{here A1}} 0} A1 A1}

test megolm-the-archives-copy-names-a-line \
    {the archive's copy of a line stored with no archive id gives it its own, and one that has it keeps it: no row beside it, no id taken off} \
    {*}$::mgx::common -body {
        ::mgx::archived {
            set ::mgx::Walk 1
            set ::mgx::off {}
            set probe {apply {{cmd op} { lappend ::mgx::off [lindex $cmd end] }}}
            mock_trace add ::tacky_messagestore_copies demote enter $probe
            ::mgx::up
            ::mgx::on
            ::mgx::on d
            d message send -chat $::mgx::JULIET -body "one"
            ::mgx::pump
            set ::mgx::Stamped 1
            d message send -chat $::mgx::JULIET -body "two"
            ::mgx::pump
            set r [list [lindex [::mgx::named] 0]]
            ::mgx::reconnect c
            mock_trace remove ::tacky_messagestore_copies demote enter $probe
            lappend r [lindex [::mgx::named] 0] $::mgx::off
        }
    } -result {{{one {}} {two A2}} {{one A1} {two A2}} {}}

test megolm-a-matrix-servers-event-id-is-no-stanzas \
    {the stanza of a line from a Matrix gateway is known by its own id, never by its event's with the "$" off} \
    {*}$::mgx::common -body {
        ::mgx::up c
        set at 1704067200000000
        c message messagestore store [list [dict create timestamp $at chat_jid $::mgx::ROMEO \
            from_jid $::mgx::ROMEO from_resource garden body "from a server" origin_id "\$abc" \
            wire_id s1 encryption matrix]]
        set S {c message messagestore adoptArchiveId $::mgx::ROMEO}
        list [{*}[subst $S] A9 abc $::mgx::ROMEO "from a server" $at] \
            [{*}[subst $S] A1 s1 $::mgx::ROMEO "from a server" $at] \
            [dict get [c message messagestore knownArchiveId $::mgx::ROMEO A1] origin_id]
    } -result {{} {1704067200000000 {}} s1}
