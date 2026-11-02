# Many transfers at once on one handle, without stalling the interpreter:
# downloads and uploads of a few MiB each run side by side against the
# plain loopback server (a child process, loopback_server.tcl) and
# tacky-core's TLS test server (a child process too), while a heartbeat
# `after 10` timer measures how long the event loop is ever kept from it.
# Every transfer must end with the right bytes, their progress must
# interleave, a cancel of one must leave the rest alone, and the worst
# stall must stay under WORST_STALL_MS.

source [file join [file dirname [info script]] helpers.tcl]

# The bound on the event loop's worst stall while the transfers run, in ms
# beyond the heartbeat's own 10. Each step of a transfer moves at most a
# CHUNK (64 KiB: one read, one write, one fcopy), which costs well under a
# millisecond in Tcl and rustls on any machine this runs on, so a stall of
# tens of milliseconds can only mean a step that does unbounded work (a
# whole body read or written at once, a blocking call). 50 ms is a frame
# and a half at 30 fps: the "no UI lag" line. The suite runs beside every
# other suite under `make test`, where the scheduler alone can take a
# process off its core for that long, so a run is retried (STALL_TRIES) and
# the best run's worst stall is what is judged: a stall the code causes
# shows in every run.
set WORST_STALL_MS 50
set STALL_TRIES 3
set MIB [expr {1 << 20}]

tls_server_start
set PORT [loopback_port]

# The heartbeat: ::worst is the longest gap between two beats, less the
# 10 ms asked for.
proc beat {} {
    set now [clock milliseconds]
    if {$::lastBeat ne ""} {
        set ::worst [expr {max($::worst, $now - $::lastBeat - 10)}]
    }
    set ::lastBeat $now
    incr ::beats
    set ::beatId [after 10 beat]
}
proc beat_start {} { set ::worst 0; set ::beats 0; set ::lastBeat ""; beat }
proc beat_stop {} { after cancel $::beatId }

# The transfers of one run, as {id spec check}: CHECK is a command prefix
# called with the done dict, answering 1 when the transfer did right.
proc download_check {path n d} {
    expr {[dict get $d status] == 200 && [file size $path] == $n && [slurp $path] eq [pattern_bytes $n]}
}
proc upload_check {n crc d} {
    expr {[dict get $d status] == 200 && [dict get $d body] eq "$n $crc"}
}
proc echo_check {bytes d} {
    expr {[dict get $d status] == 200 && [dict get $d body] eq $bytes}
}
proc plan {tls} {
    set tmp [temporaryDirectory]
    set n [expr {4 * $::MIB}]
    # A trickle (20 KB at 50 KB/s) keeps the run, and the heartbeat, going
    # for some 400 ms beside the big transfers, which take a fraction of it.
    set plan [list [list trickle [list method GET url [loopback_url /drip/20000]] \
        [list echo_check [pattern_bytes 20000]]]]
    foreach {id path} {d1 /bytes d2 /chunked} {
        set out [file join $tmp $id.bin]
        lappend plan [list $id [list method GET url [loopback_url $path/$n] path $out] \
            [list download_check $out $n]]
    }
    set src [spit [file join $tmp u1.bin] [binary_body $n]]
    lappend plan [list u1 [list method PUT url [loopback_url /sink] path $src] \
        [list upload_check $n [zlib crc32 [slurp $src]]]]
    set text [pattern_bytes [expr {3 * $::MIB}]]
    lappend plan [list u2 [list method POST url [loopback_url /sink] body $text type text/plain] \
        [list upload_check [string length $text] [zlib crc32 $text]]]
    if {$tls} {
        foreach {id size} [list d3 $n d4 [expr {3 * $::MIB}]] {
            set out [file join $tmp $id.bin]
            lappend plan [list $id [list method GET url [tls_url /bytes/$size] path $out ca_file $::tlsCert] \
                [list download_check $out $size]]
        }
        # A TLS upload is echoed into memory, which holds a mebibyte at most.
        set echo [pattern_bytes [expr {768 << 10}]]
        set src [spit [file join $tmp u3.bin] $echo]
        lappend plan [list u3 [list method POST url [tls_url /echo] path $src ca_file $::tlsCert] \
            [list echo_check $echo]]
    } else {
        foreach {id path} {d3 /close d4 /bytes} {
            set out [file join $tmp $id.bin]
            lappend plan [list $id [list method GET url [loopback_url $path/$n] path $out] \
                [list download_check $out $n]]
        }
    }
    return $plan
}
# N bytes that are not a pattern a short read could pass for.
proc binary_body {n} {
    set block ""
    for {set i 0} {$i < 4096} {incr i} { append block [binary format cu [expr {($i * 7919 + 13) % 256}]] }
    string range [string repeat $block [expr {$n / 4096 + 1}]] 0 [expr {$n - 1}]
}

