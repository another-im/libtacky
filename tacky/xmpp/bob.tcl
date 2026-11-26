# XEP-0231 Bits of Binary as plain procs over node dicts, for any entity
# that sends or serves small blobs by content id: a client (a thumbnail, a
# CAPTCHA it answers) and a component (a QR code in a form) alike. A blob
# is named by the hash of its bytes, cid `ALGO+HEX@bob.xmpp.org`, rides
# inline as <data xmlns='urn:xmpp:bob' cid=.. type=.. max-age=..>BASE64</data>
# in any stanza, and is served to whoever asks for its cid with an
# <iq type='get'><data cid=../></iq>. What a client keeps of others' blobs
# is the client's (its account store); what an entity serves of its own is
# a store here.
#
#   ::tacky::bob::cid BYTES                  -> sha1+HEX@bob.xmpp.org, the cid XEP-0231 names
#   ::tacky::bob::valid CID                  -> 1 when CID has XEP-0231's shape in a hash
#                                               function check can verify, else 0
#   ::tacky::bob::check CID BASE64 MAX       -> the bytes, when BASE64 is strictly base64
#                                               (whitespace aside), at most MAX bytes and
#                                               hashes to CID; an error naming the fault
#   ::tacky::bob::data CID TYPE BYTES ?MAXAGE?  -> the <data/> node (max-age when given)
#   ::tacky::bob::store new ?-max-entries N? ?-max-bytes N?   -> STORE
#   ::tacky::bob::store put STORE TYPE BYTES ?-max-age S?    -> the cid
#   ::tacky::bob::store get STORE CID        -> {type T bytes B max-age S}, {} when not served
#   ::tacky::bob::store drop STORE CID
#   ::tacky::bob::store destroy STORE
#   ::tacky::bob::answer STORE IQ            -> the <data/> to answer IQ (a get naming one
#                                               of STORE's cids) with, "" when it names none
#
# The functions: sha1, the one XEP-0231 names and the one cid writes, is
# tcllib's (package sha1, every build's), and the XEP-0300 ones
# tacky::crypto::digest computes (sha-256, sha-512, sha3-256, sha3-512,
# blake2b-256, blake2b-512) in
# its place. A store serves what was put in it, the newest first kept: past
# -max-entries (64) or -max-bytes (4 MiB) the oldest go. A blob put with
# -max-age S (86400 by default; XEP-0231's advice to a receiver about
# caching) is served for S seconds; one with max-age 0, which a receiver
# must not cache, until it is dropped or pushed out. tacky::crypto is
# loaded on the first hash of a XEP-0300 function, so the package loads
# without it, and a plain sha1 cid never needs it.

namespace eval ::tacky {}
namespace eval ::tacky::bob {
    variable NS urn:xmpp:bob
    variable Algos {sha1 sha-1 sha-256 sha-256 sha-512 sha-512 sha3-256 sha3-256 sha3-512 sha3-512
        blake2b-256 blake2b-256 blake2b-512 blake2b-512}
    variable Stores
    array set Stores {}
    variable Seq 0
}

# The raw digest of BYTES under a cid's function name. sha1, the one
# XEP-0231 itself names, is tcllib's: every build has it, with or without
# the native extension, so a plain cid never needs tacky::crypto. The
# XEP-0300 functions (sha-256 and up) are tacky::crypto::digest's alone,
# loaded on first use so the package loads without the extension.
proc ::tacky::bob::Digest {algo bytes} {
    variable Algos
    if {![dict exists $Algos $algo]} { error "a cid in $algo, which cannot be checked" }
    if {$algo eq "sha1"} {
        package require sha1
        return [::sha1::sha1 -bin -- $bytes]
    }
    package require tacky::crypto
    return [::tacky::crypto::digest [dict get $Algos $algo] $bytes]
}

proc ::tacky::bob::cid {bytes} {
    return "sha1+[binary encode hex [Digest sha1 $bytes]]@bob.xmpp.org"
}

proc ::tacky::bob::valid {cid} {
    variable Algos
    if {![regexp {^([a-z0-9-]+)\+([0-9a-f]+)@bob\.xmpp\.org$} $cid -> algo hex]} { return 0 }
    return [dict exists $Algos $algo]
}

