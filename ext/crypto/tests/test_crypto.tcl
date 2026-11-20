# Test of the tacky::crypto package (ext/crypto, over tacky-crypto) under
# tclsh 9. Plain asserts, no tcltest. The cases above "hmac" are the ones the
# package had over LibreSSL, kept as they were: the commands did not change.
# Usage: tclsh9.0 test_crypto.tcl /path/to/the/directory/of/tackycrypto.so
lappend auto_path [lindex $argv 0]
package require tacky::crypto

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}

# -- generate_keypair ---------------------------------------------------------

lassign [tacky::crypto::generate_keypair] priv1 pub1
check "private key is 32 bytes" {[string length $priv1] == 32}
check "public key is 32 bytes" {[string length $pub1] == 32}

lassign [tacky::crypto::generate_keypair] priv2 pub2
check "two calls do not repeat the private key" {$priv1 ne $priv2}
check "two calls do not repeat the public key" {$pub1 ne $pub2}

# -- box_open, fpush's label: a fixed vector, sealed once by an independent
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

set decrypted [tacky::crypto::box_open anotherim-fpush-encrypted-v1 $fixedPriv $fixedEnvelope]
check "a real envelope decrypts to its plaintext" {$decrypted eq $fixedPlaintext}

# -- box_open, fpush's label: argument errors --------------------------------------------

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

set rc [catch {tacky::crypto::box_open anotherim-fpush-encrypted-v1 $fixedPriv [string range $fixedEnvelope 0 10]} msg]
check "a too-short envelope is an error" {$rc == 1}
check "errorcode names ARG" {[lindex $::errorCode 3] eq "ARG"}

set badVersion [replace_byte $fixedEnvelope 0 3]
set rc [catch {tacky::crypto::box_open anotherim-fpush-encrypted-v1 $fixedPriv $badVersion} msg]
check "an unsupported version is an error" {$rc == 1}
check "errorcode names ARG for a bad version" {[lindex $::errorCode 3] eq "ARG"}

# -- box_open, fpush's label: a wrong key authenticates as garbage -----------------------

lassign [tacky::crypto::generate_keypair] wrongPriv wrongPub
set rc [catch {tacky::crypto::box_open anotherim-fpush-encrypted-v1 $wrongPriv $fixedEnvelope} msg]
check "the wrong private key fails closed" {$rc == 1}
check "errorcode names CRYPTO for the wrong key" {[lindex $::errorCode 3] eq "CRYPTO"}

# -- box_open, fpush's label: a tampered envelope is rejected ----------------------------

set tampered [flip_last_byte $fixedEnvelope]
set rc [catch {tacky::crypto::box_open anotherim-fpush-encrypted-v1 $fixedPriv $tampered} msg]
check "a tampered envelope fails closed" {$rc == 1}
check "errorcode names CRYPTO for tampering" {[lindex $::errorCode 3] eq "CRYPTO"}

# -- hashcash_solve: the XEP-0158 SHA-256 proof of work (mod_register_pow) ---
# Checked the way the server does (verify_pow): the lowercase hex SHA-256 of
# <prefix><counter> ends with the label. tcllib's sha256 is the referee.
package require sha256
foreach suffix {a 7f abc} {
    set counter [tacky::crypto::hashcash_solve example.com $suffix]
    set hex [::sha2::sha256 -hex "example.com$counter"]
    check "a counter for suffix $suffix is found, and the server would accept it" \
        {[string match "*$suffix" $hex]}
}
set c [tacky::crypto::hashcash_solve example.com a 0 1000000]
check "solving again from the solution's own counter returns it" \
    {[tacky::crypto::hashcash_solve example.com a $c 1] == $c}
set rc [catch {tacky::crypto::hashcash_solve example.com 00000 0 5} msg]
check "out of iterations is an error" {$rc == 1}
check "errorcode names NOTFOUND" {[lindex $::errorCode 3] eq "NOTFOUND"}
set rc [catch {tacky::crypto::hashcash_solve example.com zz} msg]
check "a non-hex suffix is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::hashcash_solve example.com} msg]
check "a missing suffix is a usage error" {$rc == 1}
# Four hex digits, the rig's difficulty: what took pure Tcl seconds.
set t0 [clock milliseconds]
set c4 [tacky::crypto::hashcash_solve gosplan.ee 1234]
check "difficulty 4 is solved" {[string match "*1234" [::sha2::sha256 -hex "gosplan.ee$c4"]]}
puts "     difficulty 4 in [expr {[clock milliseconds] - $t0}] ms (counter $c4)"

# -- box_open, fpush's label: a small-order ephemeral key -------------------------------
# An all-zero X25519 point makes an all-zero shared secret whatever our key;
# the envelope is refused before any key is derived from it.
binary scan $fixedEnvelope c* vals
set zeroEph [binary format c* [concat [lindex $vals 0] [lrepeat 32 0] [lrange $vals 33 end]]]
set rc [catch {tacky::crypto::box_open anotherim-fpush-encrypted-v1 $fixedPriv $zeroEph} msg]
check "an all-zero ephemeral key fails the key agreement" {$rc == 1 && $msg eq "key agreement failed"}
check "errorcode names CRYPTO for the key agreement" {[lindex $::errorCode 3] eq "CRYPTO"}

# -- hashcash_solve: its bounds -----------------------------------------------
foreach {what argv2} {
    "a negative start"        {a -1}
    "a start that is no integer" {a x}
    "zero iterations"         {a 0 0}
    "too many arguments"      {a 0 1 2}
} {
    set rc [catch {tacky::crypto::hashcash_solve example.com {*}$argv2} msg]
    check "$what is a usage error" {$rc == 1 && [string match "wrong # args*" $msg]}
}
set rc [catch {tacky::crypto::hashcash_solve example.com ""} msg]
check "an empty suffix is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::hashcash_solve example.com [string repeat a 65]} msg]
check "a suffix of 65 digits is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set c [tacky::crypto::hashcash_solve example.com A]
check "an uppercase suffix is accepted and matched" {[string match "*a" [::sha2::sha256 -hex "example.com$c"]]}