# The ids of the progress events in arrival order.
proc progress_ids {} {
    lmap e $::events {
        set ev [lindex $e 1]
        expr {[dict get $ev type] eq "progress" ? [dict get $ev id] : [continue]}
    }
}
# Whether some transfer's progress events are split by another's.
proc interleaved {ids} {
    foreach id [lsort -unique $ids] {
        set at [lsearch -all -exact $ids $id]
        if {[lindex $at end] - [lindex $at 0] + 1 > [llength $at]} { return 1 }
    }
    return 0
}
# How many transfers had reported progress when the first done came. The
# slow one, cancelled at its first progress, is left out: its done (the
# cancel's) was the first done of every run, and on a loaded machine it
# came before a fourth transfer had said anything (3 under way, one run in
# 18 of a -j 32 tree beside another).
proc started_before_first_done {} {
    set seen {}
    foreach e $::events {
        set ev [lindex $e 1]
        if {[dict get $ev id] eq "slow"} continue
        if {[dict get $ev type] eq "done"} break
        if {[dict get $ev id] ni $seen} { lappend seen [dict get $ev id] }
    }
    llength $seen
}

# Cancel transfer `slow` at its first progress, from the handle's command.
proc cancel_slow {handle events} {
    record $handle $events
    foreach ev $events {
        if {[dict get $ev id] eq "slow" && [dict get $ev type] eq "progress" && !$::slowCancelled} {
            set ::slowCancelled 1
            ::tacky::http::cancel $handle slow
        }
    }
}

# One run of PLAN with a slow download cancelled among it -> {worst stall,
# per transfer {id ok}, the slow one's error, interleaved, started}.
proc run_plan {plan} {
    reset_events
    set ::slowCancelled 0
    set h [::tacky::http::open -command cancel_slow]
    beat_start
    ::tacky::http::start $h [list id slow method GET url [loopback_url /drip/$::MIB] \
        path [file join [temporaryDirectory] slow.bin]]
    foreach item $plan {
        lassign $item id spec
        ::tacky::http::start $h [dict merge [list id $id timeout_ms 60000] $spec]
    }
    set ids [lmap item $plan { lindex $item 0 }]
    until {[llength [lmap id [concat $ids slow] { expr {[info exists ::done($id)] ? 1 : [continue]} }]]
        == [llength $ids] + 1} 60000
    beat_stop
    ::tacky::http::close $h
    set results [lmap item $plan {
        lassign $item id spec check
        list $id [expr {[info exists ::done($id)] && [{*}$check $::done($id)]}]
    }]
    set slow [expr {[info exists ::done(slow)] ? [dict get $::done(slow) error] : "no done"}]
    list $::worst $results $slow [interleaved [progress_ids]] [started_before_first_done] $::beats
}

# The best of STALL_TRIES runs: the first whose worst stall is within the
# bound, else the one with the smallest.
proc best_run {tls} {
    set best ""
    set runs 0
    while {$runs < $::STALL_TRIES} {
        incr runs
        set run [run_plan [plan $tls]]
        if {$best eq "" || [lindex $run 0] < [lindex $best 0]} { set best $run }
        if {[lindex $best 0] < $::WORST_STALL_MS} break
    }
    puts "test_http_parallel: worst stall [lindex $best 0] ms over [lindex $best 5] beats\
        ($runs run(s), tls $tls)"
    return $best
}