proc ::tacky::bob::check {cid b64 max} {
    if {![regexp {^([a-z0-9-]+)\+([0-9a-f]+)@bob\.xmpp\.org$} $cid -> algo hex]} {
        error "not a XEP-0231 cid"
    }
    set clean [string map {" " "" "\n" "" "\r" "" "\t" ""} $b64]
    # Four base64 characters are three bytes: refused before decoding.
    if {[string length $clean] / 4 * 3 > $max} { error "larger than $max bytes" }
    if {[catch {binary decode base64 -strict $clean} bytes]} { error "not base64" }
    if {[string length $bytes] > $max} { error "larger than $max bytes" }
    if {[binary encode hex [Digest $algo $bytes]] ne $hex} { error "the data does not hash to its cid" }
    return $bytes
}

proc ::tacky::bob::data {cid type bytes {maxAge ""}} {
    variable NS
    set attrs [list -cid $cid -type $type]
    if {$maxAge ne ""} { lappend attrs -max-age $maxAge }
    return [j data -ns $NS {*}$attrs -body [binary encode base64 $bytes]]
}

# -- the store of what an entity serves -----------------------------------------

proc ::tacky::bob::store {verb args} {
    switch -- $verb {
        new     { return [StoreNew {*}$args] }
        put     { return [StorePut {*}$args] }
        get     { return [StoreGet {*}$args] }
        drop    { return [StoreDrop {*}$args] }
        destroy { return [StoreDestroy {*}$args] }
        default { error "bad verb \"$verb\": must be new, put, get, drop or destroy" }
    }
}

proc ::tacky::bob::StoreNew {args} {
    variable Stores
    variable Seq
    set opts [dict merge {-max-entries 64 -max-bytes 4194304} $args]
    foreach k [dict keys $opts] {
        if {$k ni {-max-entries -max-bytes}} { error "bad option \"$k\": must be -max-entries or -max-bytes" }
        set v [dict get $opts $k]
        if {![string is entier -strict $v] || $v < 1} { error "$k must be a positive count: $v" }
    }
    set s bobstore[incr Seq]
    set Stores($s) [dict create opts $opts entries {} bytes 0]
    return $s
}

proc ::tacky::bob::Store {s} {
    variable Stores
    if {![info exists Stores($s)]} { error "no BoB store \"$s\"" }
    return $Stores($s)
}

proc ::tacky::bob::StorePut {s type bytes args} {
    variable Stores
    set st [Store $s]
    set opts [dict merge {-max-age 86400} $args]
    if {[dict keys $opts] ne {-max-age}} { error "bad option: must be -max-age" }
    set age [dict get $opts -max-age]
    if {![string is entier -strict $age] || $age < 0} { error "-max-age must be a count of seconds: $age" }
    if {$type eq ""} { error "a blob needs its MIME type" }
    set c [cid $bytes]
    StoreDrop $s $c
    set st [Store $s]
    set expires [expr {$age > 0 ? [tacky::clock seconds] + $age : 0}]
    dict set st entries $c [dict create type $type bytes $bytes max-age $age expires $expires]
    dict incr st bytes [string length $bytes]
    # The oldest go first, past either cap; the one just put always stays.
    set maxN [dict get $st opts -max-entries]
    set maxB [dict get $st opts -max-bytes]
    while {[dict size [dict get $st entries]] > 1
            && ([dict size [dict get $st entries]] > $maxN || [dict get $st bytes] > $maxB)} {
        set old [lindex [dict keys [dict get $st entries]] 0]
        dict incr st bytes [expr {-[string length [dict get $st entries $old bytes]]}]
        dict unset st entries $old
    }
    set Stores($s) $st
    return $c
}

proc ::tacky::bob::StoreGet {s cid} {
    set st [Store $s]
    if {![dict exists $st entries $cid]} { return {} }
    set e [dict get $st entries $cid]
    if {[dict get $e expires] && [dict get $e expires] <= [tacky::clock seconds]} {
        StoreDrop $s $cid
        return {}
    }
    return [dict remove $e expires]
}

proc ::tacky::bob::StoreDrop {s cid} {
    variable Stores
    set st [Store $s]
    if {![dict exists $st entries $cid]} return
    dict incr st bytes [expr {-[string length [dict get $st entries $cid bytes]]}]
    dict unset st entries $cid
    set Stores($s) $st
    return
}

proc ::tacky::bob::StoreDestroy {s} {
    variable Stores
    unset -nocomplain Stores($s)
    return
}

proc ::tacky::bob::answer {s iq} {
    variable NS
    if {[xsearch $iq -get @type] ne "get"} { return "" }
    set c [xsearch $iq data -ns $NS -get @cid]
    if {$c eq ""} { return "" }
    set e [StoreGet $s $c]
    if {$e eq {}} { return "" }
    return [data $c [dict get $e type] [dict get $e bytes] [dict get $e max-age]]
}
