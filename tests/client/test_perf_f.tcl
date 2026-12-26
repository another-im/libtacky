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
    if {[llength $command] == 2} { mock_trace add {*}$command enter $cb } else { trace add execution $command enter $cb }
    try {
        uplevel 1 $script
    } finally {
        if {[llength $command] == 2} { mock_trace remove {*}$command enter $cb } else { trace remove execution $command enter $cb }
    }
    return $::pf_n
}

proc pf_write {path bytes} {
    file mkdir [file dirname $path]
    set fh [open $path wb]
    try { puts -nonewline $fh $bytes } finally { close $fh }
}

set ::pf_dir [file join [::tcltest::temporaryDirectory] tacky_perf_f_[pid]]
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

test perf-f01-a-range-of-a-growing-file-is-never-longer-than-asked \
    {a file that grows between its size read and its read (a recording still being written) answers the length asked, not the rest of the file} \
    -body {
        set path [file join $::pf_dir growing.bin]
        pf_write $path $::pf_bytes
        set ::pf_grown 0
        rename ::file ::pf_realfile
        proc ::file {args} {
            set r [::pf_realfile {*}$args]
            if {[lindex $args 0] eq "size" && !$::pf_grown} {
                set ::pf_grown 1
                set fh [open [lindex $args 1] ab]
                puts -nonewline $fh [string repeat x 500]
                close $fh
            }
            return $r
        }
        try {
            set got [read_file_range $path 900 200]
        } finally {
            rename ::file {}
            rename ::pf_realfile ::file
        }
        list $::pf_grown [string length $got] [expr {$got eq "[string range $::pf_bytes 900 end][string repeat x 100]"}]
    } -result {1 200 1}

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

# F02: the attachment walk

# N messages of the account, each with an OMEMO share of its own whose file
# was never downloaded.
proc pf_store_shares {n} {
    set iv [string repeat i 12]; set key [string repeat k 32]
    set rows {}
    for {set i 0} {$i < $n} {incr i} {
        set url [aesgcm_url https://up.test.example.com/share/f$i.png $iv $key]
        lappend rows [dict create timestamp [expr {$i + 10}] \
            chat_jid peer@test.example.com from_jid peer@test.example.com body "" \
            server_id "" own_id "" raw_xml "" \
            attachments [list [dict create url $url type image name f$i.png size "" mime image/png]]]
    }
    $::_client message messagestore store $rows
}

proc pf_sweep_events {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "file" && [lindex $e 1] eq "<Sweep>"} { lappend out [lrange $e 2 end] }
    }
    return $out
}

test perf-f02-the-seal-walk-reads-the-directory-once-and-steps-through-its-entries \
    {a sealing walk over 600 shares, one with a plaintext file, finds the file without a directory read per share, and looks at no more than 256 shares a step} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        keep_decrypted 1
        pf_drain_sweeps
        set enc [::tacky::omemo::media_encrypt $::png8]
        set url [aesgcm_url https://up.test.example.com/share/kept.png [dict get $enc iv] [dict get $enc key]]
        pf_land $url [dict get $enc ct]
        $::_client message messagestore store [list [dict create timestamp 1 \
            chat_jid peer@test.example.com from_jid peer@test.example.com body "" \
            server_id "" own_id "" raw_xml "" \
            attachments [list [dict create url $url type image name kept.png size "" mime image/png]]]]
        pf_store_shares 600
        set full [$::_client file AttachPath $url]
        set before [expr {[pf_readb $full] eq $::png8}]
        set ::_emitted {}
        set globs [pf_calls {::tacky_file CachedFile} {
            keep_decrypted 0
            pf_drain_sweeps
        }]
        set ev [pf_sweep_events]
        set last [lindex $ev end]
        list plain_before=$before sealed=[expr {[pf_readb $full] eq [dict get $enc ct]}] \
            keyrow=[expr {[$::_client file AttachKeyRow [$::_client file UrlHash $url]] ne {}}] \
            directory_reads=$globs steps=[llength $ev] \
            done=[dict get $last -done]/[dict get $last -total] \
            flag=[[$::_client store] module_get_text [$::_client account_id] file sealed]
    } -result {plain_before=1 sealed=1 keyrow=1 directory_reads=0 steps=3 done=601/601 flag=1}

