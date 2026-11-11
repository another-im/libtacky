# Test of the tacky::otr package (ext/otr, over tacky-otr) under tclsh 9. Plain asserts, no
# tcltest. These were test_crypto.tcl's cases for tacky::crypto::otr::*
# until 1.3, when the commands left tacky::crypto for this package: the same
# cases, the namespace changed.
# Usage: tclsh9.0 test_otr.tcl /path/to/the/directory/of/tackyotr.so
lappend auto_path [lindex $argv 0]
package require tacky::otr
# The referees of the commitment's hash and the revealed MAC key: tcllib's
# SHA-256 and HMAC-SHA1, nothing of this tree's.
package require sha256
package require sha1

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}

# Byte-level edits go through binary scan/format, not string index/range:
# these values are Tcl byte arrays, and only binary's own commands are
# guaranteed not to shimmer them through a UTF-8 reinterpretation.
proc flip_last_byte {bytes} {
    binary scan $bytes c* vals
    set last [expr {[llength $vals] - 1}]
    lset vals $last [expr {([lindex $vals $last] ^ 0xff) & 0xff}]
    return [binary format c* $vals]
}

# -- OTR version 3: an AKE, data both ways and SMP through the handles ------

namespace eval otrt {
    namespace path ::tacky::otr
    proc data {b} { return [binary format I [string length $b]]$b }
    # The encrypted signature of a Reveal Signature (c m1 m2) or Signature
    # (cp m1p m2p): DATA(AES(X)) then the first 20 bytes of its MAC.
    proc encsig {dsa dh first second c m1 m2} {
        set pub [dsa_public $dsa]
        set mb [dh_mac $dh $m1 $first$second$pub[binary format I 1]]
        set x $pub[binary format I 1][dsa_sign $dsa $mb]
        set out [data [dh_crypt $dh $c $x]]
        return $out[string range [dh_mac $dh $m2 $out] 0 19]
    }
    proc check_encsig {dh msg first second c m1 m2} {
        set body [string range $msg 0 end-20]
        if {![dh_verify $dh $m2 $body [string range $msg end-19 end]]} { return "" }
        set x [dh_crypt $dh $c [string range $body 4 end]]
        set sig [string range $x end-39 end]
        set pub [string range $x 0 end-44]
        set keyid [string range $x end-43 end-40]
        set mb [dh_mac $dh $m1 $first$second$pub$keyid]
        if {![dsa_verify $pub $mb $sig]} { return "" }
        return [fingerprint $pub]
    }
}

set otrA [tacky::otr::dsa_generate]
set otrB [tacky::otr::dsa_import [tacky::otr::dsa_export [tacky::otr::dsa_generate]]]
check "an OTR key handle is named otrdsa" {[string match otrdsa* $otrA]}
check "a fingerprint is 20 bytes" {[string length [tacky::otr::dsa_fingerprint $otrA]] == 20}
check "a peer's fingerprint of our PUBKEY is ours" \
    {[tacky::otr::fingerprint [tacky::otr::dsa_public $otrA]] eq [tacky::otr::dsa_fingerprint $otrA]}

set dhA [tacky::otr::dh_new]
set dhB [tacky::otr::dh_new]
lassign [tacky::otr::dh_commit $dhB] encgx hashgx
set gx [tacky::otr::dh_public $dhB]
set gy [tacky::otr::dh_public $dhA]
check "a D-H public key passes dh_check" {[tacky::otr::dh_check $gy] == 1}
check "1 is no D-H public key" {[tacky::otr::dh_check [binary format Ic 1 1]] == 0}
set ssidB [tacky::otr::dh_agree $dhB $gy]
set r [tacky::otr::dh_reveal $dhB]
check "the commitment's hash is SHA-256 of MPI(gx)" {[::sha2::sha256 -bin $gx] eq $hashgx}
check "r opens the commitment to MPI(gx)" {[tacky::otr::open_commit $r $encgx $hashgx] eq $gx}
set rc [catch {tacky::otr::open_commit $r $encgx [flip_last_byte $hashgx]} msg]
check "a commitment that does not hash is refused" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
check "r is 16 bytes" {[string length $r] == 16}
set revealB [otrt::encsig $otrB $dhB $gx $gy c m1 m2]
set ssidA [tacky::otr::dh_agree $dhA $gx]
check "both sides agree on the ssid" {$ssidA eq $ssidB && [string length $ssidA] == 8}
check "Alice reads Bob's signature and fingerprint" \
    {[otrt::check_encsig $dhA $revealB $gx $gy c m1 m2] eq [tacky::otr::dsa_fingerprint $otrB]}
