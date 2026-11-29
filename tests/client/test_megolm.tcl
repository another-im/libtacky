# tacky_matrix's megolm/0 side (tacky/xmpp/modules/matrix.tcl,
# docs/protocol/megolm-0.md): Olm and Megolm between XMPP accounts with no
# gateway, on megolm_fixture.tcl -- juliet's devices c and e, romeo's d, a
# PEP service per account and messages between bare JIDs.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::megolmfixture

set ::mgx::common [::mgx::makeEnv]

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
    {with romeo never up his node is empty: the chat is not turned on, and a send goes the ordinary way} \
    {*}$::mgx::common -body {
        ::mgx::up {c e}
        c matrix set_encrypted -jid $::mgx::ROMEO
        ::mgx::pump
        list [dict get [c matrix state -jid $::mgx::ROMEO] encrypted] [c matrix Routes $::mgx::ROMEO] \
            [dict get [c matrix state -jid $::mgx::ROMEO] reason]
    } -result {0 0 no_devices}

test megolm-a-dm-both-ways \
    {set_encrypted, then a send: the room key in <to-device/> messages to the bare JIDs, the event in the megolm/0 namespace with the EME hint, no gateway iq; romeo reads it as juliet's Megolm row, his chat turns on, and his answer comes back} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        set ts [c message send -chat $::mgx::ROMEO -body "wherefore"]
        ::mgx::pump
        set tds [::mgx::wrote c to-device $::mgx::NS]
        set evs [::mgx::wrote c event $::mgx::NS]
        set ev [lindex $evs 0]
        set row [lindex [::mgx::rows d $::mgx::JULIET] 0]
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
            [llength [::mgx::wrote c device https://ns.another.im/matrix-e2e/0]]
    } -result [list {juliet@capulet.lit romeo@montague.lit} m.room.encrypted 1 romeo@montague.lit chat \
        https://ns.another.im/megolm/0 1 wherefore matrix 1 {wherefore here} matrix 0]

test megolm-our-other-device-reads-the-carbon \
    {e gets the room key through the to-device message to our own bare JID and reads c's send as our own row; romeo's answer reaches both} \
    {*}$::mgx::common -body {
        ::mgx::up
        ::mgx::on
        c message send -chat $::mgx::ROMEO -body "from the balcony"
        ::mgx::pump
        d message send -chat $::mgx::JULIET -body "from the garden"
        ::mgx::pump
        set row [lindex [::mgx::rows e $::mgx::ROMEO] 0]
        list [::mgx::bodies e $::mgx::ROMEO] [dict get $row encryption] \
            [expr {[dict get $row sender_fp] eq [dict get [c matrix own_keys] ed25519]}] \
            [dict get [e matrix entryOf $::mgx::ROMEO] encrypted]
    } -result {{{from the balcony} {from the garden}} matrix 1 1}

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

# ---- one-time keys (megolm-0 §4) ------------------------------------------------------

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
