# The tacky::media conformance script (tests/client/media_conformance.tcl) run
# against every backend this build has: the mock, and datachannel's adapter
# driven through mock_rtc.tcl in place of its binding. A new backend earns its place here by passing the same run.
#
# These take the backend over for the duration, so they do not use tacky_env -
# there is no backend here to have opened one.
package require tcltest
namespace import ::tcltest::*
package require tacky::media
package require tacky::media::native
package require tacky::media::host
package require tacky::media::remote
package require tacky::mockmedia
package require tacky::mockrtc
package require tacky::mediaconformance

# -- Drivers: make a backend produce one event, per media_conformance.tcl --

proc conform_drive_mock {what pc args} {
    return [mockmedia::drive $what $pc {*}$args]
}

# datachannel has no events of its own without a peer, so mock_rtc.tcl plays
# the binding delivering them, under the handle the backend was given.
proc conform_drive_rtc {what pc args} {
    switch -- $what {
        localDescription {
            lassign $args sdp type
            mockrtc::fire $pc localDescription sdp $sdp sdpType $type
        }
        iceCandidate {
            lassign $args cand mid
            # libtackymedia reports libdatachannel's mid, which names the
            # bundle's first line when the candidate came without one.
            if {$mid eq ""} { set mid audio }
            mockrtc::fire $pc iceCandidate candidate $cand mid $mid
        }
        connectionState { mockrtc::fire $pc connectionState state [lindex $args 0] }
        gatheringState  { mockrtc::fire $pc gatheringState state [lindex $args 0] }
        remoteTrack {
            # The implementation names a peer's track, and the peer's own
            # numbered mid comes with it, not the labels of tracks we add.
            set tr rtc-track[incr ::conform_rtc_seq]
            mockrtc::fire $pc track track $tr kind [lindex $args 0] mid 7
            return $tr
        }
        default { error "conform_drive_rtc: cannot drive $what" }
    }
    return
}
set ::conform_rtc_seq 0

# The script wants an attach's videoChannel by the time it next looks, with no
# event loop in between; the binding delivers it from the loop. So for the
# run the mock's two attach calls deliver it at once, the descriptor
# libtackymedia gives (a frame stream by name).
proc conform_rtc_video_events {} {
    foreach {cmd dir} {attach-video-sender preview attach-video-receiver incoming} {
        rename ::tacky::media::rtc::$cmd ::tacky::media::rtc::${cmd}__mock
        proc ::tacky::media::rtc::$cmd {h pc track args} [format {
            ::tacky::media::rtc::%s__mock $h $pc $track {*}$args
            mockrtc::fire $pc videoChannel track $track direction %s mid video \
                channel [list kind stream name /tmp/tv-conform-%s.sock]
        } $cmd $dir $dir]
    }
}

# The host backend's driver is the embedding app: every event it produces is
# one the app sends back through the same entry point backend's `media host_event`
# uses.
proc conform_drive_host {what pc args} {
    switch -- $what {
        localDescription {
            lassign $args sdp type
            conform_host_send $pc localDescription sdp $sdp sdpType $type
        }
        iceCandidate {
            lassign $args cand mid
            conform_host_send $pc iceCandidate candidate $cand mid $mid
        }
        connectionState { conform_host_send $pc connectionState state [lindex $args 0] }
        gatheringState  { conform_host_send $pc gatheringState state [lindex $args 0] }
        remoteTrack {
            set kind [lindex $args 0]
            set tr ht[incr ::conform_host_seq]
            conform_host_send $pc track track $tr kind $kind \
                mid [incr ::conform_host_seq]
            return $tr
        }
        default { error "conform_drive_host: cannot drive $what" }
    }
    return
}

proc conform_host_send {pc type args} {
    ::tacky::media::host::event [dict create pc $pc type $type {*}$args]
}

# Where the commands for the app go. Nothing reads them here; the conformance
# script checks the events coming back, not the ones going out.
proc conform_host_sink {args} {}

set ::conform_host_seq 0

