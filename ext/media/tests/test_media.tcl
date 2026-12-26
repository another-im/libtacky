# tacky::media::rtc, the binding of tacky_media.h: every command, the shape of
# every event it delivers, the refusals, and the two ways to an
# implementation -- the libtackymedia it is linked against, and a library
# named by path.
#
#   tclsh9.0 test_media.tcl <dir with tackymedia.so>
#
# deps.mk's test-media runs it with RTCMV_CAMERA=test (rtc-mv's synthetic
# camera: a container has none) and TACKYMEDIA_TESTNULL naming
# libtackymedia_testnull.so, libtackymedia's source linked with rtc-ma's
# null audio backend, which the suites that move audio load with -lib: the
# shipped library opens no device in a container. Without it those are
# skipped. What the implementation does with the calls (the m-lines, the
# fallback, the pacing, the teardown) is proven by tacky-media's own suite;
# this one proves the binding hands it the calls and hands back its events.
package require tcltest 2
namespace import ::tcltest::*
configure -verbose {body error}

lappend auto_path [file normalize [lindex $argv 0]]
package require tacky::media::rtc
# The commands through an ensemble, `rtc open ...`: a plain namespace path
# would lose `open` and `close` to Tcl's own.
namespace eval ::tacky::media::rtc { namespace export *; namespace ensemble create }
interp alias {} rtc {} ::tacky::media::rtc

set TESTNULL [expr {[info exists env(TACKYMEDIA_TESTNULL)] ? $env(TACKYMEDIA_TESTNULL) : ""}]
testConstraint testnull [expr {$TESTNULL ne "" && [file exists $TESTNULL]}]
# libtackymedia_nofd.so: testnull with no poll descriptor (tests/nofd.c),
# which the binding polls from its timer.
set NOFD [expr {[info exists env(TACKYMEDIA_NOFD)] ? $env(TACKYMEDIA_NOFD) : ""}]
testConstraint nofd [expr {$NOFD ne "" && [file exists $NOFD]}]
# libtackymedia_oldabi.so: testnull as an ABI 1.1 library answers
# (tests/oldabi.c): no name for 1.2's dataBackpressure.
set OLDABI [expr {[info exists env(TACKYMEDIA_OLDABI)] ? $env(TACKYMEDIA_OLDABI) : ""}]
testConstraint oldabi [expr {$OLDABI ne "" && [file exists $OLDABI]}]
testConstraint testCamera [expr {[info exists env(RTCMV_CAMERA)] && $env(RTCMV_CAMERA) eq "test"}]
# libtoyxform.so: a toy frame transform as a Tcl extension (tests/toyxform.c),
# its function and context as two integers, as a frame cipher's binding gives them.
set TOYXFORM [expr {[info exists env(TACKYMEDIA_TOYXFORM)] ? $env(TACKYMEDIA_TOYXFORM) : ""}]
testConstraint toyxform [expr {$TOYXFORM ne "" && [file exists $TOYXFORM]}]
if {[testConstraint toyxform]} { load $TOYXFORM Toyxform }
# libtackymedia_webrtc.so, the one implementation with test hooks: this
# build's, when it is a webrtc build (TACKY_WEBRTC_LIB, else dist/).
set WEBRTC [expr {[info exists env(TACKY_WEBRTC_LIB)] ? $env(TACKY_WEBRTC_LIB)
    : [file join [file dirname [file dirname [file dirname [file dirname [file normalize [info script]]]]]] \
        dist libtackymedia_webrtc.so]}]
testConstraint webrtcLib [file exists $WEBRTC]

# -- the events -------------------------------------------------------------

# Every event of every backend, in order: {pc type {key value ...}}.
set Events {}
proc ev {pc type args} {
    lappend ::Events [list $pc $type $args]
}

# The events of $pc of $type, each its key/value list.
proc events {pc type} {
    set out {}
    foreach e $::Events {
        if {[lindex $e 0] eq $pc && [lindex $e 1] eq $type} { lappend out [lindex $e 2] }
    }
    return $out
}

# Run the event loop until $script is true, or $ms passed. Returns the last
# value.
proc waitFor {script {ms 10000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![set ok [uplevel 1 [list expr $script]]] && [clock milliseconds] < $end} {
        after 20 {set ::tick 1}
        vwait ::tick
    }
    return $ok
}

# Two pcs of backend $h that hand each other their descriptions and
# candidates, as two clients' signalling would.
proc wire {h a b} {
    set ::Peer($a) [list $h $b]
    set ::Peer($b) [list $h $a]
}
proc relay {pc type args} {
    ev $pc $type {*}$args
    if {![info exists ::Peer($pc)]} return
    lassign $::Peer($pc) h other
    switch -- $type {
        localDescription {
            rtc set-remote-description $h $other -sdp [dict get $args sdp] -type [dict get $args sdpType]
        }
        iceCandidate {
            rtc add-remote-candidate $h $other -candidate [dict get $args candidate] -mid [dict get $args mid]
        }
    }
}

proc connected {pc} {
    expr {{state connected} in [events $pc connectionState]}
}

proc reset {} {
    set ::Events {}
    array unset ::Peer
}

# Run $body in a tclsh of its own with the package loaded (::NOFD set):
# {0 output} when it exited 0, {1 output} when it failed, crashed or ran
# past its 20 s watchdog. For the cases a use after free would crash.
proc inChild {body} {
    set script [file join [temporaryDirectory] tm-child-[pid]-[incr ::childN].tcl]
    set f [open $script w]
    puts $f [list lappend auto_path {*}$::auto_path]
    puts $f [list set ::NOFD $::NOFD]
    puts $f {package require tacky::media::rtc}
    puts $f {after 20000 {puts watchdog; exit 3}}
    puts $f $body
    close $f
    set rc [catch {exec [info nameofexecutable] $script 2>@1} out]
    file delete $script
    list $rc $out
}

# -- the package ------------------------------------------------------------

test tackymedia-commands {the binding's commands, one per call of the header} -body {
    lsort [lmap c [info commands ::tacky::media::rtc::*] {namespace tail $c}]
} -result [lsort {
    open close status capabilities codecs payload-types enumerate-audio-devices
    enumerate-cameras log-level create-peer close-peer add-track
    set-local-description set-remote-description add-remote-candidate
    open-data-channel send-data buffered-amount close-data attach-audio
    set-audio-device set-audio-volume attach-video-sender attach-video-receiver
    set-video-enabled set-video-device open-preview close-preview stats
    test-camera test-screen test-streams set-frame-transform set-codec-preference
    set-screen-parent set-screen-enabled restart-ice republish-track generate-certificate remove-track
}]

# -- the backend ------------------------------------------------------------

