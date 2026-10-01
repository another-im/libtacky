# Test of the tclcrypto extension under tclsh 9. Plain asserts, no tcltest.
# Usage: tclsh9.0 test_tclcrypto.tcl /path/to/the/directory/of/tclcrypto.so
lappend auto_path [lindex $argv 0]
package require tclcrypto

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}

# -- generate_keypair ---------------------------------------------------------

lassign [tclcrypto::generate_keypair] priv1 pub1
check "private key is 32 bytes" {[string length $priv1] == 32}
check "public key is 32 bytes" {[string length $pub1] == 32}

lassign [tclcrypto::generate_keypair] priv2 pub2
check "two calls do not repeat the private key" {$priv1 ne $priv2}
check "two calls do not repeat the public key" {$pub1 ne $pub2}

# -- fpush_decrypt: a fixed vector, sealed once by an independent
#    implementation of the server's seal and pinned here -- the only way to
#    check a *real* decrypt: nothing here can encrypt, by design (a client
#    only ever needs to decrypt what the server sends it). ------------------

set fixedPriv [binary decode hex \
    0f861ecb838d61aee6f0e098e154ee9cf121f1a118bf0dd6533df3a84e6b6eb3]
set fixedEnvelope [binary decode hex [join {
    01b26ee3664dfdd416156a28ac0c051496cff3e3b46598788c4f858984befde81f8cb5633a3ecc4
    ef32ca3ecb8017e5ddc99d4d172225d47999a86cb66923babac50339485cecb6a3c6d54fdd4e39d
    acbd299212678e4526b83406746b45aca6fa13b4a0d1
} ""]]
set fixedPlaintext {<x xmlns='jabber:x:data' type='submit'/>}

set decrypted [tclcrypto::fpush_decrypt $fixedPriv $fixedEnvelope]
check "a real envelope decrypts to its plaintext" {$decrypted eq $fixedPlaintext}

# -- fpush_decrypt: argument errors --------------------------------------------

# Byte-level edits go through binary scan/format, not string index/range:
# these values are Tcl byte arrays, and only binary's own commands are
# guaranteed not to shimmer them through a UTF-8 reinterpretation.
proc replace_byte {bytes index value} {
    binary scan $bytes c* vals
    lset vals $index $value
    return [binary format c* $vals]
}
proc flip_last_byte {bytes} {
    binary scan $bytes c* vals
    set last [expr {[llength $vals] - 1}]
    lset vals $last [expr {([lindex $vals $last] ^ 0xff) & 0xff}]
    return [binary format c* $vals]
}

set rc [catch {tclcrypto::fpush_decrypt $fixedPriv [string range $fixedEnvelope 0 10]} msg]
check "a too-short envelope is an error" {$rc == 1}
check "errorcode names ARG" {[lindex $::errorCode 3] eq "ARG"}

set badVersion [replace_byte $fixedEnvelope 0 2]
set rc [catch {tclcrypto::fpush_decrypt $fixedPriv $badVersion} msg]
check "an unsupported version is an error" {$rc == 1}
check "errorcode names ARG for a bad version" {[lindex $::errorCode 3] eq "ARG"}

# -- fpush_decrypt: a wrong key authenticates as garbage -----------------------

lassign [tclcrypto::generate_keypair] wrongPriv wrongPub
set rc [catch {tclcrypto::fpush_decrypt $wrongPriv $fixedEnvelope} msg]
check "the wrong private key fails closed" {$rc == 1}
check "errorcode names CRYPTO for the wrong key" {[lindex $::errorCode 3] eq "CRYPTO"}

# -- fpush_decrypt: a tampered envelope is rejected ----------------------------

set tampered [flip_last_byte $fixedEnvelope]
set rc [catch {tclcrypto::fpush_decrypt $fixedPriv $tampered} msg]
check "a tampered envelope fails closed" {$rc == 1}
check "errorcode names CRYPTO for tampering" {[lindex $::errorCode 3] eq "CRYPTO"}

