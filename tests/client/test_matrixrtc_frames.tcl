# MatrixRTC's frame encryption end to end, inside one process and with no
# server: two peer connections of the webrtc backend (libtackymedia_webrtc,
# on libwebrtc's dummy audio and synthetic camera) call each other over the
# loopback, and each has a tacky-matrixrtc cryptor set on it through the
# media ABI 1.5 frame hook (tacky::matrixrtc cryptor transform handed to
# tacky::media::rtc set-frame-transform as two integers, as matrixrtc.tcl
# does through tacky::media::e2ee). The sender encrypts under its own key
# ring (participant ""), the receiver decrypts the tracks it bound to the
# sender's identity: with the same key the far side's video decodes, with
# another it never does and the cryptor reports the sender undecryptable.
# The contexts are released once the hooks are cleared.
#
# Skipped, not failed, where the build has no webrtc backend.
# protocols: matrixrtc
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

testConstraint webrtcFrames [expr {[tacky_native_backend] eq "webrtc"
    && ![catch {package require tacky::matrixrtc}]}]

namespace eval ::mf {
    variable Events {}
    variable Peer
    array set Peer {}
}
proc ::mf::rtc {args} { ::tacky::media::rtc::[lindex $args 0] {*}[lrange $args 1 end] }
proc ::mf::cr {args} { ::tacky::matrixrtc::cryptor {*}$args }

proc ::mf::events {pc type} {
    set out {}
    foreach e $::mf::Events {
        if {[lindex $e 0] eq $pc && [lindex $e 1] eq $type} { lappend out [lindex $e 2] }
    }
    return $out
}
# The two pcs hand each other their descriptions and candidates.
proc ::mf::relay {pc type args} {
    lappend ::mf::Events [list $pc $type $args]
    if {![info exists ::mf::Peer($pc)]} return
    lassign $::mf::Peer($pc) h other
    switch -- $type {
        localDescription {
            rtc set-remote-description $h $other -sdp [dict get $args sdp] -type [dict get $args sdpType]
        }
        iceCandidate {
            rtc add-remote-candidate $h $other -candidate [dict get $args candidate] -mid [dict get $args mid]
        }
    }
}
proc ::mf::waitFor {script {ms 20000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![set ok [uplevel 1 [list expr $script]]] && [clock milliseconds] < $end} {
        after 20 {set ::mf::tick 1}
        vwait ::mf::tick
    }
    return $ok
}
proc ::mf::connected {pc} { expr {{state connected} in [events $pc connectionState]} }
proc ::mf::incoming {h} { dict get [rtc test-streams $h b] incoming }

# A call from a (alice: mic and camera, sending) to b (receiving), a's
# cryptor keyed with KEY_A as its own, b's with KEY_B as alice's; both
# cryptors' hooks set before the offer. Returns {h ca cb ctxa ctxb}.
proc ::mf::call {keyA keyB dir} {
    set ::mf::Events {}
    array unset ::mf::Peer
    set h [rtc open -command ::mf::relay -lib $::tacky_webrtc_lib -frame-dir $dir]
    set ::mf::Peer(a) [list $h b]
    set ::mf::Peer(b) [list $h a]
    rtc create-peer $h a -role offerer
    rtc create-peer $h b -role answerer
    set ca [cr new]
    set cb [cr new]
    cr set_key $ca "" 0 $keyA
    cr use $ca 0
    cr set_key $cb alice 0 $keyB
    lassign [cr transform $ca] fna ctxa
    lassign [cr transform $cb] fnb ctxb
    rtc set-frame-transform $h a $fna $ctxa
    rtc set-frame-transform $h b $fnb $ctxb
    rtc set-codec-preference $h a -kind video -codecs {vp8}
    rtc add-track $h a mic -kind audio -direction sendonly
    rtc add-track $h a cam -kind video -direction sendonly
    rtc attach-audio $h a mic
    rtc attach-video-sender $h a cam -device-id test
    rtc set-local-description $h a
    waitFor {[llength [events a localDescription]]}
    rtc set-local-description $h b -type answer
    waitFor {[connected a] && [connected b] && [llength [events b track]] >= 2}
    # b's tracks are alice's: bound before their frames are decoded.
    foreach t [events b track] {
        cr bind_track $cb [dict get $t track] alice
        if {[dict get $t kind] eq "video"} { rtc attach-video-receiver $h b [dict get $t track] }
    }
    list $h $ca $cb $ctxa $ctxb
}

# The hooks off, the contexts released, the cryptors freed, the call closed.
proc ::mf::hangup {h ca cb ctxa ctxb} {
    catch {rtc set-frame-transform $h a 0 0}
    catch {rtc set-frame-transform $h b 0 0}
    cr release $ctxa
    cr release $ctxb
    cr free $ca
    cr free $cb
    rtc close $h
}

test matrixrtc-frames-the-same-key-decodes \
    {a's frames encrypted under its own ring and decrypted by b's cryptor under the same key for alice: b's video decodes, nothing reported undecryptable, and no error} \
    -constraints webrtcFrames -setup {
        set key [string repeat K 32]
        lassign [::mf::call $key $key [makeDirectory mf-same]] h ca cb ctxa ctxb
    } -body {
        ::mf::waitFor {[::mf::incoming $h] >= 10}
        list [expr {[::mf::incoming $h] >= 10}] [::mf::cr events $cb] \
            [llength [::mf::events a error]] [llength [::mf::events b error]]
    } -cleanup {
        ::mf::hangup $h $ca $cb $ctxa $ctxb
        removeDirectory mf-same
    } -result {1 {} 0 0}

test matrixrtc-frames-a-wrong-key-never-decodes \
    {b holding another key for alice decodes none of a's video in five seconds, and its cryptor reports alice's index 0 undecryptable} \
    -constraints webrtcFrames -setup {
        lassign [::mf::call [string repeat K 32] [string repeat W 32] [makeDirectory mf-wrong]] h ca cb ctxa ctxb
    } -body {
        set end [expr {[clock milliseconds] + 5000}]
        set seen {}
        ::mf::waitFor {[clock milliseconds] >= $end || [::mf::incoming $h] > 0} 6000
        foreach e [::mf::cr events $cb] { lappend seen [dict get $e type] [dict get $e participant] [dict get $e index] }
        list [::mf::incoming $h] [lrange $seen 0 2]
    } -cleanup {
        ::mf::hangup $h $ca $cb $ctxa $ctxb
        removeDirectory mf-wrong
    } -result {0 {undecryptable alice 0}}

test matrixrtc-frames-released-after-clearing \
    {once both hooks are cleared the contexts are released and the cryptors freed while the call goes on: frames pass in the clear and b decodes them, and nothing calls the released cryptor} \
    -constraints webrtcFrames -setup {
        set key [string repeat K 32]
        lassign [::mf::call $key $key [makeDirectory mf-rel]] h ca cb ctxa ctxb
    } -body {
        ::mf::waitFor {[::mf::incoming $h] >= 10}
        ::mf::rtc set-frame-transform $h a 0 0
        ::mf::rtc set-frame-transform $h b 0 0
        ::mf::cr release $ctxa
        ::mf::cr release $ctxb
        ::mf::cr free $ca
        ::mf::cr free $cb
        set n [::mf::incoming $h]
        ::mf::waitFor {[::mf::incoming $h] >= $n + 10}
        list [expr {[::mf::incoming $h] >= $n + 10}] [llength [::mf::events a error]] [llength [::mf::events b error]]
    } -cleanup {
        ::mf::rtc close $h
        removeDirectory mf-rel
    } -result {1 0 0}

cleanupTests