test tackymedia-open-needs-a-command {open without -command is refused} -body {
    rtc open -frame-dir /tmp
} -returnCodes error -match glob -result {wrong # args: should be "*open -command cmd ?-option value ...?"}

test tackymedia-open-unknown-option {an option open does not have is an error} -body {
    rtc open -command ev -event-thread 1
} -returnCodes error -match glob -result {bad option "-event-thread": must be *}

test tackymedia-open-odd-options {options come in pairs} -body {
    rtc open -command
} -returnCodes error -result {options come in -name value pairs}

test tackymedia-status {status names the implementation, its ABI, its pcs and the frame directory} -setup {
    set h [rtc open -command ev -frame-dir /tmp/tm-frames]
} -body {
    rtc status $h
} -cleanup { rtc close $h } -result {abi 1.11 name datachannel peers 0 frameDir /tmp/tm-frames}

test tackymedia-capabilities {every flag of the header, 0 or 1: datachannel's} -setup {
    set h [rtc open -command ev]
} -body {
    rtc capabilities $h
} -cleanup { rtc close $h } -result {audioDevices 1 audioVolume 1 cameras 1 videoDevice 1 videoChannel 1 autoAnswer 1 sdpSanitize 1 trickleIce 1 sharedCapture 1 dataChannel 1 audioCalls 1 videoCalls 1 iceRestart 0 preview 0 dataBackpressure 1 renegotiate 0 screenCapture 0 multiReceive 0 recvonlyOffer 0 sendonly 0 frameTransform 0 simulcast 0 certificate 1 screenTrack 0 restartIce 0}

test tackymedia-capabilities-older-minor {an ABI 1.1 library: the flags 1.1 defines, by its names, and no later one asked for; restartIce, no flag, 0} -constraints oldabi -setup {
    set h [rtc open -lib $OLDABI -command ev]
} -body {
    # (status's abi is what the library's status says: testnull's own.)
    list [dict size [rtc capabilities $h]] [dict exists [rtc capabilities $h] dataBackpressure] \
        [dict get [rtc capabilities $h] preview] [dict get [rtc capabilities $h] restartIce]
} -cleanup { rtc close $h } -result {15 0 0 0}

test tackymedia-sanitize-sdp {-sanitize-sdp 1: the implementation strips, so the caller need not} -setup {
    set h [rtc open -command ev -sanitize-sdp 1]
} -body {
    dict get [rtc capabilities $h] sdpSanitize
} -cleanup { rtc close $h } -result 0

test tackymedia-codecs {the codecs, per kind} -setup {
    set h [rtc open -command ev]
} -body {
    rtc codecs $h
} -cleanup { rtc close $h } -result {audio opus video vp8}

test tackymedia-payload-types {the payload types, channels for audio only} -setup {
    set h [rtc open -command ev]
} -body {
    rtc payload-types $h
} -cleanup { rtc close $h } -result {audio {{id 111 name opus clockrate 48000 channels 2}} video {{id 96 name VP8 clockrate 90000}}}

test tackymedia-enumerate-audio-sides {audio devices: capture and playback, whatever the machine has} -setup {
    set h [rtc open -command ev]
} -body {
    dict keys [rtc enumerate-audio-devices $h]
} -cleanup { rtc close $h } -result {capture playback}

test tackymedia-enumerate-audio-shape {audio devices: each {name id default}} -constraints testnull -setup {
    set h [rtc open -command ev -lib $::TESTNULL]
} -body {
    set d [rtc enumerate-audio-devices $h]
    set keys {}
    foreach side {capture playback} {
        foreach dev [dict get $d $side] { lappend keys [dict keys $dev] }
    }
    list [dict keys $d] [lsort -unique $keys]
} -cleanup { rtc close $h } -result {{capture playback} {{name id default}}}

test tackymedia-enumerate-cameras {the cameras, each {name id facing}: the test camera here} -constraints testCamera -setup {
    set h [rtc open -command ev]
} -body {
    rtc enumerate-cameras $h
} -cleanup { rtc close $h } -result {{name {Test pattern} id test facing 0}}

test tackymedia-close-twice {closing a closed handle is harmless} -body {
    set h [rtc open -command ev]
    rtc close $h
    rtc close $h
} -result {}

test tackymedia-closed-handle {a closed backend's handle is no handle} -body {
    set h [rtc open -command ev]
    rtc close $h
    list [catch {rtc status $h} err] $err $::errorCode
} -match glob -result {1 {no such tacky::media::rtc handle: rtc*} {TACKY tacky::media::rtc -1 BAD_HANDLE}}

test tackymedia-handles-are-separate {two backends at once, each its own} -body {
    set a [rtc open -command ev]
    set b [rtc open -command ev]
    rtc create-peer $a p
    list [expr {$a ne $b}] [dict get [rtc status $a] peers] [dict get [rtc status $b] peers]
} -cleanup { rtc close $a; rtc close $b } -result {1 1 0}

# -- the implementation by path ----------------------------------------------

test tackymedia-lib-no-such-file {-lib naming nothing is refused with the loader's reason} -body {
    list [catch {rtc open -command ev -lib /nonexistent/libtackymedia_none.so} err] $err $::errorCode
} -result {1 {/nonexistent/libtackymedia_none.so: cannot open shared object file: No such file or directory} {TACKY tacky::media::rtc -100 LOAD}}

test tackymedia-lib-not-an-implementation {-lib naming a library without the header's functions is refused by name} -body {
    set lib [lindex [glob [file join [lindex $::argv 0] libdatachannel.so.*]] 0]
    list [catch {rtc open -command ev -lib $lib} err] [string match "*has no tacky_media_abi_version: not an tacky_media.h library" $err] $::errorCode
} -result {1 1 {TACKY tacky::media::rtc -100 LOAD}}

test tackymedia-lib-loads {-lib naming an implementation: it is the one that answers} -constraints testnull -body {
    set h [rtc open -command ev -lib $::TESTNULL]
    set d [rtc enumerate-audio-devices $h]
    list [dict get [rtc status $h] name] [dict get [lindex [dict get $d capture] 0] name] \
        [dict get [lindex [dict get $d playback] 0] name]
} -cleanup { rtc close $h } -result {datachannel {NULL Capture Device} {NULL Playback Device}}

test tackymedia-lib-and-linked-side-by-side {a loaded implementation and the linked one, open at once, each keep their own devices} -constraints testnull -body {
    set t [rtc open -command ev -lib $::TESTNULL]
    set l [rtc open -command ev]
    list [llength [dict get [rtc enumerate-audio-devices $t] capture]] \
        [expr {[dict get [rtc enumerate-audio-devices $l] capture] ne [dict get [rtc enumerate-audio-devices $t] capture]}]
} -cleanup { rtc close $t; rtc close $l } -result {1 1}

# -- peer connections ----------------------------------------------------------

test tackymedia-create-peer-twice {a live pc's id is taken} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    list [catch {rtc create-peer $h p} err] $err $::errorCode
} -cleanup { rtc close $h } -result {1 {create-peer: already exists} {TACKY tacky::media::rtc -5 EXISTS}}

test tackymedia-create-peer-bad-options {options are checked before the implementation sees them} -setup {
    set h [rtc open -command ev]
} -body {
    list [catch {rtc create-peer $h p -role leader} e1] $e1 \
        [catch {rtc create-peer $h p -data maybe} e2] $e2 \
        [catch {rtc create-peer $h p -ice-servers [lrepeat 65 stun:127.0.0.1:3478]} e3] $e3 $::errorCode \
        [dict get [rtc status $h] peers]
} -cleanup { rtc close $h } -result {1 {bad role "leader": must be auto, offerer, or answerer} 1 {expected boolean value but got "maybe"} 1 {create-peer: more than 64 ICE servers: invalid argument} {TACKY tacky::media::rtc -1 INVALID} 0}

test tackymedia-create-peer-every-option {create-peer takes every field of the peer config} -setup {
    set h [rtc open -command ev]
} -body {
    rtc create-peer $h p -ice-servers {stun:127.0.0.1:3478 turn:u:p@127.0.0.1:3478} -data 0 \
        -role offerer -disable-video 1 -bind-address 127.0.0.1
    list [catch {rtc add-track $h p v -kind video} err] $err [dict get [rtc status $h] peers]
} -cleanup { rtc close $h } -result {1 {add-track: not now} 1}

# ice_relay_only (since 1.2.13): a pc with -relay-only 1 and no TURN server
# gathers nothing, so no address of ours reaches an offer, where the same pc
# without it offers its host candidate; a value that is no boolean is refused.
test tackymedia-create-peer-relay-only {-relay-only 1 gathers no host or server-reflexive candidate: with no TURN server the offer carries none} -setup {
    reset
    set h [rtc open -command ev]
    rtc create-peer $h r -bind-address 127.0.0.1 -relay-only 1 -ice-servers {stun:127.0.0.1:3478}
    rtc add-track $h r a -kind audio
    rtc create-peer $h p -bind-address 127.0.0.1 -relay-only 0
    rtc add-track $h p a -kind audio
} -body {
    rtc set-local-description $h r -type offer
    rtc set-local-description $h p -type offer
    waitFor {{state complete} in [events r gatheringState] && {state complete} in [events p gatheringState]}
    set sdp [dict get [lindex [events r localDescription] end] sdp]
    list [llength [events r iceCandidate]] [regexp {a=candidate:} $sdp] \
        [expr {[llength [events p iceCandidate]] > 0}] \
        [catch {rtc create-peer $h q -relay-only maybe} e] $e
} -cleanup { rtc close $h } -result {0 0 1 1 {expected boolean value but got "maybe"}}

test tackymedia-no-such-pc {every pc command refuses an id that is no live pc} -setup {
    set h [rtc open -command ev]
} -body {
    set out {}
    foreach call {
        {rtc close-peer $h nope} {rtc add-track $h nope t} {rtc set-local-description $h nope}
        {rtc set-remote-description $h nope -sdp x -type offer}
        {rtc add-remote-candidate $h nope -candidate x} {rtc open-data-channel $h nope}
        {rtc send-data $h nope x} {rtc buffered-amount $h nope} {rtc close-data $h nope}
        {rtc attach-audio $h nope t} {rtc set-audio-device $h nope -kind capture -id x}
        {rtc set-audio-volume $h nope -kind capture -volume 1} {rtc attach-video-sender $h nope t}
        {rtc attach-video-receiver $h nope t} {rtc set-video-enabled $h nope -on 0}
        {rtc set-video-device $h nope -id x} {rtc stats $h nope} {rtc test-streams $h nope}
        {rtc set-frame-transform $h nope 0 0} {rtc set-codec-preference $h nope -codecs vp8}
    } {
        catch [subst $call] err
        lappend out [list $err [lindex $::errorCode 3]]
    }
    lsort -unique $out
} -cleanup { rtc close $h } -result {{{no such peer connection: nope} CLOSED}}

test tackymedia-close-peer-frees-the-id {a closed pc's id is free at once, and the pc answers nothing} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    rtc close-peer $h p
    list [catch {rtc stats $h p}] [dict get [rtc status $h] peers] [catch {rtc create-peer $h p}]
} -cleanup { rtc close $h } -result {1 0 0}

test tackymedia-stats-abi-1-7 {stats carries ABI 1.7's loss, jitter, round trip and video fields; libtackymedia keeps none of them (-1, and no picture)} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    set st [rtc stats $h p]
    lmap k {rtpPacketsLost rtpRemotePacketsLost jitterMs rttMs videoFramesSent videoFramesReceived
            videoWidthReceived videoHeightReceived videoFpsReceived} {dict get $st $k}
} -cleanup { rtc close $h } -result {-1 -1 -1.0 -1.0 -1 -1 0 0 0.0}

test tackymedia-add-track {add-track: the kinds and directions by name, a name twice taken} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    rtc add-track $h p a -kind audio -direction sendrecv
    rtc add-track $h p v -kind video -direction recvonly
    list [dict get [rtc stats $h p] tracks] \
        [catch {rtc add-track $h p a} e1] $e1 \
        [catch {rtc add-track $h p x -kind data} e2] $e2 \
        [catch {rtc add-track $h p y -direction sideways} e3] $e3
} -cleanup { rtc close $h } -result {2 1 {add-track: already exists} 1 {bad kind "data": must be audio or video} 1 {bad direction "sideways": must be sendrecv, sendonly, recvonly, or inactive}}

