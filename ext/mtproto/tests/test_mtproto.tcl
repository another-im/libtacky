# Test of the tacky::mtproto package (ext/mtproto, over tacky-mtproto) under tclsh 9. Plain asserts, no
# tcltest. These were test_crypto.tcl's cases for tacky::crypto::mtproto::*
# until 1.3, when the commands left tacky::crypto for this package: the same
# cases, the namespace changed.
# Usage: tclsh9.0 test_mtproto.tcl /path/to/the/directory/of/tackymtproto.so
lappend auto_path [lindex $argv 0]
package require tacky::mtproto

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

# -- MTProto 2.0 end-to-end encryption (Telegram's secret chats) --------------
#    Vectors from a second implementation (hashlib, tgcrypto, Python's
#    integers): tests/client/fixtures/mtproto/gen.py and its vectors.txt.

# mtp::err reads ::errorCode, which nothing has set yet in a suite of its
# own (in test_crypto.tcl, where these cases were, earlier ones had).
set ::errorCode NONE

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
check "mtproto: Telegram's prime passes dh_check with g = 3" {[tacky::mtproto::dh_check $p 3] == 1}
check "mtproto: and with the peer's g_a" {[tacky::mtproto::dh_check $p 3 [dict get $dh ga]] == 1}
set key [tacky::mtproto::dh_agree $p [dict get $dh a] [dict get $dh gb]]
check "mtproto: dh_agree gives Python's key" {$key eq [dict get $dh key]}
check "mtproto: from either side" {[tacky::mtproto::dh_agree $p [dict get $dh b] [dict get $dh ga]] eq $key}
check "mtproto: the key's fingerprint is Python's int64" {[tacky::mtproto::key_fingerprint $key] == [dict get $dh fp]}

lassign [tacky::mtproto::dh_keypair $p 3 [string repeat \x5c 256]] myA myGA
check "mtproto: dh_keypair gives 256-byte a and g_a" {[string length $myA] == 256 && [string length $myGA] == 256}
check "mtproto: a fresh pair agrees with the vector's b" \
    {[tacky::mtproto::dh_agree $p $myA [dict get $dh gb]] eq [tacky::mtproto::dh_agree $p [dict get $dh b] $myGA]}
check "mtproto: a fresh g_a passes the peer check" {[tacky::mtproto::dh_check $p 3 $myGA] == 1}

dict for {name v} [mtp::each prime] {
    set r [mtp::err {tacky::mtproto::dh_check [dict get $v p] [dict get $v g]}]
    switch [dict get $v verdict] {
        ok { check "mtproto: prime $name is accepted" {[lindex $r 0] == 0} }
        generator { check "mtproto: prime $name fails g's condition" {[lrange $r 1 2] eq {CRYPTO {g 2 needs p mod 8 in {7}}}} }
        default { check "mtproto: prime $name is not a safe prime" {[lrange $r 1 2] eq {CRYPTO {p is not a safe prime}}} }
    }
}
check "mtproto: g = 8 is refused" {[lrange [mtp::err {tacky::mtproto::dh_check $p 8}] 1 2] eq {CRYPTO {g 8 is not one of 2 to 7}}}
check "mtproto: g = 5 names its condition" {[lindex [mtp::err {tacky::mtproto::dh_check $p 5}] 2] eq "g 5 needs p mod 5 in {1,4}"}
check "mtproto: g = 7 holds for Telegram's prime" {[tacky::mtproto::dh_check $p 7] == 1}
set pi [mtp::int $p]
set lo [expr {1 << 1984}]
foreach {what value} [list 1 1 "p - 1" [expr {$pi - 1}] "2^1984 - 1" [expr {$lo - 1}] "p - 2^1984 + 1" [expr {$pi - $lo + 1}]] {
    check "mtproto: a peer value of $what is out of range" \
        {[lrange [mtp::err {tacky::mtproto::dh_check $p 3 [mtp::be $value]}] 1 2] eq {CRYPTO {peer value out of range}}}
    check "mtproto: dh_agree refuses a peer value of $what" \
        {[lrange [mtp::err {tacky::mtproto::dh_agree $p [dict get $dh a] [mtp::be $value]}] 1 2] eq {CRYPTO {peer value out of range}}}
}
check "mtproto: 2^1984 and p - 2^1984 are in range" \
    {[tacky::mtproto::dh_check $p 3 [mtp::be $lo]] == 1 && [tacky::mtproto::dh_check $p 3 [mtp::be [expr {$pi - $lo}]]] == 1}