# The remote backend's driver is the browser page, reporting through the
# same entry point tacky_calls' four tackymethods use.
proc conform_drive_remote {what pc args} {
    switch -- $what {
        localDescription {
            lassign $args sdp type
            ::tacky::media::remote::event $pc localDescription sdp $sdp sdpType $type
        }
        iceCandidate {
            lassign $args cand mid
            ::tacky::media::remote::event $pc iceCandidate candidate $cand mid $mid
        }
        connectionState {
            ::tacky::media::remote::event $pc connectionState state [lindex $args 0]
        }
        gatheringState {
            # A page reports no gathering state; the API does not require it.
        }
        remoteTrack {
            # Today's page renders the peer's tracks itself and reports
            # none; the report exists in the contract all the same.
            set kind [lindex $args 0]
            set tr rt[incr ::conform_remote_seq]
            ::tacky::media::remote::event $pc track track $tr kind $kind \
                mid [incr ::conform_remote_seq]
            return $tr
        }
        default { error "conform_drive_remote: cannot drive $what" }
    }
    return
}

# Every remote pc is a call the page knows by sid; the events go to a sink.
proc conform_remote_sink {args} {}
set ::conform_remote_seq 0

test media-conformance-mock {the mock backend conforms to tacky::media} -setup {
    mockmedia::reset
} -body {
    mediaconform::run mock -drive conform_drive_mock
} -result {}

test media-conformance-datachannel {the datachannel backend conforms to tacky::media} -setup {
    mockrtc::install
    conform_rtc_video_events
} -cleanup {
    mockrtc::uninstall
    foreach c {attach-video-sender attach-video-receiver} {
        rename ::tacky::media::rtc::${c}__mock ""
    }
} -body {
    mediaconform::run datachannel -drive conform_drive_rtc
} -result {}

test media-conformance-host {the host backend conforms to tacky::media} -body {
    mediaconform::run host -drive conform_drive_host \
        -open {-emit conform_host_sink}
} -result {}

# The pc the script creates carries none of the remote backend's per-call
# options, so it is opened the way tacky_calls does it: with a sid and an
# emitter. The conformance script's createPeer and openPreview have no room
# for them, so the backend is wrapped for the run.
test media-conformance-remote {the remote backend conforms to tacky::media} -setup {
    rename ::tacky::media::remote::CreatePeer ::tacky::media::remote::CreatePeer__bare
    proc ::tacky::media::remote::CreatePeer {h args} {
        ::tacky::media::remote::CreatePeer__bare $h {*}$args \
            -sid $h -emit conform_remote_sink
    }
    rename ::tacky::media::remote::OpenPreview ::tacky::media::remote::OpenPreview__bare
    proc ::tacky::media::remote::OpenPreview {name args} {
        ::tacky::media::remote::OpenPreview__bare $name {*}$args -emit conform_remote_sink
    }
} -cleanup {
    rename ::tacky::media::remote::CreatePeer ""
    rename ::tacky::media::remote::CreatePeer__bare ::tacky::media::remote::CreatePeer
    rename ::tacky::media::remote::OpenPreview ""
    rename ::tacky::media::remote::OpenPreview__bare ::tacky::media::remote::OpenPreview
} -body {
    mediaconform::run remote -drive conform_drive_remote
} -result {}

# A backend that owns less than rtc does must still conform: the script asks
# only for what the capabilities claim. This is the shape a host backend
# takes, where the embedding app owns the devices and the rendering.
test media-conformance-minimal {a backend declaring no device control conforms} -setup {
    mockmedia::reset
    mockmedia::capabilities {
        audioDevices 0 audioVolume 0 cameras 0 videoDevice 0 videoChannel 0
        autoAnswer 0 sdpSanitize 0 trickleIce 0 sharedCapture 0
    }
} -cleanup {
    mockmedia::reset
} -body {
    mediaconform::run mock -drive conform_drive_mock
} -result {}

# The script has to actually fail a backend that breaks the contract, or its
# passing above means nothing.
test media-conformance-catches-bad-capability {an unknown capability is refused} -setup {
    mockmedia::reset
    mockmedia::capabilities {audioDevices 1 telepathy 1}
} -cleanup {
    mockmedia::reset
} -body {
    set failures [mediaconform::run mock -drive conform_drive_mock]
    expr {[llength $failures] == 1
        && [string match "*unknown capability: telepathy*" $failures]}
} -result 1

