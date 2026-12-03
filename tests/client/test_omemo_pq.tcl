# PQ-OMEMO2 (profile pq, monocles' proto-XEP OMEMO-PQXDH 0.0.15) in
# tacky_omemo: the element shapes and every check of them, the padding and
# the SCE affix profile (this file's first half, no client), then the module
# over a ratchet that speaks pq (the real one, or omemo_pq_standin.tcl until
# it is merged), driven as test_omemo.tcl drives OMEMO 2. Section numbers
# are the proto-XEP's.
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness
package require tacky::testhelpers::mock

namespace eval ::test::omemopq {
    variable NS urn:monocles:omemo-pq:1
    variable R ::tacky::omemo::ratchet
    namespace path ::xmpp::client::omemo
}

# A pq bundle dict of a fresh store's, and the store.
proc ::test::omemopq::fresh_bundle {} {
    set s [tacky::omemo::ratchet store new]
    set b [::xmpp::client::omemo::pqBundleOfRatchet [tacky::omemo::ratchet store bundle $s -profile pq]]
    tacky::omemo::ratchet store free $s
    return $b
}

# The <bundle/> node of $b with $script run over its children list (in
# variable kids) first.
proc ::test::omemopq::edited {b script} {
    upvar 1 kids kids
    set node [::xmpp::client::omemo::bundleToNode $b]
    set kids [dict get $node children]
    uplevel 1 $script
    dict set node children $kids
    return $node
}
proc ::test::omemopq::child {kidsVar tag} {
    upvar 1 $kidsVar kids
    lsearch -exact [lmap c $kids { dict get $c tag }] $tag
}

# ---- padding (§4.6.3) ----

test omemopq-pad-1 {P(L) is the specification's table, Padmé rounded up to 256} -body {
    lmap L {0 255 256 1000 4095 4096 5000 10000 65536 100000 1000000} {
        ::xmpp::client::omemo::pqPadded $L
    }
} -result {256 256 512 1024 4096 4352 5120 10240 67584 100352 1015808}

test omemopq-pad-2 {an envelope is padded to exactly P(L) bytes, its <rpad/> never empty} -body {
    set out {}
    foreach text [list "" hi [string repeat x 300] [string repeat é 3000]] {
        set content [list [j body -ns jabber:client -body $text]]
        set bytes [::xmpp::client::omemo::pqEnvelope $content bob@example.org alice@example.com]
        set e [::tacky::xmpp::sce::parse $bytes]
        set rpad [xsearch $e rpad -get body]
        # The length without the padding characters, with <rpad></rpad>.
        set L [expr {[string length $bytes] - [string length $rpad]}]
        lappend out [expr {[string length $bytes] == [::xmpp::client::omemo::pqPadded $L]
            && [string length $rpad] > 0 && [regexp {^[A-Za-z0-9+/]+$} $rpad]}]
    }
    set out
} -result {1 1 1 1}

test omemopq-pad-3 {an empty message's envelope has an empty content and every affix (§4.10.1)} -body {
    set e [::tacky::xmpp::sce::parse [::xmpp::client::omemo::pqEnvelope {} bob@example.org alice@example.com]]
    list [llength [xsearch $e content *]] [llength [xsearch $e rpad]] \
        [xsearch $e from -get @jid] [xsearch $e to -get @jid] [expr {[xsearch $e time -get @stamp] ne ""}]
} -result {0 1 alice@example.com bob@example.org 1}

# ---- the affix profile (§4.6.0-§4.6.2) ----

proc ::test::omemopq::env {args} {
    array set o {-from alice@example.com -to bob@example.org -time 1 -at "" -drop {}}
    array set o $args
    set w [list -to $o(-to) -from $o(-from) -time $o(-time) -rpad 1]
    if {$o(-at) ne ""} { lappend w -at $o(-at) }
    set env [::tacky::xmpp::sce::wrap [list [j body -ns jabber:client -body hi]] {*}$w]
    dict set env children [lmap c [dict get $env children] {
        if {[dict get $c tag] in $o(-drop)} continue
        set c
    }]
    ::tacky::xmpp::sce::serialize $env
}
proc ::test::omemopq::open {bytes args} {
    array set o [list -from alice@example.com -to bob@example.org -group 0 \
        -ref [clock seconds] -now [clock seconds]]
    array set o $args
    if {[catch {::xmpp::client::omemo::pqOpenEnvelope $bytes $o(-from) $o(-to) $o(-group) $o(-ref) $o(-now)} r opts]} {
        return [lindex [dict get $opts -errorcode] 1]
    }
    return ok
}

test omemopq-affix-1 {every affix is required: no <from/>, <to/> or <time/> is refused, even 1:1} -body {
    namespace eval ::test::omemopq {
        list [open [env]] [open [env -drop from]] [open [env -drop to]] [open [env -time 0]] \
            [open [env -drop rpad]]
    }
} -result {ok NO_FROM NO_TO BAD_TIME NO_RPAD}

test omemopq-affix-2 {<from/> and <to/> must name the sender and the recipient, case folded} -body {
    namespace eval ::test::omemopq {
        list [open [env -from Alice@Example.COM -to BOB@example.org]] \
            [open [env -from mallory@example.com]] [open [env -to carol@example.org]] \
            [open [env -to room@muc.example.org] -to room@muc.example.org -group 1]
    }
} -result {ok FROM_MISMATCH TO_MISMATCH ok}

test omemopq-affix-3 {<time/> within seven days of the stanza's time, never more than seven days ahead of our clock} -body {
    namespace eval ::test::omemopq {
        set now [clock seconds]
        set day 86400
        set at {apply {s { expr {wide($s) * 1000000} }}}
        list \
            [open [env -at [{*}$at [expr {$now - 6 * $day}]]]] \
            [open [env -at [{*}$at [expr {$now - 8 * $day}]]]] \
            [open [env -at [{*}$at [expr {$now - 60 * $day}]]] -ref [expr {$now - 61 * $day}]] \
            [open [env -at [{*}$at [expr {$now - 60 * $day}]]] -ref [expr {$now - 70 * $day}]] \
            [open [env -at [{*}$at [expr {$now + 8 * $day}]]] -ref [expr {$now + 8 * $day}]]
    }
} -result {ok TIME_SKEW ok TIME_SKEW TIME_SKEW}

# ---- bundles (§4.3, §4.9.1.1, §5.1.1) ----

test omemopq-bundle-1 {our bundle written and read again is the same, with rev 4} -body {
    set b [::test::omemopq::fresh_bundle]
    set node [::xmpp::client::omemo::bundleToNode $b]
    set back [::xmpp::client::omemo::bundleFromNode [::tacky::core::xml::parse \
        [::tacky::core::xml::write $node]] pq]
    list [xsearch $node -get @rev] [dict get $back rev] [::xmpp::client::omemo::sameBundle $b $back] \
        [llength [dict get $back kem_prekeys]] [string length [dict get $back pq_identity]] \
        [tacky::omemo::ratchet pq bundle_verify [::xmpp::client::omemo::pqRatchetBundle $back]]
} -result {4 4 1 32 2592 1}