set composite [dict get [mtp::v prime composite-g2] p]
check "mtproto: dh_agree in a composite group says so" \
    {[lrange [mtp::err {tacky::mtproto::dh_agree $composite [dict get $dh a] [dict get $dh gb]}] 1 2] eq {CRYPTO {p is not a safe prime}}}
check "mtproto: dh_keypair in a group that fails g's condition says so" \
    {[lrange [mtp::err {tacky::mtproto::dh_keypair $p 2 [string repeat x 256]}] 1 2] eq {CRYPTO {g 2 needs p mod 8 in {7}}}}

dict for {name v} [mtp::each keyfp] {
    check "mtproto: key_fingerprint $name" {[tacky::mtproto::key_fingerprint [dict get $v key]] == [dict get $v fp]}
}
dict for {name v} [mtp::each filefp] {
    check "mtproto: file_fingerprint $name" {[tacky::mtproto::file_fingerprint [dict get $v key] [dict get $v iv]] == [dict get $v fp]}
}

dict for {name v} [mtp::each seal] {
    set out [dict get $v out]
    set k [dict get $v key]
    set x [dict get $v x]
    check "mtproto: Python's message $name opens" {[tacky::mtproto::open $k $x [string range $out 0 15] [string range $out 16 end]] eq [dict get $v tl]}
    check "mtproto: not as the other side's" \
        {[lrange [mtp::err {tacky::mtproto::open $k [expr {8 - $x}] [string range $out 0 15] [string range $out 16 end]}] 1 2] eq {CRYPTO {message key mismatch}}}
}
dict for {name v} [mtp::each forged] {
    set out [dict get $v out]
    set r [mtp::err {tacky::mtproto::open [dict get $v key] [dict get $v x] [string range $out 0 15] [string range $out 16 end]}]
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
        set sealed [tacky::mtproto::seal $key $x $tl]
        set pad [expr {[string length $sealed] - 16 - 4 - $n}]
        if {$pad < 16 || $pad > 79 || ([string length $sealed] - 16) % 16} { lappend lens bad:$x:$n:$pad }
        if {[tacky::mtproto::open $key $x [string range $sealed 0 15] [string range $sealed 16 end]] ne $tl} { lappend lens open:$x:$n }
    }
}
check "mtproto: seal pads 16 to 79 bytes and opens on both sides" {$lens eq {}}
set sealed [tacky::mtproto::seal $key 0 "a TL object"]
set mk [string range $sealed 0 15]
set ct [string range $sealed 16 end]
foreach {what m c} [list "a flipped msg_key byte" [flip_last_byte $mk] $ct "a flipped ciphertext byte" $mk [flip_last_byte $ct] \
                        "a short message" $mk [string range $ct 0 14] "a block short" $mk [string range $ct 16 end] "no ciphertext" $mk ""] {
    check "mtproto: open refuses $what" {[lrange [mtp::err {tacky::mtproto::open $key 0 $m $c}] 1 2] eq {CRYPTO {message key mismatch}}}
}