test media-conformance-catches-missed-event {a dropped event is caught} -setup {
    mockmedia::reset
} -cleanup {
    mockmedia::reset
} -body {
    # A driver that never fires anything: every event check must complain.
    set failures [mediaconform::run mock -drive {apply {{what pc args} {}}}]
    expr {[llength $failures] > 0}
} -result 1


# -- payloadTypes: what each backend sends, for a Muji room's intersection --

test media-payload-types-datachannel {the datachannel backend announces the opus and VP8 ids its m-lines carry} -setup {
    mockrtc::install
    ::tacky::media open datachannel
} -cleanup {
    ::tacky::media close
    mockrtc::uninstall
} -body {
    list {*}[::tacky::media payloadTypes]
} -result {audio {{id 111 name opus clockrate 48000 channels 2}} video {{id 96 name VP8 clockrate 90000}}}

test media-payload-types-host-and-remote {the host and remote backends announce the map every WebRTC stack sends} -cleanup {
    ::tacky::media close
} -body {
    set out {}
    ::tacky::media open host -emit conform_host_sink
    lappend out [list {*}[::tacky::media payloadTypes]]
    ::tacky::media open remote
    lappend out [list {*}[::tacky::media payloadTypes]]
} -result {{audio {{id 111 name opus clockrate 48000 channels 2}} video {{id 96 name VP8 clockrate 90000}}} {audio {{id 111 name opus clockrate 48000 channels 2}} video {{id 96 name VP8 clockrate 90000}}}}

test media-payload-types-without-a-backend {payloadTypes with no backend open throws like every other verb} -body {
    ::tacky::media close
    list [catch {::tacky::media payloadTypes} err] $err
} -result {1 {no media backend is open}}

test media-conformance-catches-bad-payload-type {a payload type without a clock rate is caught} -setup {
    mockmedia::reset
    mockmedia::payloadTypes {audio {{id 111 name opus}} video {}}
} -cleanup {
    mockmedia::reset
} -body {
    mediaconform::run mock -drive conform_drive_mock
} -result {{payloadTypes audio: no clockrate in id 111 name opus}}

# -- setFrameTransform / setCodecPreference (tacky-media ABI 1.5) --

test media-frame-transform-refused-without-the-capability {setFrameTransform throws on a backend without frameTransform, and nothing reaches it} -setup {
    mockrtc::install
    ::tacky::media open datachannel
} -cleanup {
    ::tacky::media close
    mockrtc::uninstall
} -body {
    ::tacky::media createPeer pc1 -command {apply {ev {}}}
    list [::tacky::media capability frameTransform] \
        [catch {::tacky::media setFrameTransform pc1 -fn 1 -ctx 2} err] $err \
        [mockrtc::calls set-frame-transform]
} -result {0 1 {setFrameTransform: the datachannel media backend has no frame transform} {}}

test media-frame-transform-reaches-the-binding {setFrameTransform hands the function and context, two integers, to the binding as they came; -fn 0 clears} -setup {
    mockrtc::install
    mockrtc::caps {frameTransform 1}
    ::tacky::media open datachannel
} -cleanup {
    ::tacky::media close
    mockrtc::uninstall
} -body {
    ::tacky::media createPeer pc1 -command {apply {ev {}}}
    ::tacky::media setFrameTransform pc1 -fn 140737488355328 -ctx 94000000
    ::tacky::media setFrameTransform pc1 -fn 0
    list [::tacky::media capability frameTransform] [mockrtc::calls set-frame-transform]
} -result {1 {{pc1 140737488355328 94000000} {pc1 0 0}}}

test media-codec-preference-by-backend {setCodecPreference: the binding is told; datachannel refuses it, the host's app and the mock take it} -setup {
    mockrtc::install
    mockmedia::reset
} -cleanup {
    ::tacky::media close
    mockrtc::uninstall
} -body {
    ::tacky::media open datachannel
    ::tacky::media createPeer pc1 -command {apply {ev {}}}
    set r [list [catch {::tacky::media setCodecPreference pc1 -kind video -codecs {vp8 vp9}} err] $err \
        [mockrtc::calls set-codec-preference]]
    ::tacky::media open host -emit conform_host_sink
    ::tacky::media createPeer pc2 -command {apply {ev {}}}
    lappend r [catch {::tacky::media setCodecPreference pc2 -codecs vp8}]
    ::tacky::media open mock
    ::tacky::media createPeer pc3 -command {apply {ev {}}}
    ::tacky::media setCodecPreference pc3 -kind audio -codecs opus
    lappend r [mockmedia::calls SetCodecPreference]
} -result {1 {set-codec-preference: not supported by this backend} {{pc1 -kind video -codecs {vp8 vp9}}} 0 {{pc3 -kind audio -codecs opus}}}