test perf-f02-an-unseal-walk-still-drops-the-key-row-of-a-file-that-is-gone \
    {unsealing, a key row whose file is gone is dropped and one whose file is there is unsealed, as before the listing} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set shares {}
        foreach name {a.png b.png} {
            set enc [::tacky::omemo::media_encrypt $::png8]
            set url [aesgcm_url https://up.test.example.com/share/$name [dict get $enc iv] [dict get $enc key]]
            pf_land $url [dict get $enc ct]
            lappend shares $url
        }
        lassign $shares gone kept
        file delete -- [$::_client file AttachPath $gone]
        keep_decrypted 1
        pf_drain_sweeps
        list gone_row=[expr {[$::_client file AttachKeyRow [$::_client file UrlHash $gone]] eq {}}] \
            kept_row=[expr {[$::_client file AttachKeyRow [$::_client file UrlHash $kept]] eq {}}] \
            kept_plain=[expr {[pf_readb [$::_client file AttachPath $kept]] eq $::png8}]
    } -result {gone_row=1 kept_row=1 kept_plain=1}

# A Seal that cancels the walk (a mode change relayed while it runs:
# SweepCancel) ends the step there: the queue's length is read again, not
# the one the step began with.
test perf-f02-a-walk-cancelled-by-a-seal-stops-in-that-step \
    {a walk cancelled from inside a Seal seals nothing more, tells no further progress and leaves no step queued} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        keep_decrypted 1
        pf_drain_sweeps
        set urls {}
        foreach name {a.png b.png c.png} ts {1 2 3} {
            set enc [::tacky::omemo::media_encrypt $::png8]
            set url [aesgcm_url https://up.test.example.com/share/$name [dict get $enc iv] [dict get $enc key]]
            pf_land $url [dict get $enc ct]
            $::_client message messagestore store [list [dict create timestamp $ts \
                chat_jid peer@test.example.com from_jid peer@test.example.com body "" \
                server_id "" own_id "" raw_xml "" \
                attachments [list [dict create url $url type image name $name size "" mime image/png]]]]
            lappend urls $url
        }
        pf_store_shares 20
        set ::_emitted {}
        set cancel {apply {{args} { $::_client file SweepCancel }}}
        mock_trace add ::tacky_file Seal leave $cancel
        try {
            set seals [pf_calls {::tacky_file Seal} {
                keep_decrypted 0
                for {set i 0} {$i < 50} {incr i} { update }
            }]
        } finally {
            mock_trace remove ::tacky_file Seal leave $cancel
        }
        set keyed 0
        foreach url $urls {
            if {[$::_client file AttachKeyRow [$::_client file UrlHash $url]] ne {}} { incr keyed }
        }
        list seals=$seals keyed=$keyed events=[llength [pf_sweep_events]] \
            sweeping=[$::_client file Sweeping] \
            flag=[[$::_client store] module_get_text [$::_client account_id] file sealed]
    } -result {seals=1 keyed=1 events=0 sweeping=0 flag=}