dict for {name v} [mtp::each ige] {
    set enc [tacky::mtproto::ige_new [dict get $v key] [dict get $v iv] encrypt]
    set plain [dict get $v plain]
    set out [tacky::mtproto::ige_update $enc [string range $plain 0 15]]
    append out [tacky::mtproto::ige_update $enc [string range $plain 16 end]]
    tacky::mtproto::ige_free $enc
    check "mtproto: IGE $name matches tgcrypto, fed in pieces" {$out eq [dict get $v cipher]}
    set dec [tacky::mtproto::ige_new [dict get $v key] [dict get $v iv] decrypt]
    check "mtproto: IGE $name decrypts" {[tacky::mtproto::ige_update $dec $out] eq $plain}
    tacky::mtproto::ige_free $dec
}
set h [tacky::mtproto::ige_new [string repeat k 32] [string repeat i 32] encrypt]
check "mtproto: an IGE handle is named ige" {[string match ige* $h]}
check "mtproto: IGE takes whole blocks only" {[lrange [mtp::err {tacky::mtproto::ige_update $h [string repeat x 17]}] 1 2] eq {ARG {the input must be whole 16-byte blocks}}}
check "mtproto: an empty piece is nothing" {[tacky::mtproto::ige_update $h ""] eq ""}
tacky::mtproto::ige_free $h
check "mtproto: a freed IGE handle is BAD_HANDLE" {[lindex [mtp::err {tacky::mtproto::ige_update $h [string repeat x 16]}] 1] eq "BAD_HANDLE"}
check "mtproto: freeing twice is BAD_HANDLE" {[lindex [mtp::err {tacky::mtproto::ige_free $h}] 1] eq "BAD_HANDLE"}
check "mtproto: an unknown direction is refused" {[string match {bad direction*} [lindex [mtp::err {tacky::mtproto::ige_new [string repeat k 32] [string repeat i 32] sideways}] 2]]}

foreach {what script} {
    "p of 255 bytes" {tacky::mtproto::dh_check [string range $p 1 end] 3}
    "the server's random of 255 bytes" {tacky::mtproto::dh_keypair $p 3 [string repeat x 255]}
    "a of 16 bytes" {tacky::mtproto::dh_agree $p [string repeat x 16] [dict get $dh gb]}
    "a key of 32 bytes" {tacky::mtproto::seal [string repeat k 32] 0 tl}
    "x = 4" {tacky::mtproto::seal $key 4 tl}
    "x = 1 to open" {tacky::mtproto::open $key 1 $mk $ct}
    "a message key of 15 bytes" {tacky::mtproto::open $key 0 [string range $mk 1 end] $ct}
    "an IGE key of 16 bytes" {tacky::mtproto::ige_new [string repeat k 16] [string repeat i 32] encrypt}
    "a file iv of 16 bytes" {tacky::mtproto::file_fingerprint [string repeat k 32] [string repeat i 16]}
    "a fingerprint of a short key" {tacky::mtproto::key_fingerprint abc}
} {
    check "mtproto: $what is an ARG error" {[lindex [mtp::err $script] 1] eq "ARG"}
}
# One value as both a byte argument and the integer after it: 256 bytes
# that also read as an integer ("0...03" is 3, "0...0" is 0). The integer is
# read first, so the bytes are taken from the value after its last
# conversion; before, the conversion freed the byte array under the pointer.
set v3 [binary format a* "[string repeat 0 255]3"]
check "mtproto: dh_check on one value for p and g refuses that p cleanly" \
    {[lindex [mtp::err {tacky::mtproto::dh_check $v3 $v3}] 1] eq "CRYPTO"}
set v3 [binary format a* "[string repeat 0 255]3"]
check "mtproto: dh_keypair on one value for p and g refuses that p cleanly" \
    {[lindex [mtp::err {tacky::mtproto::dh_keypair $v3 $v3 [string repeat x 256]}] 1] eq "CRYPTO"}
set zeros [string repeat 0 256]
set v0 [binary format a* $zeros]
set sealed [tacky::mtproto::seal $v0 $v0 "a TL object"]
check "mtproto: seal on one value for key and x seals under that key, side 0" \
    {[tacky::mtproto::open $zeros 0 [string range $sealed 0 15] [string range $sealed 16 end]] eq "a TL object"}
set v0 [binary format a* $zeros]
check "mtproto: open on one value for key and x opens it" \
    {[tacky::mtproto::open $v0 $v0 [string range $sealed 0 15] [string range $sealed 16 end]] eq "a TL object"}

check "mtproto: dh_check takes two or three arguments" {[string match "wrong # args*" [lindex [mtp::err {tacky::mtproto::dh_check $p}] 2]]}

if {$fails} {
    puts "FAILED: $fails check(s)"
    exit 1
}
puts "ok: all checks passed"