# -- digest: the XEP-0300 functions, against their FIPS vectors for "abc" ------
foreach {algo hex} {
    sha-256  ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
    sha-512  ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f
    sha3-256 3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532
    sha3-512 b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0
} {
    check "digest $algo of abc is the FIPS vector" {[binary encode hex [tacky::crypto::digest $algo abc]] eq $hex}
}
# BLAKE2b (XEP-0414, since 1.2.26): RFC 7693 Appendix A's -512 of "abc",
# the reference code's -256 of it.
foreach {algo hex} {
    blake2b-256 bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319
    blake2b-512 ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923
} {
    check "digest $algo of abc is the RFC 7693 vector" {[binary encode hex [tacky::crypto::digest $algo abc]] eq $hex}
}
check "digest sha-256 of nothing is the empty-message digest" \
    {[binary encode hex [tacky::crypto::digest sha-256 ""]] eq "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}
set rc [catch {tacky::crypto::digest md5 abc} msg]
check "an unknown hash function is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::digest sha-256} msg]
check "digest wants two arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- digest_file: the same over a file, read in pieces -------------------------
set dfPath [file join [file dirname [info script]] digest_file_[pid].bin]
set dfBytes [string repeat [binary format c* {0 1 2 255 128 10}] 50000]
set fh [open $dfPath wb]; puts -nonewline $fh $dfBytes; close $fh
foreach algo {sha-256 sha-512 sha3-256 sha3-512} {
    check "digest_file $algo of a file larger than one piece is its digest" \
        {[tacky::crypto::digest_file $algo $dfPath] eq [tacky::crypto::digest $algo $dfBytes]}
}
set fh [open $dfPath wb]; close $fh
check "digest_file of an empty file is the empty-message digest" \
    {[tacky::crypto::digest_file sha-256 $dfPath] eq [tacky::crypto::digest sha-256 ""]}
file delete $dfPath
set rc [catch {tacky::crypto::digest_file sha-256 $dfPath} msg]
check "digest_file of a missing file is an error naming it" {$rc == 1 && [string match "*digest_file_*" $msg]}
set rc [catch {tacky::crypto::digest_file md5 [info script]} msg]
check "digest_file of an unknown hash function is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::digest_file sha-256 [file dirname [info script]]} msg]
check "digest_file of a directory opens but fails reading it, naming it" {$rc == 1 && [string match "reading \"*tests\": *" $msg]}

# -- box_seal / box_open: the envelope under a caller's label ----------------
set FPUSH_LABEL anotherim-fpush-encrypted-v1
check "box_open under the push label opens the fixed push envelope" \
    {[tacky::crypto::box_open $FPUSH_LABEL $fixedPriv $fixedEnvelope] eq $fixedPlaintext}
lassign [tacky::crypto::generate_keypair] bPriv bPub
set sealed [tacky::crypto::box_seal $FPUSH_LABEL $bPub "hello push"]
check "a box sealed under the push label is a push envelope" \
    {[tacky::crypto::box_open anotherim-fpush-encrypted-v1 $bPriv $sealed] eq "hello push"}
check "a box is the plaintext plus the 61-byte header" {[string length $sealed] == 61 + 10}
set boxPlain [binary format c* {0 1 2 255 254 0}]
set sealed [tacky::crypto::box_seal drafts-v1 $bPub $boxPlain]
check "a box opens to its bytes under its own label" \
    {[tacky::crypto::box_open drafts-v1 $bPriv $sealed] eq $boxPlain}
check "two seals of one plaintext differ (fresh ephemeral key and nonce)" \
    {[tacky::crypto::box_seal drafts-v1 $bPub $boxPlain] ne $sealed}
set rc [catch {tacky::crypto::box_open drafts-v2 $bPriv $sealed} msg]
check "a box does not open under another label" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::box_open anotherim-fpush-encrypted-v1 $bPriv $sealed} msg]
check "a box under another label is no push envelope" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::box_open drafts-v1 $wrongPriv $sealed} msg]
check "a box does not open under another key" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::box_open drafts-v1 $bPriv [flip_last_byte $sealed]} msg]
check "a tampered box fails closed" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
check "an empty plaintext seals and opens" \
    {[tacky::crypto::box_open drafts-v1 $bPriv [tacky::crypto::box_seal drafts-v1 $bPub ""]] eq ""}
set rc [catch {tacky::crypto::box_seal drafts-v1 [string range $bPub 0 30] x} msg]
check "a public key of 31 bytes is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::box_seal drafts-v1 [string repeat \x00 32] x} msg]
check "sealing to the all-zero point fails the key agreement" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
foreach {what label} {"an empty label" "" "a label of 256 bytes" {[string repeat a 256]}} {
    set label [subst $label]
    set rc [catch {tacky::crypto::box_seal $label $bPub x} msg]
    check "$what is an ARG error to seal" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
    set rc [catch {tacky::crypto::box_open $label $bPriv $sealed} msg]
    check "$what is an ARG error to open" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
}
set rc [catch {tacky::crypto::box_seal drafts-v1 $bPub} msg]
check "box_seal wants three arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- the envelope binds both public keys (version 2), and reads version 1 ----
# Review of tacky-crypto, S1: X25519 ignores bit 255 of u and reads u + p as
# u, so a version 1 envelope (the label alone as HKDF info) had re-encoded
# twins that opened to the same plaintext. box_seal writes version 2, whose
# info adds the ephemeral and the recipient's public keys; box_open refuses
# a non-canonical ephemeral key in either version.
# The byte string with byte AT xor MASK.
proc flip_bit {bytes at mask} {
    binary scan $bytes c* v
    lset v $at [expr {([lindex $v $at] ^ $mask) & 0xff}]
    return [binary format c* $v]
}
# HKDF-SHA256 (RFC 5869) under 32 zero bytes of salt, 32 bytes out: one
# extract and one expand block, built from hmac to seal a version 1
# envelope here, as only the push server does.
proc hkdf32 {ikm info} {
    set prk [tacky::crypto::hmac sha-256 [string repeat \x00 32] $ikm]
    return [tacky::crypto::hmac sha-256 $prk "$info\x01"]
}
# A version 1 envelope to bPub whose ephemeral key is the u given: for u = 9,
# the base point, X25519(bPriv, 9) is bPub, so the shared secret is known
# here without an ephemeral secret.
proc v1_envelope {label ephU shared plain} {
    set nonce [tacky::crypto::random 12]
    set sealed [tacky::crypto::aead_seal [hkdf32 $shared $label] $nonce $label $plain]
    set n [expr {[string length $sealed] - 16}]
    return "\x01$ephU$nonce[string range $sealed $n end][string range $sealed 0 [expr {$n - 1}]]"
}
set sealed [tacky::crypto::box_seal drafts-v1 $bPub "bound"]
check "box_seal writes envelope version 2" {[string index $sealed 0] eq "\x02"}
set rc [catch {tacky::crypto::box_open drafts-v1 $bPriv [flip_bit $sealed 32 0x80]} msg]
check "a version 2 envelope with bit 255 of its ephemeral key set is refused" \
    {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::box_open drafts-v1 $bPriv "\x01[string range $sealed 1 end]"} msg]