# A Seal that starts the walk again (SweepStart: a new queue, its own step
# queued) leaves that step the walk's only one: the step it ran in queues
# none beside it and tells no progress of the walk it no longer has.
test perf-f02-a-walk-restarted-by-a-seal-keeps-one-step-chain \
    {a walk started again from inside a Seal runs one chain of steps, seals each file once and tells one final <Sweep>} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        keep_decrypted 1
        pf_drain_sweeps
        set urls {}
        foreach name {a.png b.png c.png d.png e.png f.png} ts {1 2 3 4 5 6} {
            set enc [::tacky::omemo::media_encrypt $::png8]
            set url [aesgcm_url https://up.test.example.com/share/$name [dict get $enc iv] [dict get $enc key]]
            pf_land $url [dict get $enc ct]
            $::_client message messagestore store [list [dict create timestamp $ts \
                chat_jid peer@test.example.com from_jid peer@test.example.com body "" \
                server_id "" own_id "" raw_xml "" \
                attachments [list [dict create url $url type image name $name size "" mime image/png]]]]
            lappend urls $url
        }
        set ::_emitted {}
        set ::pf_restarted 0
        set ::pf_chains 0
        set restart {apply {{args} {
            if {!$::pf_restarted} {
                set ::pf_restarted 1
                $::_client file SweepStart seal
            }
        }}}
        # Steps queued once a step is through: two after the restart's
        # step when it queued one beside the new walk's.
        set count {apply {{args} {
            set n 0
            foreach id [tacky::clock after info] {
                if {[string match *SweepStep* [lindex [tacky::clock after info $id] 0]]} { incr n }
            }
            if {$n > $::pf_chains} { set ::pf_chains $n }
        }}}
        mock_trace add ::tacky_file Seal leave $restart
        mock_trace add ::tacky_file_sweep SweepStep leave $count
        try {
            set seals [pf_calls {::tacky_file Seal} {
                keep_decrypted 0
                pf_drain_sweeps
            }]
        } finally {
            mock_trace remove ::tacky_file Seal leave $restart
            mock_trace remove ::tacky_file_sweep SweepStep leave $count
        }
        set keyed 0
        foreach url $urls {
            if {[$::_client file AttachKeyRow [$::_client file UrlHash $url]] ne {}} { incr keyed }
        }
        set finals 0
        foreach e [pf_sweep_events] {
            if {[dict get $e -done] == [dict get $e -total]} { incr finals }
        }
        list restarted=$::pf_restarted chains=$::pf_chains seals=$seals keyed=$keyed finals=$finals \
            flag=[[$::_client store] module_get_text [$::_client account_id] file sealed]
    } -result {restarted=1 chains=1 seals=6 keyed=6 finals=1 flag=1}

# F04: the thumbnail cache sorts only to evict

test perf-f04-a-thumbnail-that-fits-sorts-nothing \
    {set_thumbnail under the cache's bound sorts no index; over it the oldest still go first} \
    {*}$file_env -body {
        set sorts [pf_calls lsort {
            for {set i 0} {$i < 20} {incr i} {
                $::_client file set_thumbnail -path /p/$i.png -data [string repeat x 100]
            }
        } {lsort -integer -index 1 *}]
        # Over the bound: the one that makes room goes (all are as old).
        set saved $::tacky_file::FILE_THUMB_CACHE_BYTES
        try {
            set ::tacky_file::FILE_THUMB_CACHE_BYTES 2200
            set evicting [pf_calls lsort {
                $::_client file set_thumbnail -path /p/new.png -data [string repeat y 300]
            } {lsort -integer -index 1 *}]
        } finally {
            set ::tacky_file::FILE_THUMB_CACHE_BYTES $saved
        }
        set kept 0
        for {set i 0} {$i < 20} {incr i} {
            if {[dict get [$::_client file get_thumbnail -path /p/$i.png] data] ne ""} { incr kept }
        }
        list sorts=$sorts evicting=$evicting kept=$kept \
            new=[string length [dict get [$::_client file get_thumbnail -path /p/new.png] data]]
    } -result {sorts=0 evicting=1 kept=19 new=300}

# F06: one digest per function

test perf-f06-a-function-named-twice-is-computed-once \
    {hash_check computes each function once however often a share names it, with the same verdicts, conflicting repeats included} \
    -body {
        set bytes "the bytes"
        set good [binary encode base64 [hash_digest sha-256 $bytes]]
        set bad [binary encode base64 [hash_digest sha-256 other]]
        set calls [pf_calls [namespace which hash_digest] {
            set v1 [hash_check [list [list sha-256 $good] [list sha-256 $good] [list sha-256 $good]] $bytes]
        }]
        list calls=$calls $v1 \
            [hash_check [list [list sha-256 $good] [list sha-256 $bad]] $bytes] \
            [hash_check [list [list sha-256 $bad] [list sha-256 $good]] $bytes] \
            [hash_check [list [list sha-256 $good] [list sha-256 not*base64]] $bytes] \
            [hash_check [list {md5 AAAA} [list sha-256 $good] {md5 BBBB}] $bytes] \
            [hash_check {{md5 AAAA}} $bytes]
    } -result {calls=1 ok mismatch mismatch mismatch ok unknown}

# F05: the presence ledger evicts its oldest without listing it