# -- hashcash_solve: the XEP-0158 SHA-256 proof of work (mod_register_pow) ---
# Checked the way the server does (verify_pow): the lowercase hex SHA-256 of
# <prefix><counter> ends with the label. tcllib's sha256 is the referee.
package require sha256
foreach suffix {a 7f abc} {
    set counter [tclcrypto::hashcash_solve example.com $suffix]
    set hex [::sha2::sha256 -hex "example.com$counter"]
    check "a counter for suffix $suffix is found, and the server would accept it" \
        {[string match "*$suffix" $hex]}
}
set c [tclcrypto::hashcash_solve example.com a 0 1000000]
check "solving again from the solution's own counter returns it" \
    {[tclcrypto::hashcash_solve example.com a $c 1] == $c}
set rc [catch {tclcrypto::hashcash_solve example.com 00000 0 5} msg]
check "out of iterations is an error" {$rc == 1}
check "errorcode names NOTFOUND" {[lindex $::errorCode 3] eq "NOTFOUND"}
set rc [catch {tclcrypto::hashcash_solve example.com zz} msg]
check "a non-hex suffix is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tclcrypto::hashcash_solve example.com} msg]
check "a missing suffix is a usage error" {$rc == 1}
# Four hex digits, the rig's difficulty: what took pure Tcl seconds.
set t0 [clock milliseconds]
set c4 [tclcrypto::hashcash_solve gosplan.ee 1234]
check "difficulty 4 is solved" {[string match "*1234" [::sha2::sha256 -hex "gosplan.ee$c4"]]}
puts "     difficulty 4 in [expr {[clock milliseconds] - $t0}] ms (counter $c4)"

# -- fpush_decrypt: a small-order ephemeral key -------------------------------
# An all-zero X25519 point makes an all-zero shared secret whatever our key;
# the envelope is refused before any key is derived from it.
binary scan $fixedEnvelope c* vals
set zeroEph [binary format c* [concat [lindex $vals 0] [lrepeat 32 0] [lrange $vals 33 end]]]
set rc [catch {tclcrypto::fpush_decrypt $fixedPriv $zeroEph} msg]
check "an all-zero ephemeral key fails the key agreement" {$rc == 1 && $msg eq "key agreement failed"}
check "errorcode names CRYPTO for the key agreement" {[lindex $::errorCode 3] eq "CRYPTO"}

# -- hashcash_solve: its bounds -----------------------------------------------
foreach {what argv2} {
    "a negative start"        {a -1}
    "a start that is no integer" {a x}
    "zero iterations"         {a 0 0}
    "too many arguments"      {a 0 1 2}
} {
    set rc [catch {tclcrypto::hashcash_solve example.com {*}$argv2} msg]
    check "$what is a usage error" {$rc == 1 && [string match "wrong # args*" $msg]}
}
set rc [catch {tclcrypto::hashcash_solve example.com ""} msg]
check "an empty suffix is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tclcrypto::hashcash_solve example.com [string repeat a 65]} msg]
check "a suffix of 65 digits is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set c [tclcrypto::hashcash_solve example.com A]
check "an uppercase suffix is accepted and matched" {[string match "*a" [::sha2::sha256 -hex "example.com$c"]]}

# -- digest: the XEP-0300 functions, against their FIPS vectors for "abc" ------
foreach {algo hex} {
    sha-256  ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
    sha-512  ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f
    sha3-256 3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532
    sha3-512 b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0
} {
    check "digest $algo of abc is the FIPS vector" {[binary encode hex [tclcrypto::digest $algo abc]] eq $hex}
}
check "digest sha-256 of nothing is the empty-message digest" \
    {[binary encode hex [tclcrypto::digest sha-256 ""]] eq "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}
set rc [catch {tclcrypto::digest md5 abc} msg]
check "an unknown hash function is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tclcrypto::digest sha-256} msg]
check "digest wants two arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- box_seal / box_open: the envelope under a caller's label ----------------
set FPUSH_LABEL anotherim-fpush-encrypted-v1
check "box_open under the push label opens the fixed push envelope" \
    {[tclcrypto::box_open $FPUSH_LABEL $fixedPriv $fixedEnvelope] eq $fixedPlaintext}
lassign [tclcrypto::generate_keypair] bPriv bPub
set sealed [tclcrypto::box_seal $FPUSH_LABEL $bPub "hello push"]
check "a box sealed under the push label is a push envelope" \
    {[tclcrypto::fpush_decrypt $bPriv $sealed] eq "hello push"}
check "a box is the plaintext plus the 61-byte header" {[string length $sealed] == 61 + 10}
set boxPlain [binary format c* {0 1 2 255 254 0}]
set sealed [tclcrypto::box_seal drafts-v1 $bPub $boxPlain]
check "a box opens to its bytes under its own label" \
    {[tclcrypto::box_open drafts-v1 $bPriv $sealed] eq $boxPlain}
check "two seals of one plaintext differ (fresh ephemeral key and nonce)" \
    {[tclcrypto::box_seal drafts-v1 $bPub $boxPlain] ne $sealed}
set rc [catch {tclcrypto::box_open drafts-v2 $bPriv $sealed} msg]
check "a box does not open under another label" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tclcrypto::fpush_decrypt $bPriv $sealed} msg]
check "a box under another label is no push envelope" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tclcrypto::box_open drafts-v1 $wrongPriv $sealed} msg]
check "a box does not open under another key" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tclcrypto::box_open drafts-v1 $bPriv [flip_last_byte $sealed]} msg]
check "a tampered box fails closed" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
check "an empty plaintext seals and opens" \
    {[tclcrypto::box_open drafts-v1 $bPriv [tclcrypto::box_seal drafts-v1 $bPub ""]] eq ""}