test tackymedia-offer-events {an offer: localDescription {sdp sdpType}, then gathering and candidates {candidate mid}} -setup {
    reset
    set h [rtc open -command ev]
    rtc create-peer $h p -bind-address 127.0.0.1
    rtc add-track $h p a -kind audio
} -body {
    rtc set-local-description $h p -type offer
    waitFor {{state complete} in [events p gatheringState]}
    set ld [lindex [events p localDescription] 0]
    set cand [lindex [events p iceCandidate] 0]
    list [dict keys $ld] [dict get $ld sdpType] [string match "v=0*m=audio*" [dict get $ld sdp]] \
        [dict keys $cand] [string match "candidate:*" [dict get $cand candidate]] \
        [lsort -unique [events p gatheringState]] [dict get [rtc stats $h p] signalingState]
} -cleanup { rtc close $h } -result {{sdp sdpType} offer 1 {candidate mid} 1 {{state complete} {state inprogress}} have-local-offer}

test tackymedia-delivered-from-the-loop {events wait for the event loop: none during the call that caused them} -setup {
    reset
    set h [rtc open -command ev]
    rtc create-peer $h p
    rtc add-track $h p a
} -body {
    rtc set-local-description $h p
    set during [llength $::Events]
    waitFor {[llength [events p localDescription]]}
    list $during [llength [events p localDescription]]
} -cleanup { rtc close $h } -result {0 1}

test tackymedia-error-event {an SDP the implementation rejects: error {op reason fatal sdpType}} -setup {
    reset
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    rtc set-remote-description $h p -sdp "this is no sdp" -type offer
    waitFor {[llength [events p error]]}
    set e [lindex [events p error] 0]
    list [dict keys $e] [dict get $e op] [dict get $e fatal] [dict get $e sdpType] [expr {[dict get $e reason] ne ""}]
} -cleanup { rtc close $h } -result {{op reason fatal sdpType} setRemoteDescription 1 offer 1}