test perf-f05-a-full-ledger-drops-its-oldest-without-listing-its-keys \
    {past LEDGER_MAX the oldest presence goes, and the ledger's keys are never listed for it} \
    {*}$file_env -body {
        set saved $::tacky_client::LEDGER_MAX
        set ::tacky_client::LEDGER_MAX 3
        try {
            set lists [pf_calls dict {
                foreach r {a b c d e} {
                    $::_client LedgerNote [dict create tag presence ns jabber:client \
                        attrs [dict create from peer@test.example.com/$r] children {} text ""]
                }
            } {dict keys *}]
        } finally {
            set ::tacky_client::LEDGER_MAX $saved
        }
        list keys_listed=$lists [dict keys [set [$::_client info vars Ledger]]]
    } -result {keys_listed=0 {peer@test.example.com/c peer@test.example.com/d peer@test.example.com/e}}

# F10: a frame with no null or surrogate is not read as one string

test perf-f10-a-plain-frame-is-dispatched-without-the-null-and-surrogate-passes \
    {dispatch takes the null and surrogate passes only for a frame whose text could carry one, and dispatches the same} \
    -setup {
        set ::pf_calls_seen {}
        if {[llength [info commands ::tacky::backend]]} {
            rename ::tacky::backend ::pf_saved_backend
        }
        proc ::tacky::backend {args} { lappend ::pf_calls_seen $args }
    } -cleanup {
        rename ::tacky::backend {}
        if {[llength [info commands ::pf_saved_backend]]} {
            rename ::pf_saved_backend ::tacky::backend
        }
    } -body {
        set passes [pf_calls ::tacky::core::wire::unnull {
            ::tacky::core::wire::dispatch {["account","exists",{"acc":"a@b"}]}
        }]
        set passes2 [pf_calls ::tacky::core::wire::unnull {
            ::tacky::core::wire::dispatch {["account","exists",{"acc":"a@b","x":null}]}
            ::tacky::core::wire::dispatch {["account","exists",{"acc":"a\ud800@b"}]}
            ::tacky::core::wire::dispatch {["account","exists",{"acc":"a\uDBFFz@b"}]}
        }]
        list plain=$passes others=$passes2 $::pf_calls_seen
    } -result [list plain=0 others=3 [list {account exists -acc a@b} {account exists -acc a@b} \
        [list account exists -acc a�@b] [list account exists -acc a�z@b]]]

file delete -force -- $::pf_dir
# F11: a sealing walk with nothing cached

test perf-f11-a-seal-walk-with-no-cached-file-does-not-read-the-history \
    {a sealing walk over 600 shares none of whose files is cached reads no row of the history, ends at once and sets the flag; one with a cached file still seals it} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        keep_decrypted 1
        pf_drain_sweeps
        pf_store_shares 600
        set ::_emitted {}
        set reads [pf_calls {::tacky_messagestore omemoAttachmentLists} {
            keep_decrypted 0
            pf_drain_sweeps
        }]
        set ev [pf_sweep_events]
        set out [list history_reads=$reads events=[llength $ev] \
            done=[dict get [lindex $ev end] -done]/[dict get [lindex $ev end] -total] \
            flag=[[$::_client store] module_get_text [$::_client account_id] file sealed]]
        # A cached file: the history is read, the file sealed.
        keep_decrypted 1
        pf_drain_sweeps
        set enc [::tacky::omemo::media_encrypt $::png8]
        set url [aesgcm_url https://up.test.example.com/share/kept.png [dict get $enc iv] [dict get $enc key]]
        pf_land $url [dict get $enc ct]
        $::_client message messagestore store [list [dict create timestamp 1 \
            chat_jid peer@test.example.com from_jid peer@test.example.com body "" \
            server_id "" own_id "" raw_xml "" \
            attachments [list [dict create url $url type image name kept.png size "" mime image/png]]]]
        set full [$::_client file AttachPath $url]
        set reads [pf_calls {::tacky_messagestore omemoAttachmentLists} {
            keep_decrypted 0
            pf_drain_sweeps
        }]
        lappend out history_reads=$reads sealed=[expr {[pf_readb $full] eq [dict get $enc ct]}]
    } -result {history_reads=0 events=1 done=0/0 flag=1 history_reads=1 sealed=1}

cleanupTests
