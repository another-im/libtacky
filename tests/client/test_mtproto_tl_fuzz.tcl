# ::tacky::xmpp::mtproto::tl (tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl) under mutation: the
# codec's seeds (every constructor with every field, and whole envelopes
# carrying text, media, a sticker and the re-keying actions) with bytes
# flipped, cut short, lengths edited and words duplicated decode to a dict
# or raise {MTPROTO PARSE}, never anything else, and quickly; then mutated
# envelopes sealed under a chat's key go through `receive`, which never
# raises. The Rust side's libFuzzer target (mtproto, tacky-mtproto) covers open.
# protocols: mtproto
package require tcltest
namespace import ::tcltest::*
package require tacky::crypto
package require tacky::mtproto
package require tacky::xmpp::mtproto

namespace eval ::f {
    variable seeds {}
    variable seed 20261025
}

# A small deterministic generator, so a failure names its iteration.
proc ::f::rand {n} {
    variable seed
    set seed [expr {($seed * 6364136223846793005 + 1442695040888963407) & 0xffffffffffffffff}]
    return [expr {($seed >> 33) % $n}]
}

proc ::f::sample {type} {
    switch -- $type {
        int { return 7 }
        long { return -9000000000 }
        double { return 0.25 }
        string { return "text é" }
        bytes { return [string repeat \xab 300] }
    }
    if {[regexp {^Vector<(.+)>$} $type -> inner]} { return [list [sample $inner] [sample $inner]] }
    foreach n [::tacky::xmpp::mtproto::tl::Names] {
        if {[dict get $::tacky::xmpp::mtproto::tl::C($n) type] eq $type} { return [sampleOf $n] }
    }
}
proc ::f::sampleOf {name} {
    set d [dict create _ $name]
    foreach f [dict get $::tacky::xmpp::mtproto::tl::C($name) fields] {
        lassign $f fname ftype bit
        if {$ftype eq "#"} continue
        if {$ftype eq "true"} { dict set d $fname 1; continue }
        dict set d $fname [sample $ftype]
    }
    return $d
}
proc ::f::layer {msg} {
    ::tacky::xmpp::mtproto::tl::encode [dict create _ decryptedMessageLayer \
        random_bytes [string repeat \x01 15] layer 144 in_seq_no 2 out_seq_no 3 message $msg]
}

foreach n [::tacky::xmpp::mtproto::tl::Names] {
    lappend ::f::seeds [::tacky::xmpp::mtproto::tl::encode [::f::sampleOf $n]]
}
lappend ::f::seeds \
    [::f::layer {_ decryptedMessage random_id 1 ttl 0 message hello reply_to_random_id 5}] \
    [::f::layer [dict create _ decryptedMessage random_id 2 ttl 10 message "" media [dict create \
        _ decryptedMessageMediaDocument thumb [string repeat \xff 40] thumb_w 90 thumb_h 60 \
        mime_type image/jpeg size 123456 key [string repeat k 32] iv [string repeat i 32] \
        attributes [list {_ documentAttributeImageSize w 800 h 600} {_ documentAttributeFilename file_name a.jpg}] \
        caption ""]]] \
    [::f::layer [dict create _ decryptedMessage random_id 3 ttl 0 message "" media [dict create \
        _ decryptedMessageMediaExternalDocument id 5 access_hash 6 date 7 mime_type image/webp size 8 \
        thumb {_ photoCachedSize type s location {_ fileLocation dc_id 2 volume_id 3 local_id 4 secret 5} w 1 h 1 bytes abc} \
        dc_id 2 attributes [list {_ documentAttributeSticker alt x stickerset {_ inputStickerSetShortName short_name p}}]]]] \
    [::f::layer {_ decryptedMessageService random_id 4 action {_ decryptedMessageActionRequestKey exchange_id 9 g_a abc}}] \
    [::f::layer {_ decryptedMessageService random_id 5 action {_ decryptedMessageActionDeleteMessages random_ids {1 2 3}}}]

# One mutation of `b`: a flipped byte, a cut, a length byte set to an edge,
# a 32-bit word set to a large count, a word duplicated or removed.
proc ::f::mutate {b} {
    set n [string length $b]
    if {$n == 0} { return [binary format cu [rand 256]] }
    switch -- [rand 6] {
        0 {
            set i [rand $n]
            return [string replace $b $i $i [binary format cu [expr {[scan [string index $b $i] %c] ^ (1 + [rand 255])}]]]
        }
        1 { return [string range $b 0 [expr {[rand $n] - 1}]] }
        2 {
            set i [rand $n]
            return [string replace $b $i $i [binary format cu [lindex {0 1 253 254 255} [rand 5]]]]
        }
        3 {
            set i [expr {[rand [expr {max(1, $n / 4)}]] * 4}]
            set v [lindex {1025 1024 0x7fffffff 0xffffffff 0x1cb5c415 0x100000} [rand 6]]
            return [string replace $b $i [expr {$i + 3}] [binary format i $v]]
        }
        4 {
            set i [expr {[rand [expr {max(1, $n / 4)}]] * 4}]
            return [string range $b 0 [expr {$i + 3}]][string range $b $i end]
        }
        5 {
            set i [expr {[rand [expr {max(1, $n / 4)}]] * 4}]
            return [string range $b 0 [expr {$i - 1}]][string range $b [expr {$i + 4}] end]
        }
    }
}