test tackymedia-error-candidate-advisory {a candidate the implementation refuses: error op addRemoteCandidate fatal 0} -setup {
    reset
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    rtc add-remote-candidate $h p -candidate "candidate:garbage" -mid audio
    waitFor {[llength [events p error]]}
    set e [lindex [events p error] 0]
    list [dict get $e op] [dict get $e fatal] [dict exists $e kind] [dict exists $e sdpType]
} -cleanup { rtc close $h } -result {addRemoteCandidate 0 0 0}

test tackymedia-error-attach-audio-kind {attach-audio on a track that is not there: error op attachAudio fatal 1} -setup {
    reset
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    rtc attach-audio $h p nosuchtrack
    waitFor {[llength [events p error]]}
    set e [lindex [events p error] 0]
    list [dict get $e op] [dict get $e fatal]
} -cleanup { rtc close $h } -result {attachAudio 1}

test tackymedia-preview-unsupported {open-preview and close-preview: datachannel has no shared camera} -setup {
    set h [rtc open -command ev]
} -body {
    list [catch {rtc open-preview $h self -device-id test} e1] $e1 [lindex $::errorCode 3] \
        [catch {rtc close-preview $h self} e2] $e2
} -cleanup { rtc close $h } -result {1 {open-preview: not supported by this backend} UNSUPPORTED 1 {close-preview: not supported by this backend}}

test tackymedia-audio-before-attach {the audio calls before attach-audio are no-ops} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    rtc set-audio-device $h p -kind capture -id x
    rtc set-audio-volume $h p -kind playback -volume 0.5
    rtc set-video-enabled $h p -on 0
    rtc set-video-device $h p -id x
    list [catch {rtc set-audio-device $h p -kind camera -id x} err] $err \
        [catch {rtc set-audio-volume $h p -volume 0.5} err] $err
} -cleanup { rtc close $h } -result {1 {bad kind "camera": must be capture or playback} 1 {set-audio-volume: invalid argument}}

# -- a call over the loopback ----------------------------------------------------

# Audio both ways on the null backend, video one way from the test camera; a
# speaker that is not there at attach falls back to the default
# (deviceFallback), a microphone that is not there later keeps the one open
# (an advisory error).
test tackymedia-loopback-call {a call between two pcs: every media event's shape, the attach and device calls, the preview's stream ended with the video off and a new one with it on, the stats (libtackymedia measures no audio level: -1)} -constraints {testnull testCamera} -setup {
    reset
    set h [rtc open -command relay -lib $::TESTNULL -frame-dir [makeDirectory tm-frames]]
    wire $h a b
    rtc create-peer $h a -bind-address 127.0.0.1 -role offerer
    rtc create-peer $h b -bind-address 127.0.0.1 -role answerer
} -body {
    rtc add-track $h a mic -kind audio
    rtc add-track $h a cam -kind video -direction sendonly
    rtc attach-audio $h a mic -input-volume 0.8 -output-volume 0.9
    rtc attach-video-sender $h a cam -device-id test
    rtc set-local-description $h a
    waitFor {[connected a] && [connected b] && [llength [events b track]] >= 2} 20000
    set tracks [events b track]
    foreach t $tracks {
        set tr([dict get $t kind]) [dict get $t track]
    }
    rtc attach-audio $h b $tr(audio) -input "" -output no-such-speaker
    rtc attach-video-receiver $h b $tr(video)
    waitFor {[llength [events b videoChannel]] && [llength [events a videoChannel]]}
    rtc set-audio-volume $h a -kind capture -volume 0.5
    rtc set-audio-device $h b -kind capture -id no-such-mic
    rtc set-video-device $h a -id test
    rtc set-video-enabled $h a -on 0
    rtc set-video-enabled $h a -on 1
    waitFor {[llength [events b deviceFallback]] && [llength [events b error]]
             && [llength [events a videoChannel]] == 2}
    set va [lindex [events a videoChannel] 0]
    set vb [lindex [events b videoChannel] 0]
    set sa [rtc stats $h a]
    set sb [rtc stats $h b]
    list [lsort [lmap t $tracks {dict keys $t}]] [lsort [lmap t $tracks {dict get $t kind}]] \
        [dict keys $va] [dict get $va direction] [dict get $va track] [dict get $va channel kind] \
        [lmap v [events a videoChannel] {file exists [dict get $v channel name]}] \
        [dict get $vb direction] [dict get $vb track] [dict keys [dict get $vb channel]] \
        [lindex [events b deviceFallback] 0] \
        [dict get $sa connectionState] [dict get $sa audioCapture] [dict get $sa videoSender] \
        [dict get $sb audioPlayback] [dict get $sb videoReceiver] [dict get $sb tracks] \
        [expr {[dict get $sa localAddress] ne ""}] [dict get $sa rtpPacketsSent] \
        [dict get $sa audioLevelSent] [dict get $sb audioLevelReceived] \
        [llength [events a error]] [lindex [events b error] 0]
} -cleanup { rtc close $h; removeDirectory tm-frames } -match glob -result [list \
    {{track kind mid} {track kind mid}} {audio video} \
    {track direction mid channel} preview cam stream {0 1} \
    incoming * {kind name} \
    {kind playback id no-such-speaker reason *} \
    connected 1 1 1 1 2 1 -1 -1.0 -1.0 0 {op setAudioDevice reason * fatal 0 kind capture}]

# -- the data channel ----------------------------------------------------------

test tackymedia-data-channel {a data pc: dataChannel {state label}, dataLow, dataMessage {bytes} as sent, close} -setup {
    reset
    set h [rtc open -command relay]
    wire $h a b
    rtc create-peer $h a -data 1 -bind-address 127.0.0.1
    rtc create-peer $h b -data 1 -bind-address 127.0.0.1
} -body {
    rtc open-data-channel $h a -label file
    waitFor {{state open label file} in [events a dataChannel] && {state open label file} in [events b dataChannel]} 20000
    set bytes [binary format c* {0 1 2 255 0 128 10 13}]
    rtc send-data $h a $bytes
    rtc send-data $h b "reply"
    waitFor {[llength [events b dataMessage]] && [llength [events a dataMessage]]}
    set amount [rtc buffered-amount $h a]
    rtc close-data $h a
    waitFor {{state closed label file} in [events b dataChannel]}
    list [llength [events a dataLow]] [lindex [events a dataLow] 0] \
        [expr {[dict get [lindex [events b dataMessage] 0] bytes] eq $bytes}] \
        [dict keys [lindex [events b dataMessage] 0]] \
        [dict get [lindex [events a dataMessage] 0] bytes] \
        [string is integer -strict $amount] \
        [expr {{state closed label file} in [events b dataChannel]}] \
        [dict get [rtc stats $h b] dataBytesReceived]
} -cleanup { rtc close $h } -match glob -result {[1-9]* {} 1 bytes reply 1 1 8}