check "a version 2 envelope relabelled version 1 does not open" \
    {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set nine "\x09[string repeat \x00 31]"
set old [v1_envelope drafts-v1 $nine $bPub "sealed before the change"]
check "a version 1 envelope still opens" \
    {[tacky::crypto::box_open drafts-v1 $bPriv $old] eq "sealed before the change"}
set rc [catch {tacky::crypto::box_open drafts-v1 $bPriv [flip_bit $old 32 0x80]} msg]
check "a version 1 envelope with bit 255 of its ephemeral key set is refused" \
    {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO" && $msg eq "the ephemeral key is not canonical"}
# 9 + p = 2^255 - 10: the same point as 9, in an encoding X25519 never writes.
set ninePlusP "\xf6[string repeat \xff 30]\x7f"
set rc [catch {tacky::crypto::box_open drafts-v1 $bPriv "\x01$ninePlusP[string range $old 33 end]"} msg]
check "a version 1 envelope whose ephemeral u is re-encoded as u + p is refused" \
    {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO" && $msg eq "the ephemeral key is not canonical"}
set rc [catch {tacky::crypto::box_open drafts-v1 $bPriv "\x03[string range $sealed 1 end]"} msg]
check "an envelope of version 3 is an ARG error naming it" \
    {$rc == 1 && [lindex $::errorCode 3] eq "ARG" && $msg eq "unsupported envelope version 3"}

# -- aead_seal / aead_open: AES-256-GCM, the GCM paper's test case 16 ---------
set gKey [binary decode hex feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308]
set gIv  [binary decode hex cafebabefacedbaddecaf888]
set gPt  [binary decode hex d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39]
set gAad [binary decode hex feedfacedeadbeeffeedfacedeadbeefabaddad2]
set gCt  522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662
set gTag 76fc6ece0f4e1768cddf8853bb2d551b
set g [tacky::crypto::aead_seal $gKey $gIv $gAad $gPt]
check "aead_seal is the test vector, the tag after the ciphertext" \
    {[binary encode hex $g] eq "$gCt$gTag"}
check "aead_open opens the test vector" {[tacky::crypto::aead_open $gKey $gIv $gAad $g] eq $gPt}
set rc [catch {tacky::crypto::aead_open $gKey $gIv "other" $g} msg]
check "aead_open refuses other associated data" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::aead_open $gKey $gIv $gAad [flip_last_byte $g]} msg]
check "aead_open refuses a tampered tag" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::aead_open $gKey $gIv $gAad [replace_byte $g 0 0]} msg]
check "aead_open refuses a tampered ciphertext" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
check "an empty plaintext under empty data is its tag alone" \
    {[string length [tacky::crypto::aead_seal $gKey $gIv "" ""]] == 16
     && [tacky::crypto::aead_open $gKey $gIv "" [tacky::crypto::aead_seal $gKey $gIv "" ""]] eq ""}
set rc [catch {tacky::crypto::aead_open $gKey $gIv "" [string range $g 0 14]} msg]
check "sealed data shorter than a tag is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}

# -- aead_seal_file / aead_open_file: the same cipher over files, in pieces --
set fdir [file join [pwd] _aead_file_test_[pid]]
file mkdir $fdir
proc fput {path bytes} { set f [open $path wb]; puts -nonewline $f $bytes; close $f }
proc fget {path} { set f [open $path rb]; set b [read $f]; close $f; return $b }
# Sizes about the 1 MiB piece and the 16-byte tag held back across pieces.
foreach len {0 1 15 16 17 1048575 1048576 1048577 1048591 1048592 3145750} {
    foreach iv [list $gIv [binary decode hex 000102030405060708090a0b0c0d0e0f]] {
        set plain [string range [string repeat [tacky::crypto::random 4093] [expr {$len / 4093 + 1}]] 0 [expr {$len - 1}]]
        fput $fdir/p $plain
        tacky::crypto::aead_seal_file $gKey $iv $fdir/p $fdir/c
        set want [tacky::crypto::aead_seal $gKey $iv "" $plain]
        check "aead_seal_file of $len bytes ([string length $iv]-byte iv) is aead_seal's" {[fget $fdir/c] eq $want}
        tacky::crypto::aead_open_file $gKey $iv $fdir/c $fdir/back
        check "aead_open_file of $len bytes gives the plaintext back" {[fget $fdir/back] eq $plain}
        check "aead_open_file with no out checks the tag alone" {[catch {tacky::crypto::aead_open_file $gKey $iv $fdir/c}] == 0}
    }
}
fput $fdir/c [flip_last_byte [fget $fdir/c]]
set rc [catch {tacky::crypto::aead_open_file $gKey $gIv $fdir/c $fdir/back} msg]
check "aead_open_file refuses a tampered file" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO" && $msg eq "authentication failed"}
fput $fdir/c [string range $want 0 9]
set rc [catch {tacky::crypto::aead_open_file $gKey $gIv $fdir/c} msg]
check "aead_open_file refuses a file shorter than a tag" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::aead_seal_file $gKey $gIv $fdir/nothing $fdir/c} msg]
check "aead_seal_file of a missing file is an error" {$rc == 1}
set rc [catch {tacky::crypto::aead_seal_file [string range $gKey 0 7] $gIv $fdir/p $fdir/c} msg]
check "aead_seal_file refuses a short key" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::aead_seal_file $gKey $gIv $fdir/p} msg]
check "aead_seal_file wants an out" {$rc == 1}
file delete -force $fdir
foreach n {0 15 24 33} {
    set rc [catch {tacky::crypto::aead_seal [string repeat k $n] $gIv "" x} msg]
    check "a key of $n bytes is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG" && $msg eq "the key is 16 or 32 bytes"}
}
foreach n {0 11 13 15 17} {
    set rc [catch {tacky::crypto::aead_open $gKey [string repeat i $n] "" $g} msg]
    check "an iv of $n bytes is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG" && $msg eq "the iv is 12 or 16 bytes"}
}

# -- AES-128-GCM: the GCM paper's test case 4 (case 16's inputs, a 16-byte key)
set g128 [tacky::crypto::aead_seal [string range $gKey 0 15] $gIv $gAad $gPt]
check "a 16-byte key is AES-128-GCM: test case 4" \
    {[binary encode hex $g128] eq "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e0915bc94fbc3221a5db94fae95ae7121a47"}
check "aead_open opens it under the 16-byte key" {[tacky::crypto::aead_open [string range $gKey 0 15] $gIv $gAad $g128] eq $gPt}
set rc [catch {tacky::crypto::aead_open $gKey $gIv $gAad $g128} msg]
check "and not under the 32-byte key" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}

