# another-rtc's patches/libdatachannel-dtls-bio-lock.patch, through the real another-rtc
# backend: pairs of data pcs in this process, connected over the loopback
# at once, so each side's DTLS start() and the peer's first flight meet as
# they do in a group call's mesh. Unpatched, libdatachannel wrote the peer's
# record into the SSL's input BIO while start() was reading it, and about one
# handshake in ten failed at once ("Handshake failed: fatal I/O error"); every
# pair must now connect.
#
# Skipped, not failed, under the `anotherRtc` constraint (tests/taco/helpers.tcl)
# on a build without the another-rtc extensions: a MEDIA_BACKEND=webrtc build.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tackymedia
package require tackymedia::another_rtc


namespace eval ::dr {
    variable PAIRS 64
    variable State
    array set State {}
}

# Every event of pc $h: descriptions and candidates go to its partner, the
# connection state is kept.
proc ::dr::event {h other ev} {
    variable State
    switch -- [dict get $ev type] {
        localDescription {
            set type [dict get $ev sdpType]
            ::tacky::media setRemoteDescription $other -sdp [dict get $ev sdp] -type $type
        }
        iceCandidate {
            ::tacky::media addRemoteCandidate $other \
                -candidate [dict get $ev candidate] -mid [dict get $ev mid]
        }
        connectionState {
            set s [dict get $ev state]
            if {$s in {connected failed}} { set State($h) $s }
        }
    }
}

proc ::dr::settled {} {
    variable State
    variable PAIRS
    expr {[array size State] == 2 * $PAIRS}
}

test media-dtls-pairs-connected-at-once-all-connect \
    {data pcs connected in pairs, all at once, over the loopback: every DTLS handshake completes} \
    -constraints anotherRtc -setup {
        set ::dr_was [::tacky::media backend]
        ::tacky::media close
        ::tacky::media open another-rtc
        set ::dr_bind [expr {[info exists ::tacky::media::another_rtc::BindAddress] ? $::tacky::media::another_rtc::BindAddress : ""}]
        set ::tacky::media::another_rtc::BindAddress 127.0.0.1
        array unset ::dr::State
    } -cleanup {
        for {set i 0} {$i < $::dr::PAIRS} {incr i} {
            catch {::tacky::media closePeer dra$i}
            catch {::tacky::media closePeer drb$i}
        }
        set ::tacky::media::another_rtc::BindAddress $::dr_bind
        ::tacky::media close
        if {$::dr_was ne ""} { ::tacky::media open $::dr_was }
    } -body {
        for {set i 0} {$i < $::dr::PAIRS} {incr i} {
            ::tacky::media createPeer dra$i -data 1 -command [list ::dr::event dra$i drb$i]
            ::tacky::media createPeer drb$i -data 1 -command [list ::dr::event drb$i dra$i]
        }
        for {set i 0} {$i < $::dr::PAIRS} {incr i} {
            ::tacky::media openDataChannel dra$i
        }
        set deadline [expr {[clock milliseconds] + 20000}]
        while {![::dr::settled] && [clock milliseconds] < $deadline} {
            after 50 {set ::dr_tick 1}
            vwait ::dr_tick
        }
        set failed {}
        foreach {h s} [array get ::dr::State] {
            if {$s ne "connected"} { lappend failed $h }
        }
        list [array size ::dr::State] [lsort $failed]
    } -result [list 128 {}]