# -- openPreview / closePreview: the self-view with no pc --

test media-preview-refused-without-the-capability {openPreview throws on a backend without preview (datachannel opens the camera per pc)} -setup {
    mockrtc::install
    ::tacky::media open datachannel
} -cleanup {
    ::tacky::media close
    mockrtc::uninstall
} -body {
    list [::tacky::media capability preview] \
        [catch {::tacky::media openPreview pv -command {apply {ev {}}}} err] $err \
        [catch {::tacky::media closePreview pv}]
} -result {0 1 {openPreview: the datachannel media backend has no preview} 0}

test media-preview-events-reach-its-command {a preview's events go to its -command under its name, until closePreview} -setup {
    mockmedia::reset
    ::tacky::media open mock
    set ::pvEvents {}
} -cleanup {
    ::tacky::media close
    unset -nocomplain ::pvEvents
} -body {
    ::tacky::media openPreview gc:room -command {apply {ev {lappend ::pvEvents $ev}}} \
        -device-id cam1
    set ev [lindex $::pvEvents 0]
    ::tacky::media closePreview gc:room
    ::tacky::media::emit gc:room error op openPreview reason late fatal 1
    list [llength $::pvEvents] [dict get $ev pc] [dict get $ev type] \
        [dict get $ev track] [dict get $ev direction] [dict get $ev mid] \
        [dict get $ev channel kind] \
        [mockmedia::calls OpenPreview] [mockmedia::calls ClosePreview]
} -result {1 gc:room videoChannel {} preview {} stream {{gc:room -device-id cam1}} gc:room}

test media-preview-options-reach-the-backend {openPreview hands its further options to the backend, without the -command} -setup {
    mockmedia::reset
    ::tacky::media open mock
} -cleanup {
    ::tacky::media close
} -body {
    ::tacky::media openPreview pv -command {apply {ev {}}} -room r@muc.example.com -emit x
    mockmedia::calls OpenPreview
} -result {{pv -device-id {} -room r@muc.example.com -emit x}}

test media-preview-backend-refusal-unregisters {a backend refusing OpenPreview throws and leaves no callback behind} -setup {
    mockmedia::reset
    ::tacky::media open mock
    set ::pvEvents {}
} -cleanup {
    ::tacky::media close
    unset -nocomplain ::pvEvents
} -body {
    mockmedia::fail OpenPreview "camera busy"
    set r [list [catch {::tacky::media openPreview pv \
        -command {apply {ev {lappend ::pvEvents $ev}}}} err] $err]
    ::tacky::media::emit pv error op openPreview reason late fatal 1
    lappend r [llength $::pvEvents]
} -result {1 {camera busy} 0}

test media-preview-refuses-a-live-pc-name {openPreview under the name of a live pc throws and leaves the pc's callback alone} -setup {
    mockmedia::reset
    ::tacky::media open mock
    set ::pvEvents {}
    set ::pcEvents {}
} -cleanup {
    ::tacky::media close
    unset -nocomplain ::pvEvents ::pcEvents
} -body {
    ::tacky::media createPeer pc1 -command {apply {ev {lappend ::pcEvents $ev}}}
    set r [list [catch {::tacky::media openPreview pc1 \
        -command {apply {ev {lappend ::pvEvents $ev}}}} err] $err [mockmedia::calls OpenPreview]]
    ::tacky::media::emit pc1 error op x reason y fatal 0
    lappend r [llength $::pvEvents] [llength $::pcEvents]
} -result {1 {openPreview: pc1 is in use} {} 0 1}

test media-preview-needs-a-command {openPreview without -command throws} -setup {
    mockmedia::reset
    ::tacky::media open mock
} -cleanup {
    ::tacky::media close
} -body {
    list [catch {::tacky::media openPreview pv} err] $err [mockmedia::calls OpenPreview]
} -result {1 {openPreview: -command required} {}}
