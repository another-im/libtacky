# Benchmarks of worker N's findings of the performance audit of 2026-11-22
# (perfbench.tcl), the native ones reachable through the Tcl bindings: the
# OMEMO session record kept after every unwrap (N01) and the hashcash
# solver (N08). The Rust-level ones (N02 SRV lookups, N04 the TLS input
# queue, N07 the MatrixRTC frame cryptor) are tacky-core/tests/bench_perf_n.rs
# and tacky-matrixrtc/tests/bench_perf_n.rs. Run directly, from tests/client:
#
#   PERF_SIZE=small tclsh9.0 bench_perf_n.tcl
#
# The files are sparse, under _build/perf_n/, never a memory-backed /tmp.

set ::pn_here [file dirname [file normalize [info script]]]
set ::pn_root [file dirname [file dirname $::pn_here]]
foreach d [list [file join $::pn_root tacky] \
        {*}[lsort [glob -nocomplain -type d [file join $::pn_root _build ext *]]] \
        {*}[lsort [glob -nocomplain -type d [file join $::pn_root _build linux ext *]]] \
        $::pn_here] {
    lappend auto_path $d
}
cd $::pn_here
source [file join $::pn_here perfbench.tcl]
package require tacky::crypto
package require tacky::omemo

set ::pn_work [file join $::pn_root _build perf_n [pid]-[clock microseconds]]
file mkdir $::pn_work

namespace eval ::pn {
    proc r {args} { tailcall ::tacky::omemo::ratchet {*}$args }

    # Alice's `n` messages to Bob after Bob's session answered hers: Bob's
    # store and session as bytes, and the messages, oldest first.
    proc conversation {n} {
        set alice [r store new]
        set bob [r store new]
        set b [r store bundle $bob]
        set a [r session initiate $alice -identity [dict get $b identity] \
            -signed_prekey [dict get $b signed_prekey] -prekey [lindex [dict get $b prekeys] 0]]
        set first [r session encrypt_key $a $alice first]
        set acc [r session accept $bob [dict get $first bytes]]
        set bs [dict get $acc session]
        set reply [r session encrypt_key $bs $bob reply]
        r session decrypt_key $a $alice [dict get $reply bytes] 0
        set msgs {}
        for {set i 0} {$i < $n} {incr i} {
            lappend msgs [dict get [r session encrypt_key $a $alice [binary format I $i]] bytes]
        }
        list [r store to_bytes $bob] [r session to_bytes $bs] $msgs
    }
}

# N01
# An archive of N messages read newest first, as a catch-up page is:
# the newest derives and keeps every key before it, each older one opens
# from those, and the host keeps the session's record after every unwrap
# (to_bytes, which the binding asks twice: the length, then the bytes).
# MAX_SKIP is 2000, so the insane size is the protocol's ceiling.
perf::case N01 {OMEMO session: an archive read newest first, the session record kept after each unwrap -- N = messages in the archive (the newest skips N-1 keys, 1000 kept at most)} \
    {small 100 big 1000 insane 2000} {
    lassign [::pn::conversation $n] storeBytes sessionBytes msgs
    set st [::pn::r store from_bytes $storeBytes]
} {
    set s [::pn::r session from_bytes $sessionBytes]
    foreach m [lreverse $msgs] {
        catch {::pn::r session decrypt_key $s $st $m 0}
        ::pn::r session to_bytes $s
    }
    ::pn::r session free $s
} {
    ::pn::r store free $st
}

# N08
# N tries of the hashcash solver for a suffix no try matches, under a
# prefix of 3071 bytes (the longest hashcash.tcl lets through: 48 SHA-256
# blocks per try before the prefix was hashed once).
perf::case N08 {hashcash_solve for a suffix no try matches, under a 3071-byte prefix -- N = tries} \
    {small 20000 big 200000 insane 2000000} {
    set prefix [string range [string repeat "conference.example.org/" 200] 0 3070]
} {
    catch {::tacky::crypto::hashcash_solve $prefix [string repeat 0 64] 0 $n}
}

file delete -force $::pn_work
