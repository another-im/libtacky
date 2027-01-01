# The remote media backend on its own, below tacky_calls: the knobs it leaves
# to the page, the questions it answers itself, and the data channel's
# close. The call flows over it are test_calls_remote.tcl's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::media
package require tacky::media::remote

# What the backend tells the page lands in ::rb_page, events for a pc in
# ::rb_events.
proc rb_page {args} { lappend ::rb_page $args }
proc rb_pc_sink {ev} { lappend ::rb_events $ev }

proc rb_setup {} {
    set ::rb_was [::tacky::media backend]
    set ::rb_page {}
    set ::rb_events {}
    ::tacky::media open remote
    ::tacky::media createPeer p1 -command rb_pc_sink -sid tk-1 -emit rb_page
}

proc rb_cleanup {} {
    ::tacky::media close
    if {$::rb_was ne ""} { ::tacky::media open $::rb_was }
}

set rb_env [list -setup rb_setup -cleanup rb_cleanup]

# -- what the page owns -----------------------------------------------------

test media-remote-device-knobs-are-the-pages \
    {device, volume, camera and camera on/off choices tell the page nothing and fail nothing} \
    {*}$rb_env -body {
        ::tacky::media setLocalDescription p1
        set ::rb_page {}
        ::tacky::media setAudioDevice p1 -kind capture -id mic1
        ::tacky::media setAudioVolume p1 -kind playback -volume 0.3
        ::tacky::media setVideoDevice p1 -id cam1
        ::tacky::media setVideoEnabled p1 -on 0
        ::tacky::media setVideoEnabled p1
        list $::rb_page $::rb_events
    } -result {{} {}}

test media-remote-declares-no-devices {the backend claims none of the device capabilities} \
    {*}$rb_env -body {
        set caps [::tacky::media capabilities]
        list [dict get $caps audioDevices] [dict get $caps audioVolume] \
            [dict get $caps cameras] [dict get $caps videoDevice]
    } -result {0 0 0 0}

test media-remote-enumerate-audio-is-empty \
    {audio enumeration answers no devices, at once, without the page} \
    {*}$rb_env -body {
        set ::rb_got NONE
        ::tacky::media enumerateAudioDevices -command {set ::rb_got}
        list $::rb_got $::rb_page
    } -result {{capture {} playback {}} {}}

test media-remote-enumerate-cameras-is-empty \
    {camera enumeration answers an empty list, at once, without the page} \
    {*}$rb_env -body {
        set ::rb_got NONE
        ::tacky::media enumerateCameras -command {set ::rb_got}
        list $::rb_got $::rb_page
    } -result {{} {}}

test media-remote-answer-without-a-callback-is-quiet \
    {an enumeration with no callback is dropped rather than thrown} \
    {*}$rb_env -body {
        ::tacky::media::remote::EnumerateAudioDevices
        ::tacky::media::remote::EnumerateCameras -command ""
        set ::rb_page
    } -result {}

# -- the data channel's close ---------------------------------------------------

test media-remote-close-data-before-open-is-silent \
    {closing a channel the page was never asked for sends nothing} \
    {*}$rb_env -body {
        ::tacky::media createPeer d1 -command rb_pc_sink -sid ft-1 -emit rb_page -data 1
        ::tacky::media closeData d1
        ::tacky::media closeData nosuchpc
        set ::rb_page
    } -result {}

test media-remote-close-data-tells-the-page \
    {once the page holds the pc, closeData is <MediaDataClose> for its sid} \
    {*}$rb_env -body {
        ::tacky::media createPeer d1 -command rb_pc_sink -sid ft-1 -emit rb_page -data 1
        ::tacky::media openDataChannel d1
        ::tacky::media setLocalDescription d1
        set ::rb_page {}
        ::tacky::media closeData d1
        set ::rb_page
    } -result {{<MediaDataClose> -sid ft-1}}

test media-remote-close-data-carries-the-room \
    {a room pc's close names the room and participant, as its other events do} \
    {*}$rb_env -body {
        ::tacky::media createPeer d2 -command rb_pc_sink -sid ft-2 -emit rb_page -data 1 \
            -room hall@muc.example -participant hall@muc.example/bob
        ::tacky::media setLocalDescription d2
        set ::rb_page {}
        ::tacky::media closeData d2
        set ::rb_page
    } -result {{<MediaDataClose> -sid ft-2 -room hall@muc.example -participant hall@muc.example/bob}}

