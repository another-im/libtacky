# tackycrypto with tacky-crypto failing where no input makes it fail: no
# entropy, a key derivation, GCM either way, AES-CTR, AES-CBC, a digest (in one call or
# streamed), an HMAC or a PBKDF2 that does not complete. Each command must fail closed -- the error
# {TACKY tacky::crypto 2 CRYPTO} and its words, no bytes -- and work again once
# tacky-crypto does. Runs against the tackycrypto.so deps.mk's
# test-crypto links with tests/crypto_faults.c, whose wrappers fail
# while ::env(TACKYCRYPTO_FAULT) names them.
# Usage: tclsh9.0 test_crypto_faults.tcl /path/to/_build/fault/crypto
lappend auto_path [lindex $argv 0]
package require tacky::crypto

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# {errorcode message} of a script run while TACKYCRYPTO_FAULT=FNS; {} when it
# did not raise.
proc faulted {fns script} {
    set ::env(TACKYCRYPTO_FAULT) $fns
    set rc [catch [list uplevel 1 $script] msg opts]
    unset ::env(TACKYCRYPTO_FAULT)
    return [expr {$rc ? [list [dict get $opts -errorcode] $msg] : {}}]
}
set CRYPTO {TACKY tacky::crypto 2 CRYPTO}

lassign [tacky::crypto::generate_keypair] priv pub
set key [string repeat k 32]
set iv [string repeat i 12]

puts "-- no entropy"
check "generate_keypair fails closed" {[faulted tacky_crypto_random {tacky::crypto::generate_keypair}] eq [list $CRYPTO "key generation failed"]}
check "random fails closed" {[faulted tacky_crypto_random {tacky::crypto::random 16}] eq [list $CRYPTO "random: no randomness"]}
check "box_seal fails closed, before any key agreement" {[faulted tacky_crypto_random {tacky::crypto::box_seal lbl $pub hello}] eq [list $CRYPTO "key generation failed"]}

puts "-- no key derivation"
set box [tacky::crypto::box_seal lbl $pub hello]
check "box_seal fails closed" {[faulted tacky_crypto_hkdf_sha256 {tacky::crypto::box_seal lbl $pub hello}] eq [list $CRYPTO "key agreement failed"]}
check "box_open fails closed" {[faulted tacky_crypto_hkdf_sha256 {tacky::crypto::box_open lbl $priv $box}] eq [list $CRYPTO "key agreement failed"]}

puts "-- no cipher"
check "aead_seal fails closed" {[faulted tacky_crypto_aes_gcm_seal {tacky::crypto::aead_seal $key $iv "" hello}] eq [list $CRYPTO "sealing failed"]}
set sealed [tacky::crypto::aead_seal $key $iv "" hello]
check "aead_open fails closed, never as a wrong tag's success" {[faulted tacky_crypto_aes_gcm_open {tacky::crypto::aead_open $key $iv "" $sealed}] eq [list $CRYPTO "authentication failed"]}
check "aes_ctr fails closed" {[faulted tacky_crypto_aes_encrypt {tacky::crypto::aes_ctr $key [string repeat i 16] hello}] eq [list $CRYPTO "aes-ctr failed"]}
check "aes_cbc_encrypt fails closed" {[faulted tacky_crypto_aes_encrypt {tacky::crypto::aes_cbc_encrypt $key [string repeat i 16] hello}] eq [list $CRYPTO "aes-cbc failed"]}
check "aes_cbc_decrypt fails closed" {[faulted tacky_crypto_aes_decrypt {tacky::crypto::aes_cbc_decrypt $key [string repeat i 16] [string repeat x 16]}] eq [list $CRYPTO "aes-cbc: bad padding"]}
check "box_seal fails closed after the key agreement" {[faulted tacky_crypto_aes_gcm_seal {tacky::crypto::box_seal lbl $pub hello}] eq [list $CRYPTO "sealing failed"]}
check "box_open fails closed" {[faulted tacky_crypto_aes_gcm_open {tacky::crypto::box_open lbl $priv $box}] eq [list $CRYPTO "envelope authentication failed"]}

puts "-- no digest, HMAC or PBKDF2"
check "digest fails closed" {[faulted tacky_crypto_digest {tacky::crypto::digest sha-256 abc}] eq [list $CRYPTO "digest failed"]}
check "digest_file fails closed without a context" {[faulted tacky_crypto_digest_new {tacky::crypto::digest_file sha-256 [info script]}] eq [list $CRYPTO "digest failed"]}
check "digest_file fails closed at the finish" {[faulted tacky_crypto_digest_finish {tacky::crypto::digest_file sha-256 [info script]}] eq [list $CRYPTO "digest failed"]}
set faultFile [file join [pwd] aead_digest_[pid].bin]
set f [open $faultFile wb]; puts -nonewline $f [tacky::crypto::aead_seal $key $iv "" hello]; close $f
foreach fn {tacky_crypto_digest_new tacky_crypto_digest_finish} {
    check "aead_open_file fails closed on $fn" {[faulted $fn {tacky::crypto::aead_open_file $key $iv $faultFile "" sha-256}] eq [list $CRYPTO "digest failed"]}
}
file delete $faultFile
check "hashcash_solve fails closed without a context, never as a miss" {[faulted tacky_crypto_digest_new {tacky::crypto::hashcash_solve example.com a}] eq [list $CRYPTO "digest failed"]}
check "hashcash_solve fails closed at a try's finish, never as a miss" {[faulted tacky_crypto_digest_finish {tacky::crypto::hashcash_solve example.com a}] eq [list $CRYPTO "digest failed"]}
check "hashcash_solve fails closed when a try's copy of the prefix fails, never as a miss" {[faulted tacky_crypto_digest_copy {tacky::crypto::hashcash_solve example.com a}] eq [list $CRYPTO "digest failed"]}
check "hmac fails closed" {[faulted tacky_crypto_hmac {tacky::crypto::hmac sha-256 k d}] eq [list $CRYPTO "hmac failed"]}
check "pbkdf2 fails closed" {[faulted tacky_crypto_pbkdf2 {tacky::crypto::pbkdf2 sha-256 p s 1 32}] eq [list $CRYPTO "pbkdf2 failed"]}
check "hkdf fails closed" {[faulted tacky_crypto_hkdf_sha256 {tacky::crypto::hkdf "" k i 32}] eq [list $CRYPTO "hkdf failed"]}

puts "-- and all of it works again"
check "a box seals and opens" {[tacky::crypto::box_open lbl $priv [tacky::crypto::box_seal lbl $pub hello]] eq "hello"}
check "aead opens what it sealed" {[tacky::crypto::aead_open $key $iv "" $sealed] eq "hello"}
check "aes_ctr answers" {[tacky::crypto::aes_ctr $key [string repeat i 16] [tacky::crypto::aes_ctr $key [string repeat i 16] hello]] eq "hello"}
check "random and digest answer" {[string length [tacky::crypto::random 16]] == 16 && [binary encode hex [tacky::crypto::digest sha-256 abc]] eq "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}
check "digest_file answers" {[tacky::crypto::digest_file sha-256 [info script]] eq [tacky::crypto::digest sha-256 [readFile [info script] binary]]}
check "hmac and pbkdf2 answer" {[string length [tacky::crypto::hmac sha-256 k d]] == 32 && [string length [tacky::crypto::pbkdf2 sha-256 p s 1 32]] == 32}
check "hkdf answers" {[string length [tacky::crypto::hkdf "" k i 32]] == 32}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
