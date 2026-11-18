# Test of the tacky::crypto::openpgp ensemble (ext/crypto, over
# tacky-crypto's `openpgp`) under tclsh 9: every subcommand, its errors and
# their -errorcode {TACKY OPENPGP <NAME>}, a 1 MiB payload, and keygen's
# time (logged). Plain asserts, no tcltest, as test_crypto.tcl. In a build
# without OpenPGP (WITH_OPENPGP=0) it checks that every subcommand says
# NOT_BUILT and stops there.
# Usage: tclsh9.0 test_openpgp.tcl /path/to/the/directory/of/tackycrypto.so
lappend auto_path [lindex $argv 0]
package require tacky::crypto

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# The NAME of the error a script raises, or "" when it raises none.
proc errname {script} {
    if {[catch {uplevel 1 $script} msg opts]} {
        set ec [dict get $opts -errorcode]
        if {[lrange $ec 0 1] eq {TACKY OPENPGP}} { return [lindex $ec 2] }
        return "other: $ec $msg"
    }
    return ""
}
proc done {} {
    if {$::fails} { puts "$::fails FAILED"; exit 1 }
    puts "all passed"; exit 0
}

check "the ensemble exists" {[namespace ensemble exists ::tacky::crypto::openpgp]}

if {![tacky::crypto::openpgp available]} {
    foreach call {
        {keygen Ann a@b} {fingerprint k} {armor x} {dearmor x} {info k}
        {encrypt x -to {k}} {decrypt m -key k} {sign d -key k} {verify d s k}
        {symmetric_encrypt d pw} {symmetric_decrypt m pw} {secret_encrypt k pw}
        {secret_decrypt b pw}
    } {
        check "[lindex $call 0]: NOT_BUILT" {[errname {tacky::crypto::openpgp {*}$call}] eq "NOT_BUILT"}
    }
    done
}

# -- keygen, fingerprint, info -------------------------------------------------

set t [clock microseconds]
set ann [tacky::crypto::openpgp keygen Ann ann@example.org]
puts "keygen: [expr {[clock microseconds] - $t}] us"
set bob [tacky::crypto::openpgp keygen "" bob@example.net]
dict with ann { set aSec $secret; set aPub $public; set aFpr $fpr }
dict with bob { set bSec $secret; set bPub $public; set bFpr $fpr }

check "keygen answers secret, public, fpr" {[lsort [dict keys $ann]] eq {fpr public secret}}
check "fpr is 40 uppercase hex" {[regexp {^[0-9A-F]{40}$} $aFpr]}
check "two keys differ" {$aFpr ne $bFpr}
check "fingerprint of the public key" {[tacky::crypto::openpgp fingerprint $aPub] eq $aFpr}
check "fingerprint of the secret key" {[tacky::crypto::openpgp fingerprint $aSec] eq $aFpr}

set info [tacky::crypto::openpgp info $aPub]
check "info: fpr" {[dict get $info fpr] eq $aFpr}
check "info: user id NAME <ADDR>" {[dict get $info userids] eq {{Ann <ann@example.org>}}}
check "info: Delta Chat's <ADDR> for no name" {[dict get [tacky::crypto::openpgp info $bPub] userids] eq {<bob@example.net>}}
check "info: ed25519 primary" {[dict get $info algo] eq "ed25519"}
check "info: created is recent" {abs([dict get $info created] - [clock seconds]) < 600}
check "info: public" {[dict get $info secret] == 0}
check "info: secret" {[dict get [tacky::crypto::openpgp info $aSec] secret] == 1}
set sub [lindex [dict get $info subkeys] 0]
check "info: one cv25519 encryption subkey" {[llength [dict get $info subkeys]] == 1
    && [dict get $sub algo] eq "cv25519" && [dict get $sub usage] eq "encrypt"
    && [regexp {^[0-9A-F]{40}$} [dict get $sub fpr]]}

# Text in the user id goes as UTF-8.
set u [tacky::crypto::openpgp keygen "Ünï" "ü@example.org"]
check "keygen: UTF-8 user id" {[dict get [tacky::crypto::openpgp info [dict get $u public]] userids] eq [list "Ünï <ü@example.org>"]}

check "keygen: empty address is ARG" {[errname {tacky::crypto::openpgp keygen Ann ""}] eq "ARG"}
check "keygen: < in the name is ARG" {[errname {tacky::crypto::openpgp keygen "A<b" a@b}] eq "ARG"}
check "keygen: a newline is ARG" {[errname {tacky::crypto::openpgp keygen "A\nb" a@b}] eq "ARG"}
check "fingerprint of junk is KEY" {[errname {tacky::crypto::openpgp fingerprint junk}] eq "KEY"}
check "info of junk is KEY" {[errname {tacky::crypto::openpgp info junk}] eq "KEY"}
check "keygen: arity is a Tcl error" {[string match "other:*" [errname {tacky::crypto::openpgp keygen Ann}]]}
check "an unknown subcommand is a Tcl error" {[catch {tacky::crypto::openpgp nosuch}] == 1}

