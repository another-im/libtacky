# tclcrypto with tacky-crypto failing where no input makes it fail: no
# entropy, a key derivation, GCM either way, a digest, an HMAC or a PBKDF2
# that does not complete. Each command must fail closed -- the error
# {ATCL tclcrypto 2 CRYPTO} and its words, no bytes -- and work again once
# tacky-crypto does. Runs against the tackycrypto.so deps.mk's
# test-tackycrypto links with tests/crypto_faults.c, whose wrappers fail
# while ::env(TCLCRYPTO_FAULT) names them.
# Usage: tclsh9.0 test_tackycrypto_faults.tcl /path/to/_build/fault/tackycrypto
lappend auto_path [lindex $argv 0]
package require tclcrypto

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# {errorcode message} of a script run while TCLCRYPTO_FAULT=FNS; {} when it
# did not raise.
proc faulted {fns script} {
    set ::env(TCLCRYPTO_FAULT) $fns
    set rc [catch [list uplevel 1 $script] msg opts]
    unset ::env(TCLCRYPTO_FAULT)
    return [expr {$rc ? [list [dict get $opts -errorcode] $msg] : {}}]
}
set CRYPTO {ATCL tclcrypto 2 CRYPTO}

lassign [tclcrypto::generate_keypair] priv pub
set key [string repeat k 32]
set iv [string repeat i 12]

puts "-- no entropy"
check "generate_keypair fails closed" {[faulted tacky_crypto_random {tclcrypto::generate_keypair}] eq [list $CRYPTO "key generation failed"]}
check "random fails closed" {[faulted tacky_crypto_random {tclcrypto::random 16}] eq [list $CRYPTO "random: no randomness"]}
check "box_seal fails closed, before any key agreement" {[faulted tacky_crypto_random {tclcrypto::box_seal lbl $pub hello}] eq [list $CRYPTO "key generation failed"]}

puts "-- no key derivation"
set box [tclcrypto::box_seal lbl $pub hello]
check "box_seal fails closed" {[faulted tacky_crypto_hkdf_sha256 {tclcrypto::box_seal lbl $pub hello}] eq [list $CRYPTO "key agreement failed"]}
check "box_open fails closed" {[faulted tacky_crypto_hkdf_sha256 {tclcrypto::box_open lbl $priv $box}] eq [list $CRYPTO "key agreement failed"]}

puts "-- no cipher"
check "aead_seal fails closed" {[faulted tacky_crypto_aes_gcm_seal {tclcrypto::aead_seal $key $iv "" hello}] eq [list $CRYPTO "sealing failed"]}
set sealed [tclcrypto::aead_seal $key $iv "" hello]
check "aead_open fails closed, never as a wrong tag's success" {[faulted tacky_crypto_aes_gcm_open {tclcrypto::aead_open $key $iv "" $sealed}] eq [list $CRYPTO "authentication failed"]}
check "box_seal fails closed after the key agreement" {[faulted tacky_crypto_aes_gcm_seal {tclcrypto::box_seal lbl $pub hello}] eq [list $CRYPTO "sealing failed"]}
check "box_open fails closed" {[faulted tacky_crypto_aes_gcm_open {tclcrypto::box_open lbl $priv $box}] eq [list $CRYPTO "envelope authentication failed"]}

puts "-- no digest, HMAC or PBKDF2"
check "digest fails closed" {[faulted tacky_crypto_digest {tclcrypto::digest sha-256 abc}] eq [list $CRYPTO "digest failed"]}
check "hashcash_solve fails closed, never as a miss" {[faulted tacky_crypto_digest {tclcrypto::hashcash_solve example.com a}] eq [list $CRYPTO "digest failed"]}
check "hmac fails closed" {[faulted tacky_crypto_hmac {tclcrypto::hmac sha-256 k d}] eq [list $CRYPTO "hmac failed"]}
check "pbkdf2 fails closed" {[faulted tacky_crypto_pbkdf2 {tclcrypto::pbkdf2 sha-256 p s 1 32}] eq [list $CRYPTO "pbkdf2 failed"]}

puts "-- and all of it works again"
check "a box seals and opens" {[tclcrypto::box_open lbl $priv [tclcrypto::box_seal lbl $pub hello]] eq "hello"}
check "aead opens what it sealed" {[tclcrypto::aead_open $key $iv "" $sealed] eq "hello"}
check "random and digest answer" {[string length [tclcrypto::random 16]] == 16 && [binary encode hex [tclcrypto::digest sha-256 abc]] eq "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}
check "hmac and pbkdf2 answer" {[string length [tclcrypto::hmac sha-256 k d]] == 32 && [string length [tclcrypto::pbkdf2 sha-256 p s 1 32]] == 32}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
