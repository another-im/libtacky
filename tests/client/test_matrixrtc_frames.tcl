# MatrixRTC's frame encryption end to end, inside one process and with no
# server: two peer connections of the webrtc backend (libtackymedia_webrtc,
# on libwebrtc's dummy audio and synthetic camera) call each other over the
# loopback, and each has a tacky-matrixrtc cryptor set on it through the
# media ABI 1.6 frame hook (tacky::matrixrtc cryptor transform handed to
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

# The publisher as matrixrtc.tcl makes it (its Publish: our microphone and
# camera on two sendonly tracks), on tacky::media's webrtc backend, its
# frames through our cryptor (own ring, key KEY); the far side b, a pc of
# the same backend standing in for the SFU and a subscriber, takes the
# offer, binds each track it gets in its own cryptor (video to alice, keyed
# KEY; audio to AUDIO_OWNER, keyed KEY_C) and plays the video. Returns
# {ca cb ctxa ctxb}.
namespace eval ::mf::pub { variable Ev {} }
proc ::mf::pub::ev {pc args} {
    set args [lindex $args 0]
    lappend ::mf::pub::Ev [list $pc {*}$args]
    set other [expr {$pc eq "pub" ? "b" : "pub"}]
    switch -- [dict get $args type] {
        localDescription {
            ::tacky::media setRemoteDescription $other -sdp [dict get $args sdp] -type [dict get $args sdpType]
            if {$other eq "b"} { ::tacky::media setLocalDescription b -type answer }
        }
        iceCandidate {
            ::tacky::media addRemoteCandidate $other -candidate [dict get $args candidate] -mid [dict get $args mid]
        }
    }
}
proc ::mf::pub::of {pc type} {
    set out {}
    foreach e $::mf::pub::Ev {
        lassign $e p
        set d [lrange $e 1 end]
        if {$p eq $pc && [dict get $d type] eq $type} { lappend out $d }
    }
    return $out
}
proc ::mf::pub::call {key keyC audioOwner dir} {
    set ::mf::pub::Ev {}
    package require tacky::media::native
    ::tacky::media::native::RegisterWebrtc
    ::tacky::media open webrtc -lib $::tacky_webrtc_lib -frame-dir $dir
    ::tacky::media createPeer pub -command [list ::mf::pub::ev pub] -sfu publisher
    ::tacky::media createPeer b -command [list ::mf::pub::ev b]
    set ca [::mf::cr new]
    set cb [::mf::cr new]
    ::mf::cr set_key $ca "" 0 $key
    ::mf::cr use $ca 0
    ::mf::cr set_key $cb alice 0 $key
    ::mf::cr set_key $cb carol 0 $keyC
    lassign [::mf::cr transform $ca] fna ctxa
    lassign [::mf::cr transform $cb] fnb ctxb
    ::tacky::media setFrameTransform pub -fn $fna -ctx $ctxa
    ::tacky::media setFrameTransform b -fn $fnb -ctx $ctxb
    ::tacky::media setCodecPreference pub -kind video -codecs {vp8}
    ::tacky_matrixrtc::Publish ::tacky::media pub 1 1 {} test
    ::tacky::media setLocalDescription pub -type offer
    ::mf::waitFor {[llength [::mf::pub::of b track]] >= 2
        && {state connected} in [lmap e [::mf::pub::of b connectionState] { dict filter $e key state }]}
    foreach t [::mf::pub::of b track] {
        set owner [expr {[dict get $t kind] eq "video" ? "alice" : $audioOwner}]
        ::mf::cr bind_track $cb [dict get $t track] $owner
        if {[dict get $t kind] eq "video"} { ::tacky::media attachVideoReceiver b [dict get $t track] }
    }
    list $ca $cb $ctxa $ctxb
}
proc ::mf::pub::hangup {ca cb ctxa ctxb} {
    catch {::tacky::media setFrameTransform pub -fn 0}
    catch {::tacky::media setFrameTransform b -fn 0}
    ::mf::cr release $ctxa
    ::mf::cr release $ctxb
    ::mf::cr free $ca
    ::mf::cr free $cb
    ::tacky::media close
}
proc ::mf::pub::incoming {} {
    dict get [::tacky::media::rtc::test-streams $::tacky::media::native::B b] incoming
}

