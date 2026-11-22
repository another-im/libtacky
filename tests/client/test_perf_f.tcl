# The costs of the file module's range reads, attachment walk, thumbnail
# cache and hash checks, of the presence ledger and of the JSON dispatcher
# (the performance audit of 2026-11-22, F01..F10): each test pins what the
# inefficiency changed -- how often a command ran -- and that the answers
# stay the same.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

# test_file.tcl's 8x8 PNG: real image bytes, nothing more needed of them.
set ::png8 [binary decode base64 iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC]

set acc user@test.example.com
set file_env [tacky_env -mock conn -account $acc]

# Common: used by more than one finding's tests below.

# How many times COMMAND ran (entered) while SCRIPT ran in the caller,
# counting only the calls whose words match PATTERN when one is given.
proc pf_calls {command script {pattern *}} {
    set ::pf_n 0
    set ::pf_pattern $pattern
    set cb {apply {{cmd op} { if {[string match $::pf_pattern $cmd]} { incr ::pf_n } }}}
    trace add execution $command enter $cb
    try {
        uplevel 1 $script
    } finally {
        trace remove execution $command enter $cb
    }
    return $::pf_n
}

proc pf_write {path bytes} {
    file mkdir [file dirname $path]
    set fh [open $path wb]
    try { puts -nonewline $fh $bytes } finally { close $fh }
}

set ::pf_dir [file join /tmp tacky_perf_f_[pid]]
file mkdir $::pf_dir

proc pf_readb {path} {
    set f [open $path rb]
    try { return [read $f] } finally { close $f }
}

proc keep_decrypted {v} { tacky setting set -key keep_attachments_decrypted -value $v }

proc pf_drain_sweeps {} {
    for {set i 0} {$i < 100000} {incr i} {
        if {![$::_client file Sweeping]} return
        update
    }
    error "sweep did not finish"
}

# A downloaded share landed as OnDownloaded sees one (test_file.tcl `land`).
proc pf_land {url bytes} {
    set id [$::_client file NewTransfer download $url]
    set parsed [aesgcm_parse $url]
    if {$parsed ne ""} {
        lassign $parsed - iv key
        $::_client file SetTransfer $id mediakey $key
        $::_client file SetTransfer $id mediaiv $iv
    }
    set full [$::_client file AttachPath $url]
    $::_client file SetTransfer $id tmpfile $full.part
    pf_write $full.part $bytes
    $::_client file OnDownloaded $id $full t1 {status ok code 200}
}

# F01: a range of a plaintext file is read from its offset

# 1000 bytes, every value of a byte, so a slice is told from any other.
set ::pf_bytes [binary format c* [lmap i [lsearch -all [lrepeat 1000 x] x] {expr {$i & 255}}]]

# The (offset, length) pairs `file read` is asked: inside, at the edges,
# past the end, empty, and the ones it reads as none.
set ::pf_ranges {
    {0 -1} {0 10} {5 1} {990 10} {990 100} {999 1} {1000 5} {5000 1} {0 0} {7 0}
    {-3 4} {x 4} {3 x} {3 -1} {0 1000} {0 1001} {1 99999999999999999999} {99999999999999999999 1}
}

# What `file read` answers for each range: the slices as read whole and cut,
# the way it always answered them.
proc pf_expected {bytes} {
    lmap r $::pf_ranges {
        lassign $r off len
        if {![string is integer -strict $off] || $off < 0} { set off 0 }
        if {[string is integer -strict $len] && $len >= 0} {
            string range $bytes $off [expr {$off + $len - 1}]
        } else {
            string range $bytes $off end
        }
    }
}

test perf-f01-a-range-of-an-own-file-is-read-without-reading-the-file-whole \
    {file read -path with -offset/-length answers the same slices and never reads the whole file for one} \
    {*}$file_env -body {
        set path [file join $::pf_dir own.bin]
        pf_write $path $::pf_bytes
        set got {}
        set whole [pf_calls [namespace which read_file] {
            foreach r $::pf_ranges {
                lassign $r off len
                lappend got [$::_client file read -path $path -offset $off -length $len]
            }
        }]
        set missing [catch {$::_client file read -path [file join $::pf_dir nothing.bin] -offset 3 -length 2} err]
        # One read without a range is still the file whole.
        set all [$::_client file read -path $path]
        list same=[expr {$got eq [pf_expected $::pf_bytes]}] whole_reads=$whole \
            missing=$missing,$err all=[expr {$all eq $::pf_bytes}]
    } -result {same=1 whole_reads=1 {missing=1,file is not on disk} all=1}

test perf-f01-a-range-of-a-plain-cached-download-is-read-without-reading-it-whole \
    {keeping decrypted, file read -url answers the same slices of the plaintext without a whole read per range; a sealed one still answers them} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        keep_decrypted 1
        pf_drain_sweeps
        set enc [::tacky::omemo::media_encrypt $::pf_bytes]
        set url [aesgcm_url https://up.test.example.com/share/range.bin [dict get $enc iv] [dict get $enc key]]
        pf_land $url [dict get $enc ct]
        set plain [expr {[$::_client file AttachKeyRow [$::_client file UrlHash $url]] eq {}}]
        set got {}
        set whole [pf_calls [namespace which read_file] {
            foreach r $::pf_ranges {
                lassign $r off len
                lappend got [$::_client file read -url $url -offset $off -length $len]
            }
        }]
        set res [list plain=$plain same=[expr {$got eq [pf_expected $::pf_bytes]}] whole_reads=$whole]
        # Sealed again (on the first read: Settle): the slices come out of
        # the decrypted bytes alike.
        keep_decrypted 0
        pf_drain_sweeps
        set got {}
        foreach r $::pf_ranges {
            lassign $r off len
            lappend got [$::_client file read -url $url -offset $off -length $len]
        }
        set sealed [expr {[$::_client file AttachKeyRow [$::_client file UrlHash $url]] ne {}}]
        lappend res sealed=$sealed sealed_same=[expr {$got eq [pf_expected $::pf_bytes]}]
    } -result {plain=1 same=1 whole_reads=1 sealed=1 sealed_same=1}

file delete -force -- $::pf_dir
cleanupTests
