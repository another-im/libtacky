# A test-only stand-in for tacky::crypto's MTProto 2.0 commands
# (tacky::crypto::mtproto::*, the design's section 3.1, tacky-crypto's
# src/mtproto.rs), so tacky/xmpp/mtproto.tcl's suites run before the binding
# that has them is merged. Installed only when the loaded tacky::crypto has
# no `::tacky::crypto::mtproto::seal`; with the real binding it installs
# nothing, and the suites run on that.
#
# Unlike omemo_v2_standin.tcl this is the real computation, slowly: the
# digests are tacky::crypto's, AES's block function is tcllib's `aes` (ECB,
# one block per call), the IGE chaining, the MTProto 2.0 KDF, the padding,
# the Diffie-Hellman arithmetic and the checks are written out here from the
# formulas. So its output is byte for byte what the binding gives, and a
# vector that passes here passes there. What it does not do: wipe anything,
# run in constant time, or test primality as thoroughly (Miller-Rabin, 24
# rounds, for a prime outside the known-good table).
#
# The commands, names and argument orders as the binding has them:
#
#   dh_check P G ?PEER?   dh_keypair P G RANDOM   dh_agree P A PEER
#   key_fingerprint KEY   seal KEY X TL           open KEY X MSGKEY CT
#   ige_new KEY IV encrypt|decrypt   ige_update H BYTES   ige_free H
#   file_fingerprint KEY IV
#
# Errors: {TACKY tacky::crypto 2 CRYPTO} for a refused value or a message
# that does not open, {TACKY tacky::crypto 1 ARG} for a malformed argument.
package provide tacky::mtprotocryptostandin 0.1
package require tacky::crypto

namespace eval ::tacky::crypto::mtproto::standin {
    variable installed 0
    # SHA-256 of the 256-byte primes taken without the primality tests: the
    # known good prime of core.telegram.org/mtproto/security_guidelines.
    variable KNOWN {}
    # Primes verified in this process.
    variable VERIFIED {}
    variable Seq 0
    variable H
    array set H {}
}

proc ::tacky::crypto::mtproto::standin::needed {} {
    expr {[info commands ::tacky::crypto::mtproto::seal] eq ""}
}

proc ::tacky::crypto::mtproto::standin::Crypto {msg} {
    return -code error -errorcode {TACKY tacky::crypto 2 CRYPTO} $msg
}
proc ::tacky::crypto::mtproto::standin::Arg {msg} {
    return -code error -errorcode {TACKY tacky::crypto 1 ARG} $msg
}

proc ::tacky::crypto::mtproto::standin::ToInt {bytes} {
    if {$bytes eq ""} { return 0 }
    binary scan $bytes H* h
    return [expr {"0x$h" + 0}]
}
proc ::tacky::crypto::mtproto::standin::ToBytes {n len} {
    set h [format %0*llx [expr {$len * 2}] $n]
    if {[string length $h] > $len * 2} { Arg "value longer than $len bytes" }
    return [binary decode hex $h]
}
proc ::tacky::crypto::mtproto::standin::ModExp {b e m} {
    set r 1
    set b [expr {$b % $m}]
    while {$e > 0} {
        if {$e & 1} { set r [expr {($r * $b) % $m}] }
        set e [expr {$e >> 1}]
        set b [expr {($b * $b) % $m}]
    }
    return $r
}
proc ::tacky::crypto::mtproto::standin::RandomBelow {n} {
    set len [expr {([string length [format %llx $n]] + 1) / 2 + 8}]
    return [expr {[ToInt [::tacky::crypto::random $len]] % $n}]
}
proc ::tacky::crypto::mtproto::standin::Probable {n} {
    if {$n < 4} { return [expr {$n == 2 || $n == 3}] }
    if {($n & 1) == 0} { return 0 }
    foreach sp {3 5 7 11 13 17 19 23 29 31 37} {
        if {$n % $sp == 0} { return [expr {$n == $sp}] }
    }
    set d [expr {$n - 1}]
    set s 0
    while {($d & 1) == 0} { set d [expr {$d >> 1}]; incr s }
    for {set i 0} {$i < 24} {incr i} {
        set a [expr {2 + [RandomBelow [expr {$n - 3}]]}]
        set x [ModExp $a $d $n]
        if {$x == 1 || $x == $n - 1} continue
        set ok 0
        for {set r 1} {$r < $s} {incr r} {
            set x [expr {($x * $x) % $n}]
            if {$x == $n - 1} { set ok 1; break }
        }
        if {!$ok} { return 0 }
    }
    return 1
}