# A run judged: the stall, each transfer, the cancelled one, progress
# interleaved, at least four transfers under way before the first ended,
# and a heartbeat that beat all along (twenty times at least: the trickle
# alone takes some 400 ms).
proc verdict {run} {
    lassign $run worst results slow interleaved started beats
    list [expr {$worst < $::WORST_STALL_MS ? "within bound" : "stalled $worst ms"}] \
        $results $slow $interleaved [expr {$started >= 4}] [expr {$beats >= 20}]
}

test http-parallel-the-heartbeat-sees-a-stall {the measure works: a callback that blocks for 80 ms shows as a stall of about that} -body {
    beat_start
    after 30 {after 80}
    until {$::beats >= 15} 5000
    beat_stop
    expr {$::worst >= 60 && $::worst < 1000}
} -result 1

test http-parallel-plain {four downloads and two uploads of a few MiB at once over plain http, one more cancelled: right bytes, interleaved progress, no stall} -body {
    verdict [best_run 0]
} -result {{within bound} {{trickle 1} {d1 1} {d2 1} {u1 1} {u2 1} {d3 1} {d4 1}} cancelled 1 1 1}

# The first tacky::core::net::tls::import of a process loads the platform's
# root certificates (about 35 ms, once, inside the C extension): a cost of
# the process's first TLS channel, not of a transfer, so one request is made
# before the heartbeat starts.
proc tls_warm_up {} {
    reset_events
    set h [::tacky::http::open -command record]
    ::tacky::http::start $h [list id warm method GET url [tls_url /hello] ca_file $::tlsCert]
    wait_done warm
    ::tacky::http::close $h
}

test http-parallel-plain-and-tls {plain and TLS downloads and uploads at once, one more cancelled: right bytes, interleaved progress, no stall} -constraints tlsServer -setup {
    tls_warm_up
} -body {
    verdict [best_run 1]
} -result {{within bound} {{trickle 1} {d1 1} {d2 1} {u1 1} {u2 1} {d3 1} {d4 1} {u3 1}} cancelled 1 1 1}

test http-parallel-cancel-leaves-the-rest {cancelling one of several transfers in flight ends that one alone} -setup {
    reset_events
} -body {
    set h [::tacky::http::open -command record]
    foreach id {a b c} {
        ::tacky::http::start $h [list id $id method GET url [loopback_url /drip/20000] \
            path [file join [temporaryDirectory] cancel-$id.bin]]
    }
    until {[llength [progress_ids]] >= 3}
    ::tacky::http::cancel $h b
    set errors [lmap id {a b c} { dict get [wait_done $id 20000] error }]
    ::tacky::http::close $h
    list $errors [expr {[slurp [file join [temporaryDirectory] cancel-a.bin]] eq [pattern_bytes 20000]}] \
        [expr {[slurp [file join [temporaryDirectory] cancel-c.bin]] eq [pattern_bytes 20000]}]
} -result {{{} cancelled {}} 1 1}

test http-no-body-statuses-end-at-the-head {a 204 or 304 without a length ends at its head, though the server keeps the socket open} -setup {
    reset_events
} -body {
    set h [::tacky::http::open -command record]
    ::tacky::http::start $h [list id s204 method GET url [loopback_url /status/204]]
    ::tacky::http::start $h [list id s304 method GET url [loopback_url /status/304] \
        path [file join [temporaryDirectory] s304.bin]]
    set out [lmap id {s204 s304} {
        set d [wait_done $id 3000]
        if {$d eq ""} { list $id "no done" } else { list $id [dict get $d status] [dict get $d error] [dict get $d body] }
    }]
    ::tacky::http::close $h
    set out
} -result {{s204 204 {} {}} {s304 304 {} {}}}

loopback_stop
tls_server_stop
file delete {*}[glob -nocomplain -directory [temporaryDirectory] *.bin]