test tackymedia-send-data-refusals {send-data: a pc with no channel refuses, and bytes must be bytes} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
    rtc create-peer $h d -data 1
    rtc open-data-channel $h d
} -body {
    list [catch {rtc send-data $h p x} e1] $e1 [catch {rtc buffered-amount $h p} e2] $e2 \
        [catch {rtc send-data $h d "€"} e3] [string match "*byte*" $e3]
} -cleanup { rtc close $h } -result {1 {send-data: not now} 1 {buffered-amount: not now} 1 1}

# -- closing from inside an event ------------------------------------------------

test tackymedia-close-from-the-callback {a backend closed from its own event: the round stops there, the handle is gone} -setup {
    set ::seen {}
    set h [rtc open -command {apply {{pc type args} {
        lappend ::seen $type
        ::tacky::media::rtc::close $::h
    }}}]
    rtc create-peer $h p -bind-address 127.0.0.1
    rtc add-track $h p a
} -body {
    rtc set-local-description $h p
    waitFor {[llength $::seen]} 5000
    after 300 {set ::tick 1}; vwait ::tick
    list $::seen [catch {rtc status $h}]
} -result {localDescription 1}

test tackymedia-close-from-a-fatal-error-on-the-timer {a timer-polled backend closed from its fatal error event: the handle is gone and no later tick runs against it} -constraints nofd -body {
    # The ordinary "close on fatal 1" over an implementation with no poll
    # descriptor: the round that finished the close freed the backend, and
    # the timer must not be armed again on it (the freed memory is zeroed,
    # so a tick that still ran would crash this child).
    inChild {
        set ::seen {}
        set h [::tacky::media::rtc::open -lib $::NOFD -command {apply {{pc type args} {
            lappend ::seen [list $type [dict get $args fatal]]
            ::tacky::media::rtc::close $::h
        }}}]
        ::tacky::media::rtc::create-peer $h p -bind-address 127.0.0.1
        # Two refusals queued, so the round has a second event after the close.
        ::tacky::media::rtc::set-remote-description $h p -sdp garbage -type offer
        ::tacky::media::rtc::set-remote-description $h p -sdp garbage -type offer
        after 300 {set ::tick 1}; vwait ::tick
        set n [llength $::seen]
        after 200 {set ::tick 1}; vwait ::tick
        puts [list $::seen [catch {::tacky::media::rtc::status $h}] [expr {[llength $::seen] == $n}]]
    }
} -result {0 {{{error 1}} 1 1}}

test tackymedia-close-after-a-nested-loop {a callback that runs update and then closes: no second round inside it, the close lands after the round, no event follows} -body {
    # The callback queues one more event (a refused description) and runs a
    # nested loop while the round still has events to deliver; the backend
    # is closed when the loop returns. A second poll inside the first, or a
    # close finished before the round is over, would deliver the rest of the
    # round to a freed backend (zeroed: this child would crash).
    inChild {
        set ::seen {}
        set h [::tacky::media::rtc::open -command {apply {{pc type args} {
            lappend ::seen $type
            if {[llength $::seen] == 1} {
                ::tacky::media::rtc::set-remote-description $::h p -sdp garbage -type offer
                after 50
                update
                lappend ::seen updated
                ::tacky::media::rtc::close $::h
            }
        }}}]
        ::tacky::media::rtc::create-peer $h p -bind-address 127.0.0.1
        ::tacky::media::rtc::add-track $h p a
        ::tacky::media::rtc::set-local-description $h p
        after 500
        after 500 {set ::tick 1}; vwait ::tick
        puts [list $::seen [catch {::tacky::media::rtc::status $h}]]
    }
} -result {0 {{localDescription updated} 1}}

test tackymedia-create-peer-shared-literal {one literal as -ice-servers and as -data: the URLs survive the boolean's conversion} -setup {
    set h [rtc open -command ev]
} -body {
    # The ICE server list and the boolean are the same object; the URLs are
    # taken from the list after the boolean is read, not before.
    set one [lindex {1 x} 0]
    rtc create-peer $h p -ice-servers $one -data $one -bind-address 127.0.0.1
    dict get [rtc status $h] peers
} -cleanup { rtc close $h } -result 1

test tackymedia-close-peer-from-the-callback {a pc closed from its own event hears no more of itself} -setup {
    set ::seen {}
    set h [rtc open -command {apply {{pc type args} {
        lappend ::seen $type
        ::tacky::media::rtc::close-peer $::h $pc
    }}}]
    rtc create-peer $h p -bind-address 127.0.0.1
    rtc add-track $h p a
} -body {
    rtc set-local-description $h p
    waitFor {[llength $::seen]} 5000
    after 300 {set ::tick 1}; vwait ::tick
    list $::seen [dict get [rtc status $h] peers]
} -cleanup { rtc close $h } -result {localDescription 0}

test tackymedia-callback-error {an event command that fails is a background error, and delivery goes on} -setup {
    set ::bg {}
    set ::wasBg [interp bgerror {}]
    interp bgerror {} {apply {{msg opts} { lappend ::bg $msg }}}
    set ::seen {}
    set h [rtc open -command {apply {{pc type args} {
        lappend ::seen $type
        if {$type eq "localDescription"} { error "the handler broke" }
    }}}]
    rtc create-peer $h p -bind-address 127.0.0.1
    rtc add-track $h p a
} -body {
    rtc set-local-description $h p
    waitFor {"gatheringState" in $::seen} 5000
    list [lindex $::bg 0] [lindex $::seen 0] [expr {"gatheringState" in $::seen}]
} -cleanup { rtc close $h; interp bgerror {} $::wasBg } -result {{the handler broke} localDescription 1}

test tackymedia-interp-deleted {an interpreter deleted with a backend open closes it: no event and no log line runs against it afterwards} -body {
    # The child's event and log commands are aliases of this interpreter's
    # lappend, so whatever would run in the child afterwards shows here.
    set ::childEvents {}
    set ::childLines {}
    interp create child
    interp alias child note {} lappend ::childEvents
    interp alias child noteLog {} lappend ::childLines
    child eval [list set auto_path $::auto_path]
    child eval {
        package require tacky::media::rtc
        ::tacky::media::rtc::log-level debug noteLog
        set h [::tacky::media::rtc::open -command note]
        ::tacky::media::rtc::create-peer $h p -bind-address 127.0.0.1
        ::tacky::media::rtc::add-track $h p a
        ::tacky::media::rtc::set-local-description $h p
    }
    # Both reach the child while it lives...
    waitFor {[llength $::childEvents] && [llength $::childLines]} 5000
    set alive [list [expr {[llength $::childEvents] > 0}] [expr {[llength $::childLines] > 0}]]
    # ...and with more of each on their way (a second pc gathering, its
    # events and lines queued while no loop runs), the child goes.
    child eval {
        ::tacky::media::rtc::create-peer $h q -bind-address 127.0.0.1
        ::tacky::media::rtc::add-track $h q a
        ::tacky::media::rtc::set-local-description $h q
        after 300
    }
    set events [llength $::childEvents]
    set lines [llength $::childLines]
    interp delete child
    after 500 {set ::tick 1}; vwait ::tick
    list {*}$alive [expr {[llength $::childEvents] - $events}] [expr {[llength $::childLines] - $lines}]
} -cleanup { rtc log-level none } -result {1 1 0 0}