proc ::test::omemopq::refusal {node} {
    if {[catch {::xmpp::client::omemo::bundleFromNode $node pq} r opts]} {
        return [lindex [dict get $opts -errorcode] 1]
    }
    return ok
}

test omemopq-bundle-2 {a KEM key tagged 0x08 (Round-3 Kyber), or of another length, is refused} -body {
    set b [::test::omemopq::fresh_bundle]
    set kyber [dict replace $b kem_signed_prekey \
        [dict replace [dict get $b kem_signed_prekey] key \x08[string range [dict get $b kem_signed_prekey key] 1 end]]]
    set k0 [lindex [dict get $b kem_prekeys] 0]
    set shortpk [dict replace $b kem_prekeys [lreplace [dict get $b kem_prekeys] 0 0 \
        [dict replace $k0 key [string range [dict get $k0 key] 0 end-1]]]]
    list [::test::omemopq::refusal [::xmpp::client::omemo::bundleToNode $kyber]] \
        [::test::omemopq::refusal [::xmpp::client::omemo::bundleToNode $shortpk]]
} -result {PQ_MALFORMED PQ_MALFORMED}

test omemopq-bundle-3 {the hybrid identity's lengths are checked} -body {
    set b [::test::omemopq::fresh_bundle]
    lmap {f n} {pq_identity 2591 pq_signature 4626 identity_signature 63} {
        ::test::omemopq::refusal [::xmpp::client::omemo::bundleToNode \
            [dict replace $b $f [string range [dict get $b $f] 0 $n-1]]]
    }
} -result {PQ_MALFORMED PQ_MALFORMED PQ_MALFORMED}

test omemopq-bundle-4 {a type attribute is decorative: absent or the algorithm is taken, another refuses the key} -body {
    set b [::test::omemopq::fresh_bundle]
    set out {}
    foreach {tag type} {pq-ik "" pq-ik ML-DSA-65 kem-spk ML-KEM-1024 kem-spk ML-KEM-768} {
        set node [::test::omemopq::edited $b {
            set i [::test::omemopq::child kids $tag]
            set c [lindex $kids $i]
            dict set c attrs [dict remove [dict get $c attrs] type]
            if {$type ne ""} { dict set c attrs type $type }
            lset kids $i $c
        }]
        lappend out [::test::omemopq::refusal $node]
    }
    set out
} -result {ok PQ_MALFORMED ok PQ_MALFORMED}

test omemopq-bundle-5 {a bundle without KEM material or without a hybrid identity is an outdated peer's, refused} -body {
    set b [::test::omemopq::fresh_bundle]
    lmap tag {kem-spk kem-spks pq-ik pq-sig ik-sig} {
        ::test::omemopq::refusal [::test::omemopq::edited $b {
            set kids [lreplace $kids [::test::omemopq::child kids $tag] [::test::omemopq::child kids $tag]]
        }]
    }
} -result {OUTDATED OUTDATED OUTDATED OUTDATED OUTDATED}

test omemopq-bundle-6 {no one-time KEM pre-keys is a last-resort bundle, taken; unknown children are ignored} -body {
    set b [::test::omemopq::fresh_bundle]
    set node [::test::omemopq::edited $b {
        set i [::test::omemopq::child kids kem-prekeys]
        lset kids $i [dict replace [lindex $kids $i] children {}]
        lappend kids [j future-thing -ns urn:monocles:omemo-pq:1 -body x]
    }]
    set r [::xmpp::client::omemo::bundleFromNode $node pq]
    llength [dict get $r kem_prekeys]
} -result 0

test omemopq-bundle-7 {another rev is read, and marks the bundle outdated for the diagnosis alone} -body {
    set b [::test::omemopq::fresh_bundle]
    set node [::xmpp::client::omemo::bundleToNode $b]
    dict set node attrs rev 3
    set r [::xmpp::client::omemo::bundleFromNode $node pq]
    list [dict get $r rev] [dict get $r outdated]
} -result {3 1}

test omemopq-bundle-8 {a substituted one-time KEM key fails the bundle's signatures (§4.9.1's binding)} -body {
    set b [::test::omemopq::fresh_bundle]
    set k0 [lindex [dict get $b kem_prekeys] 0]
    set forged [dict replace $b kem_prekeys [lreplace [dict get $b kem_prekeys] 0 0 \
        [dict replace $k0 key \x0a[tacky::crypto::random 1568]]]]
    list [tacky::omemo::ratchet pq bundle_verify [::xmpp::client::omemo::pqRatchetBundle $b]] \
        [tacky::omemo::ratchet pq bundle_verify [::xmpp::client::omemo::pqRatchetBundle $forged]] \
        [tacky::omemo::ratchet pq bundle_verify [::xmpp::client::omemo::pqRatchetBundle \
            [dict replace $b kem_prekeys [lrange [dict get $b kem_prekeys] 1 end]]]]
} -result {1 0 0}

# ---- the KEM binding and the hybrid fingerprint (§4.9.1, §4.9.3 vectors) ----

test omemopq-vector-1 {the KEM binding is §4.9.1's vector} -body {
    binary encode hex [tacky::omemo::ratchet pq kem_binding \
        -kem_signed_prekey [dict create id 1 key [string repeat \xaa 4]] \
        -kem_prekeys [list [dict create id 2 key [string repeat \xbb 3]] \
                           [dict create id 3 key [string repeat \xcc 5]]]]
} -result 7f93e76279a9e5c4dffe34e20c809fb2d1ef8dafaebf26742725aa4a1eba4d0ffac892689509fa655a04fb8a6d6c0beff91f757ab714b6cb8c8cd3303c8c98f2

test omemopq-vector-2 {the hybrid fingerprint is §4.9.3's vector} -body {
    tacky::omemo::ratchet pq fingerprint [string repeat \x11 32] [string repeat \x22 2592]
} -result 6b6ea370b7cbc0078f992487b235ab384a7f272b232e508a2d27da9b42f1def7f2def0daffbdfd91a33065c1e383473a1eacce6e5709833d286c5e399e19c77a

# ---- the header (§4.6.4, §4.9.7) ----

proc ::test::omemopq::header {script} {
    ::tacky::core::xml::parse [::tacky::core::xml::write [j encrypted -ns urn:monocles:omemo-pq:1 {
        j header -sid 7 $script
    }]]
}