# -- a 16-byte IV, as older OMEMO clients and XEP-0454 files have it. NIST's
#    CAVP files carry 8-, 96- and 1024-bit IVs and the GCM paper 8- and
#    60-byte ones, none of 16 bytes: these answers are the GCM paper's
#    inputs with the IV cafebabefacedbaddecaf888feedface, computed by Python's
#    cryptography (OpenSSL) and here by RustCrypto's aes-gcm.
set iv16 [binary decode hex cafebabefacedbaddecaf888feedface]
foreach {what key hex} {
    AES-128 {[string range $gKey 0 15]} 710b5746678b6ba050b7b313b4eb3eb5b4b787bc37adf97a283cf269efb1745f33f559ac93afcc71c1527aca31492c6b1a33a3ce34872f7e05f793aa8632a7ac1974d9378bc3d3ac53a2a1ab
    AES-256 {$gKey}                     3dabe8c2c442b078986cd191bd84ec31ee311189a8ad97ab7964cb95f3b90dc13164021ff694951f66f88dbfc72d41e3469c881a08e02d29b37cfeb37f69084b3da90040aba0ba1012f8efaf
} {
    set key [subst $key]
    set s16 [tacky::crypto::aead_seal $key $iv16 $gAad $gPt]
    check "$what-GCM under a 16-byte IV is the cross-checked answer" {[binary encode hex $s16] eq $hex}
    check "$what-GCM under a 16-byte IV opens" {[tacky::crypto::aead_open $key $iv16 $gAad $s16] eq $gPt}
    set rc [catch {tacky::crypto::aead_open $key $iv16 $gAad [flip_last_byte $s16]} msg]
    check "$what-GCM under a 16-byte IV refuses a tampered tag" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
    set rc [catch {tacky::crypto::aead_open $key [string range $iv16 0 11] $gAad $s16} msg]
    check "$what-GCM: the IV's first 12 bytes are another IV" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
}
set rc [catch {tacky::crypto::aead_open $gKey $gIv ""} msg]
check "aead_open wants four arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- aes_ctr: NIST SP 800-38A F.5.1 (CTR-AES128) and F.5.5 (CTR-AES256) --------
set cIv [binary decode hex f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff]
set cPt [binary decode hex 6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710]
foreach {what key ct} {
    F.5.1 2b7e151628aed2a6abf7158809cf4f3c
          874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff5ae4df3edbd5d35e5b4f09020db03eab1e031dda2fbe03d1792170a0f3009cee
    F.5.5 603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4
          601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c52b0930daa23de94ce87017ba2d84988ddfc9c58db67aada613c2dd08457941a6
} {
    set key [binary decode hex $key]
    check "aes_ctr encrypts SP 800-38A $what" {[binary encode hex [tacky::crypto::aes_ctr $key $cIv $cPt]] eq $ct}
    check "aes_ctr decrypts SP 800-38A $what with the same call" {[tacky::crypto::aes_ctr $key $cIv [binary decode hex $ct]] eq $cPt}
    check "aes_ctr over a part block is the keystream's prefix ($what)" \
        {[binary encode hex [tacky::crypto::aes_ctr $key $cIv [string range $cPt 0 36]]] eq [string range $ct 0 73]}
}
# The counter is the whole 128-bit block, big-endian: ff..ff wraps to 00..00
# (Python's cryptography, OpenSSL, gives the same 48 bytes).
check "aes_ctr counts over all 128 bits and wraps" \
    {[binary encode hex [tacky::crypto::aes_ctr [string repeat \x00 16] [string repeat \xff 16] [string repeat \x00 48]]] eq "3f5b8cc9ea855a0afa7347d23e8d664e66e94bd4ef8a2c3b884cfa59ca342b2e58e2fccefa7e3061367f1d57a4e7455a"}
set k32x [string repeat k 32]
# -- aes_cbc_encrypt / aes_cbc_decrypt: NIST SP 800-38A F.2.1 (CBC-AES128) and
#    F.2.5 (CBC-AES256); PKCS #7 pads the four whole blocks with a fifth, so
#    the vector is the first 64 bytes of what comes out. ----------------------
set bIv [binary decode hex 000102030405060708090a0b0c0d0e0f]
foreach {what key ct} {
    F.2.1 2b7e151628aed2a6abf7158809cf4f3c
          7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b273bed6b8e3c1743b7116e69e222295163ff1caa1681fac09120eca307586e1a7
    F.2.5 603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4
          f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d39f23369a9d9bacfa530e26304231461b2eb05e2c39be9fcda6c19078c6a9d1b
} {
    set key [binary decode hex $key]
    set out [tacky::crypto::aes_cbc_encrypt $key $bIv $cPt]
    check "aes_cbc_encrypt is SP 800-38A $what, a padding block after it" \
        {[string length $out] == 80 && [binary encode hex [string range $out 0 63]] eq $ct}
    check "aes_cbc_decrypt opens SP 800-38A $what padded" {[tacky::crypto::aes_cbc_decrypt $key $bIv $out] eq $cPt}
    set rc [catch {tacky::crypto::aes_cbc_decrypt $key $bIv [binary decode hex $ct]} msg]
    check "aes_cbc_decrypt refuses $what with no padding block" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
}
foreach n {0 1 15 16 17 1000} {
    set p [tacky::crypto::random [expr {$n ? $n : 1}]]
    if {!$n} { set p "" }
    set c [tacky::crypto::aes_cbc_encrypt $k32x [string repeat i 16] $p]
    check "aes_cbc pads $n bytes to [expr {($n / 16 + 1) * 16}] and opens them" \
        {[string length $c] == ($n / 16 + 1) * 16 && [tacky::crypto::aes_cbc_decrypt $k32x [string repeat i 16] $c] eq $p}
}
set rc [catch {tacky::crypto::aes_cbc_decrypt $k32x [string repeat i 16] [string repeat x 17]} msg]
check "aes_cbc_decrypt refuses a part block" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::aes_cbc_decrypt $k32x [string repeat i 16] ""} msg]
check "aes_cbc_decrypt refuses nothing" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::aes_cbc_decrypt [string repeat k 24] [string repeat i 16] [string repeat x 16]} msg]
check "aes_cbc takes a 16- or 32-byte key" {$rc == 1 && $msg eq "the key is 16 or 32 bytes"}
set rc [catch {tacky::crypto::aes_cbc_decrypt $k32x [string repeat i 32] [string repeat x 16]} msg]
check "aes_cbc takes a 16-byte iv alone" {$rc == 1 && $msg eq "the iv is 16 bytes"}
set rc [catch {tacky::crypto::aes_cbc_encrypt $k32x [string repeat i 16]} msg]
check "aes_cbc_encrypt wants three arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

set k32 [tacky::crypto::random 32]
set i16 [tacky::crypto::random 16]
set big [tacky::crypto::random 65536]
check "aes_ctr round trips 64 KiB under a random key" \
    {[tacky::crypto::aes_ctr $k32 $i16 [tacky::crypto::aes_ctr $k32 $i16 $big]] eq $big
     && [tacky::crypto::aes_ctr $k32 $i16 $big] ne $big}
check "aes_ctr of nothing is nothing" {[tacky::crypto::aes_ctr $k32 $i16 ""] eq ""}
foreach n {0 15 24 33} {
    set rc [catch {tacky::crypto::aes_ctr [string repeat k $n] $i16 x} msg]
    check "aes_ctr: a key of $n bytes is an ARG error" \
        {$rc == 1 && $::errorCode eq {TACKY tacky::crypto 1 ARG} && $msg eq "the key is 16 or 32 bytes"}
}
foreach n {0 8 12 15 17 32} {
    set rc [catch {tacky::crypto::aes_ctr $k32 [string repeat i $n] x} msg]
    check "aes_ctr: an iv of $n bytes is an ARG error" \
        {$rc == 1 && [lindex $::errorCode 3] eq "ARG" && $msg eq "the iv is 16 bytes"}
}
set rc [catch {tacky::crypto::aes_ctr $k32 $i16} msg]
check "aes_ctr wants three arguments" {$rc == 1 && [string match "wrong # args*" $msg]}
set rc [catch {tacky::crypto::aes_ctr $k32 $i16 "\u0100"} msg]
check "aes_ctr refuses a character above \\xff" {$rc == 1}