# -- the log -----------------------------------------------------------------

test tackymedia-log {log-level: the implementation's lines, each `level line` on this thread; none silences} -body {
    set ::lines {}
    rtc log-level debug {apply {{level line} { lappend ::lines [list $level $line] }}}
    set h [rtc open -command ev]
    rtc create-peer $h p -bind-address 127.0.0.1
    rtc add-track $h p a
    rtc set-local-description $h p
    waitFor {[llength $::lines]} 5000
    rtc log-level none
    set n [llength $::lines]
    rtc create-peer $h q -bind-address 127.0.0.1
    after 300 {set ::tick 1}; vwait ::tick
    list [expr {$n > 0}] [lsort -unique [lmap l $::lines {expr {[lindex $l 0] in {fatal error warning info debug}}}]] \
        [expr {[llength $::lines] == $n}]
} -cleanup { rtc close $h } -result {1 1 1}

test tackymedia-log-exit {a process that exits while the implementation's threads log through the sink exits cleanly} -body {
    # The pc is still gathering, its lines on their way, when exit runs
    # Tcl_Finalize: from then on the sink takes no line, and none is inside
    # a Tcl mutex that Tcl has finalized.
    set script [file join [temporaryDirectory] log_exit.tcl]
    set f [open $script w]
    puts $f [list lappend auto_path {*}$::auto_path]
    puts $f {
        package require tacky::media::rtc
        ::tacky::media::rtc::log-level verbose {apply {{level line} { incr ::n }}}
        set h [::tacky::media::rtc::open -command {apply {{args} {}}}]
        for {set i 0} {$i < 4} {incr i} {
            ::tacky::media::rtc::create-peer $h p$i -bind-address 127.0.0.1
            ::tacky::media::rtc::add-track $h p$i a
            ::tacky::media::rtc::set-local-description $h p$i
        }
        after 50 {set ::tick 1}; vwait ::tick
        exit 0
    }
    close $f
    set out {}
    for {set i 0} {$i < 5} {incr i} {
        lappend out [catch {exec [info nameofexecutable] $script 2>@1} msg]
    }
    file delete $script
    set out
} -result {0 0 0 0 0}

test tackymedia-log-level-every-backend {log-level tells the backend another interpreter opened, not only this one's} -body {
    # This interpreter has no backend; the child's was opened with the log
    # off. Its lines come here once log-level here asks for them.
    set ::lines {}
    interp create child
    child eval [list set auto_path $::auto_path]
    child eval {
        package require tacky::media::rtc
        set h [::tacky::media::rtc::open -command {apply {{args} {}}}]
    }
    rtc log-level debug {apply {{level line} { lappend ::lines $line }}}
    child eval {
        ::tacky::media::rtc::create-peer $h p -bind-address 127.0.0.1
        ::tacky::media::rtc::add-track $h p a
        ::tacky::media::rtc::set-local-description $h p
    }
    waitFor {[llength $::lines]} 5000
    expr {[llength $::lines] > 0}
} -cleanup { rtc log-level none; interp delete child } -result 1

test tackymedia-log-after-a-close {closing the backend that holds the native sink leaves another's lines flowing, and log-level reaches it after} -body {
    # b, opened last, holds the library's one sink; closing it handed the
    # sink to nobody, and log-level afterwards only told a non-owner.
    set ::lines {}
    set a [rtc open -command ev]
    set b [rtc open -command ev]
    rtc log-level debug {apply {{level line} { lappend ::lines $line }}}
    rtc close $b
    rtc create-peer $a p -bind-address 127.0.0.1
    rtc add-track $a p a
    rtc set-local-description $a p
    set first [expr {[waitFor {[llength $::lines]} 5000] > 0}]
    rtc close-peer $a p
    rtc log-level none
    rtc log-level debug {apply {{level line} { lappend ::lines $line }}}
    after 300 {set ::tick 1}; vwait ::tick
    set ::lines {}
    rtc create-peer $a q -bind-address 127.0.0.1
    rtc add-track $a q a
    rtc set-local-description $a q
    list $first [expr {[waitFor {[llength $::lines]} 5000] > 0}]
} -cleanup { rtc log-level none; rtc close $a } -result {1 1}

test tackymedia-log-bad-level {log-level takes the header's levels} -body {
    rtc log-level loud {apply {{l m} {}}}
} -returnCodes error -result {bad level "loud": must be none, fatal, error, warning, info, debug, or verbose}

# -- encoded frames (ABI 1.6) ----------------------------------------------------

test tackymedia-frame-transform-args {set-frame-transform takes two addresses as integers} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    set out {}
    foreach call {{rtc set-frame-transform $h p} {rtc set-frame-transform $h p x 0}
                  {rtc set-frame-transform $h p 0 -1}} {
        lappend out [catch [subst $call] err] $err
    }
    set out
} -cleanup { rtc close $h } -match glob -result {1 {wrong # args: should be "* handle pc fn ctx"} 1 {expected integer but got "x"} 1 {not an address: -1}}

test tackymedia-frame-transform-unsupported {datachannel has no frame transform and no codec choice: UNSUPPORTED, by name} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    set out {}
    foreach call {{rtc set-frame-transform $h p 1 2} {rtc set-frame-transform $h p 0 0}
                  {rtc set-codec-preference $h p -kind video -codecs {vp9 vp8}}} {
        catch [subst $call] err
        lappend out [lindex $::errorCode 3]
    }
    set out
} -cleanup { rtc close $h } -result {UNSUPPORTED UNSUPPORTED UNSUPPORTED}

test tackymedia-frame-transform-older-minor {an ABI 1.1 library, whatever it exports, is not asked for 1.6's calls} -constraints oldabi -setup {
    set h [rtc open -lib $OLDABI -command ev]
    rtc create-peer $h p
} -body {
    list [catch {rtc set-frame-transform $h p 0 0} err] $err [lindex $::errorCode 3] \
        [catch {rtc set-codec-preference $h p -codecs vp8} err] $err
} -cleanup { rtc close $h } -result {1 {set-frame-transform: the implementation is older than ABI 1.6} UNSUPPORTED 1 {set-codec-preference: the implementation is older than ABI 1.6}}

test tackymedia-codec-preference-args {set-codec-preference: a kind by name, a list of names} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    list [catch {rtc set-codec-preference $h p -kind data -codecs vp8} err] $err \
        [catch {rtc set-codec-preference $h p -codecs "\{"} err] $err
} -cleanup { rtc close $h } -result {1 {bad kind "data": must be audio or video} 1 {unmatched open brace in list}}