set rc [catch {tclcrypto::box_seal drafts-v1 [string range $bPub 0 30] x} msg]
check "a public key of 31 bytes is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tclcrypto::box_seal drafts-v1 [string repeat \x00 32] x} msg]
check "sealing to the all-zero point fails the key agreement" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
foreach {what label} {"an empty label" "" "a label of 256 bytes" {[string repeat a 256]}} {
    set label [subst $label]
    set rc [catch {tclcrypto::box_seal $label $bPub x} msg]
    check "$what is an ARG error to seal" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
    set rc [catch {tclcrypto::box_open $label $bPriv $sealed} msg]
    check "$what is an ARG error to open" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
}
set rc [catch {tclcrypto::box_seal drafts-v1 $bPub} msg]
check "box_seal wants three arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- aead_seal / aead_open: AES-256-GCM, the GCM paper's test case 16 ---------
set gKey [binary decode hex feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308]
set gIv  [binary decode hex cafebabefacedbaddecaf888]
set gPt  [binary decode hex d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39]
set gAad [binary decode hex feedfacedeadbeeffeedfacedeadbeefabaddad2]
set gCt  522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662
set gTag 76fc6ece0f4e1768cddf8853bb2d551b
set g [tclcrypto::aead_seal $gKey $gIv $gAad $gPt]
check "aead_seal is the test vector, the tag after the ciphertext" \
    {[binary encode hex $g] eq "$gCt$gTag"}
check "aead_open opens the test vector" {[tclcrypto::aead_open $gKey $gIv $gAad $g] eq $gPt}
set rc [catch {tclcrypto::aead_open $gKey $gIv "other" $g} msg]
check "aead_open refuses other associated data" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tclcrypto::aead_open $gKey $gIv $gAad [flip_last_byte $g]} msg]
check "aead_open refuses a tampered tag" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tclcrypto::aead_open $gKey $gIv $gAad [replace_byte $g 0 0]} msg]
check "aead_open refuses a tampered ciphertext" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
check "an empty plaintext under empty data is its tag alone" \
    {[string length [tclcrypto::aead_seal $gKey $gIv "" ""]] == 16
     && [tclcrypto::aead_open $gKey $gIv "" [tclcrypto::aead_seal $gKey $gIv "" ""]] eq ""}
set rc [catch {tclcrypto::aead_open $gKey $gIv "" [string range $g 0 14]} msg]
check "sealed data shorter than a tag is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tclcrypto::aead_seal [string range $gKey 0 15] $gIv "" x} msg]
check "a 16-byte key is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tclcrypto::aead_seal $gKey [string range $gIv 0 10] "" x} msg]
check "an 11-byte iv is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tclcrypto::aead_open $gKey $gIv ""} msg]
check "aead_open wants four arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- random -------------------------------------------------------------------
check "random 32 is 32 bytes" {[string length [tclcrypto::random 32]] == 32}
check "two draws differ" {[tclcrypto::random 16] ne [tclcrypto::random 16]}
foreach n {0 65537 x} {
    set rc [catch {tclcrypto::random $n} msg]
    check "random $n is refused" {$rc == 1}
}

if {$fails} {
    puts "FAILED: $fails check(s)"
    exit 1
}
puts "ok: all checks passed"
