# Test of the tackyomemo extension's PQ-OMEMO2 (profile pq) under tclsh 9:
# the commands README.md lists under "PQ-OMEMO2", through the Tcl commands
# alone -- the bundle published and verified, a whole exchange with its
# <pq-auth> and payload, the store's KEM pre-key upkeep, the proto-XEP's
# known answers, and every refusal the glue or the ratchet makes. In a
# build without the profile it checks that nothing of it is there.
#
# Usage: tclsh9.0 test_omemo_pq.tcl /path/to/_build/ext/omemo
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::omemo 0.2

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc errname {script} {
    if {[catch [list uplevel 1 $script] msg]} {
        if {[lindex $::errorCode 0] eq "TACKY"} { return [lindex $::errorCode 3] }
        return TCL
    }
    return OK
}
proc errmsg {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $msg }
    return ""
}
proc flipped {bytes index} {
    binary scan [string index $bytes $index] cu b
    return [string replace $bytes $index $index [binary format c [expr {$b ^ 1}]]]
}

namespace import ::tacky::omemo::ratchet::*

if {![llength [info commands ::tacky::omemo::ratchet::pq::*]]} {
    puts "-- a build without PQ-OMEMO2"
    check "no pq ensemble" {"pq" ni [namespace eval ::tacky::omemo::ratchet {namespace export}]}
    check "-profile pq is Tcl's error" {[errname {store identity [store new] -profile pq}] eq "TCL"}
    puts ""
    if {$fails} { puts "$fails FAILED"; exit 1 }
    puts "all ok"
    exit 0
}