test matrixrtc-frames-the-publisher-sends-our-audio-and-video \
    {matrixrtc.tcl's publisher (Publish: addTrack sendonly and the capture attached) on the webrtc backend sends our camera and our microphone through our cryptor: the far side's video, bound to alice under our key, decodes; its audio, bound to carol under another key, reaches the hook encrypted and is reported undecryptable} \
    -constraints webrtcFrames -setup {
        set key [string repeat K 32]
        lassign [::mf::pub::call $key [string repeat C 32] carol [makeDirectory mf-pub]] ca cb ctxa ctxb
    } -body {
        ::mf::waitFor {[::mf::pub::incoming] >= 10}
        set seen {}
        ::mf::waitFor {[llength [set seen [concat $seen [::mf::cr events $cb]]]] > 0} 5000
        list [expr {[::mf::pub::incoming] >= 10}] \
            [lmap e $seen { list [dict get $e type] [dict get $e participant] }] \
            [lsort [lmap t [::mf::pub::of b track] { dict get $t kind }]] \
            [llength [::mf::pub::of pub error]] [llength [::mf::pub::of b error]]
    } -cleanup {
        ::mf::pub::hangup $ca $cb $ctxa $ctxb
        removeDirectory mf-pub
    } -result {1 {{undecryptable carol}} {audio video} 0 0}

test matrixrtc-frames-the-publishers-audio-decodes-under-our-key \
    {the same publisher's audio, bound to alice under our key on the far side, decodes: nothing reported undecryptable while the video plays} \
    -constraints webrtcFrames -setup {
        set key [string repeat K 32]
        lassign [::mf::pub::call $key [string repeat C 32] alice [makeDirectory mf-pub2]] ca cb ctxa ctxb
    } -body {
        ::mf::waitFor {[::mf::pub::incoming] >= 30}
        list [expr {[::mf::pub::incoming] >= 30}] [::mf::cr events $cb] \
            [llength [::mf::pub::of pub error]] [llength [::mf::pub::of b error]]
    } -cleanup {
        ::mf::pub::hangup $ca $cb $ctxa $ctxb
        removeDirectory mf-pub2
    } -result {1 {} 0 0}

# Camera and screen at the same time (issue #101): the screen on a track
# of its own beside the camera's, added to the publisher that is up as
# livekit.tcl's SetScreenShare adds it (tacky::media addTrack -source
# screen, the capability screenTrack), over the real backend's loopback
# and the real cryptor.
test matrixrtc-frames-the-screen-goes-beside-the-camera-under-our-key \
    {the publisher on the webrtc backend gets the screen's own sendonly track in a new offer while the camera sends: the far side has a third track, whose frames decode under our key as the camera's do (the largest picture received becomes the screen's, 1280 wide, the camera's being 640), nothing undecryptable; the screen taken off again (removeTrack and the next offer) leaves the camera's frames coming and no error on either pc} \
    -constraints webrtcFrames -setup {
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        set key [string repeat K 32]
        lassign [::mf::pub::call $key [string repeat C 32] alice [makeDirectory mf-scr]] ca cb ctxa ctxb
    } -body {
        ::mf::waitFor {[::mf::pub::incoming] >= 10}
        ::mf::waitFor {[dict get [::tacky::media stats b] videoWidthReceived] == 640} 10000
        set out [list [::tacky::media capability screenTrack] [dict get [::tacky::media stats b] videoWidthReceived]]
        ::tacky::media addTrack pub screen -kind video -direction sendonly -source screen
        ::tacky::media attachVideoSender pub screen -device-id screen
        ::tacky::media setLocalDescription pub -type offer
        ::mf::waitFor {[llength [::mf::pub::of b track]] >= 3}
        set t [lindex [::mf::pub::of b track] end]
        ::mf::cr bind_track $cb [dict get $t track] alice
        ::tacky::media attachVideoReceiver b [dict get $t track]
        ::mf::waitFor {[dict get [::tacky::media stats b] videoWidthReceived] == 1280}
        lappend out [dict get $t kind] [dict get [::tacky::media stats b] videoWidthReceived] \
            [dict get [::tacky::media::rtc::test-screen $::tacky::media::native::B] open]
        set answers [llength [::mf::pub::of b localDescription]]
        ::tacky::media removeTrack pub screen
        ::tacky::media setLocalDescription pub -type offer
        ::mf::waitFor {[llength [::mf::pub::of b localDescription]] > $answers}
        set n [::mf::pub::incoming]
        ::mf::waitFor {[::mf::pub::incoming] >= $n + 10}
        lappend out [expr {[::mf::pub::incoming] >= $n + 10}] \
            [dict get [::tacky::media::rtc::test-screen $::tacky::media::native::B] open] [::mf::cr events $cb] \
            [llength [::mf::pub::of pub error]] [llength [::mf::pub::of b error]]
    } -cleanup {
        ::mf::pub::hangup $ca $cb $ctxa $ctxb
        removeDirectory mf-scr
        unset -nocomplain ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN)
    } -result {1 640 video 1280 1 1 0 {} 0 0}

cleanupTests