test media-remote-an-offer-with-an-ice-restart-is-asked-of-the-page \
    {setLocalDescription -ice-restart 1 on a pc the page holds is one <MediaRestartIce> for its sid; before that it opens the pc as ever, and a plain offer of an SFU's publisher says nothing} \
    {*}$rb_env -body {
        ::tacky::media createPeer d3 -command rb_pc_sink -sid room#pub -emit rb_page -sfu publisher
        ::tacky::media setLocalDescription d3 -type offer -ice-restart 1
        set first [lmap e $::rb_page { lindex $e 0 }]
        set ::rb_page {}
        ::tacky::media setLocalDescription d3 -type offer
        ::tacky::media setLocalDescription d3 -type offer -ice-restart 1
        list $first $::rb_page
    } -result {<MediaOpen> {{<MediaRestartIce> -sid room#pub}}}

test media-remote-a-calls-next-offer-restarts-ice \
    {a call's pc: the first offer opens it, another is asked for as <MediaRestartIce>; a file's pc is asked for none, and one closed, or made again under its name, hears nothing of the one before} \
    {*}$rb_env -body {
        ::tacky::media setLocalDescription p1 -type offer
        set out [list [lmap e $::rb_page { lindex $e 0 }]]
        set ::rb_page {}
        ::tacky::media setLocalDescription p1 -type offer
        ::tacky::media setLocalDescription p1 -type offer -ice-restart 1
        lappend out $::rb_page
        ::tacky::media createPeer d1 -command rb_pc_sink -sid ft-1 -emit rb_page -data 1
        ::tacky::media setLocalDescription d1 -type offer
        ::tacky::media closePeer p1
        set ::rb_page {}
        ::tacky::media setLocalDescription d1 -type offer
        ::tacky::media setLocalDescription p1 -type offer -ice-restart 1
        ::tacky::media createPeer p1 -command rb_pc_sink -sid tk-2 -emit rb_page
        lappend out $::rb_page
        ::tacky::media setLocalDescription p1 -type offer -ice-restart 1
        lappend out [lmap e $::rb_page { lrange $e 0 2 }]
    } -result {<MediaOpen> {{<MediaRestartIce> -sid tk-1} {<MediaRestartIce> -sid tk-1}} {} {{<MediaOpen> -sid tk-2}}}

# -- the self-view with no pc ------------------------------------------------

test media-remote-declares-preview {the page shows the shared camera with no pc} \
    {*}$rb_env -body {
        list [::tacky::media capability preview] [::tacky::media capability sharedCapture] \
            [::tacky::media capability videoChannel]
    } -result {1 1 0}

test media-remote-preview-tells-the-page \
    {openPreview and closePreview become <MediaPreviewOpen> and <MediaPreviewClose> for that name, and the pc hears nothing} \
    {*}$rb_env -body {
        set ::rb_pv {}
        ::tacky::media openPreview gc:room -command {apply {ev {lappend ::rb_pv $ev}}} \
            -emit rb_page -device-id cam1
        ::tacky::media openPreview gc:room -command {apply {ev {lappend ::rb_pv $ev}}} \
            -emit rb_page
        ::tacky::media closePreview gc:room
        ::tacky::media closePreview gc:room
        list $::rb_page $::rb_pv $::rb_events
    } -result {{{<MediaPreviewOpen> -preview gc:room} {<MediaPreviewClose> -preview gc:room}} {} {}}

test media-remote-preview-carries-the-room \
    {a preview opened for a room names the room and participant, as that room's pcs do} \
    {*}$rb_env -body {
        ::tacky::media openPreview gc:room -command rb_pc_sink -emit rb_page \
            -room room@muc.example.com -participant user@example.com/res
        ::tacky::media closePreview gc:room
        set ::rb_page
    } -result {{<MediaPreviewOpen> -preview gc:room -room room@muc.example.com -participant user@example.com/res} {<MediaPreviewClose> -preview gc:room -room room@muc.example.com -participant user@example.com/res}}

test media-remote-preview-needs-emit {openPreview without -emit throws and registers nothing} \
    {*}$rb_env -body {
        list [catch {::tacky::media openPreview gc:room -command rb_pc_sink} err] $err \
            $::rb_page
    } -result {1 {remote media backend: openPreview needs -emit} {}}

test media-remote-close-ends-previews {closing the backend closes a preview still open} \
    {*}$rb_env -body {
        ::tacky::media openPreview gc:room -command rb_pc_sink -emit rb_page
        ::tacky::media close
        set ::rb_page
    } -result {{<MediaPreviewOpen> -preview gc:room} {<MediaPreviewClose> -preview gc:room}}

# -- an SFU's legs (since 1.3.0) ------------------------------------------------

test media-remote-a-reported-track-is-the-pcs-track-event \
    {the page's report of a track (calls media_track's way in) reaches the pc's caller as a track event with its mid} \
    {*}$rb_env -body {
        ::tacky::media::remote::event p1 track track pg-7 kind video mid 3
        set ::rb_events
    } -result {{pc p1 type track track pg-7 kind video mid 3}}

test media-remote-audio-levels-are-kept \
    {the page's audio levels are kept for tacky::media audioLevel and reach no caller} \
    {*}$rb_env -body {
        set out [list [::tacky::media audioLevel p1]]
        ::tacky::media::remote::event p1 audioLevel local 0.5 remote 0.125
        lappend out [::tacky::media audioLevel p1] $::rb_events
    } -result {{local -1 remote -1} {local 0.5 remote 0.125} {}}

test media-remote-video-added-to-an-open-publisher-asks-the-page \
    {a video track added to an SFU publisher the page opened without video is <MediaAddVideo> (the page adds its camera and offers again), once; before the open, or on another pc, it only marks the open's -video} \
    {*}$rb_env -body {
        ::tacky::media createPeer pub -command rb_pc_sink -sid tk-pub -emit rb_page -sfu publisher
        ::tacky::media addTrack pub audio -kind audio -direction sendonly
        ::tacky::media setLocalDescription pub -type offer
        ::tacky::media addTrack pub video -kind video -direction sendonly
        ::tacky::media addTrack pub video2 -kind video -direction sendonly
        ::tacky::media addTrack p1 video -kind video
        ::tacky::media setLocalDescription p1 -type offer
        set ::rb_page
    } -result {{<MediaOpen> -sid tk-pub -role offer -video 0 -ice_servers {} -sfu publisher} {<MediaAddVideo> -sid tk-pub} {<MediaOpen> -sid tk-1 -role offer -video 1 -ice_servers {}}}

test media-remote-a-camera-not-added-is-asked-of-the-page-again \
    {a camera asked of an open SFU publisher and not added (removeTrack of `video`, livekit.tcl's CameraFailed) is forgotten without a word to the page, so the next addTrack is <MediaAddVideo> again; it used to be asked once per pc. Another track than the screen and that camera still does not leave a pc} \
    {*}$rb_env -body {
        ::tacky::media createPeer pub -command rb_pc_sink -sid tk-pub -emit rb_page -sfu publisher
        ::tacky::media addTrack pub audio -kind audio -direction sendonly
        ::tacky::media setLocalDescription pub -type offer
        ::tacky::media addTrack pub video -kind video -direction sendonly
        ::tacky::media removeTrack pub video
        ::tacky::media addTrack pub video -kind video -direction sendonly
        list [lrange $::rb_page 1 end] [catch {::tacky::media removeTrack pub audio}]
    } -result {{{<MediaAddVideo> -sid tk-pub} {<MediaAddVideo> -sid tk-pub}} 1}

test media-remote-an-encrypted-calls-pc-says-so-on-open \
    {a pc created with -e2ee 1 (a call whose frames are encrypted) opens with <MediaOpen> -e2ee 1, for the page to fail one whose transform never came; -e2ee 0 says nothing} \
    {*}$rb_env -body {
        ::tacky::media createPeer pub -command rb_pc_sink -sid tk-pub -emit rb_page -sfu publisher -e2ee 1
        ::tacky::media addTrack pub audio -kind audio -direction sendonly
        ::tacky::media setLocalDescription pub -type offer
        ::tacky::media createPeer sub -command rb_pc_sink -sid tk-sub -emit rb_page -sfu subscriber -e2ee 0
        ::tacky::media setRemoteDescription sub -sdp "v=0" -type offer
        set ::rb_page
    } -result {{<MediaOpen> -sid tk-pub -role offer -video 0 -ice_servers {} -sfu publisher -e2ee 1} {<MediaOpen> -sid tk-sub -role answer -video 0 -ice_servers {} -sfu subscriber} {<MediaRemote> -sid tk-sub -sdp v=0 -type offer}}

test media-remote-a-screen-on-an-open-publisher-asks-the-page \
    {the track `screen` added to an SFU publisher that is up is <MediaAddScreen> (the page shares a screen and offers again) and its removal <MediaRemoveScreen>; on a pc not open, or another track's removal, is an error} \
    {*}$rb_env -body {
        ::tacky::media createPeer pub -command rb_pc_sink -sid tk-pub -emit rb_page -sfu publisher
        set early [catch {::tacky::media addTrack pub screen -kind video -direction sendonly}]
        ::tacky::media addTrack pub audio -kind audio -direction sendonly
        ::tacky::media setLocalDescription pub -type offer
        ::tacky::media addTrack pub screen -kind video -direction sendonly
        ::tacky::media removeTrack pub screen
        list $early [catch {::tacky::media removeTrack pub audio}] [lrange $::rb_page 1 end]
    } -result {1 1 {{<MediaAddScreen> -sid tk-pub} {<MediaRemoveScreen> -sid tk-pub}}}

test media-remote-a-screen-with-its-sound-asks-the-page-for-both \
    {the track `screen` added with -audio 1 (since 1.3.0-rc1) is <MediaAddScreen> -audio 1: the page puts the capture's sound on a line of its own, msid `screen_audio`; -audio 0 is the picture alone} \
    {*}$rb_env -body {
        ::tacky::media createPeer pub -command rb_pc_sink -sid tk-pub -emit rb_page -sfu publisher
        ::tacky::media addTrack pub audio -kind audio -direction sendonly
        ::tacky::media setLocalDescription pub -type offer
        ::tacky::media addTrack pub screen -kind video -direction sendonly -audio 1
        ::tacky::media removeTrack pub screen
        ::tacky::media addTrack pub screen -kind video -direction sendonly -audio 0
        lrange $::rb_page 1 end
    } -result {{<MediaAddScreen> -sid tk-pub -audio 1} {<MediaRemoveScreen> -sid tk-pub} {<MediaAddScreen> -sid tk-pub}}