set sigA [otrt::encsig $otrA $dhA $gy $gx cp m1p m2p]
check "Bob reads Alice's signature" \
    {[otrt::check_encsig $dhB $sigA $gy $gx cp m1p m2p] eq [tacky::otr::dsa_fingerprint $otrA]}
check "a flipped MAC fails" {[otrt::check_encsig $dhB [flip_last_byte $sigA] $gy $gx cp m1p m2p] eq ""}
tacky::otr::dh_forget $dhB
set rc [catch {tacky::otr::dh_reveal $dhB} msg]
check "after dh_forget there is no r" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}

set kA [tacky::otr::keys_new $dhA $gx]
set kB [tacky::otr::keys_new $dhB $gy]
set ctr [binary decode hex 0000000000000001]
set ct [tacky::otr::keys_encrypt $kA $ctr "hello Bob"]
set tag [tacky::otr::keys_mac $kA $ct]
check "Bob verifies Alice's MAC" {[tacky::otr::keys_verify $kB $ct $tag] == 1}
check "a wrong MAC is 0" {[tacky::otr::keys_verify $kB $ct [flip_last_byte $tag]] == 0}
check "Bob decrypts" {[tacky::otr::keys_decrypt $kB $ctr $ct] eq "hello Bob"}
check "the revealed MAC key is Alice's sending one" \
    {[::sha1::hmac -bin -key [tacky::otr::keys_reveal $kB] $ct] eq $tag}

proc otr_smp {fa fb ssid sa sb} {
    set a [tacky::otr::smp_new]
    set b [tacky::otr::smp_new]
    set m1 [tacky::otr::smp_step1 $a $fa $fb $ssid $sa]
    tacky::otr::smp_step2a $b $m1
    set m2 [tacky::otr::smp_step2b $b $fb $fa $ssid $sb]
    set m3 [tacky::otr::smp_step3 $a $m2]
    lassign [tacky::otr::smp_step4 $b $m3] m4 bob
    set alice [tacky::otr::smp_step5 $a $m4]
    tacky::otr::smp_free $a
    tacky::otr::smp_free $b
    return [list $alice $bob]
}
set fa [tacky::otr::dsa_fingerprint $otrA]
set fb [tacky::otr::dsa_fingerprint $otrB]
check "SMP with one secret succeeds both sides" {[otr_smp $fa $fb $ssidA s3cret s3cret] eq {1 1}}
check "SMP with two secrets fails both sides" {[otr_smp $fa $fb $ssidA s3cret other] eq {0 0}}

set smp [tacky::otr::smp_new]
set rc [catch {tacky::otr::smp_step3 $smp ""} msg]
check "an SMP step out of order is a CRYPTO error" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::otr::smp_step1 $smp short $fb $ssidA s} msg]
check "a short fingerprint is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::otr::dsa_sign $otrA abc} msg]
check "signing other than 32 bytes is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::otr::keys_encrypt $kA 1234 x} msg]
check "a counter of other than 8 bytes is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::otr::dh_mac $dhA m9 x} msg]
check "an unknown MAC key name is refused" {$rc == 1 && [string match {bad MAC key*} $msg]}
set rc [catch {tacky::otr::dh_crypt $dhA k x} msg]
check "an unknown AES key name is refused" {$rc == 1 && [string match {bad AES key*} $msg]}
set rc [catch {tacky::otr::dsa_import garbage} msg]
check "a damaged private key is refused" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::otr::keys_new $dhA [binary format Ic 1 1]} msg]
check "pairing with an illegal D-H key is refused" {$rc == 1}
check "dsa_verify of a key no client makes is 0" {[tacky::otr::dsa_verify abcd [string repeat x 32] [string repeat y 40]] == 0}
set rc [catch {tacky::otr::fingerprint abcd} msg]
check "the fingerprint of no key is an error" {$rc == 1}
foreach {free h} [list dsa_free $otrA dsa_free $otrB dh_free $dhA dh_free $dhB keys_free $kA keys_free $kB smp_free $smp] {
    tacky::otr::$free $h
}
set rc [catch {tacky::otr::dh_public $dhA} msg]
check "a freed handle is BAD_HANDLE" {$rc == 1 && [lindex $::errorCode 3] eq "BAD_HANDLE"}
set rc [catch {tacky::otr::smp_free $smp} msg]
check "freeing twice is BAD_HANDLE" {$rc == 1 && [lindex $::errorCode 3] eq "BAD_HANDLE"}
set rc [catch {tacky::otr::dh_new extra} msg]
check "dh_new takes no arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

if {$fails} {
    puts "FAILED: $fails check(s)"
    exit 1
}
puts "ok: all checks passed"