test tackymedia-frame-transform-webrtc {a call over libwebrtc with a toy frame cipher on both pcs, its function and context given as integers: every frame through it both ways, the video decoding, none after a clear} -constraints {webrtcLib toyxform} -setup {
    reset
    set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
    set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
    set h [rtc open -command relay -lib $::WEBRTC -frame-dir [makeDirectory tm-xf]]
    wire $h a b
    rtc create-peer $h a -role offerer
    rtc create-peer $h b -role answerer
    lassign [toyxform::new] fn cx
} -body {
    rtc set-frame-transform $h a $fn $cx
    rtc set-frame-transform $h b $fn $cx
    rtc set-codec-preference $h a -kind video -codecs {vp8}
    rtc add-track $h a mic -kind audio -direction sendonly
    rtc add-track $h a cam -kind video -direction sendonly
    rtc attach-audio $h a mic
    rtc attach-video-sender $h a cam -device-id test
    rtc set-local-description $h a
    waitFor {[llength [events a localDescription]]}
    rtc set-local-description $h b -type answer
    waitFor {[connected a] && [connected b] && [llength [events b track]] >= 2} 20000
    foreach t [events b track] {
        if {[dict get $t kind] eq "video"} { rtc attach-video-receiver $h b [dict get $t track] }
    }
    # Both counts: a frame may be received more often than it was sent. The
    # pacer fills a probe with packets sent before, and a one-packet frame
    # that is already through is assembled, and transformed, once more.
    waitFor {[dict get [rtc test-streams $h b] incoming] >= 10 && [dict get [toyxform::counts $cx] recv] >= 40
        && [dict get [toyxform::counts $cx] send] >= 40} 20000
    set on [toyxform::counts $cx]
    set incoming [dict get [rtc test-streams $h b] incoming]
    rtc set-frame-transform $h a 0 $cx
    rtc set-frame-transform $h b 0 0
    set off [toyxform::counts $cx]
    waitFor {[dict get [rtc test-streams $h b] incoming] >= $incoming + 10} 20000
    list [expr {[dict get $on send] >= 40}] [expr {[dict get $on recv] >= 40}] [dict get $on foreign] \
        [expr {[dict get [rtc test-streams $h b] incoming] >= $incoming + 10}] \
        [expr {[toyxform::counts $cx] eq $off}] [llength [events a error]] [llength [events b error]]
} -cleanup {
    rtc close $h
    toyxform::free $cx
    removeDirectory tm-xf
    unset -nocomplain ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO)
} -result {1 1 0 1 1 0 0}

test tackymedia-capabilities-webrtc {libtackymedia_webrtc is ABI 1.11 and declares 1.6's flags, 1.8's simulcast and 1.9's certificate} -constraints webrtcLib -setup {
    set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
    set h [rtc open -command ev -lib $::WEBRTC]
} -body {
    set c [rtc capabilities $h]
    list [dict get [rtc status $h] abi] [dict get $c multiReceive] [dict get $c recvonlyOffer] \
        [dict get $c sendonly] [dict get $c frameTransform] [dict get $c simulcast] [dict get $c certificate]
} -cleanup { rtc close $h } -result {1.11 1 1 1 1 1 1}

test tackymedia-screen-track-webrtc {the screen on a track of its own beside the camera's (ABI 1.10): where the library captures a screen it declares screenTrack; add-track -source screen makes a send-only video line named as the caller named it, attach-video-sender on it starts the capture and leaves the camera open, remove-track lets the capture go and the line is inactive in the next offer; a -source that is not a sendonly video track's, and removing another track, are refused} -constraints webrtcLib -setup {
    set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
    set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
    set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
    reset
    set h [rtc open -command relay -lib $::WEBRTC -frame-dir [makeDirectory tm-st]]
} -body {
    rtc create-peer $h st -role offerer
    rtc add-track $h st cam -kind video -direction sendonly
    rtc attach-video-sender $h st cam
    set out [list [dict get [rtc capabilities $h] screenTrack]]
    lappend out [catch {rtc add-track $h st screen -kind video -direction sendrecv -source screen}] [lrange $::errorCode 0 2] \
        [catch {rtc add-track $h st screen -kind audio -direction sendonly -source screen}] \
        [catch {rtc add-track $h st screen -kind video -direction sendonly -source window}]
    rtc add-track $h st screen -kind video -direction sendonly -source screen
    lappend out [dict get [rtc test-screen $h] open]
    rtc attach-video-sender $h st screen -device-id screen
    lappend out [dict get [rtc test-screen $h] open] [catch {rtc remove-track $h st nosuch}] [lrange $::errorCode 0 2]
    rtc set-local-description $h st
    waitFor {[llength [events st localDescription]] >= 1}
    set sdp [dict get [lindex [events st localDescription] 0] sdp]
    lappend out [regexp -all {a=sendonly} $sdp] [regexp {a=msid:tacky screen\r} $sdp]
    rtc remove-track $h st screen
    lappend out [dict get [rtc test-screen $h] open]
    rtc set-local-description $h st
    waitFor {[llength [events st localDescription]] >= 2}
    set sdp [dict get [lindex [events st localDescription] 1] sdp]
    lappend out [regexp -all {a=sendonly} $sdp] [regexp -all {a=inactive} $sdp]
} -cleanup {
    rtc close $h
    removeDirectory tm-st
    unset -nocomplain ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA)
} -result {1 1 {TACKY tacky::media::rtc -1} 1 1 0 1 1 {TACKY tacky::media::rtc -1} 2 1 0 1 1}

test tackymedia-own-line-webrtc {a camera added to a pc that has a line which only brings the peer's video: libwebrtc's own way puts it on that line, as ever; add-track -own-line 1 (ABI 1.11) gives it one of its own} -constraints webrtcLib -setup {
    set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
    set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
    reset
    set h [rtc open -command relay -lib $::WEBRTC -frame-dir [makeDirectory tm-ol]]
} -body {
    set out {}
    foreach own {{} {-own-line 1}} {
        incr n
        rtc create-peer $h from$n -role offerer
        rtc create-peer $h to$n
        rtc add-track $h from$n cam -kind video -direction sendonly
        rtc set-local-description $h from$n
        waitFor {[llength [events from$n localDescription]] >= 1}
        rtc set-remote-description $h to$n -sdp [dict get [lindex [events from$n localDescription] 0] sdp] -type offer
        rtc set-local-description $h to$n -type answer
        waitFor {[llength [events to$n localDescription]] >= 1}
        rtc add-track $h to$n mine -kind video -direction sendrecv {*}$own
        rtc set-local-description $h to$n -type offer
        waitFor {[llength [events to$n localDescription]] >= 2}
        set sdp [dict get [lindex [events to$n localDescription] 1] sdp]
        lappend out [list [regexp -all {m=video} $sdp] [regexp -all {a=recvonly} $sdp] [regexp -all {a=sendrecv} $sdp]]
    }
    set out
} -cleanup {
    rtc close $h
    removeDirectory tm-ol
    unset -nocomplain ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) n
} -result {{1 0 1} {2 1 1}}