test omemopq-kex-1 {the transcript's keys: kex='true' alone, every block as written less its resource, unparsable ones left out} -body {
    set enc [::test::omemopq::header {
        j keys -jid Bob@Example.org/phone {
            j key -rid 12 -kex true -body [binary encode base64 abc]
            j key -rid 13 -body [binary encode base64 def]
            j key -rid 14 -kex 1 -body [binary encode base64 ghi]
            j key -rid x -kex true -body [binary encode base64 jkl]
            j key -rid 15 -kex true -body "!!"
        }
        j keys -jid bob@example.org {
            j key -rid 12 -kex true -body [binary encode base64 mno]
        }
    }]
    ::xmpp::client::omemo::pqKexEntries [lindex [xsearch $enc header] 0]
} -result {{Bob@Example.org 12 abc} {bob@example.org 12 mno}}

test omemopq-kex-2 {a <keys/> block is read to 128 <key/>s at most (§4.6.4, §6.19)} -body {
    set enc [::test::omemopq::header {
        j keys -jid bob@example.org {
            for {set i 1} {$i <= 200} {incr i} {
                j key -rid $i -kex true -body [binary encode base64 k$i]
            }
        }
    }]
    llength [::xmpp::client::omemo::pqKexEntries [lindex [xsearch $enc header] 0]]
} -result 128

test omemopq-auth-1 {<pq-auth/> is read with its lengths and type checked} -body {
    set ok [dict create pq_identity [string repeat a 2592] pq_signature [string repeat b 4627] \
        identity_signature [string repeat c 64]]
    set out {}
    foreach {f v} [list "" "" identity_signature [string repeat c 63] pq_identity [string repeat a 2593]] {
        set a $ok
        if {$f ne ""} { dict set a $f $v }
        set h [::test::omemopq::header [list j #as-is [::xmpp::client::omemo::pqAuthToNode $a]]]
        lappend out [catch {::xmpp::client::omemo::pqAuthFromNode [lindex [xsearch $h header] 0]}]
    }
    set h [::test::omemopq::header {}]
    lappend out [::xmpp::client::omemo::pqAuthFromNode [lindex [xsearch $h header] 0]]
    set n [::xmpp::client::omemo::pqAuthToNode $ok]
    set i [lsearch -exact [lmap c [dict get $n children] { dict get $c tag }] pq-ik]
    set c [lindex [dict get $n children] $i]
    dict set c attrs type SLH-DSA
    dict set n children [lreplace [dict get $n children] $i $i $c]
    set h [::test::omemopq::header [list j #as-is $n]]
    lappend out [catch {::xmpp::client::omemo::pqAuthFromNode [lindex [xsearch $h header] 0]}]
} -result {0 1 1 {} 1}

test omemopq-enc-1 {an element with <pq-auth/>, keys, <payload/> and <commit/> is read back as written} -body {
    set auth [dict create pq_identity [string repeat a 2592] pq_signature [string repeat b 4627] \
        identity_signature [string repeat c 64]]
    set enc [dict create profile pq sender_device 7 iv "" payload ciphertext commit [string repeat C 64] \
        pq_auth $auth keys [list [dict create device 12 kex 1 jid bob@example.org data abc] \
                                 [dict create device 13 kex 0 jid bob@example.org data def]]]
    set node [::tacky::core::xml::parse [::tacky::core::xml::write [::xmpp::client::omemo::encToNode $enc]]]
    set back [::xmpp::client::omemo::encFromNode $node]
    list [dict get $back profile] [dict get $back payload] [expr {[dict get $back commit] eq [string repeat C 64]}] \
        [expr {[dict get $back pq_auth] eq $auth}] [dict get $back kex_entries] [llength [dict get $back keys]]
} -result {pq ciphertext 1 1 {{bob@example.org 12 abc}} 2}

# =====================================================================
# The module: juliet (the client under test) and romeo's device, both on
# PQ-OMEMO2.
# =====================================================================

namespace eval ::test::omemopq {
    variable JULIET  juliet@capulet.lit/balcony
    variable JBARE   juliet@capulet.lit
    variable ROMEO   romeo@montague.lit
    variable RDEV    4242
    variable seq 0
    variable events {}
}

# The module's procs by their bare names, for the bodies below.
foreach cmd {bundlesNode devicesNode encFromNode encToNode profileOf bundleFromNode bundleToNode
        deviceListFromNode deviceListToNode pqRatchetBundle raw} {
    if {![llength [info commands ::$cmd]]} { interp alias {} ::$cmd {} ::xmpp::client::omemo::$cmd }
}

set common [list -setup {
    omemo_fake_server create srv
    omemo_test_client create c -jid $::test::omemopq::JULIET
    set ::R [omemo_peer $::test::omemopq::ROMEO $::test::omemopq::RDEV]
    set ::test::omemopq::events {}
} -cleanup {
    foreach v {::R ::R2} { if {[info exists $v]} { catch {[set $v] destroy} } }
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::R ::R2
    if {[tacky::clock frozen]} { tacky::clock thaw -drop }
}]

proc ::test::omemopq::settle {} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer c $JBARE] == 0} {
            update
            if {[srv answer c $JBARE] == 0} return
        }
    }
}
proc ::test::omemopq::up {} { c ready; settle }
proc ::test::omemopq::watch {event} {
    c bus subscribe test-$event $event [list apply {{event args} {
        lappend ::test::omemopq::events [list $event {*}$args]
    }} $event]
}
proc ::test::omemopq::busEvents {event} {
    lmap e $::test::omemopq::events { if {[lindex $e 0] ne $event} continue; lrange $e 1 end }
}

