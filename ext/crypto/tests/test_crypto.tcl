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

# N08
# The prefix is hashed once and each try finishes a copy of its state with
# the counter's digits (N08): prefixes about SHA-256's 64-byte
# block and its 55-byte padding edge, and a JID's longest, and counters
# whose digit count changes, give what tcllib computes over the whole.
foreach plen {0 1 55 56 63 64 65 119 3071} {
    set prefix [string range [string repeat "conference.example.org/" 200] 0 [expr {$plen - 1}]]
    foreach start {0 95 9999999999990 9223372036854770000} {
        set c [tacky::crypto::hashcash_solve $prefix 3 $start 100000]
        check "a $plen-byte prefix from $start: the counter found the server would accept" \
            {$c >= $start && [string match "*3" [::sha2::sha256 -hex "$prefix$c"]]}
    }
}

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
    blake2b-256 bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319
    blake2b-512 ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923
} {
    check "digest $algo of abc is the FIPS (or RFC 7693) vector" {[binary encode hex [tacky::crypto::digest $algo abc]] eq $hex}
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
foreach algo {sha-256 sha-512 sha3-256 sha3-512 blake2b-256 blake2b-512} {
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
# The digests of the plaintext, taken as it is opened.
set algos {sha-256 sha3-512 sha-1}
set wanted [concat {*}[lmap a $algos { list $a [tacky::crypto::digest $a $plain] }]]
check "aead_open_file with no out answers the plaintext's digests" {[tacky::crypto::aead_open_file $gKey $iv $fdir/c "" $algos] eq $wanted}
file delete $fdir/back
check "aead_open_file with an out answers them too" {[tacky::crypto::aead_open_file $gKey $iv $fdir/c $fdir/back $algos] eq $wanted && [fget $fdir/back] eq $plain}
check "aead_open_file with no hash function answers nothing" {[tacky::crypto::aead_open_file $gKey $iv $fdir/c "" {}] eq ""}
foreach bad {md5 {sha-256 md5} {sha-1 sha-1 sha-1 sha-1 sha-1 sha-1 sha-1 sha-1 sha-1}} {
    set rc [catch {tacky::crypto::aead_open_file $gKey $iv $fdir/c "" $bad} msg]
    check "aead_open_file refuses the hash functions $bad" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
}
fput $fdir/c [flip_last_byte [fget $fdir/c]]
set rc [catch {tacky::crypto::aead_open_file $gKey $gIv $fdir/c "" sha-256} msg]
check "aead_open_file tells no digest of a tampered file" {$rc == 1 && $msg eq "authentication failed"}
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

# -- x25519: RFC 7748 6.1 --------------------------------------------------------
set aPriv [binary decode hex 77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a]
set aPub  [binary decode hex 8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a]
set bPriv [binary decode hex 5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb]
set bPub  [binary decode hex de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f]
set want 4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742
check "x25519 gives RFC 7748's shared secret from Alice's side" {[binary encode hex [tacky::crypto::x25519 $aPriv $bPub]] eq $want}
check "x25519 gives RFC 7748's shared secret from Bob's side" {[binary encode hex [tacky::crypto::x25519 $bPriv $aPub]] eq $want}
lassign [tacky::crypto::generate_keypair] k1 p1
lassign [tacky::crypto::generate_keypair] k2 p2
check "two fresh keypairs agree" {[tacky::crypto::x25519 $k1 $p2] eq [tacky::crypto::x25519 $k2 $p1]}
set rc [catch {tacky::crypto::x25519 $k1 [string repeat \x00 32]} msg]
check "an all-zero public key fails the key agreement" {$rc == 1 && $msg eq "key agreement failed" && [lindex $::errorCode 3] eq "CRYPTO"}
set rc [catch {tacky::crypto::x25519 $k1 [string range $p2 1 end]} msg]
check "a short public key is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::x25519 [string range $k1 1 end] $p2} msg]
check "a short private key is an ARG error" {$rc == 1 && [lindex $::errorCode 3] eq "ARG"}
set rc [catch {tacky::crypto::x25519 $k1} msg]
check "x25519 wants two arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- hkdf: RFC 5869 A.1 and A.3 --------------------------------------------------
set ikm [string repeat \x0b 22]
check "hkdf gives RFC 5869's case 1" {[binary encode hex [tacky::crypto::hkdf \
    [binary decode hex 000102030405060708090a0b0c] $ikm [binary decode hex f0f1f2f3f4f5f6f7f8f9] 42]] eq \
    "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"}
check "hkdf gives RFC 5869's case 3 (no salt, no info)" {[binary encode hex [tacky::crypto::hkdf "" $ikm "" 42]] eq \
    "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"}
check "hkdf gives 8160 bytes at most" {[string length [tacky::crypto::hkdf "" $ikm "" 8160]] == 8160}
foreach n {0 8161 x} {
    set rc [catch {tacky::crypto::hkdf "" $ikm "" $n} msg]
    check "hkdf of $n bytes is refused" {$rc == 1}
}
set rc [catch {tacky::crypto::hkdf "" $ikm ""} msg]
check "hkdf wants four arguments" {$rc == 1 && [string match "wrong # args*" $msg]}

# -- random -------------------------------------------------------------------
check "random 32 is 32 bytes" {[string length [tacky::crypto::random 32]] == 32}
check "two draws differ" {[tacky::crypto::random 16] ne [tacky::crypto::random 16]}
foreach n {0 65537 x} {
    set rc [catch {tacky::crypto::random $n} msg]
    check "random $n is refused" {$rc == 1}
}

if {$fails} {
    puts "FAILED: $fails check(s)"
    exit 1
}
puts "ok: all checks passed"