# -- armor ---------------------------------------------------------------------

set text [tacky::crypto::openpgp armor $aPub]
check "armor: a public key block" {[string match "-----BEGIN PGP PUBLIC KEY BLOCK-----*" $text]}
check "dearmor: back to the bytes" {[tacky::crypto::openpgp dearmor $text] eq $aPub}
check "armor: a private key block" {[string match "-----BEGIN PGP PRIVATE KEY BLOCK-----*" [tacky::crypto::openpgp armor $aSec]]}
check "an armored key reads as a binary one" {[tacky::crypto::openpgp fingerprint $text] eq $aFpr}
check "armor of junk is MESSAGE" {[errname {tacky::crypto::openpgp armor "plain text"}] eq "MESSAGE"}
check "dearmor of junk is MESSAGE" {[errname {tacky::crypto::openpgp dearmor "no armor"}] eq "MESSAGE"}

# -- encrypt, decrypt ----------------------------------------------------------

set plain [encoding convertto utf-8 "hello bob, été"]
set msg [tacky::crypto::openpgp encrypt $plain -to [list $bPub $aPub] -sign $aSec]
check "armor: a message" {[string match "-----BEGIN PGP MESSAGE-----*" [tacky::crypto::openpgp armor $msg]]}
set d [tacky::crypto::openpgp decrypt $msg -key $bSec -verify [list $aPub]]
check "decrypt: the plaintext" {[dict get $d plain] eq $plain}
check "decrypt: signed by ann" {[dict get $d signed_by] eq $aFpr}
check "decrypt: valid" {[dict get $d valid] == 1}
check "decrypt: the sender reads her own copy" {[dict get [tacky::crypto::openpgp decrypt $msg -key $aSec] plain] eq $plain}
set d [tacky::crypto::openpgp decrypt $msg -key $bSec]
check "decrypt: no verifying keys: no signer, not valid" {[dict get $d signed_by] eq "" && [dict get $d valid] == 0}
check "decrypt: the answer's keys" {[lsort [dict keys $d]] eq {plain signed_by skipped valid}}
set d [tacky::crypto::openpgp decrypt [tacky::crypto::openpgp armor $msg] -key $bSec -verify [list $aPub]]
check "decrypt: an armored message" {[dict get $d valid] == 1}
set u [tacky::crypto::openpgp encrypt abc -to [list $bPub] -compress 0]
set d [tacky::crypto::openpgp decrypt $u -key $bSec -verify [list $aPub]]
check "decrypt: unsigned: no signer" {[dict get $d plain] eq "abc" && [dict get $d signed_by] eq "" && [dict get $d valid] == 0}
set big [string repeat a 8192]
check "compression shrinks" {[string length [tacky::crypto::openpgp encrypt $big -to [list $bPub]]]
    < [string length [tacky::crypto::openpgp encrypt $big -to [list $bPub] -compress 0]] - 4000}

# {tag version} of each packet of a binary message, new-format headers.
proc packets {m} {
    set out {}
    set i 0
    while {$i < [string length $m]} {
        binary scan [string index $m $i] cu h
        set tag [expr {$h & 0x3f}]
        binary scan [string index $m [incr i]] cu l
        if {$l < 192} { set n $l; incr i
        } elseif {$l < 224} { binary scan [string index $m [expr {$i + 1}]] cu l2; set n [expr {(($l - 192) << 8) + $l2 + 192}]; incr i 2
        } elseif {$l == 255} { binary scan [string range $m [expr {$i + 1}] [expr {$i + 4}]] Iu n; incr i 5
        } else { set n [expr {[string length $m] - $i - 1}]; incr i }
        binary scan [string index $m $i] cu v
        lappend out [list $tag $v]
        if {$tag == 18} break
        incr i $n
    }
    return $out
}
check "encrypt -format auto to keys that advertise SEIPDv2: v6 PKESKs, SEIPDv2" \
    {[packets [tacky::crypto::openpgp encrypt x -to [list $bPub $aPub] -compress 0]] eq {{1 6} {1 6} {18 2}}}