# -- hmac: RFC 4231 (SHA-256, SHA-512) and RFC 2202 (SHA-1) -------------------
set key1 [string repeat \x0b 20]
set key6 [string repeat \xaa 131]
set jefe "what do ya want for nothing?"
set long "Test Using Larger Than Block-Size Key - Hash Key First"
foreach {what algo key data hex} {
    "RFC 2202 case 1"  sha-1   $key1 "Hi There" b617318655057264e28bc0b6fb378c8ef146be00
    "RFC 2202 case 2"  sha-1   Jefe  $jefe      effcdf6ae5eb2fa2d27416d5f184df9c259a7c79
    "RFC 4231 case 1"  sha-256 $key1 "Hi There" b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7
    "RFC 4231 case 2"  sha-256 Jefe  $jefe      5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843
    "RFC 4231 case 6"  sha-256 $key6 $long      60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54
    "RFC 4231 case 2"  sha-512 Jefe  $jefe      164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737
    "RFC 4231 case 6"  sha-512 $key6 $long      80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f3526b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598
} {
    set key [subst $key]; set data [subst $data]
    check "hmac $algo, $what" {[binary encode hex [tacky::crypto::hmac $algo $key $data]] eq $hex}
}
check "hmac sha3-256, NIST's keylen<blocklen example" \
    {[binary encode hex [tacky::crypto::hmac sha3-256 [binary format c* [lseq 32]] "Sample message for keylen<blocklen"]]
     eq "4fe8e202c4f058e8dddc23d8c34e467343e23555e24fc2f025d598f558f67205"}
check "hmac under an empty key and over nothing is defined (RFC 2104)" {[string length [tacky::crypto::hmac sha-256 "" ""]] == 32}
set rc [catch {tacky::crypto::hmac md5 k d} msg]
check "hmac with an unknown hash function is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
# SHA-1 for SCRAM-SHA-1's StoredKey and the XEP-0114 handshake: FIPS 180's
# "abc" and the empty message.
check "digest sha-1 of abc is the FIPS vector (SCRAM-SHA-1, XEP-0114)" \
    {[binary encode hex [tacky::crypto::digest sha-1 abc]] eq "a9993e364706816aba3e25717850c26c9cd0d89d"}
check "digest sha-1 of nothing is the empty-message digest" \
    {[binary encode hex [tacky::crypto::digest sha-1 ""]] eq "da39a3ee5e6b4b0d3255bfef95601890afd80709"}
set rc [catch {tacky::crypto::digest SHA-1 abc} msg]
check "hash names are XEP-0300's, case and all: SHA-1 is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::hmac sha-256 \u0100 d} msg]
check "hmac takes bytes: a character above \\xff in the key is an error" {$rc == 1}
set rc [catch {tacky::crypto::hmac sha-256 k} msg]
check "hmac wants three arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- pbkdf2: RFC 6070 (SHA-1), and the same inputs' published SHA-256 and
#    SHA-512 answers (tacky-crypto's hash.rs cites them) --------------------
foreach {what algo pw salt rounds len hex} {
    "RFC 6070 case 1" sha-1 password salt 1    20 0c60c80f961f0e71f3a9b524af6012062fe037a6
    "RFC 6070 case 2" sha-1 password salt 2    20 ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957
    "RFC 6070 case 3" sha-1 password salt 4096 20 4b007901b765489abead49d926f721d065a429c1
    "RFC 6070 case 5" sha-1 passwordPASSWORDpassword saltSALTsaltSALTsaltSALTsaltSALTsalt 4096 25 3d2eec4fe41c849b80c8d83662c0e44a8b291a964cf2f07038
    "1 round"         sha-256 password salt 1  32 120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b
    "1 round"         sha-512 password salt 1  64 867f70cf1ade02cff3752599a3a53dc4af34c7a669815ae5d513554e1c8cf252c02d470a285a0501bad999bfe943c08f050235d7d68b1da55e63f73b60a57fce
} {
    check "pbkdf2 $algo, $what" {[binary encode hex [tacky::crypto::pbkdf2 $algo $pw $salt $rounds $len]] eq $hex}
}
check "pbkdf2, RFC 6070 case 6: a NUL in the password and the salt" \
    {[binary encode hex [tacky::crypto::pbkdf2 sha-1 pass\x00word sa\x00lt 4096 16]] eq "56fa6aa75548099dcc37d7f03425e0c3"}
foreach {what args} {
    "zero rounds"           {sha-256 p s 0 32}
    "2^32 rounds"           {sha-256 p s 4294967296 32}
    "zero bytes out"        {sha-256 p s 1 0}
    "65537 bytes out"       {sha-256 p s 1 65537}
    "an unknown hash"       {md5 p s 1 16}
} {
    set rc [catch {tacky::crypto::pbkdf2 {*}$args} msg]
    check "pbkdf2 with $what is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
}
set rc [catch {tacky::crypto::pbkdf2 sha-256 p s many 32} msg]
check "pbkdf2 rounds that are no integer are an error" {$rc == 1 && [string match "expected integer*" $msg]}
set rc [catch {tacky::crypto::pbkdf2 sha-256 p s 1} msg]
check "pbkdf2 wants five arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- equal --------------------------------------------------------------------
check "equal bytes are equal" {[tacky::crypto::equal [binary decode hex 00ff10] [binary decode hex 00ff10]] == 1}
check "one byte apart is unequal" {[tacky::crypto::equal [binary decode hex 00ff10] [binary decode hex 00ff11]] == 0}
check "a prefix is unequal" {[tacky::crypto::equal abc ab] == 0}
check "two empty strings are equal" {[tacky::crypto::equal "" ""] == 1}
check "the answer is 1 or 0, not a boolean word" {[tacky::crypto::equal a a] eq "1" && [tacky::crypto::equal a b] eq "0"}
set rc [catch {tacky::crypto::equal a} msg]
check "equal wants two arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- random -------------------------------------------------------------------
check "random 32 is 32 bytes" {[string length [tacky::crypto::random 32]] == 32}
check "two draws differ" {[tacky::crypto::random 16] ne [tacky::crypto::random 16]}
foreach n {0 65537 x} {
    set rc [catch {tacky::crypto::random $n} msg]
    check "random $n is refused" {$rc == 1}
}

# -- OTR version 3: an AKE, data both ways and SMP through the handles ------