# =============================================================================
puts "-- command surface"
check "pq has five subcommands" {[lsort [info commands ::tacky::omemo::ratchet::pq::*]] eq [lsort [lmap c {bundle_verify fingerprint kem_binding kex_auth_sign kex_auth_verify} {string cat ::tacky::omemo::ratchet::pq:: $c}]]}
foreach args {
    {store pq_identity} {store refill_kem_prekeys} {store rotate_kem_signed_prekey}
    {store rotate_kem_signed_prekey x -now} {store prune_kem_prekeys x} {store prune_kem_prekeys x -before}
    {pq fingerprint x} {pq kem_binding} {pq kem_binding -kem_prekeys {}} {pq bundle_verify}
    {pq kex_auth_sign} {pq kex_auth_verify -sender a}
} {
    check "wrong # args: $args" {[string match {wrong # args*} [errmsg $args]]}
}

# =============================================================================
puts "-- the known answers of the proto-XEP"
set ik [string repeat \x11 32]
set pqik [string repeat \x22 2592]
check "hybrid fingerprint, §4.9.3" {[pq fingerprint $ik $pqik] eq "6b6ea370b7cbc0078f992487b235ab384a7f272b232e508a2d27da9b42f1def7f2def0daffbdfd91a33065c1e383473a1eacce6e5709833d286c5e399e19c77a"}
set binding [pq kem_binding -kem_signed_prekey [list id 1 key [string repeat \xaa 4]] \
    -kem_prekeys [list [list id 2 key [string repeat \xbb 3]] [list id 3 key [string repeat \xcc 5]]]]
check "KEM binding, §4.9.1" {[binary encode hex $binding] eq "7f93e76279a9e5c4dffe34e20c809fb2d1ef8dafaebf26742725aa4a1eba4d0ffac892689509fa655a04fb8a6d6c0beff91f757ab714b6cb8c8cd3303c8c98f2"}
check "no one-time keys: another binding" {[pq kem_binding -kem_signed_prekey [list id 1 key [string repeat \xaa 4]]] ne $binding}
set sealed [payload seal "" -profile pq -sender alice@example.com -recipient bob@example.com -sid 42]
check "seal under pq: ciphertext, key_material and commit" {[lsort [dict keys $sealed]] eq {ciphertext commit key_material} && [string length [dict get $sealed key_material]] == 32 && [string length [dict get $sealed commit]] == 64 && [string length [dict get $sealed ciphertext]] == 16}
check "the fingerprint's key lengths are checked" {[errname {pq fingerprint x $pqik}] eq "ENCODING" && [errname {pq fingerprint $ik x}] eq "ENCODING"}

# =============================================================================
puts "-- the store"
set alice [store new]
set bob [store new]
set published [store bundle $bob -profile pq]
check "the bundle's fields" {[lsort [dict keys $published]] eq {identity identity_signature kem_prekeys kem_signed_prekey pq_identity pq_signature prekeys signed_prekey}}
check "100 EC and 32 KEM one-time pre-keys" {[llength [dict get $published prekeys]] == 100 && [llength [dict get $published kem_prekeys]] == 32}
check "the identity is legacy's" {[dict get $published identity] eq [store identity $bob] && [store identity $bob -profile pq] eq [store identity $bob]}
check "the EC part is legacy's" {[dict get $published signed_prekey] eq [dict get [store bundle $bob] signed_prekey]}
set kspk [dict get $published kem_signed_prekey]
check "a KEM key: 1569 bytes, tag 0x0A" {[string length [dict get $kspk key]] == 1569 && [string index [dict get $kspk key] 0] eq "\x0a"}
check "lengths of the hybrid identity" {[string length [dict get $published pq_identity]] == 2592 && [string length [dict get $published pq_signature]] == 4627 && [string length [dict get $published identity_signature]] == 64}
check "pq_identity is the bundle's" {[store pq_identity $bob] eq [dict get $published pq_identity]}
check "the KEM keys are signed as libsignal signs: verify -profile pq" {[verify [dict get $published identity] [dict get $kspk key] [dict get $kspk signature] -profile pq]}
check "bundle_verify takes our own bundle" {[pq bundle_verify $published]}
check "fingerprint -profile pq is the key's hex" {[fingerprint [store identity $bob] -profile pq] eq [binary encode hex [store identity $bob]]}

set dropped [dict replace $published kem_prekeys [lrange [dict get $published kem_prekeys] 1 end]]
check "a KEM key dropped: 0" {![pq bundle_verify $dropped]}
set forged [dict replace $published pq_signature [flipped [dict get $published pq_signature] 100]]
check "the ML-DSA signature off: 0" {![pq bundle_verify $forged]}
set forged [dict replace $published identity_signature [flipped [dict get $published identity_signature] 3]]
check "the classical one off: 0" {![pq bundle_verify $forged]}
set kyber [dict replace $published kem_signed_prekey [dict replace $kspk key "\x08[string range [dict get $kspk key] 1 end]"]]
check "a Round-3 Kyber tag: ENCODING" {[errname {pq bundle_verify $kyber}] eq "ENCODING"}
check "a field missing: ENCODING" {[errname {pq bundle_verify [dict remove $published pq_identity]}] eq "ENCODING"}
check "a key of the wrong length: ENCODING" {[errname {pq bundle_verify [dict replace $published identity x]}] eq "ENCODING"}
check "a KEM key of the wrong length: ENCODING" {[errname {pq bundle_verify [dict replace $published kem_signed_prekey [dict replace $kspk key x]]}] eq "ENCODING"}
check "kem_prekeys not a list: Tcl's error" {[errname {pq bundle_verify [dict replace $published kem_prekeys "\{"]}] eq "TCL"}
check "prekeys are not looked at" {[pq bundle_verify [dict remove $published prekeys]]}

check "refill_kem_prekeys: a full store makes none" {[store refill_kem_prekeys $bob] == 0}
store rotate_kem_signed_prekey $bob -now 1000
check "rotated: a new KEM signed pre-key" {[dict get [store bundle $bob -profile pq] kem_signed_prekey id] != [dict get $kspk id]}
check "prune before the retirement: nothing" {[store prune_kem_prekeys $bob -before 1000] == 0}
check "prune after: the retired key" {[store prune_kem_prekeys $bob -before 1001] == 1}
check "a negative time: ENCODING" {[errname {store prune_kem_prekeys $bob -before -1}] eq "ENCODING"}
check "an unknown option: Tcl's error" {[string match {bad option "-after"*} [errmsg {store prune_kem_prekeys $bob -after 1}]]}
store rotate_kem_signed_prekey $bob
set published [store bundle $bob -profile pq]

# A store kept before PQ-OMEMO2 (the crate's fixture of OMEMO 0.3): STATE
# until refill_kem_prekeys makes its keys.
set fixture [file join [file dirname [file normalize [info script]]] .. .. .. tacky-omemo tests fixtures v1-bob.store]
set f [open $fixture rb]; set old [store from_bytes [read $f]]; close $f
check "an old store has no PQ identity: STATE" {[errname {store pq_identity $old}] eq "STATE" && [errname {store bundle $old -profile pq}] eq "STATE"}
check "nor can it sign a <pq-auth>" {[errname {pq kex_auth_sign $old -sender a@b -sid 1 -keys {}}] eq "STATE"}
check "refill_kem_prekeys makes them: 32" {[store refill_kem_prekeys $old] == 32 && [pq bundle_verify [store bundle $old -profile pq]]}
check "and they are kept" {[pq bundle_verify [store bundle [store from_bytes [store to_bytes $old]] -profile pq]]}

# =============================================================================
puts "-- Alice and Bob"
set ec [lindex [dict get $published prekeys] 7]
set kem [lindex [dict get $published kem_prekeys] 9]
set a [session initiate $alice -profile pq -bundle $published -prekey [dict get $ec id] -kem_prekey [dict get $kem id] -registration 4242]
check "a pq session" {[session profile $a] eq "pq" && [session remote_identity $a] eq [store identity $bob]}
set payload [payload seal "<envelope/>" -profile pq -sender alice@example.com -recipient bob@example.com -sid 4242]
set kex [session encrypt_key $a $alice [dict get $payload key_material]]
check "a key exchange" {[dict get $kex prekey]}
set keys [list [list bob@example.com 1 [dict get $kex bytes]]]
set auth [pq kex_auth_sign $alice -sender alice@example.com -sid 4242 -keys $keys]
check "<pq-auth>: three fields" {[lsort [dict keys $auth]] eq {identity_signature pq_identity pq_signature} && [dict get $auth pq_identity] eq [store pq_identity $alice]}
set claimed [session prekey_identity [dict get $kex bytes] -profile pq]
check "the key exchange names Alice's identity" {$claimed eq [store identity $alice]}
proc kexv {sender sid keys auth claimed} {
    pq kex_auth_verify -sender $sender -sid $sid -identity $claimed -pq_identity [dict get $auth pq_identity] \
        -pq_signature [dict get $auth pq_signature] -identity_signature [dict get $auth identity_signature] -keys $keys
}
check "Bob verifies it" {[kexv Alice@Example.COM 4242 $keys $auth $claimed]}
check "another sid: 0" {![kexv alice@example.com 4243 $keys $auth $claimed]}
check "a key left out: 0" {![kexv alice@example.com 4242 {} $auth $claimed]}
check "another identity: 0" {![kexv alice@example.com 4242 $keys $auth [store identity $bob]]}
check "a short signature: ENCODING" {[errname {kexv alice@example.com 4242 $keys [dict replace $auth pq_signature x] $claimed}] eq "ENCODING"}
check "a -keys entry that is not a triple: ENCODING" {[errname {kexv alice@example.com 4242 {{a 1}} $auth $claimed}] eq "ENCODING"}
check "a rid out of range: ENCODING" {[errname {kexv alice@example.com 4242 {{a -1 x}} $auth $claimed}] eq "ENCODING"}

set accepted [session accept $bob [dict get $kex bytes] -profile pq]
check "accept: the key, the pre-keys used" {[dict get $accepted key_material] eq [dict get $payload key_material] && [dict get $accepted used_prekey] == [dict get $ec id] && [dict get $accepted used_kem_prekey] == [dict get $kem id]}
set b [dict get $accepted session]
set opened [payload open [dict get $accepted key_material] {} [dict get $payload ciphertext] -profile pq -commit [dict get $payload commit] -sender alice@example.com -recipient bob@example.com -sid 4242]
check "the payload opens" {$opened eq "<envelope/>"}
check "another binding: CRYPTO" {[errname {payload open [dict get $accepted key_material] {} [dict get $payload ciphertext] -profile pq -commit [dict get $payload commit] -sender alice@example.com -recipient room@example.com -sid 4242}] eq "CRYPTO"}
check "a commitment off: CRYPTO" {[errname {payload open [dict get $accepted key_material] {} [dict get $payload ciphertext] -profile pq -commit [flipped [dict get $payload commit] 0] -sender alice@example.com -recipient bob@example.com -sid 4242}] eq "CRYPTO"}
check "a commitment of 63 bytes: ENCODING" {[errname {payload open [dict get $accepted key_material] {} [dict get $payload ciphertext] -profile pq -commit [string range [dict get $payload commit] 1 end] -sender alice@example.com -recipient bob@example.com -sid 4242}] eq "ENCODING"}
check "an IV: ENCODING" {[errname {payload open [dict get $accepted key_material] x [dict get $payload ciphertext] -profile pq -commit [dict get $payload commit] -sender a -recipient b -sid 1}] eq "ENCODING"}
check "no -commit: wrong # args" {[string match {wrong # args*} [errmsg {payload open [dict get $accepted key_material] {} [dict get $payload ciphertext] -profile pq -sender a -recipient b -sid 1}]]}
check "-commit to seal: wrong # args" {[string match {wrong # args*} [errmsg {payload seal x -profile pq -sender a -recipient b -sid 1 -commit x}]]}
check "the same key exchange again: STATE (a duplicate)" {[errname {session decrypt_key $b $bob [dict get $kex bytes] 1}] eq "STATE"}
check "nor can a second session accept it: PREKEY" {[errname {session accept $bob [dict get $kex bytes] -profile pq}] eq "PREKEY"}

set n 0
foreach round {1 2 3 4 5 6 7 8} {
    foreach {from fstore to tstore} [list $b $bob $a $alice $a $alice $b $bob] {
        set m [string repeat [binary format c $n] 32]
        set w [session encrypt_key $from $fstore $m]
        set u [session decrypt_key $to $tstore [dict get $w bytes] [dict get $w prekey]]
        if {[dict get $u key_material] ne $m} { check "message $n" 0 }
        incr n
    }
}
check "16 messages both ways" {$n == 16}
check "answered: no more key exchanges" {![dict get [session encrypt_key $a $alice [string repeat x 32]] prekey]}
check "decrypt_key under pq says used_kem_prekey" {"used_kem_prekey" in [dict keys [session decrypt_key $b $bob [dict get [session encrypt_key $a $alice [string repeat y 32]] bytes] 0]]}
set back [session from_bytes [session to_bytes $b]]
check "a pq session read back" {[session profile $back] eq "pq" && [session remote_identity $back] eq [store identity $alice]}
set w [session encrypt_key $a $alice [string repeat z 32]]
check "and it reads on" {[dict get [session decrypt_key $back $bob [dict get $w bytes] 0] key_material] eq [string repeat z 32]}
check "lookahead under pq" {[dict get [session lookahead $b [dict get [session encrypt_key $a $alice [string repeat q 32]] bytes] 0] derive] == 1}
check "wants_heartbeat and restart_pending" {![session wants_heartbeat $a] && ![session restart_pending $a]}

# Restart from Bob's bundle: pending until answered; another device's
# bundle is another identity.
session restart $a $alice -bundle $published
check "restarted: pending" {[session restart_pending $a]}
check "another identity: IDENTITY" {[errname {session restart $a $alice -bundle [store bundle $alice -profile pq]}] eq "IDENTITY"}
check "-registration is initiate's only" {[string match {wrong # args*} [errmsg {session restart $a $alice -bundle $published -registration 1}]]}
set fresh [session encrypt_key $a $alice [string repeat r 32]]
check "the restart's key exchange" {[dict get $fresh prekey]}
check "the lookahead of a new key exchange is fresh" {[dict get [session prekey_lookahead [dict get $fresh bytes] -profile pq] fresh]}
set u [session decrypt_key $b $bob [dict get $fresh bytes] 1]
check "Bob takes it" {[dict get $u key_material] eq [string repeat r 32] && [dict get $u used_kem_prekey] == 0}

# Initiate's refusals.
check "-registration is required" {[string match {wrong # args*} [errmsg {session initiate $alice -profile pq -bundle $published}]]}
check "a pre-key not in the bundle: ENCODING" {[errname {session initiate $alice -profile pq -bundle $published -prekey 1 -registration 1}] eq "ENCODING"}
check "a forged bundle: CRYPTO" {[errname {session initiate $alice -profile pq -bundle [dict replace $published pq_signature [flipped [dict get $published pq_signature] 9]] -registration 1}] eq "CRYPTO"}
check "a prekeys entry without a key: ENCODING" {[errname {session initiate $alice -profile pq -bundle [dict replace $published prekeys {{id 5}}] -registration 1}] eq "ENCODING"}
check "the last resort when no -kem_prekey" {[session profile [session initiate $alice -profile pq -bundle [dict remove $published prekeys] -registration 1]] eq "pq"}
check "an id out of range: ENCODING" {[errname {session initiate $alice -profile pq -bundle $published -kem_prekey -2 -registration 1}] eq "ENCODING"}
check "the old initiate is not pq's" {[errname {session initiate $alice -identity [store identity $bob] -signed_prekey [dict get $published signed_prekey] -profile pq}] eq "TCL"}
check "a v3 message is not pq's" {[errname {session accept $bob [dict get [session encrypt_key [session initiate $alice -identity [store identity $bob] -signed_prekey [dict get [store bundle $bob] signed_prekey]] $alice x] bytes] -profile pq}] eq "ENCODING"}

foreach h [list $a $b $back] { session free $h }
foreach h [list $alice $bob $old] { store free $h }

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