proc ::tacky::crypto::mtproto::standin::CheckP {p g} {
    variable KNOWN
    variable VERIFIED
    if {[string length $p] != 256} { Arg "p is 256 bytes" }
    if {![string is integer -strict $g]} { Arg "g is an integer" }
    set n [ToInt $p]
    if {!($n > (1 << 2047) && $n < (1 << 2048))} { Crypto "p is not a safe prime" }
    switch -- $g {
        2 { if {$n % 8 != 7} { Crypto "g 2 needs p mod 8 = 7" } }
        3 { if {$n % 3 != 2} { Crypto "g 3 needs p mod 3 = 2" } }
        4 {}
        5 { if {$n % 5 ni {1 4}} { Crypto "g 5 needs p mod 5 in {1,4}" } }
        6 { if {$n % 24 ni {19 23}} { Crypto "g 6 needs p mod 24 in {19,23}" } }
        7 { if {$n % 7 ni {3 5 6}} { Crypto "g 7 needs p mod 7 in {3,5,6}" } }
        default { Crypto "g $g is not supported" }
    }
    set h [::tacky::crypto::digest sha-256 $p]
    if {$h in $KNOWN || $h in $VERIFIED} { return $n }
    if {![Probable $n] || ![Probable [expr {($n - 1) / 2}]]} { Crypto "p is not a safe prime" }
    lappend VERIFIED $h
    if {[llength $VERIFIED] > 8} { set VERIFIED [lrange $VERIFIED end-7 end] }
    return $n
}
proc ::tacky::crypto::mtproto::standin::CheckPeer {n peer} {
    if {[string length $peer] > 256} { Crypto "peer value out of range" }
    set v [ToInt $peer]
    set lo [expr {1 << (2048 - 64)}]
    if {!($v > 1 && $v < $n - 1 && $v >= $lo && $v <= $n - $lo)} {
        Crypto "peer value out of range"
    }
    return $v
}

proc ::tacky::crypto::mtproto::standin::dh_check {p g {peer ""}} {
    set n [CheckP $p $g]
    if {[llength [info level 0]] == 4} { CheckPeer $n $peer }
    return 1
}
proc ::tacky::crypto::mtproto::standin::dh_keypair {p g random} {
    set n [CheckP $p $g]
    if {[string length $random] != 256} { Arg "random is 256 bytes" }
    set lo [expr {1 << (2048 - 64)}]
    while 1 {
        set a [expr {[ToInt [::tacky::crypto::random 256]] ^ [ToInt $random]}]
        set ga [ModExp $g $a $n]
        if {$ga > 1 && $ga < $n - 1 && $ga >= $lo && $ga <= $n - $lo} break
    }
    list [ToBytes $a 256] [ToBytes $ga 256]
}
proc ::tacky::crypto::mtproto::standin::dh_agree {p a peer} {
    if {[string length $p] != 256} { Arg "p is 256 bytes" }
    if {[string length $a] != 256} { Arg "a is 256 bytes" }
    set n [ToInt $p]
    set v [CheckPeer $n $peer]
    return [ToBytes [ModExp $v [ToInt $a] $n] 256]
}
proc ::tacky::crypto::mtproto::standin::key_fingerprint {key} {
    if {[string length $key] != 256} { Arg "the key is 256 bytes" }
    binary scan [string range [::tacky::crypto::digest sha-1 $key] 12 19] w fp
    return $fp
}
proc ::tacky::crypto::mtproto::standin::file_fingerprint {key iv} {
    if {[string length $key] != 32 || [string length $iv] != 32} { Arg "key and iv are 32 bytes" }
    package require md5 2
    set d [md5::md5 -- $key$iv]
    binary scan $d ii a b
    return [expr {$a ^ $b}]
}

# AES-256-IGE over tcllib's block function: iv = c_0 || p_0, each 16 bytes.
proc ::tacky::crypto::mtproto::standin::Xor16 {a b} {
    binary scan $a WW a1 a2
    binary scan $b WW b1 b2
    binary format WW [expr {$a1 ^ $b1}] [expr {$a2 ^ $b2}]
}
proc ::tacky::crypto::mtproto::standin::IgeRun {hVar data} {
    upvar 1 $hVar h
    package require aes
    set len [string length $data]
    if {$len % 16} { Arg "length is a multiple of 16" }
    set k [dict get $h aes]
    set cprev [dict get $h c]
    set pprev [dict get $h p]
    set out {}
    for {set i 0} {$i < $len} {incr i 16} {
        set blk [string range $data $i [expr {$i + 15}]]
        if {[dict get $h encrypt]} {
            set c [Xor16 [aes::Encrypt $k [Xor16 $blk $cprev]] $pprev]
            set pprev $blk
            set cprev $c
            append out $c
        } else {
            set p [Xor16 [aes::Decrypt $k [Xor16 $blk $pprev]] $cprev]
            set cprev $blk
            set pprev $p
            append out $p
        }
    }
    dict set h c $cprev
    dict set h p $pprev
    return $out
}
proc ::tacky::crypto::mtproto::standin::IgeOnce {key iv encrypt data} {
    package require aes
    set h [dict create aes [aes::Init ecb $key [string repeat \x00 16]] \
        c [string range $iv 0 15] p [string range $iv 16 31] encrypt $encrypt]
    set out [IgeRun h $data]
    aes::Final [dict get $h aes]
    return $out
}
proc ::tacky::crypto::mtproto::standin::ige_new {key iv mode} {
    variable Seq
    variable H
    package require aes
    if {[string length $key] != 32 || [string length $iv] != 32} { Arg "key and iv are 32 bytes" }
    switch -- $mode { encrypt { set e 1 } decrypt { set e 0 } default { Arg "encrypt or decrypt" } }
    set name ige[incr Seq]
    set H($name) [dict create aes [aes::Init ecb $key [string repeat \x00 16]] \
        c [string range $iv 0 15] p [string range $iv 16 31] encrypt $e]
    return $name
}
proc ::tacky::crypto::mtproto::standin::ige_update {name bytes} {
    variable H
    if {![info exists H($name)]} { Arg "no such cipher $name" }
    set h $H($name)
    set out [IgeRun h $bytes]
    set H($name) $h
    return $out
}
proc ::tacky::crypto::mtproto::standin::ige_free {name} {
    variable H
    if {[info exists H($name)]} {
        aes::Final [dict get $H($name) aes]
        unset H($name)
    }
    return
}