namespace eval otrt {
    namespace path ::tacky::crypto::otr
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

set otrA [tacky::crypto::otr::dsa_generate]
set otrB [tacky::crypto::otr::dsa_import [tacky::crypto::otr::dsa_export [tacky::crypto::otr::dsa_generate]]]
check "an OTR key handle is named otrdsa" {[string match otrdsa* $otrA]}
check "a fingerprint is 20 bytes" {[string length [tacky::crypto::otr::dsa_fingerprint $otrA]] == 20}
check "a peer's fingerprint of our PUBKEY is ours" \
    {[tacky::crypto::otr::fingerprint [tacky::crypto::otr::dsa_public $otrA]] eq [tacky::crypto::otr::dsa_fingerprint $otrA]}

set dhA [tacky::crypto::otr::dh_new]
set dhB [tacky::crypto::otr::dh_new]
lassign [tacky::crypto::otr::dh_commit $dhB] encgx hashgx
set gx [tacky::crypto::otr::dh_public $dhB]
set gy [tacky::crypto::otr::dh_public $dhA]
check "a D-H public key passes dh_check" {[tacky::crypto::otr::dh_check $gy] == 1}
check "1 is no D-H public key" {[tacky::crypto::otr::dh_check [binary format Ic 1 1]] == 0}
set ssidB [tacky::crypto::otr::dh_agree $dhB $gy]
set r [tacky::crypto::otr::dh_reveal $dhB]
check "the commitment's hash is SHA-256 of MPI(gx)" {[tacky::crypto::digest sha-256 $gx] eq $hashgx}
check "r opens the commitment to MPI(gx)" {[tacky::crypto::otr::open_commit $r $encgx $hashgx] eq $gx}
set rc [catch {tacky::crypto::otr::open_commit $r $encgx [flip_last_byte $hashgx]} msg]
check "a commitment that does not hash is refused" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
check "r is 16 bytes" {[string length $r] == 16}
set revealB [otrt::encsig $otrB $dhB $gx $gy c m1 m2]
set ssidA [tacky::crypto::otr::dh_agree $dhA $gx]
check "both sides agree on the ssid" {$ssidA eq $ssidB && [string length $ssidA] == 8}
check "Alice reads Bob's signature and fingerprint" \
    {[otrt::check_encsig $dhA $revealB $gx $gy c m1 m2] eq [tacky::crypto::otr::dsa_fingerprint $otrB]}
set sigA [otrt::encsig $otrA $dhA $gy $gx cp m1p m2p]
check "Bob reads Alice's signature" \
    {[otrt::check_encsig $dhB $sigA $gy $gx cp m1p m2p] eq [tacky::crypto::otr::dsa_fingerprint $otrA]}
check "a flipped MAC fails" {[otrt::check_encsig $dhB [flip_last_byte $sigA] $gy $gx cp m1p m2p] eq ""}
tacky::crypto::otr::dh_forget $dhB
set rc [catch {tacky::crypto::otr::dh_reveal $dhB} msg]
check "after dh_forget there is no r" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}

set kA [tacky::crypto::otr::keys_new $dhA $gx]
set kB [tacky::crypto::otr::keys_new $dhB $gy]
set ctr [binary decode hex 0000000000000001]
set ct [tacky::crypto::otr::keys_encrypt $kA $ctr "hello Bob"]
set tag [tacky::crypto::otr::keys_mac $kA $ct]
check "Bob verifies Alice's MAC" {[tacky::crypto::otr::keys_verify $kB $ct $tag] == 1}
check "a wrong MAC is 0" {[tacky::crypto::otr::keys_verify $kB $ct [flip_last_byte $tag]] == 0}
check "Bob decrypts" {[tacky::crypto::otr::keys_decrypt $kB $ctr $ct] eq "hello Bob"}
check "the revealed MAC key is Alice's sending one" \
    {[tacky::crypto::hmac sha-1 [tacky::crypto::otr::keys_reveal $kB] $ct] eq $tag}

proc otr_smp {fa fb ssid sa sb} {
    set a [tacky::crypto::otr::smp_new]
    set b [tacky::crypto::otr::smp_new]
    set m1 [tacky::crypto::otr::smp_step1 $a $fa $fb $ssid $sa]
    tacky::crypto::otr::smp_step2a $b $m1
    set m2 [tacky::crypto::otr::smp_step2b $b $fb $fa $ssid $sb]
    set m3 [tacky::crypto::otr::smp_step3 $a $m2]
    lassign [tacky::crypto::otr::smp_step4 $b $m3] m4 bob
    set alice [tacky::crypto::otr::smp_step5 $a $m4]
    tacky::crypto::otr::smp_free $a
    tacky::crypto::otr::smp_free $b
    return [list $alice $bob]
}
set fa [tacky::crypto::otr::dsa_fingerprint $otrA]
set fb [tacky::crypto::otr::dsa_fingerprint $otrB]
check "SMP with one secret succeeds both sides" {[otr_smp $fa $fb $ssidA s3cret s3cret] eq {1 1}}
check "SMP with two secrets fails both sides" {[otr_smp $fa $fb $ssidA s3cret other] eq {0 0}}

set smp [tacky::crypto::otr::smp_new]
set rc [catch {tacky::crypto::otr::smp_step3 $smp ""} msg]
check "an SMP step out of order is a CRYPTO error" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::otr::smp_step1 $smp short $fb $ssidA s} msg]
check "a short fingerprint is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::otr::dsa_sign $otrA abc} msg]
check "signing other than 32 bytes is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::otr::keys_encrypt $kA 1234 x} msg]
check "a counter of other than 8 bytes is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::otr::dh_mac $dhA m9 x} msg]
check "an unknown MAC key name is refused" {$rc == 1 && [string match {bad MAC key*} $msg]}
set rc [catch {tacky::crypto::otr::dh_crypt $dhA k x} msg]
check "an unknown AES key name is refused" {$rc == 1 && [string match {bad AES key*} $msg]}
set rc [catch {tacky::crypto::otr::dsa_import garbage} msg]
check "a damaged private key is refused" {$rc == 1 && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::otr::keys_new $dhA [binary format Ic 1 1]} msg]
check "pairing with an illegal D-H key is refused" {$rc == 1}
check "dsa_verify of a key no client makes is 0" {[tacky::crypto::otr::dsa_verify abcd [string repeat x 32] [string repeat y 40]] == 0}
set rc [catch {tacky::crypto::otr::fingerprint abcd} msg]
check "the fingerprint of no key is an error" {$rc == 1}
foreach {free h} [list dsa_free $otrA dsa_free $otrB dh_free $dhA dh_free $dhB keys_free $kA keys_free $kB smp_free $smp] {
    tacky::crypto::otr::$free $h
}
set rc [catch {tacky::crypto::otr::dh_public $dhA} msg]
check "a freed handle is BAD_HANDLE" {$rc == 1 && [lindex $::errorCode 3] eq "BAD_HANDLE"}
set rc [catch {tacky::crypto::otr::smp_free $smp} msg]
check "freeing twice is BAD_HANDLE" {$rc == 1 && [lindex $::errorCode 3] eq "BAD_HANDLE"}
set rc [catch {tacky::crypto::otr::dh_new extra} msg]
check "dh_new takes no arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- MTProto 2.0 end-to-end encryption (Telegram's secret chats) --------------
#    Vectors from a second implementation (hashlib, tgcrypto, Python's
#    integers): tests/client/fixtures/mtproto/gen.py and its vectors.txt.