set v1 [tacky::crypto::openpgp encrypt x -to [list $bPub $aPub] -sign $aSec -format v1]
check "encrypt -format v1: v3 PKESKs, SEIPDv1 (what GnuPG reads)" {[packets $v1] eq {{1 3} {1 3} {18 1}}}
check "encrypt -format v1: the PKESKs name the key ids (not anonymous)" {[string range $v1 3 10] ne [string repeat \0 8]}
check "encrypt -format v1: reads back, signed" {[dict get [tacky::crypto::openpgp decrypt $v1 -key $bSec -verify [list $aPub]] valid] == 1}
check "encrypt -format v2" {[packets [tacky::crypto::openpgp encrypt x -to [list $bPub] -compress 0 -format v2]] eq {{1 6} {18 2}}}
check "encrypt: an unknown -format is a Tcl error" {[string match "other:*" [errname {tacky::crypto::openpgp encrypt x -to [list $bPub] -format v3}]]}
check "encrypt: no -to is ARG" {[errname {tacky::crypto::openpgp encrypt x}] eq "ARG"}
check "encrypt: empty -to is ARG" {[errname {tacky::crypto::openpgp encrypt x -to {}}] eq "ARG"}
check "encrypt: a bad recipient is KEY" {[errname {tacky::crypto::openpgp encrypt x -to {junk}}] eq "KEY"}
check "encrypt: signing with a public key is KEY" {[errname {tacky::crypto::openpgp encrypt x -to [list $bPub] -sign $bPub}] eq "KEY"}
check "encrypt: an unknown option is a Tcl error" {[string match "other:*" [errname {tacky::crypto::openpgp encrypt x -to [list $bPub] -bogus 1}]]}
check "encrypt: an option without a value" {[errname {tacky::crypto::openpgp encrypt x -to}] ne ""}
check "decrypt: not to this key is DECRYPT" {[errname {tacky::crypto::openpgp decrypt $u -key $aSec}] eq "DECRYPT"}
check "decrypt: junk is MESSAGE" {[errname {tacky::crypto::openpgp decrypt junk -key $bSec}] eq "MESSAGE"}
# Review of 2026-11-17: an unverified signature names no signer.
set carol [tacky::crypto::openpgp keygen "" carol@example.com]
set d [tacky::crypto::openpgp decrypt $msg -key $bSec -verify [list [dict get $carol public]]]
check "decrypt: a signer not among -verify: signed_by empty, not ann's" {[dict get $d signed_by] eq "" && [dict get $d valid] == 0}
# M3: a bad stored key beside a good one is skipped and reported.
set d [tacky::crypto::openpgp decrypt $msg -key $bSec -verify [list junk $aPub ""]]
check "decrypt: a bad key beside a good one: verified, skipped {0 2}" {[dict get $d valid] == 1 && [dict get $d signed_by] eq $aFpr && [dict get $d skipped] eq {0 2}}
set d [tacky::crypto::openpgp decrypt $msg -key $bSec -verify [list junk]]
check "decrypt: only a bad key: still decrypts, unverified" {[dict get $d plain] eq $plain && [dict get $d valid] == 0 && [dict get $d skipped] eq {0}}
# M4: a ZLIB bomb stops at -max, and at 64 MiB by default.
set bomb [tacky::crypto::openpgp encrypt [string repeat \0 [expr {2 << 20}]] -to [list $bPub]]
check "a 2 MiB bomb is a few KiB" {[string length $bomb] < 16384}
check "decrypt: past -max is MESSAGE" {[errname {tacky::crypto::openpgp decrypt $bomb -key $bSec -max 1048576}] eq "MESSAGE"}
check "decrypt: at -max passes" {[string length [dict get [tacky::crypto::openpgp decrypt $bomb -key $bSec -max [expr {2 << 20}]] plain]] == 2 << 20}
check "decrypt: -max 0 is ARG" {[errname {tacky::crypto::openpgp decrypt $bomb -key $bSec -max 0}] eq "ARG"}
check "decrypt: -max over 256 MiB is ARG" {[errname {tacky::crypto::openpgp decrypt $bomb -key $bSec -max 268435457}] eq "ARG"}
set t [clock microseconds]
set bigbomb [tacky::crypto::openpgp encrypt [string repeat \0 [expr {(64 << 20) + 1}]] -to [list $bPub]]
check "a 64 MiB + 1 bomb is under 1 MiB" {[string length $bigbomb] < 1048576}
check "decrypt: 64 MiB + 1 is refused by default" {[errname {tacky::crypto::openpgp decrypt $bigbomb -key $bSec}] eq "MESSAGE"}
puts "64 MiB bomb made and refused: [expr {[clock microseconds] - $t}] us"
unset bigbomb
set sbomb [tacky::crypto::openpgp symmetric_encrypt [string repeat \0 [expr {2 << 20}]] pw]
check "symmetric_decrypt: past -max is MESSAGE" {[errname {tacky::crypto::openpgp symmetric_decrypt $sbomb pw -max 1048576}] eq "MESSAGE"}
check "decrypt: no -key is ARG" {[errname {tacky::crypto::openpgp decrypt $u}] eq "ARG"}
check "decrypt: a public key is KEY" {[errname {tacky::crypto::openpgp decrypt $u -key $bPub}] eq "KEY"}
binary scan $msg c* vals
lset vals end [expr {([lindex $vals end] ^ 1) & 0xff}]
set bad [binary format c* $vals]
check "decrypt: a flipped byte is refused" {[errname {tacky::crypto::openpgp decrypt $bad -key $bSec}] in {DECRYPT MESSAGE}}
check "a character above \\xff is a Tcl error, not a truncation" {[string match "other:*" [errname {tacky::crypto::openpgp encrypt "Ā" -to [list $bPub]}]]}