# Romeo's PQ-OMEMO2 device list and bundle on his PEP (only those).
proc ::test::omemopq::romeoOffers {{peer ""} {dev ""}} {
    variable ROMEO; variable RDEV
    if {$peer eq ""} { set peer $::R }
    if {$dev eq ""} { set dev $RDEV }
    srv put $ROMEO [devicesNode pq] current [deviceListToNode pq [list $dev]]
    srv put $ROMEO [bundlesNode pq] $dev [bundleToNode [$peer bundle pq]]
}
# Romeo reads juliet's published PQ-OMEMO2 bundle.
proc ::test::omemopq::romeoLearnsJuliet {} {
    variable JBARE; variable ROMEO; variable RDEV
    set dev [c omemo device_id]
    $::R set_device_list $JBARE pq [list $dev]
    $::R set_device_list $ROMEO pq [list $RDEV]
    set bundle [srv item $JBARE [bundlesNode pq] $dev]
    if {$bundle eq ""} { error "juliet published no pq bundle" }
    $::R set_bundle $JBARE $dev [bundleFromNode $bundle pq]
}
# A message from romeo: $enc (encFromNode's dict) as he would wrap it.
proc ::test::omemopq::message {enc {outer {}} {body 1}} {
    variable JULIET; variable ROMEO
    j message -from $ROMEO/garden -to $JULIET -type chat -id m[incr ::test::omemopq::seq] {
        j #as-is [encToNode $enc]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:monocles:omemo-pq:1 -name PQ-OMEMO2
        if {$body} { j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO." }
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::test::omemopq::seq -by $::test::omemopq::JBARE
        foreach n $outer { j #as-is $n }
    }
}
# Romeo's PQ-OMEMO2 message carrying $text (an envelope to juliet).
proc ::test::omemopq::romeoSends {text {outer {}} {extra {}}} {
    variable JBARE
    set r [$::R encrypt pq [list $JBARE] [$::R pq_envelope $text $JBARE $extra]]
    message [dict get $r enc] $outer
}
# Juliet's PQ-OMEMO2 chat with romeo: mode pq, both sides know the keys.
proc ::test::omemopq::pqChat {} {
    variable ROMEO
    up
    romeoOffers
    romeoLearnsJuliet
    c omemo set_mode -jid $ROMEO -mode pq
}
proc ::test::omemopq::delivered {} { lindex [c delivered] end }
proc ::test::omemopq::failed {} {
    lmap e [c events <DecryptFailed>] { dict get $e -reason }
}
proc ::test::omemopq::childTags {s} { lsort [lmap ch [dict get $s children] { dict get $ch tag }] }

# Juliet's send to romeo under the chat's mode: the <encrypted/> nodes, or
# the error code.
proc ::test::omemopq::send {text {extra {}}} {
    variable ROMEO
    catch {c omemo encrypt_message $ROMEO $text $extra}
    settle
    if {[catch {c omemo encrypt_message $ROMEO $text $extra} nodes]} { return $::errorCode }
    return $nodes
}

# ---- publication (§4.2, §4.3, §4.5, §7.2) ----

test omemopq-publish-1 {our PQ-OMEMO2 list and bundle go to the profile's own nodes: rev 4, 32 one-time KEM keys, signatures that verify} \
    {*}$common -body {
        ::test::omemopq::up
        set dev [c omemo device_id]
        set b [srv item $::test::omemopq::JBARE [bundlesNode pq] $dev]
        set parsed [bundleFromNode $b pq]
        list [expr {[deviceListFromNode [srv item $::test::omemopq::JBARE [devicesNode pq] current]] eq $dev}] \
            [xsearch $b -get @rev] [llength [dict get $parsed kem_prekeys]] \
            [tacky::omemo::ratchet pq bundle_verify [pqRatchetBundle $parsed]] \
            [expr {$dev in [deviceListFromNode [srv item $::test::omemopq::JBARE [devicesNode v2] current]]}]
    } -result [list 1 4 32 1 1]

test omemopq-publish-2 {a reconnect with our keys as published republishes nothing, though the transcript is signed afresh} \
    {*}$common -body {
        ::test::omemopq::up
        c disconnect
        srv clear_publishes
        ::test::omemopq::up
        lmap pub [srv publishes] { lindex $pub 1 }
    } -result {}

test omemopq-publish-3 {a published bundle whose signatures no longer verify is put right at the next connect (§7.2, §7.6)} \
    {*}$common -body {
        ::test::omemopq::up
        set dev [c omemo device_id]
        set b [bundleFromNode [srv item $::test::omemopq::JBARE [bundlesNode pq] $dev] pq]
        dict set b pq_signature [string repeat \x00 4627]
        srv put $::test::omemopq::JBARE [bundlesNode pq] $dev [bundleToNode $b]
        c disconnect
        srv clear_publishes
        ::test::omemopq::up
        list [lmap pub [srv publishes] { lindex $pub 1 }] \
            [tacky::omemo::ratchet pq bundle_verify [pqRatchetBundle \
                [bundleFromNode [srv item $::test::omemopq::JBARE [bundlesNode pq] $dev] pq]]]
    } -result {urn:monocles:omemo-pq:1:bundles 1}

test omemopq-publish-4 {the KEM signed pre-key is kept across connects and rotated after 30 days, the old one kept (§4.5.1)} \
    {*}$common -body {
        tacky::clock freeze
        ::test::omemopq::up
        set dev [c omemo device_id]
        set spk0 [dict get [bundleFromNode [srv item $::test::omemopq::JBARE [bundlesNode pq] $dev] pq] kem_signed_prekey id]
        c disconnect
        tacky::clock advance [expr {29 * 86400 * 1000}]
        ::test::omemopq::up
        set spk1 [dict get [bundleFromNode [srv item $::test::omemopq::JBARE [bundlesNode pq] $dev] pq] kem_signed_prekey id]
        c disconnect
        tacky::clock advance [expr {2 * 86400 * 1000}]
        ::test::omemopq::up
        set spk2 [dict get [bundleFromNode [srv item $::test::omemopq::JBARE [bundlesNode pq] $dev] pq] kem_signed_prekey id]
        list [expr {$spk0 == $spk1}] [expr {$spk2 != $spk1}]
    } -result {1 1}

# ---- the mode (explicit only, never a downgrade) ----

test omemopq-mode-1 {auto never writes PQ-OMEMO2: a peer on a PQ-OMEMO2 list alone gets nothing under it} \
    {*}$common -body {
        ::test::omemopq::up
        ::test::omemopq::romeoOffers
        set r [::test::omemopq::send hi]
        list [lindex $r 0] [c omemo mode -jid $::test::omemopq::ROMEO]
    } -result {TACKY_OMEMO_TERMINAL auto}

test omemopq-mode-2 {a chat set to pq whose peer has OMEMO 2 alone fails the send, never written in OMEMO 2 instead} \
    {*}$common -body {
        ::test::omemopq::up
        srv put $::test::omemopq::ROMEO [devicesNode v2] current [deviceListToNode v2 [list $::test::omemopq::RDEV]]
        srv put $::test::omemopq::ROMEO [bundlesNode v2] $::test::omemopq::RDEV [bundleToNode [$::R bundle v2]]
        c omemo set_mode -jid $::test::omemopq::ROMEO -mode pq
        lindex [::test::omemopq::send hi] 0
    } -result TACKY_OMEMO_TERMINAL

test omemopq-mode-3 {set_mode takes pq; mode answers it} \
    {*}$common -body {
        c omemo set_mode -jid $::test::omemopq::ROMEO -mode pq
        list [c omemo mode -jid $::test::omemopq::ROMEO] [catch {c omemo set_mode -jid x@y -mode pqq}]
    } -result {pq 1}

# ---- sending (§4.4.1, §4.6, §4.9.7, §5.5.2, §4.7) ----

test omemopq-send-1 {a message under pq: one PQ-OMEMO2 element, its key exchange signed (<pq-auth/>), a <commit/>, and romeo reads it} \
    {*}$common -body {
        ::test::omemopq::pqChat
        set nodes [::test::omemopq::send "post-quantum hello"]
        set n [lindex $nodes 0]
        set enc [encFromNode $n]
        set d [$::R decrypt $::test::omemopq::JBARE $enc]
        lassign [$::R read_envelope [dict get $d plaintext] $::test::omemopq::JBARE] body
        list [llength $nodes] [profileOf $n] [expr {[dict get $enc pq_auth] ne ""}] \
            [string length [dict get $enc commit]] [dict get $d status] $body \
            [expr {[string length [dict get $d plaintext]] % 256}]
    } -result {1 pq 1 64 ok {post-quantum hello} 0}

test omemopq-send-2 {the key exchange's <pq-auth/> verifies over the handshake transcript of every key exchange in the header} \
    {*}$common -body {
        ::test::omemopq::pqChat
        set enc [encFromNode [lindex [::test::omemopq::send hi] 0]]
        set k [lindex [dict get $enc kex_entries] 0]
        set a [dict get $enc pq_auth]
        tacky::omemo::ratchet pq kex_auth_verify -sender $::test::omemopq::JBARE -sid [c omemo device_id] \
            -identity [tacky::omemo::ratchet session prekey_identity [lindex $k 2] -profile pq] \
            -pq_identity [dict get $a pq_identity] -pq_signature [dict get $a pq_signature] \
            -identity_signature [dict get $a identity_signature] -keys [dict get $enc kex_entries]
    } -result 1

test omemopq-send-3 {romeo's bundle is pinned when it is taken: trust_list shows its hybrid fingerprint} \
    {*}$common -body {
        ::test::omemopq::pqChat
        ::test::omemopq::send hi
        set row [lindex [c omemo trust_list -jid $::test::omemopq::ROMEO] 0]
        list [dict get $row pq_pin] [expr {[dict get $row pq_fingerprint] eq [tacky::omemo::ratchet pq fingerprint \
            [tacky::omemo::ratchet store identity [$::R store_handle] -profile pq] \
            [tacky::omemo::ratchet store pq_identity [$::R store_handle]]]}] [dict get $row profiles]
    } -result {pinned 1 pq}

# ---- receiving (§4.4.2, §4.9.7, §5.5.2, §4.6.x) ----

test omemopq-recv-1 {romeo's key exchange with a valid <pq-auth/> is read, and pins his PQ identity first} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c clear
        c feed [::test::omemopq::romeoSends "from romeo"]
        set s [::test::omemopq::delivered]
        list [xsearch $s body -get body] [xsearch $s encryption -get @name] [dict get $s omemo_profile] \
            [dict get [lindex [c omemo trust_list -jid $::test::omemopq::ROMEO] 0] pq_pin]
    } -result {{from romeo} PQ-OMEMO2 pq pinned}

test omemopq-recv-2 {a key exchange without <pq-auth/> is refused before the ratchet sees it: the sender's client must be updated} \
    {*}$common -body {
        ::test::omemopq::pqChat
        set r [$::R encrypt pq [list $::test::omemopq::JBARE] [$::R pq_envelope hi $::test::omemopq::JBARE]]
        set enc [dict remove [dict get $r enc] pq_auth]
        c clear
        c feed [::test::omemopq::message $enc]
        list [::test::omemopq::failed] [c omemo trust_list -jid $::test::omemopq::ROMEO]
    } -result {outdated {}}

test omemopq-recv-3 {a <pq-auth/> whose signature does not verify is refused} \
    {*}$common -body {
        ::test::omemopq::pqChat
        set r [$::R encrypt pq [list $::test::omemopq::JBARE] [$::R pq_envelope hi $::test::omemopq::JBARE]]
        set enc [dict get $r enc]
        dict set enc pq_auth identity_signature [string repeat \x01 64]
        c clear
        c feed [::test::omemopq::message $enc]
        ::test::omemopq::failed
    } -result pq_auth

test omemopq-recv-4 {a key exchange signed by another identity than the one it names is refused} \
    {*}$common -body {
        ::test::omemopq::pqChat
        set r [$::R encrypt pq [list $::test::omemopq::JBARE] [$::R pq_envelope second $::test::omemopq::JBARE]]
        set enc [dict get $r enc]
        set other [tacky::omemo::ratchet store new]
        tacky::omemo::ratchet store refill_kem_prekeys $other
        dict set enc pq_auth [tacky::omemo::ratchet pq kex_auth_sign $other -sender $::test::omemopq::ROMEO \
            -sid $::test::omemopq::RDEV -keys [dict get [encFromNode [encToNode $enc]] kex_entries]]
        tacky::omemo::ratchet store free $other
        c clear
        c feed [::test::omemopq::message $enc]
        list [::test::omemopq::failed] [c omemo trust_list -jid $::test::omemopq::ROMEO]
    } -result {pq_auth {}}

test omemopq-recv-4b {a key exchange under another PQ identity than the one pinned for (romeo, his key) is an identity change: refused, told, shown} \
    {*}$common -body {
        ::test::omemopq::pqChat
        ::test::omemopq::watch omemo:<PqIdentityChanged>
        set ik [binary encode hex [tacky::omemo::ratchet store identity [$::R store_handle] -profile pq]]
        c omemo PutPqPin $::test::omemopq::ROMEO $ik [dict create pq [binary encode hex [tacky::crypto::random 2592]] \
            at 0 how bundle]
        c clear
        c feed [::test::omemopq::romeoSends hi]
        list [::test::omemopq::failed] [llength [::test::omemopq::busEvents omemo:<PqIdentityChanged>]] \
            [c omemo Session $::test::omemopq::ROMEO $::test::omemopq::RDEV pq]
    } -result {pq_identity 1 {}}

test omemopq-recv-5 {a payload without <commit/>, or with one that does not match, is refused undecrypted} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c feed [::test::omemopq::romeoSends first]
        set out {}
        foreach commit [list "" [string repeat \x00 64]] {
            set r [$::R encrypt pq [list $::test::omemopq::JBARE] [$::R pq_envelope x $::test::omemopq::JBARE]]
            set enc [dict replace [dict get $r enc] commit $commit]
            c clear
            c feed [::test::omemopq::message $enc]
            lappend out [::test::omemopq::failed]
        }
        set out
    } -result {payload payload}

test omemopq-recv-6 {the envelope's affixes are the profile's: another <to/>, or a <time/> eight days old, is refused} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c feed [::test::omemopq::romeoSends first]
        set out {}
        set old [expr {([clock seconds] - 8 * 86400) * 1000000}]
        foreach {to at} [list rosaline@capulet.lit "" $::test::omemopq::JBARE $old] {
            set r [$::R encrypt pq [list $::test::omemopq::JBARE] [$::R pq_envelope x $to {} $at] $::test::omemopq::JBARE]
            c clear
            c feed [::test::omemopq::message [dict get $r enc]]
            lappend out [::test::omemopq::failed]
        }
        set out
    } -result {sce sce}