namespace eval mtp {
    variable vectors {}
    set f [open [file join [file dirname [file normalize [info script]]] .. .. .. tests client fixtures mtproto vectors.txt]]
    foreach line [split [read -nonewline $f] \n] {
        set words [split $line " "]
        set fields [dict create]
        foreach w [lrange $words 2 end] {
            regexp {^([^=]+)=(.*)$} $w -> k v
            if {$k in {fp g x verdict}} { dict set fields $k $v } else { dict set fields $k [binary decode hex $v] }
        }
        dict set vectors [lindex $words 0] [lindex $words 1] $fields
    }
    close $f
    proc v {kind name} { variable vectors; dict get $vectors $kind $name }
    proc each {kind} { variable vectors; dict get $vectors $kind }
    # An integer as 256 big-endian bytes, and back.
    proc be {n} { binary decode hex [format %0512llx $n] }
    proc int {b} { binary scan $b H* h; expr {"0x$h"} }
    proc err {script} {
        set rc [catch {uplevel 1 $script} msg]
        list $rc [lindex $::errorCode 3] $msg
    }
}

set dh [mtp::v dh telegram-g3]
set p [dict get $dh p]
check "mtproto: Telegram's prime passes dh_check with g = 3" {[tacky::crypto::mtproto::dh_check $p 3] == 1}
check "mtproto: and with the peer's g_a" {[tacky::crypto::mtproto::dh_check $p 3 [dict get $dh ga]] == 1}
set key [tacky::crypto::mtproto::dh_agree $p [dict get $dh a] [dict get $dh gb]]
check "mtproto: dh_agree gives Python's key" {$key eq [dict get $dh key]}
check "mtproto: from either side" {[tacky::crypto::mtproto::dh_agree $p [dict get $dh b] [dict get $dh ga]] eq $key}
check "mtproto: the key's fingerprint is Python's int64" {[tacky::crypto::mtproto::key_fingerprint $key] == [dict get $dh fp]}

lassign [tacky::crypto::mtproto::dh_keypair $p 3 [string repeat \x5c 256]] myA myGA
check "mtproto: dh_keypair gives 256-byte a and g_a" {[string length $myA] == 256 && [string length $myGA] == 256}
check "mtproto: a fresh pair agrees with the vector's b" \
    {[tacky::crypto::mtproto::dh_agree $p $myA [dict get $dh gb]] eq [tacky::crypto::mtproto::dh_agree $p [dict get $dh b] $myGA]}
check "mtproto: a fresh g_a passes the peer check" {[tacky::crypto::mtproto::dh_check $p 3 $myGA] == 1}

dict for {name v} [mtp::each prime] {
    set r [mtp::err {tacky::crypto::mtproto::dh_check [dict get $v p] [dict get $v g]}]
    switch [dict get $v verdict] {
        ok { check "mtproto: prime $name is accepted" {[lindex $r 0] == 0} }
        generator { check "mtproto: prime $name fails g's condition" {[lrange $r 1 2] eq {CRYPTO {g 2 needs p mod 8 in {7}}}} }
        default { check "mtproto: prime $name is not a safe prime" {[lrange $r 1 2] eq {CRYPTO {p is not a safe prime}}} }
    }
}
check "mtproto: g = 8 is refused" {[lrange [mtp::err {tacky::crypto::mtproto::dh_check $p 8}] 1 2] eq {CRYPTO {g 8 is not one of 2 to 7}}}
check "mtproto: g = 5 names its condition" {[lindex [mtp::err {tacky::crypto::mtproto::dh_check $p 5}] 2] eq "g 5 needs p mod 5 in {1,4}"}
check "mtproto: g = 7 holds for Telegram's prime" {[tacky::crypto::mtproto::dh_check $p 7] == 1}
set pi [mtp::int $p]
set lo [expr {1 << 1984}]
foreach {what value} [list 1 1 "p - 1" [expr {$pi - 1}] "2^1984 - 1" [expr {$lo - 1}] "p - 2^1984 + 1" [expr {$pi - $lo + 1}]] {
    check "mtproto: a peer value of $what is out of range" \
        {[lrange [mtp::err {tacky::crypto::mtproto::dh_check $p 3 [mtp::be $value]}] 1 2] eq {CRYPTO {peer value out of range}}}
    check "mtproto: dh_agree refuses a peer value of $what" \
        {[lrange [mtp::err {tacky::crypto::mtproto::dh_agree $p [dict get $dh a] [mtp::be $value]}] 1 2] eq {CRYPTO {peer value out of range}}}
}
check "mtproto: 2^1984 and p - 2^1984 are in range" \
    {[tacky::crypto::mtproto::dh_check $p 3 [mtp::be $lo]] == 1 && [tacky::crypto::mtproto::dh_check $p 3 [mtp::be [expr {$pi - $lo}]]] == 1}
set composite [dict get [mtp::v prime composite-g2] p]
check "mtproto: dh_agree in a composite group says so" \
    {[lrange [mtp::err {tacky::crypto::mtproto::dh_agree $composite [dict get $dh a] [dict get $dh gb]}] 1 2] eq {CRYPTO {p is not a safe prime}}}
check "mtproto: dh_keypair in a group that fails g's condition says so" \
    {[lrange [mtp::err {tacky::crypto::mtproto::dh_keypair $p 2 [string repeat x 256]}] 1 2] eq {CRYPTO {g 2 needs p mod 8 in {7}}}}

dict for {name v} [mtp::each keyfp] {
    check "mtproto: key_fingerprint $name" {[tacky::crypto::mtproto::key_fingerprint [dict get $v key]] == [dict get $v fp]}
}
dict for {name v} [mtp::each filefp] {
    check "mtproto: file_fingerprint $name" {[tacky::crypto::mtproto::file_fingerprint [dict get $v key] [dict get $v iv]] == [dict get $v fp]}
}

dict for {name v} [mtp::each seal] {
    set out [dict get $v out]
    set k [dict get $v key]
    set x [dict get $v x]
    check "mtproto: Python's message $name opens" {[tacky::crypto::mtproto::open $k $x [string range $out 0 15] [string range $out 16 end]] eq [dict get $v tl]}
    check "mtproto: not as the other side's" \
        {[lrange [mtp::err {tacky::crypto::mtproto::open $k [expr {8 - $x}] [string range $out 0 15] [string range $out 16 end]}] 1 2] eq {CRYPTO {message key mismatch}}}
}
dict for {name v} [mtp::each forged] {
    set out [dict get $v out]
    set r [mtp::err {tacky::crypto::mtproto::open [dict get $v key] [dict get $v x] [string range $out 0 15] [string range $out 16 end]}]
    if {[dict get $v verdict] eq "ok"} {
        check "mtproto: framing $name opens" {[lindex $r 0] == 0 && [lindex $r 2] eq [dict get $v tl]}
    } else {
        check "mtproto: framing $name is refused like any other failure" {[lrange $r 1 2] eq {CRYPTO {message key mismatch}}}
    }
}

