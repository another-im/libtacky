# Stream management (tacky/xmpp/session/sm.tcl) under sm_fuzz.tcl's
# simulated server: the seeds that once had findings have none. A failure
# names each seed and its findings; `tclsh9.0 tests/client/sm_fuzz.tcl
# -seed N -v 1` replays it with its event log.
#
# answered-never-acked is left out: a fresh session does not replay a
# request whose answer came (FreshReplay), and nothing reports it `acked`
# either; acking it at the fresh Ready puts its ack ahead of earlier
# stanzas the fresh session replays (acked-order). Open (2026-11-11).
package require tcltest
namespace import ::tcltest::*

set ::FUZZ_LIB 1
source [file join [file dirname [info script]] sm_fuzz.tcl]

namespace eval ::smFuzz {}

# The seeds of $seeds with findings under $opts, each with its findings.
proc ::smFuzz::findings {seeds {opts {}}} {
    set out {}
    foreach seed $seeds {
        set f [lsearch -all -inline -not -index 0 [sim::seed $seed 300 $opts] answered-never-acked]
        if {[llength $f]} { lappend out $seed [lrange $f 0 3] }
    }
    return $out
}

# A <failed h/> the link died behind, before the fresh session it led to
# was bound: the next dial's fresh session wrote again what the h had
# confirmed (Reset dropped failed_h).
test sm-fuzz-a-failed-h-outlives-the-dial {the seeds that resent what a <failed h/> confirmed have no findings} -body {
    ::smFuzz::findings {12 185 283 302 847}
} -result {}

# A resume took delivered_h back to what was durable while the host, still
# on the old stream's stanzas, reported counts above it; the fresh session
# that followed started at delivered_h, and its <a/> covered its first
# stanzas with those old numbers before the host had them: lost.
test sm-fuzz-a-fresh-count-starts-past-the-hosts {the seeds whose fresh session acked stanzas the host never had have no findings} -body {
    ::smFuzz::findings {36 115 365 369 521}
} -result {}

# XEP-0198 §4: h wraps from 2^32-1 back to zero. Each fresh session's
# outbound count starts a few stanzas short of 2^32 (sm_fuzz.tcl -wrap
# out), so acks, resumes and <failed h/> all run through the wrap. (-wrap
# both, the inbound count too, is not here: a session that has received
# 2^31 stanzas reads as a host behind and acks nothing more, see
# SessionDurable; no real session gets there.)
test sm-fuzz-the-outbound-count-wraps {seeds run with the outbound count through 2^32 have no findings} -body {
    ::smFuzz::findings [lseq 1 40] {-wrap out}
} -result {}

cleanupTests
