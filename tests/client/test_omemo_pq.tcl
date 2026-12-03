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

cleanupTests