# The MTProto 2.0 KDF (core.telegram.org/api/end-to-end): x 0 for the
# creator's messages, 8 for the other party's.
proc ::tacky::crypto::mtproto::standin::Kdf {key x msgKey} {
    set a [::tacky::crypto::digest sha-256 $msgKey[string range $key $x [expr {$x + 35}]]]
    set b [::tacky::crypto::digest sha-256 [string range $key [expr {40 + $x}] [expr {75 + $x}]]$msgKey]
    set aesKey [string range $a 0 7][string range $b 8 23][string range $a 24 31]
    set aesIv [string range $b 0 7][string range $a 8 23][string range $b 24 31]
    list $aesKey $aesIv
}
proc ::tacky::crypto::mtproto::standin::MsgKey {key x plain} {
    string range [::tacky::crypto::digest sha-256 [string range $key [expr {88 + $x}] [expr {119 + $x}]]$plain] 8 23
}
proc ::tacky::crypto::mtproto::standin::CheckKeyX {key x} {
    if {[string length $key] != 256} { Arg "the key is 256 bytes" }
    if {$x ni {0 8}} { Arg "x is 0 or 8" }
}

proc ::tacky::crypto::mtproto::standin::seal {key x tl} {
    CheckKeyX $key $x
    set plain [binary format i [string length $tl]]$tl
    binary scan [::tacky::crypto::random 1] cu r
    set pad [expr {(16 - [string length $plain] % 16) % 16 + 16 * (1 + $r % 4)}]
    append plain [::tacky::crypto::random $pad]
    set mk [MsgKey $key $x $plain]
    lassign [Kdf $key $x $mk] k iv
    return $mk[IgeOnce $k $iv 1 $plain]
}
proc ::tacky::crypto::mtproto::standin::open {key x msgKey ct} {
    CheckKeyX $key $x
    set n [string length $ct]
    if {[string length $msgKey] != 16 || $n < 16 || $n % 16} { Crypto "message key mismatch" }
    lassign [Kdf $key $x $msgKey] k iv
    set plain [IgeOnce $k $iv 0 $ct]
    set ok [::tacky::crypto::equal [MsgKey $key $x $plain] $msgKey]
    binary scan $plain iu len
    set padLen [expr {$n - 4 - $len}]
    if {!$ok || $len > $n - 4 - 12 || $padLen < 12 || $padLen > 1024} {
        Crypto "message key mismatch"
    }
    return [string range $plain 4 [expr {3 + $len}]]
}

proc ::tacky::crypto::mtproto::standin::install {} {
    variable installed
    variable KNOWN
    if {$installed || ![needed]} { return 0 }
    set KNOWN [list [::tacky::crypto::digest sha-256 [binary decode hex [join {
        C71CAEB9C6B1C9048E6C522F70F13F73980D40238E3E21C14934D037563D930F
        48198A0AA7C14058229493D22530F4DBFA336F6E0AC925139543AED44CCE7C37
        20FD51F69458705AC68CD4FE6B6B13ABDC9746512969328454F18FAF8C595F64
        2477FE96BB2A941D5BCD1D4AC8CC49880708FA9B378E3C4F3A9060BEE67CF9A4
        A4A695811051907E162753B56B0F6B410DBA74D8A84B2A14B3144E0EF1284754
        FD17ED950D5965B4B9DD46582DB1178D169C6BC465B0D6FF9CA3928FEF5B9AE4
        E418FC15E83EBEA0F87FA9FF5EED70050DED2849F47BF959D956850CE929851F
        0D8115F635B105EE2E4E15D04B2454BF6F4FADF034B10403119CD8E3B92FCC5B
    } ""]]]]
    foreach c {dh_check dh_keypair dh_agree key_fingerprint seal open
               ige_new ige_update ige_free file_fingerprint} {
        interp alias {} ::tacky::crypto::mtproto::$c {} ::tacky::crypto::mtproto::standin::$c
    }
    set installed 1
    return 1
}

::tacky::crypto::mtproto::standin::install
