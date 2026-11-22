# Benchmarks of worker F's findings of the performance audit of 2026-11-22
# (perfbench.tcl): file read ranges, the attachment walk, the chunked
# decoder, the thumbnail cache, the presence ledger, hash checks and the
# JSON dispatcher. Run directly, from tests/client:
#
#   PERF_SIZE=small tclsh9.0 bench_perf_f.tcl
#
# The account's store is a file on disk under a raw key (SQLCipher), as a
# real one is; the big files are sparse files under _build/perf_f/, never a
# memory-backed /tmp.

# What tests/run.tcl gives a suite: the packages of this tree.
set ::pf_here [file dirname [file normalize [info script]]]
set ::pf_root [file dirname [file dirname $::pf_here]]
foreach d [list [file join $::pf_root tacky] \
        {*}[lsort [glob -nocomplain -type d [file join $::pf_root _build ext *]]] \
        $::pf_here [file join $::pf_root tests driver]] {
    lappend auto_path $d
}
cd $::pf_here
source [file join $::pf_here perfbench.tcl]
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::http
package require tacky::core::wire

set ::pf_work [file join $::pf_root _build perf_f [pid]-[clock microseconds]]
file mkdir $::pf_work

# Common: used by more than one finding's case below.

# The client, made once on first use: an account whose store is on disk.
proc pf_client {} {
    if {[info exists ::_client] && $::_client ne ""} { return $::_client }
    set env [tacky_env -mock conn -backend-client [list \
        -host test.example.com -username user -password pass -resource res \
        -store-path [file join $::pf_work store.aps] -rawkey [::tacky::crypto::random 32] \
        -data-dir [file join $::pf_work data]] \
        -extra-setup {set ::_client c}]
    uplevel #0 [dict get $env -setup]
    return $::_client
}

# A sparse file of SIZE bytes, its first MiB not zero.
proc pf_sparse {path size} {
    set fh [open $path wb]
    puts -nonewline $fh [string repeat "0123456789abcdef" 65536]
    chan truncate $fh $size
    close $fh
}

# F01

perf::case F01 "file read -path of a sparse file in 1 MiB ranges, the whole file up to 1000 MB, 64 ranges beyond -- N = file size in MB" \
    {small 20 big 300 insane 3072} {
    set c [pf_client]
    set path [file join $::pf_work read.bin]
    pf_sparse $path [expr {$n << 20}]
    set ranges [expr {$n > 1000 ? 64 : $n}]
} {
    for {set i 0} {$i < $ranges} {incr i} {
        $c file read -path $path -offset [expr {$i << 20}] -length 1048576
    }
} {
    file delete -- $path
}

file delete -force -- $::pf_work
exit 0