test omemopq-recv-7 {a key for our device in another JID's <keys/> block is not ours; a block naming us in another case is} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c feed [::test::omemopq::romeoSends first]
        set out {}
        foreach jid {tybalt@capulet.lit JULIET@Capulet.LIT} {
            set r [$::R encrypt pq [list $::test::omemopq::JBARE] [$::R pq_envelope x $::test::omemopq::JBARE]]
            set enc [dict get $r enc]
            dict set enc keys [lmap k [dict get $enc keys] { dict set k jid $jid }]
            c clear
            c feed [::test::omemopq::message $enc]
            lappend out [::test::omemopq::failed] [xsearch [::test::omemopq::delivered] body -get body]
        }
        set out
    } -result {not_for_us {[OMEMO] Message not encrypted for this device} {} x}

test omemopq-recv-8 {keys for our device are tried in turn: a broken one first, then the one that unwraps} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c feed [::test::omemopq::romeoSends first]
        set r [$::R encrypt pq [list $::test::omemopq::JBARE] [$::R pq_envelope second $::test::omemopq::JBARE]]
        set enc [dict get $r enc]
        set mine [lindex [dict get $enc keys] 0]
        # Not marked a key exchange: one that were would be in the
        # <pq-auth/> transcript, which the sender signed without it.
        set junk [dict replace $mine data [string repeat \x04 80] kex 0]
        dict set enc keys [linsert [dict get $enc keys] 0 $junk]
        c clear
        c feed [::test::omemopq::message $enc]
        xsearch [::test::omemopq::delivered] body -get body
    } -result second

