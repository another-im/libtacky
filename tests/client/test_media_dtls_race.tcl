# libdatachannel's lock of the DTLS input BIO (a patch of tacky-media's until
# upstream's 0.24.4 had it), through the real datachannel backend: pairs of data pcs in this process, connected over the loopback
# at once, so each side's DTLS start() and the peer's first flight meet as
# they do in a group call's mesh. Unpatched, libdatachannel wrote the peer's
# record into the SSL's input BIO while start() was reading it, and about one
# handshake in ten failed at once ("Handshake failed: fatal I/O error"); every
# pair must now connect.
#
# The same pairs run over webrtc on a webrtc build, where libwebrtc's DTLS
# is the one met at once. Skipped, not failed, under the `nativeMedia`
# constraint (tests/client/helpers.tcl) on a build with no native backend.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::media
package require tacky::media::native


namespace eval ::dr {
    variable PAIRS 64
    variable State
    array set State {}
}

# Every event of pc $h: descriptions and candidates go to its partner, the
# connection state is kept. The partner answers an offer itself where the
# backend does not (autoAnswer 0: webrtc), as backend does.
proc ::dr::event {h other ev} {
    variable State
    switch -- [dict get $ev type] {
        localDescription {
            set type [dict get $ev sdpType]
            ::tacky::media setRemoteDescription $other -sdp [dict get $ev sdp] -type $type
            if {$type eq "offer" && ![::tacky::media capability autoAnswer]} {
                ::tacky::media setLocalDescription $other -type answer
            }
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
    -constraints nativeMedia -setup {
        set ::dr_was [::tacky::media backend]
        ::tacky::media close
        tacky_media_reopen
        set ::dr_bind [expr {[info exists ::tacky::media::native::BindAddress] ? $::tacky::media::native::BindAddress : ""}]
        set ::tacky::media::native::BindAddress 127.0.0.1
        array unset ::dr::State
    } -cleanup {
        for {set i 0} {$i < $::dr::PAIRS} {incr i} {
            catch {::tacky::media closePeer dra$i}
            catch {::tacky::media closePeer drb$i}
        }
        set ::tacky::media::native::BindAddress $::dr_bind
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
