# Worker N's findings of the performance audit of 2026-11-22 that the Tcl
# bindings reach, counted or answered rather than timed (ROBOTS.md). Most of
# N's fixes are below the bindings and their regression tests sit beside the
# Rust (tacky-omemo/tests/record_writes.rs, tacky-core's net::tls and
# stream::srv tests); these hold what a Tcl caller sees: the hashcash
# solver's answers under a prefix hashed once (N08). bench_perf_n.tcl times
# the paths.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::crypto

namespace eval ::pn {
    variable dir [file join [pwd] _perf_n_[pid]]
    proc put {path bytes} { set f [open $path wb]; puts -nonewline $f $bytes; close $f }
    proc get {path} { set f [open $path rb]; set b [read $f]; close $f; return $b }
}
file mkdir $::pn::dir

# N08
test perf-n08-hashcash-under-a-long-prefix-answers-as-hashing-it-whole \
    {hashcash_solve under prefixes about SHA-256's block and padding edges and of 3071 bytes finds the first counter whose digest of prefix and counter, hashed whole, ends in the suffix} \
    -body {
        set out {}
        foreach plen {54 55 56 63 64 65 3071} {
            set prefix [string range [string repeat "conference.example.org/" 200] 0 [expr {$plen - 1}]]
            set c [tacky::crypto::hashcash_solve $prefix 5a 0 100000]
            # The first such counter: every one before it misses.
            set first 1
            for {set i 0} {$i < $c} {incr i} {
                if {[string match *5a [binary encode hex [tacky::crypto::digest sha-256 $prefix$i]]]} { set first 0; break }
            }
            lappend out [expr {$first && [string match *5a [binary encode hex [tacky::crypto::digest sha-256 $prefix$c]]]}]
        }
        set out
    } -result {1 1 1 1 1 1 1}

file delete -force $::pn::dir
cleanupTests