test omemopq-recv-9 {at most eight of a block's keys for our device are tried} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c feed [::test::omemopq::romeoSends first]
        set r [$::R encrypt pq [list $::test::omemopq::JBARE] [$::R pq_envelope ninth $::test::omemopq::JBARE]]
        set enc [dict get $r enc]
        set mine [lindex [dict get $enc keys] 0]
        set junk [dict replace $mine data [string repeat \x04 80] kex 0]
        dict set enc keys [list {*}[lrepeat 8 $junk] $mine]
        c clear
        c feed [::test::omemopq::message $enc]
        expr {[xsearch [::test::omemopq::delivered] body -get body] ne "ninth"}
    } -result 1

test omemopq-recv-10 {nothing outside the element is believed but the server's routing and the receipt and marker requests (§4.7.1)} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c clear
        c feed [::test::omemopq::romeoSends "authentic" [list \
            [j replace -ns urn:xmpp:message-correct:0 -id earlier] \
            [j retract -ns urn:xmpp:message-retract:1 -id earlier] \
            [j active -ns http://jabber.org/protocol/chatstates] \
            [j ephemeral -ns urn:xmpp:ephemeral:0 -timer 60] \
            [j x -ns jabber:x:oob { j url -body https://attacker.example/x }] \
            [j thread -body t1] \
            [j subject -body forged] \
            [j request -ns urn:xmpp:receipts] \
            [j markable -ns urn:xmpp:chat-markers:0] \
            [j origin-id -ns urn:xmpp:sid:0 -id o1] \
            [j store -ns urn:xmpp:hints]]]
        ::test::omemopq::childTags [::test::omemopq::delivered]
    } -result {body encryption markable origin-id request stanza-id store}

test omemopq-recv-11 {what the envelope carries beside the body is read} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c clear
        c feed [::test::omemopq::romeoSends "fixed" {} [list [j replace -ns urn:xmpp:message-correct:0 -id earlier] \
            [j active -ns http://jabber.org/protocol/chatstates]]]
        set s [::test::omemopq::delivered]
        list [xsearch $s replace -get @id] [llength [xsearch $s active]]
    } -result {earlier 1}

test omemopq-recv-12 {an envelope with no body (a receipt, a heartbeat) makes no empty message} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c feed [::test::omemopq::romeoSends first]
        set r [$::R encrypt pq [list $::test::omemopq::JBARE] \
            [::xmpp::client::omemo::pqEnvelope [list [j received -ns urn:xmpp:receipts -id m1]] \
                $::test::omemopq::JBARE $::test::omemopq::ROMEO]]
        c clear
        c feed [::test::omemopq::message [dict get $r enc] {} 0]
        set s [::test::omemopq::delivered]
        list [llength [xsearch $s body]] [xsearch $s received -get @id]
    } -result {0 m1}

# ---- strict mode (§4.7.1) ----

test omemopq-strict-1 {in a chat set to pq a cleartext stanza loses its chat states, receipts, markers and reactions; its body stays} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c clear
        c feed [j message -from $::test::omemopq::ROMEO/garden -to $::test::omemopq::JULIET -type chat -id p1 {
            j body -body "in the clear"
            j composing -ns http://jabber.org/protocol/chatstates
            j received -ns urn:xmpp:receipts -id m1
            j displayed -ns urn:xmpp:chat-markers:0 -id m1
            j reactions -ns urn:xmpp:reactions:0 -id m1 { j reaction -body x }
            j markable -ns urn:xmpp:chat-markers:0
        }]
        ::test::omemopq::childTags [::test::omemopq::delivered]
    } -result {body markable}

test omemopq-strict-2 {a chat not set to pq is left as it is} \
    {*}$common -body {
        ::test::omemopq::up
        c clear
        c feed [j message -from $::test::omemopq::ROMEO/garden -to $::test::omemopq::JULIET -type chat -id p1 {
            j composing -ns http://jabber.org/protocol/chatstates
        }]
        ::test::omemopq::childTags [::test::omemopq::delivered]
    } -result composing

# ---- separation (§1.2) ----

test omemopq-separate-1 {an OMEMO 2 message from a device we hold a PQ-OMEMO2 session with uses OMEMO 2's session, never the PQ one} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c feed [::test::omemopq::romeoSends first]
        set pqBefore [tacky::omemo::ratchet session to_bytes [c omemo Session $::test::omemopq::ROMEO $::test::omemopq::RDEV pq]]
        set dev [c omemo device_id]
        srv put $::test::omemopq::ROMEO [devicesNode v2] current [deviceListToNode v2 [list $::test::omemopq::RDEV]]
        $::R set_device_list $::test::omemopq::JBARE v2 [list $dev]
        $::R set_bundle $::test::omemopq::JBARE $dev [bundleFromNode [srv item $::test::omemopq::JBARE [bundlesNode v2] $dev] v2]
        set r [$::R encrypt v2 [list $::test::omemopq::JBARE] [$::R envelope "via omemo 2" $::test::omemopq::JBARE]]
        c clear
        c feed [j message -from $::test::omemopq::ROMEO/garden -to $::test::omemopq::JULIET -type chat -id v2m {
            j #as-is [encToNode [dict get $r enc]]
        }]
        list [xsearch [::test::omemopq::delivered] body -get body] \
            [expr {[tacky::omemo::ratchet session to_bytes [c omemo Session $::test::omemopq::ROMEO $::test::omemopq::RDEV pq]] eq $pqBefore}] \
            [tacky::omemo::ratchet session profile [c omemo Session $::test::omemopq::ROMEO $::test::omemopq::RDEV v2]]
    } -result {{via omemo 2} 1 v2}

# ---- pins (§4.9.2, §10.1) ----

test omemopq-pin-1 {a bundle under another PQ identity than the pin is refused and shown as changed; verify_hybrid with the bundle's hybrid fingerprint re-pins it, trusted and verified} \
    {*}$common -body {
        ::test::omemopq::up
        ::test::omemopq::romeoOffers
        ::test::omemopq::romeoLearnsJuliet
        c omemo set_mode -jid $::test::omemopq::ROMEO -mode pq
        # A key exchange with a legacy session made romeo's row; a pin of
        # another ML-DSA key stands for him.
        set ik [binary encode hex [tacky::omemo::ratchet store identity [$::R store_handle] -profile pq]]
        c omemo PutPqPin $::test::omemopq::ROMEO $ik [dict create pq [binary encode hex [tacky::crypto::random 2592]] \
            at 0 how bundle]
        set first [lindex [::test::omemopq::send hi] 0]
        set row [lindex [c omemo trust_list -jid $::test::omemopq::ROMEO] 0]
        set hfp [tacky::omemo::ratchet pq fingerprint \
            [tacky::omemo::ratchet store identity [$::R store_handle] -profile pq] \
            [tacky::omemo::ratchet store pq_identity [$::R store_handle]]]
        set ::got ""
        c omemo verify_hybrid -jid $::test::omemopq::ROMEO -device $::test::omemopq::RDEV -fingerprint $ik \
            -hybrid $hfp -command {apply {{r} {set ::got $r}}} -onerror {apply {{e} {set ::got "error: $e"}}}
        ::test::omemopq::settle
        set after [lindex [c omemo trust_list -jid $::test::omemopq::ROMEO] 0]
        set second [::test::omemopq::send hi]
        list $first [dict get $row pq_pin] [dict get $row pq_refused] $::got [dict get $after pq_pin] \
            [expr {[dict get $after pq_fingerprint] eq $hfp}] [dict get $after trust] [dict get $after verified] \
            [dict get $after pq_verified] [profileOf [lindex $second 0]]
    } -result {TACKY_OMEMO_TERMINAL none identity_changed repinned pinned 1 trusted 1 1 pq}

test omemopq-pin-2 {verify_hybrid answers mismatch, changing nothing, for a hybrid fingerprint matching neither the pin nor the bundle or a classical key that is not the device's; verified for the pinned one} \
    {*}$common -body {
        ::test::omemopq::pqChat
        ::test::omemopq::send hi
        set before [lindex [c omemo trust_list -jid $::test::omemopq::ROMEO] 0]
        set ik [dict get $before fingerprint]
        set out {}
        foreach {fp hybrid} [list $ik [string repeat ab 64] [string repeat cd 32] [dict get $before pq_fingerprint]] {
            set ::got ""
            c omemo verify_hybrid -jid $::test::omemopq::ROMEO -device $::test::omemopq::RDEV \
                -fingerprint $fp -hybrid $hybrid -command {apply {{r} {set ::got $r}}} \
                -onerror {apply {{e} {set ::got error}}}
            ::test::omemopq::settle
            lappend out $::got
        }
        # The pinned one matches: verified, from the pin, nothing fetched.
        set ::got ""
        c omemo verify_hybrid -jid $::test::omemopq::ROMEO -device $::test::omemopq::RDEV \
            -fingerprint $ik -hybrid [dict get $before pq_fingerprint] -command {apply {{r} {set ::got $r}}}
        set after [lindex [c omemo trust_list -jid $::test::omemopq::ROMEO] 0]
        list $out [dict get $before verified] $::got [dict get $after verified] [dict get $after pq_verified]
    } -result {{mismatch mismatch} 0 verified 1 1}

test omemopq-pin-3 {our own hybrid fingerprint is the one our published bundle makes} \
    {*}$common -body {
        ::test::omemopq::up
        set b [bundleFromNode [srv item $::test::omemopq::JBARE [bundlesNode pq] [c omemo device_id]] pq]
        expr {[c omemo own_pq_fingerprint] eq [tacky::omemo::ratchet pq fingerprint \
            [raw [dict get $b identity_key]] [dict get $b pq_identity]]}
    } -result 1

# ---- our own devices (§6.18) ----

test omemopq-wipe-1 {wiping every other device clears PQ-OMEMO2's list and bundles too, this device kept on it} \
    {*}$common -body {
        ::test::omemopq::up
        set own [c omemo device_id]
        srv put $::test::omemopq::JBARE [devicesNode pq] current [deviceListToNode pq [list $own 555]]
        set other [omemo_peer $::test::omemopq::JBARE 555]
        srv put $::test::omemopq::JBARE [bundlesNode pq] 555 [bundleToNode [$other bundle pq]]
        $other destroy
        set ::got ""
        c omemo wipe_own_devices -command {apply {{r} {set ::got $r}}}
        ::test::omemopq::settle
        list [lmap r [dict get $::got results] { list [dict get $r device] [dict get $r profile] \
                [dict get $r list] [dict get $r bundle] }] \
            [expr {[deviceListFromNode [srv item $::test::omemopq::JBARE [devicesNode pq] current]] eq $own}] \
            [expr {[srv item $::test::omemopq::JBARE [bundlesNode pq] 555] eq ""}] \
            [expr {[srv item $::test::omemopq::JBARE [bundlesNode pq] $own] ne ""}]
    } -result {{{555 pq removed removed}} 1 1 1}

# ---- empty messages (§4.10) ----

proc ::test::omemopq::emptiesTo {jid} {
    lmap w [c written] {
        if {[dict get $w tag] ne "message" || [xsearch $w -get @to] ne $jid} continue
        if {[llength [xsearch $w body]]} continue
        set w
    }
}

test omemopq-empty-1 {the answer to romeo's key exchange is an empty message with a payload: an empty envelope, every affix, a commitment, stored for his archive} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c clear
        c feed [::test::omemopq::romeoSends first]
        set w [lindex [::test::omemopq::emptiesTo $::test::omemopq::ROMEO] 0]
        set enc [encFromNode [lindex [xsearch $w encrypted] 0]]
        set d [$::R decrypt $::test::omemopq::JBARE $enc $::test::omemopq::ROMEO]
        set e [::xmpp::client::omemo::pqOpenEnvelope [dict get $d plaintext] $::test::omemopq::JBARE \
            $::test::omemopq::ROMEO 0 [clock seconds] [clock seconds]]
        list [dict get $enc has_payload] [string length [dict get $enc commit]] [dict get $d status] \
            [llength [dict get $e content]] [llength [xsearch $w store]] [xsearch $w encryption -get @name]
    } -result {1 64 ok 0 1 PQ-OMEMO2}

test omemopq-empty-2 {a message of romeo's at counter 53 of its chain (the 54th, counters counting from 0) is answered with one heartbeat: an empty PQ-OMEMO2 message with a payload and <no-store/>} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c feed [::test::omemopq::romeoSends first]
        # Romeo reads the answer, so his next messages ride the session.
        foreach w [::test::omemopq::emptiesTo $::test::omemopq::ROMEO] {
            $::R decrypt $::test::omemopq::JBARE [encFromNode [lindex [xsearch $w encrypted] 0]] $::test::omemopq::ROMEO
        }
        c clear
        for {set i 1} {$i <= 54} {incr i} { c feed [::test::omemopq::romeoSends "n$i"] }
        set beats [::test::omemopq::emptiesTo $::test::omemopq::ROMEO]
        set w [lindex $beats 0]
        set enc [encFromNode [lindex [xsearch $w encrypted] 0]]
        list [llength $beats] [dict get $enc has_payload] [llength [xsearch $w no-store]] \
            [llength [xsearch $w store]] [dict get [$::R decrypt $::test::omemopq::JBARE $enc $::test::omemopq::ROMEO] status]
    } -result {1 1 1 0 ok}

# ---- what a build without PQ-OMEMO2 makes of it, and the features ----

test omemopq-features-1 {PQ-OMEMO2's revision features are advertised (diagnostics, §11 item 3)} \
    {*}$common -body {
        lsort [lsearch -all -inline -glob [c features] urn:monocles:*]
    } -result {urn:monocles:omemo-pq:1 urn:monocles:omemo-pq:1:bundle-v4 urn:monocles:omemo-pq:1:devices+notify urn:monocles:omemo-pq:1:kex-auth urn:monocles:omemo-pq:1:pqxdh urn:monocles:omemo-pq:1:spqr}

test omemopq-foreign-1 {where PQ-OMEMO2 is not spoken, a PQ-OMEMO2 message is a notice naming it, not an OMEMO placeholder} \
    {*}$common -body {
        set saved $::xmpp::client::omemo::PROFILES
        try {
            ::test::omemopq::pqChat
            set m [::test::omemopq::romeoSends "unreadable here"]
            set ::xmpp::client::omemo::PROFILES {v2 legacy}
            c clear
            c feed $m
            set s [::test::omemopq::delivered]
            list [xsearch $s body -get body] [dict getdef $s unreadable ""]
        } finally {
            set ::xmpp::client::omemo::PROFILES $saved
        }
    } -result {{[PQ-OMEMO2] This message is encrypted in a way this client cannot read.} unreadable:urn:monocles:omemo-pq:1}

test omemopq-envelope-alone-1 {a chat set to pq carries everything in the envelope: an upload goes under a hidden name, a link preview rides} \
    {*}$common -body {
        ::test::omemopq::pqChat
        ::test::omemopq::send warm
        list [c omemo EnvelopeAlone $::test::omemopq::ROMEO] [c omemo CarriesContent $::test::omemopq::ROMEO]
    } -result {1 1}

# ---- lane A's API (REQUESTS-A.md) ----

test omemopq-api-1 {a chat set to a mode this build does not know refuses its sends, never read as auto (the user's ruling of 2026-12-03)} \
    {*}$common -body {
        ::test::omemopq::up
        srv put $::test::omemopq::ROMEO [devicesNode v2] current [deviceListToNode v2 [list $::test::omemopq::RDEV]]
        srv put $::test::omemopq::ROMEO [bundlesNode v2] $::test::omemopq::RDEV [bundleToNode [$::R bundle v2]]
        c setting set -key omemo.mode.$::test::omemopq::ROMEO -value pq-next
        list [::test::omemopq::send hi] [c omemo mode -jid $::test::omemopq::ROMEO]
    } -result {{TACKY_OMEMO_TERMINAL UNKNOWN_MODE} pq-next}

test omemopq-api-2 {chat_state under pq names who has no PQ-OMEMO2 device (pq_missing) and whose post-quantum identity changed (pq_identity_changed)} \
    {*}$common -body {
        ::test::omemopq::up
        srv put $::test::omemopq::ROMEO [devicesNode pq] current [deviceListToNode pq {}]
        c omemo set_mode -jid $::test::omemopq::ROMEO -mode pq
        set first [::test::omemopq::send hi]
        set st1 [c omemo chat_state -jid $::test::omemopq::ROMEO]
        ::test::omemopq::romeoOffers
        set ik [binary encode hex [tacky::omemo::ratchet store identity [$::R store_handle] -profile pq]]
        c omemo PutPqPin $::test::omemopq::ROMEO $ik [dict create pq [binary encode hex [tacky::crypto::random 2592]] \
            at 0 how bundle]
        c omemo FetchDevicelist $::test::omemopq::ROMEO pq
        ::test::omemopq::settle
        set second [::test::omemopq::send hi]
        set st2 [c omemo chat_state -jid $::test::omemopq::ROMEO]
        list $first [dict get $st1 pq_missing] $second [dict get $st2 pq_identity_changed]
    } -result [list {TACKY_OMEMO_TERMINAL PQ_NO_DEVICE} romeo@montague.lit {TACKY_OMEMO_TERMINAL PQ_IDENTITY} romeo@montague.lit]

test omemopq-api-3 {a device whose key exchange presented another post-quantum identity shows it as pq_new_fingerprint beside the pin} \
    {*}$common -body {
        ::test::omemopq::pqChat
        c feed [::test::omemopq::romeoSends first]
        set ik [binary encode hex [tacky::omemo::ratchet store identity [$::R store_handle] -profile pq]]
        set other [tacky::crypto::random 2592]
        c omemo PqChanged $::test::omemopq::ROMEO $::test::omemopq::RDEV $ik $other
        set row [lindex [c omemo trust_list -jid $::test::omemopq::ROMEO] 0]
        list [dict get $row pq_pin] [expr {[dict get $row pq_new_fingerprint] eq [tacky::omemo::ratchet pq fingerprint \
            [binary decode hex $ik] $other]}] [dict get $row pq_verified] [dict get $row pq_outdated]
    } -result {changed 1 0 0}

test omemopq-build-1 {library version says whether OMEMO carries PQ-OMEMO2: the omemo_pq flag a host hides its switch by} \
    -body {
        tacky_library create ::pqlib
        try { dict get [::pqlib version] omemo_pq } finally { ::pqlib destroy }
    } -result 1

cleanupTests