# ABI 1.9: a certificate made ahead, and a pc made with it (create-peer
# -certificate): its PEM and SHA-256 fingerprint; one that is not a
# certificate is refused.
proc certificate_case {lib} {
    set h [expr {$lib eq "" ? [rtc open -command ev] : [rtc open -command ev -lib $lib]}]
    try {
        set c [rtc generate-certificate $h]
        rtc create-peer $h cert1 -certificate [dict get $c pem]
        set bad [catch {rtc create-peer $h cert2 -certificate "not a certificate"}]
        list [string match "*BEGIN CERTIFICATE*PRIVATE KEY*" [dict get $c pem]] \
            [regexp {^([0-9A-F]{2}:){31}[0-9A-F]{2}$} [dict get $c fingerprint]] $bad
    } finally {
        rtc close $h
    }
}
test tackymedia-certificate {generate-certificate: a PEM with the key and an upper-case SHA-256 fingerprint; create-peer -certificate takes it and refuses what is not one (datachannel)} -body {
    certificate_case ""
} -result {1 1 1}

test tackymedia-certificate-webrtc {the same on libtackymedia_webrtc} -constraints webrtcLib -setup {
    set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
} -body {
    certificate_case $::WEBRTC
} -result {1 1 1}

test tackymedia-restart-ice-webrtc {libtackymedia_webrtc restarts ICE (tacky_media_restart_ice): restartIce 1, and an offer after restart-ice is under new credentials} -constraints webrtcLib -setup {
    set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
    reset
    set h [rtc open -command relay -lib $::WEBRTC]
    rtc create-peer $h a -role offerer
} -body {
    rtc add-track $h a mic -kind audio
    rtc set-local-description $h a
    waitFor {[llength [events a localDescription]] >= 1}
    set first [dict get [lindex [events a localDescription] 0] sdp]
    rtc restart-ice $h a
    rtc set-local-description $h a -type offer
    waitFor {[llength [events a localDescription]] >= 2}
    set second [dict get [lindex [events a localDescription] 1] sdp]
    regexp {a=ice-ufrag:(\S+)} $first -> u1
    regexp {a=ice-ufrag:(\S+)} $second -> u2
    list [dict get [rtc capabilities $h] restartIce] [expr {$u1 ne $u2}]
} -cleanup { rtc close $h; unset -nocomplain ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) } -result {1 1}

test tackymedia-simulcast-webrtc {libtackymedia_webrtc sends a video track as simulcast layers (ABI 1.8, add-track -layers): with 2 the offer's video line names the rids q and h and a=simulcast:send q;h, with 3 q;h;f; without the option or with 1 no rid, a pc's later track too; more than 3, and layers of an audio track, are refused} -constraints webrtcLib -setup {
    set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
    reset
    set h [rtc open -command relay -lib $::WEBRTC]
} -body {
    set out {}
    foreach {pc opts} {s2 {-layers 2} s3 {-layers 3} s1 {} s0 {-layers 1}} {
        rtc create-peer $h $pc -role offerer
        rtc add-track $h $pc cam -kind video -direction sendonly {*}$opts
        rtc set-local-description $h $pc
        waitFor {[llength [events $pc localDescription]] >= 1}
        set sdp [dict get [lindex [events $pc localDescription] 0] sdp]
        lappend out [list [lsort [regexp -all -inline {a=rid:\S+ send} $sdp]] \
            [regexp -inline {a=simulcast:send [^\r\n]+} $sdp]]
    }
    rtc create-peer $h s4 -role offerer
    lappend out [catch {rtc add-track $h s4 cam -kind video -layers 4} e] [lrange $::errorCode 0 2] \
        [catch {rtc add-track $h s4 mic -kind audio -layers 2} e] [lrange $::errorCode 0 2]
} -cleanup { rtc close $h; unset -nocomplain ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) } -result {{{{a=rid:h send} {a=rid:q send}} {{a=simulcast:send q;h}}} {{{a=rid:f send} {a=rid:h send} {a=rid:q send}} {{a=simulcast:send q;h;f}}} {{} {}} {{} {}} 1 {TACKY tacky::media::rtc -1} 1 {TACKY tacky::media::rtc -1}}

test tackymedia-restart-ice-libtackymedia {libtackymedia has no ICE restart: restartIce 0, restart-ice UNSUPPORTED by name} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    list [dict get [rtc capabilities $h] restartIce] [catch {rtc restart-ice $h p} e] $e \
        [lindex $::errorCode 3]
} -cleanup { rtc close $h } -result {0 1 {restart-ice: the implementation has no ICE restart} UNSUPPORTED}

# -- the test hooks -------------------------------------------------------------

test tackymedia-test-hooks-refused {the linked implementation has no test hooks: both are UNSUPPORTED, by name} -setup {
    set h [rtc open -command ev]
    rtc create-peer $h p
} -body {
    set out {}
    foreach call {{rtc test-camera $h} {rtc test-streams $h p}} {
        catch [subst $call] err
        lappend out [list $err [lindex $::errorCode 2] [lindex $::errorCode 3]]
    }
    set out
} -cleanup { rtc close $h } -result {{{test-camera: the implementation has no test hooks} -3 UNSUPPORTED} {{test-streams: the implementation has no test hooks} -3 UNSUPPORTED}}

test tackymedia-test-hooks-testnull {a library opened by path without the hooks is refused the same way} -constraints testnull -body {
    set h [rtc open -command ev -lib $::TESTNULL]
    list [catch {rtc test-camera $h} err] $err
} -cleanup { rtc close $h } -result {1 {test-camera: the implementation has no test hooks}}

test tackymedia-test-hooks-webrtc {libtackymedia_webrtc's hooks: the camera's state and a pc's frame counts, nothing moving yet} -constraints webrtcLib -setup {
    set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
    set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
    set h [rtc open -command ev -lib $::WEBRTC]
    rtc create-peer $h p
} -body {
    set cam [rtc test-camera $h]
    list [lsort [dict keys $cam]] [dict get $cam open] [dict get $cam users] \
        [rtc test-streams $h p] [catch {rtc test-streams $h nope} err] $err
} -cleanup { rtc close $h } -result {{open opens preview users} 0 0 {preview 0 incoming 0} 1 {no such peer connection: nope}}

test tackymedia-test-hooks-args {the hooks take a handle, and a pc} -body {
    list [catch {::tacky::media::rtc::test-camera} e1] $e1 [catch {::tacky::media::rtc::test-streams x} e2] $e2
} -result {1 {wrong # args: should be "::tacky::media::rtc::test-camera handle"} 1 {wrong # args: should be "::tacky::media::rtc::test-streams handle pc"}}

# A failure fails the make that ran this (tcltest alone exits 0).
set failed $::tcltest::numTests(Failed)
cleanupTests
exit [expr {$failed > 0}]