set lens {}
foreach x {0 8} {
    for {set n 0} {$n < 40} {incr n} {
        set tl [string repeat \xab $n]
        set sealed [tacky::crypto::mtproto::seal $key $x $tl]
        set pad [expr {[string length $sealed] - 16 - 4 - $n}]
        if {$pad < 16 || $pad > 79 || ([string length $sealed] - 16) % 16} { lappend lens bad:$x:$n:$pad }
        if {[tacky::crypto::mtproto::open $key $x [string range $sealed 0 15] [string range $sealed 16 end]] ne $tl} { lappend lens open:$x:$n }
    }
}
check "mtproto: seal pads 16 to 79 bytes and opens on both sides" {$lens eq {}}
set sealed [tacky::crypto::mtproto::seal $key 0 "a TL object"]
set mk [string range $sealed 0 15]
set ct [string range $sealed 16 end]
foreach {what m c} [list "a flipped msg_key byte" [flip_last_byte $mk] $ct "a flipped ciphertext byte" $mk [flip_last_byte $ct] \
                        "a short message" $mk [string range $ct 0 14] "a block short" $mk [string range $ct 16 end] "no ciphertext" $mk ""] {
    check "mtproto: open refuses $what" {[lrange [mtp::err {tacky::crypto::mtproto::open $key 0 $m $c}] 1 2] eq {CRYPTO {message key mismatch}}}
}

dict for {name v} [mtp::each ige] {
    set enc [tacky::crypto::mtproto::ige_new [dict get $v key] [dict get $v iv] encrypt]
    set plain [dict get $v plain]
    set out [tacky::crypto::mtproto::ige_update $enc [string range $plain 0 15]]
    append out [tacky::crypto::mtproto::ige_update $enc [string range $plain 16 end]]
    tacky::crypto::mtproto::ige_free $enc
    check "mtproto: IGE $name matches tgcrypto, fed in pieces" {$out eq [dict get $v cipher]}
    set dec [tacky::crypto::mtproto::ige_new [dict get $v key] [dict get $v iv] decrypt]
    check "mtproto: IGE $name decrypts" {[tacky::crypto::mtproto::ige_update $dec $out] eq $plain}
    tacky::crypto::mtproto::ige_free $dec
}
set h [tacky::crypto::mtproto::ige_new [string repeat k 32] [string repeat i 32] encrypt]
check "mtproto: an IGE handle is named ige" {[string match ige* $h]}
check "mtproto: IGE takes whole blocks only" {[lrange [mtp::err {tacky::crypto::mtproto::ige_update $h [string repeat x 17]}] 1 2] eq {ARG {the input must be whole 16-byte blocks}}}
check "mtproto: an empty piece is nothing" {[tacky::crypto::mtproto::ige_update $h ""] eq ""}
tacky::crypto::mtproto::ige_free $h
check "mtproto: a freed IGE handle is BAD_HANDLE" {[lindex [mtp::err {tacky::crypto::mtproto::ige_update $h [string repeat x 16]}] 1] eq "BAD_HANDLE"}
check "mtproto: freeing twice is BAD_HANDLE" {[lindex [mtp::err {tacky::crypto::mtproto::ige_free $h}] 1] eq "BAD_HANDLE"}
check "mtproto: an unknown direction is refused" {[string match {bad direction*} [lindex [mtp::err {tacky::crypto::mtproto::ige_new [string repeat k 32] [string repeat i 32] sideways}] 2]]}

foreach {what script} {
    "p of 255 bytes" {tacky::crypto::mtproto::dh_check [string range $p 1 end] 3}
    "the server's random of 255 bytes" {tacky::crypto::mtproto::dh_keypair $p 3 [string repeat x 255]}
    "a of 16 bytes" {tacky::crypto::mtproto::dh_agree $p [string repeat x 16] [dict get $dh gb]}
    "a key of 32 bytes" {tacky::crypto::mtproto::seal [string repeat k 32] 0 tl}
    "x = 4" {tacky::crypto::mtproto::seal $key 4 tl}
    "x = 1 to open" {tacky::crypto::mtproto::open $key 1 $mk $ct}
    "a message key of 15 bytes" {tacky::crypto::mtproto::open $key 0 [string range $mk 1 end] $ct}
    "an IGE key of 16 bytes" {tacky::crypto::mtproto::ige_new [string repeat k 16] [string repeat i 32] encrypt}
    "a file iv of 16 bytes" {tacky::crypto::mtproto::file_fingerprint [string repeat k 32] [string repeat i 16]}
    "a fingerprint of a short key" {tacky::crypto::mtproto::key_fingerprint abc}
} {
    check "mtproto: $what is an ARG error" {[lindex [mtp::err $script] 1] eq "ARG"}
}
# One value as both a byte argument and the integer after it: 256 bytes
# that also read as an integer ("0...03" is 3, "0...0" is 0). The integer is
# read first, so the bytes are taken from the value after its last
# conversion; before, the conversion freed the byte array under the pointer.
set v3 [binary format a* "[string repeat 0 255]3"]
check "mtproto: dh_check on one value for p and g refuses that p cleanly" \
    {[lindex [mtp::err {tacky::crypto::mtproto::dh_check $v3 $v3}] 1] eq "CRYPTO"}
set v3 [binary format a* "[string repeat 0 255]3"]
check "mtproto: dh_keypair on one value for p and g refuses that p cleanly" \
    {[lindex [mtp::err {tacky::crypto::mtproto::dh_keypair $v3 $v3 [string repeat x 256]}] 1] eq "CRYPTO"}
set zeros [string repeat 0 256]
set v0 [binary format a* $zeros]
set sealed [tacky::crypto::mtproto::seal $v0 $v0 "a TL object"]
check "mtproto: seal on one value for key and x seals under that key, side 0" \
    {[tacky::crypto::mtproto::open $zeros 0 [string range $sealed 0 15] [string range $sealed 16 end]] eq "a TL object"}
set v0 [binary format a* $zeros]
check "mtproto: open on one value for key and x opens it" \
    {[tacky::crypto::mtproto::open $v0 $v0 [string range $sealed 0 15] [string range $sealed 16 end]] eq "a TL object"}

check "mtproto: dh_check takes two or three arguments" {[string match "wrong # args*" [lindex [mtp::err {tacky::crypto::mtproto::dh_check $p}] 2]]}

if {$fails} {
    puts "FAILED: $fails check(s)"
    exit 1
}
puts "ok: all checks passed"