# -- a mebibyte ----------------------------------------------------------------

set mib [string repeat [binary format c* {0 1 2 3 4 5 6 7 250 251 252 253 254 255 128 127}] 65536]
set t [clock microseconds]
set m [tacky::crypto::openpgp encrypt $mib -to [list $bPub] -sign $aSec]
set d [tacky::crypto::openpgp decrypt $m -key $bSec -verify [list $aPub]]
puts "1 MiB signed, encrypted and back: [expr {[clock microseconds] - $t}] us"
check "1 MiB round trip" {[string length $mib] == 1048576 && [dict get $d plain] eq $mib && [dict get $d valid] == 1}

# -- sign, verify ----------------------------------------------------------------

set sig [tacky::crypto::openpgp sign data -key $aSec]
check "verify: good" {[tacky::crypto::openpgp verify data $sig $aPub] == 1}
check "verify: armored signature" {[tacky::crypto::openpgp verify data [tacky::crypto::openpgp armor $sig] $aPub] == 1}
check "verify: other data" {[tacky::crypto::openpgp verify date $sig $aPub] == 0}
check "verify: other key" {[tacky::crypto::openpgp verify data $sig $bPub] == 0}
check "verify: junk signature is MESSAGE" {[errname {tacky::crypto::openpgp verify data junk $aPub}] eq "MESSAGE"}
check "verify: junk key is KEY" {[errname {tacky::crypto::openpgp verify data $sig junk}] eq "KEY"}
check "sign: a public key is KEY" {[errname {tacky::crypto::openpgp sign data -key $aPub}] eq "KEY"}

# -- symmetric (SecureJoin) ------------------------------------------------------

set s [tacky::crypto::openpgp symmetric_encrypt vc-request-pubkey "auth token" -sign $aSec]
set d [tacky::crypto::openpgp symmetric_decrypt $s "auth token" -verify [list $bPub $aPub]]
check "symmetric: round trip, signed" {[dict get $d plain] eq "vc-request-pubkey" && [dict get $d signed_by] eq $aFpr && [dict get $d valid] == 1}
set d [tacky::crypto::openpgp symmetric_decrypt $s "auth token" -verify [list [dict get $carol public] junk]]
check "symmetric: unverified names no signer, bad key skipped" {[dict get $d signed_by] eq "" && [dict get $d valid] == 0 && [dict get $d skipped] eq {1}}
set d [tacky::crypto::openpgp symmetric_decrypt [tacky::crypto::openpgp symmetric_encrypt x pw] pw]
check "symmetric: unsigned" {[dict get $d plain] eq "x" && [dict get $d signed_by] eq "" && [dict get $d valid] == 0}
check "symmetric: wrong passphrase is DECRYPT" {[errname {tacky::crypto::openpgp symmetric_decrypt $s "auth tokem"}] eq "DECRYPT"}
check "symmetric: empty passphrase is ARG" {[errname {tacky::crypto::openpgp symmetric_encrypt x ""}] eq "ARG"}
check "symmetric: a UTF-8 passphrase" {[dict get [tacky::crypto::openpgp symmetric_decrypt [tacky::crypto::openpgp symmetric_encrypt x "päss"] "päss"] plain] eq "x"}

# -- the XEP-0373 backup ---------------------------------------------------------

set code TWNK-KD5Y-MT3T-E1GS-DRDB-KVTW
set blob [tacky::crypto::openpgp secret_encrypt $aSec $code]
check "backup: round trip" {[tacky::crypto::openpgp secret_decrypt $blob $code] eq $aSec}
check "backup: wrong code is DECRYPT" {[errname {tacky::crypto::openpgp secret_decrypt $blob TWNK-KD5Y-MT3T-E1GS-DRDB-KVTX}] eq "DECRYPT"}
check "backup: a public key is KEY" {[errname {tacky::crypto::openpgp secret_encrypt $aPub $code}] eq "KEY"}
check "backup: not a key inside is KEY" {[errname {tacky::crypto::openpgp secret_decrypt [tacky::crypto::openpgp symmetric_encrypt hello $code] $code}] eq "KEY"}
check "backup: the same as symmetric_decrypt's plain" {[dict get [tacky::crypto::openpgp symmetric_decrypt $blob $code] plain] eq $aSec}

done
