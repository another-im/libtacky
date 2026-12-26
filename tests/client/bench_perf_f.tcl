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

# F02

# A step that throws leaves the walk marked running with no next step: a
# walk that has not moved for a while is reported, not waited on forever.
proc pf_drain_sweeps {c} {
    set still 0
    while {[$c file Sweeping]} {
        update
        if {[incr still] > 1000000} { error "the walk did not finish" }
    }
}

# N shares in the history, one in five with its file on disk and its key
# row (sealed already): a sealing walk over them settles nothing.
perf::case F02 "sealing walk over the history's OMEMO shares, one in five with its file on disk and sealed already -- N = shares in the history (files = N/5)" \
    {small 500 big 10000 insane 100000} {
    set c [pf_client]
    set acc [$c account_id]
    set dir [file join [$c cget -data-dir] attachments]
    file mkdir $dir
    set iv [string repeat i 12]; set key [string repeat k 32]
    set rows {}
    set ops {}
    for {set i 0} {$i < $n} {incr i} {
        set url [aesgcm_url https://up.test.example.com/s$n/f$i.png $iv $key]
        # A second apart: id-less rows of one sender within a second of
        # each other are checked against each other as duplicates, which
        # made the setup quadratic (100,000 rows did not file in 10 min).
        lappend rows [dict create timestamp [expr {$i * 1000000 + 10}] \
            chat_jid peer$n@test.example.com from_jid peer$n@test.example.com body "" \
            server_id "" own_id "" raw_xml "" \
            attachments [list [dict create url $url type image name f$i.png size "" mime image/png]]]
        if {$i % 5 == 0} {
            set hash [$c file UrlHash $url]
            set fh [open [file join $dir $hash.png] wb]; puts -nonewline $fh x; close $fh
            lappend ops [::tacky::core::storage::op_module_put_text $acc attachment_key $hash \
                [list [binary encode base64 $iv] [binary encode base64 $key]]]
        }
        if {[llength $rows] >= 500} {
            $c message messagestore store $rows
            set rows {}
        }
    }
    if {[llength $rows]} { $c message messagestore store $rows }
    [$c store] commit $ops
} {
    $c file SweepStart seal
    pf_drain_sweeps $c
}

# F03

perf::case F03 "chunked decoder over a 64 MiB body fed in 64 KiB reads -- N = chunk size in bytes (smaller is harder: 64 MiB/N chunks)" \
    {small 8192 big 512 insane 16} {
    set chunk [string repeat x $n]
    set line [encoding convertto iso8859-1 [format %x $n]\r\n$chunk\r\n]
    set wire [string repeat $line [expr {(64 << 20) / $n}]]
    append wire [encoding convertto iso8859-1 0\r\n\r\n]
    set reads {}
    for {set i 0} {$i < [string length $wire]} {incr i 65536} {
        lappend reads [string range $wire $i [expr {$i + 65535}]]
    }
    unset wire
} {
    set dec [::tacky::http::DecoderNew chunked]
    set got 0
    foreach r $reads {
        set fed [::tacky::http::DecoderFeed $dec $r 0]
        set dec [dict get $fed decoder]
        incr got [string length [dict get $fed data]]
        if {[dict get $fed end] ne "more"} break
    }
    if {$got != (64 << 20)} { error "decoded $got bytes" }
} {
    unset reads
}

# F04

perf::case F04 "200 set_thumbnail calls of 200 bytes, the cache under its bound -- N = thumbnails already cached" \
    {small 500 big 10000 insane 100000} {
    set c [pf_client]
    set acc [$c account_id]
    set data [string repeat t 200]
    set ops {}
    set now [clock seconds]
    for {set i 0} {$i < $n} {incr i} {
        set hash [$c file UrlHash /t$n/$i.png]
        lappend ops [::tacky::core::storage::op_module_put $acc thumbnail $hash \
                [encoding convertto utf-8 "image/webp 8 8"]\n$data] \
            [::tacky::core::storage::op_module_put_text $acc thumbnail_meta $hash "200 $now"]
    }
    [$c store] commit $ops
    unset ops
    # The index read again with them in it.
    set [$c.file.drawnthumbs info vars ThumbLoaded] 0
    $c file get_thumbnail -path /t$n/0.png
} {
    for {set i 0} {$i < 200} {incr i} {
        $c file set_thumbnail -path /new$n/$i.png -data $data
    }
}

# F05

perf::case F05 "presences of new full JIDs into a presence ledger full at its cap of 5000 -- N = presences fed" \
    {small 1000 big 50000 insane 500000} {
    set c [pf_client]
    for {set i 0} {$i < 5000} {incr i} {
        $c LedgerNote [dict create tag presence ns jabber:client \
            attrs [dict create from fill$i@test.example.com/r] children {} text ""]
    }
    set stanzas [lmap i [lsearch -all [lrepeat $n x] x] {
        dict create tag presence ns jabber:client \
            attrs [dict create from p$n-$i@test.example.com/r] children {} text ""
    }]
} {
    foreach s $stanzas { $c LedgerNote $s }
} {
    unset stanzas
}

# F06

perf::case F06 "hash_file_check of a sparse file whose share names sha-256 twice (offer and checksum) -- N = file size in MB" \
    {small 20 big 300 insane 3072} {
    pf_client
    set path [file join $::pf_work hash.bin]
    pf_sparse $path [expr {$n << 20}]
    set good [binary encode base64 [hash_file_digest sha-256 $path]]
} {
    if {[hash_file_check [list [list sha-256 $good] [list sha-256 $good]] $path] ne "ok"} {
        error "hash check failed"
    }
} {
    file delete -- $path
}

# F10

perf::case F10 "dispatch of setting get frames, 64 MiB of frames in all (64 MiB/N frames) -- N = bytes of the string each frame carries" \
    {small 1024 big 65536 insane 4194304} {
    # Only the dispatcher is measured: the backend answers nothing.
    catch {rename ::tacky::backend {}}
    proc ::tacky::backend {args} {}
    set frame [format {["setting","get",{"key":"%s"}]} [string repeat a $n]]
    set count [expr {(64 << 20) / $n}]
} {
    for {set i 0} {$i < $count} {incr i} {
        ::tacky::core::wire::dispatch $frame
    }
}

# F11

# N shares in the history and no file of any in the cache (a profile whose
# attachments were never fetched, or cleared): the sealing walk a start
# makes until one completes (SealOnce) has nothing to seal. Filed once per
# size; another case's files are moved aside first.
perf::case F11 "sealing walk at a start with no file cached -- N = OMEMO shares in the history" \
    {small 500 big 10000 insane 100000} {
    set c [pf_client]
    set dir [file join [$c cget -data-dir] attachments]
    if {[file exists $dir]} { file rename $dir $dir.aside-[clock microseconds] }
    if {![info exists ::pf_f11($n)]} {
        set iv [string repeat i 12]; set key [string repeat k 32]
        set rows {}
        for {set i 0} {$i < $n} {incr i} {
            set url [aesgcm_url https://up.test.example.com/u$n/f$i.png $iv $key]
            lappend rows [dict create timestamp [expr {$i * 1000000 + 10}] \
                chat_jid peer11-$n@test.example.com from_jid peer11-$n@test.example.com body "" \
                server_id "" own_id "" raw_xml "" \
                attachments [list [dict create url $url type image name f$i.png size "" mime image/png]]]
            if {[llength $rows] >= 500} {
                $c message messagestore store $rows
                set rows {}
            }
        }
        if {[llength $rows]} { $c message messagestore store $rows }
        set ::pf_f11($n) 1
    }
} {
    $c file SweepStart seal
    pf_drain_sweeps $c
}

file delete -force -- $::pf_work
exit 0
