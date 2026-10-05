# tclcrypto with libcrypto failing where no input makes it fail: no entropy
# (RAND_bytes), an allocation refused (EVP_CIPHER_CTX_new), a digest that
# does not complete (EVP_Digest). Each command must fail closed -- the error
# {ATCL tclcrypto 2 CRYPTO} and its words, no bytes -- and work again once
# libcrypto does. Runs against the tclcrypto.so the Makefile's `faults`
# target links with tests/crypto_faults.c, whose wrappers fail while
# ::env(TCLCRYPTO_FAULT) names them.
# Usage: tclsh9.0 test_tclcrypto_faults.tcl /path/to/OUTDIR/faults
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
check "generate_keypair fails closed" {[faulted RAND_bytes {tclcrypto::generate_keypair}] eq [list $CRYPTO "key generation failed"]}
check "random fails closed" {[faulted RAND_bytes {tclcrypto::random 16}] eq [list $CRYPTO "random: no randomness"]}
check "box_seal fails closed, before any key agreement" {[faulted RAND_bytes {tclcrypto::box_seal lbl $pub hello}] eq [list $CRYPTO "key generation failed"]}

puts "-- no cipher context"
check "aead_seal fails closed" {[faulted EVP_CIPHER_CTX_new {tclcrypto::aead_seal $key $iv "" hello}] eq [list $CRYPTO "sealing failed"]}
set sealed [tclcrypto::aead_seal $key $iv "" hello]
check "aead_open fails closed, never as a wrong tag's success" {[faulted EVP_CIPHER_CTX_new {tclcrypto::aead_open $key $iv "" $sealed}] eq [list $CRYPTO "authentication failed"]}
check "box_seal fails closed after the key agreement" {[faulted EVP_CIPHER_CTX_new {tclcrypto::box_seal lbl $pub hello}] eq [list $CRYPTO "sealing failed"]}

puts "-- no digest"
check "digest fails closed" {[faulted EVP_Digest {tclcrypto::digest sha-256 abc}] eq [list $CRYPTO "digest failed"]}

puts "-- and all of it works again"
check "a box seals and opens" {[tclcrypto::box_open lbl $priv [tclcrypto::box_seal lbl $pub hello]] eq "hello"}
check "aead opens what it sealed" {[tclcrypto::aead_open $key $iv "" $sealed] eq "hello"}
check "random and digest answer" {[string length [tclcrypto::random 16]] == 16 && [binary encode hex [tclcrypto::digest sha-256 abc]] eq "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