test mtproto-tl-fuzz-mutations-decode-or-raise-parse \
    {20,000 mutations of the seeds decode to a dict or raise {MTPROTO PARSE}, nothing else, none of them taking 250 ms; a decoded dict encodes again} -body {
    set other {}
    set parsed 0
    set refused 0
    set slowest 0
    set t0 [clock milliseconds]
    for {set i 0} {$i < 20000} {incr i} {
        set s [lindex $::f::seeds [::f::rand [llength $::f::seeds]]]
        set m [::f::mutate $s]
        if {[::f::rand 4] == 0} { set m [::f::mutate $m] }
        set u0 [clock microseconds]
        set failed [catch {::tacky::xmpp::mtproto::tl::decode $m} r opts]
        set slowest [expr {max($slowest, [clock microseconds] - $u0)}]
        if {$failed} {
            if {[dict get $opts -errorcode] ne {MTPROTO PARSE}} { lappend other $i [dict get $opts -errorcode] $r }
            incr refused
        } else {
            incr parsed
            if {[catch {::tacky::xmpp::mtproto::tl::encode $r} e opts]} { lappend other $i encode $e }
        }
    }
    set ms [expr {[clock milliseconds] - $t0}]
    puts stderr "mtproto TL mutations: 20000 in $ms ms, $parsed decoded, $refused refused, the slowest decode [expr {$slowest / 1000.0}] ms"
    # The bound is on one decode, not on the run: what it guards against is
    # an input the decoder spends long on (a length word it trusted), which a
    # bound on that decode catches, while a bound on the run's wall time
    # failed whenever the machine was busy -- beside `make test`'s other
    # jobs the run took 9.5 s, alone 2 (2026-11-20).
    list [lrange $other 0 5] [expr {$parsed > 1000 && $refused > 1000}] [expr {$slowest < 250000}]
} -result {{} 1 1}

test mtproto-tl-fuzz-receive-never-raises \
    {mutated envelopes sealed under the chat's key, and mutated sealed bytes, go through receive as items, never as an error} -body {
    set p [binary decode hex [join {
        C71CAEB9C6B1C9048E6C522F70F13F73980D40238E3E21C14934D037563D930F
        48198A0AA7C14058229493D22530F4DBFA336F6E0AC925139543AED44CCE7C37
        20FD51F69458705AC68CD4FE6B6B13ABDC9746512969328454F18FAF8C595F64
        2477FE96BB2A941D5BCD1D4AC8CC49880708FA9B378E3C4F3A9060BEE67CF9A4
        A4A695811051907E162753B56B0F6B410DBA74D8A84B2A14B3144E0EF1284754
        FD17ED950D5965B4B9DD46582DB1178D169C6BC465B0D6FF9CA3928FEF5B9AE4
        E418FC15E83EBEA0F87FA9FF5EED70050DED2849F47BF959D956850CE929851F
        0D8115F635B105EE2E4E15D04B2454BF6F4FADF034B10403119CD8E3B92FCC5B
    } ""]]
    set a [::tacky::xmpp::mtproto::create -role creator -p $p -g 3]
    set b [::tacky::xmpp::mtproto::create -role recipient -p $p -g 3]
    lassign [::tacky::xmpp::mtproto::accept $b [dict get $a g_a] 1] b
    lassign [::tacky::xmpp::mtproto::established $a [dict get $b g_a] [dict get $b fp] 1] a
    set key [dict get $a key]
    set fp [binary format w [dict get $a fp]]
    set errors {}
    set kinds {}
    set layers [lrange $::f::seeds end-4 end]
    for {set i 0} {$i < 400} {incr i} {
        set st $b
        if {$i % 2} {
            set data $fp[::tacky::mtproto::seal $key 0 [::f::mutate [lindex $layers [::f::rand 5]]]]
        } else {
            set data [::f::mutate $fp[::tacky::mtproto::seal $key 0 [lindex $layers [::f::rand 5]]]]
        }
        if {[catch {::tacky::xmpp::mtproto::receive $st $data 2} r opts]} {
            lappend errors $i $r
        } else {
            foreach it [lindex $r 1] { dict incr kinds [dict get $it kind] }
        }
    }
    list $errors [expr {[dict exists $kinds dropped] && [llength [dict keys $kinds]] >= 2}]
} -result {{} 1}
