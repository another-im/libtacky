# The host media backend's device, video and data-channel verbs: what each
# one sends the embedding app, and what the backend answers by itself for
# the questions it never asks the app (it declares no device capability).
# The event half and SDP commands are test_media_host.tcl's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::media
package require tacky::media::host

proc hc_sink {args} { lappend ::hc_cmds $args }
proc hc_pc_sink {ev} { lappend ::hc_events $ev }

proc hc_setup {} {
    set ::hc_was [::tacky::media backend]
    set ::hc_cmds {}
    set ::hc_events {}
    ::tacky::media open host -emit hc_sink -data-channel 1
    ::tacky::media createPeer p1 -command hc_pc_sink
    set ::hc_cmds {}
}

proc hc_cleanup {} {
    ::tacky::media close
    # A later open without -data-channel must not inherit this one's.
    ::tacky::media::host::Open -data-channel 0
    if {$::hc_was ne ""} { ::tacky::media open $::hc_was }
}

set hc_env [list -setup hc_setup -cleanup hc_cleanup]

# -- devices and video: commands out ---------------------------------------

test media-host-audio-device-goes-to-the-app \
    {a device choice reaches the app by kind, since the app owns its devices} \
    {*}$hc_env -body {
        ::tacky::media setAudioDevice p1 -kind capture -id mic7
        ::tacky::media setAudioVolume p1 -kind playback -volume 0.25
        set ::hc_cmds
    } -result {{-op setAudioDevice -pc p1 -kind capture -id mic7} {-op setAudioVolume -pc p1 -kind playback -volume 0.25}}

test media-host-camera-and-mute-go-to-the-app \
    {camera swap and video mute are the app's to carry out} \
    {*}$hc_env -body {
        ::tacky::media setVideoDevice p1 -id cam-front
        ::tacky::media setVideoEnabled p1 -on 0
        set ::hc_cmds
    } -result {{-op setVideoDevice -pc p1 -id cam-front} {-op setVideoEnabled -pc p1 -on 0}}

test media-host-video-enabled-defaults-on {setVideoEnabled with no -on turns video on} \
    {*}$hc_env -body {
        ::tacky::media setVideoEnabled p1
        lindex $::hc_cmds 0
    } -result {-op setVideoEnabled -pc p1 -on 1}

# -- enumeration: answered here, never asked of the app ----------------------

test media-host-enumerate-audio-is-empty \
    {audio enumeration answers no devices at once and asks the app nothing} \
    {*}$hc_env -body {
        set ::hc_got NONE
        ::tacky::media enumerateAudioDevices -command {set ::hc_got}
        list $::hc_got $::hc_cmds
    } -result {{capture {} playback {}} {}}

test media-host-enumerate-cameras-is-empty \
    {camera enumeration answers an empty list and asks the app nothing} \
    {*}$hc_env -body {
        set ::hc_got NONE
        ::tacky::media enumerateCameras -command {set ::hc_got}
        list $::hc_got $::hc_cmds
    } -result {{} {}}

test media-host-answer-without-a-callback-is-quiet \
    {enumeration with no -command reaching the backend is dropped, not an error} \
    {*}$hc_env -body {
        ::tacky::media::host::EnumerateCameras
        ::tacky::media::host::EnumerateAudioDevices -command ""
        set ::hc_cmds
    } -result {}

# -- the data channel ---------------------------------------------------------

test media-host-declares-the-data-channel-it-was-told \
    {-data-channel 1 at open is the dataChannel capability} \
    {*}$hc_env -body {
        ::tacky::media capability dataChannel
    } -result 1

test media-host-data-pc-says-so {a data pc's createPeer tells the app it carries a channel} \
    {*}$hc_env -body {
        ::tacky::media createPeer d1 -command hc_pc_sink -data 1
        set ::hc_cmds
    } -result {{-op createPeer -pc d1 -iceServers {} -data 1}}

test media-host-open-data-channel-names-its-label \
    {openDataChannel asks the app for a channel labelled file by default} \
    {*}$hc_env -body {
        ::tacky::media createPeer d1 -command hc_pc_sink -data 1
        set ::hc_cmds {}
        ::tacky::media openDataChannel d1
        ::tacky::media openDataChannel d1 -label other
        set ::hc_cmds
    } -result {{-op openDataChannel -pc d1 -label file} {-op openDataChannel -pc d1 -label other}}

test media-host-send-data-crosses-as-base64 \
    {sendData hands the app the exact bytes, base64, binary included} \
    {*}$hc_env -body {
        ::tacky::media createPeer d1 -command hc_pc_sink -data 1
        set ::hc_cmds {}
        set bytes "\x00\x01\xffhello\x80"
        ::tacky::media sendData d1 $bytes
        set cmd [lindex $::hc_cmds 0]
        list [dict get $cmd -op] [dict get $cmd -pc] \
            [expr {[binary decode base64 [dict get $cmd -b64]] eq $bytes}]
    } -result {sendData d1 1}

test media-host-close-data-tells-the-app {closeData becomes a closeData command for that pc} \
    {*}$hc_env -body {
        ::tacky::media createPeer d1 -command hc_pc_sink -data 1
        set ::hc_cmds {}
        ::tacky::media closeData d1
        set ::hc_cmds
    } -result {{-op closeData -pc d1}}

test media-host-data-message-round-trip \
    {bytes the app reports come back to the pc decoded, as they were sent} \
    {*}$hc_env -body {
        ::tacky::media createPeer d1 -command hc_pc_sink -data 1
        set bytes "\x00\xfe binary"
        ::tacky::media::host::event [dict create pc d1 type dataMessage \
            b64 [binary encode base64 $bytes]]
        set ev [lindex $::hc_events end]
        list [dict get $ev type] [expr {[dict get $ev bytes] eq $bytes}]
    } -result {dataMessage 1}

test media-host-data-message-not-base64-is-reported \
    {a dataMessage the app garbled is a non-fatal error, not bytes} \
    {*}$hc_env -body {
        ::tacky::media createPeer d1 -command hc_pc_sink -data 1
        ::tacky::media::host::event {pc d1 type dataMessage b64 {!!not base64!!}}
        set ev [lindex $::hc_events end]
        list [dict get $ev type] [dict get $ev fatal] [dict get $ev reason]
    } -result {error 0 {dataMessage b64 is not base64}}


# -- the self-view with no pc: openPreview / closePreview -------------------

test media-host-declares-preview {the host backend declares preview, a claim on the app as sharedCapture is} \
    {*}$hc_env -body {
        list [::tacky::media capability preview] [::tacky::media capability sharedCapture]
    } -result {1 1}

test media-host-preview-goes-to-the-app \
    {openPreview and closePreview are commands for the app, and the channel is the preview's name} \
    {*}$hc_env -body {
        ::tacky::media openPreview gc:room -command hc_pc_sink -device-id cam1
        set ev [lindex $::hc_events end]
        ::tacky::media closePreview gc:room
        list $::hc_cmds [dict get $ev pc] [dict get $ev type] [dict get $ev track] \
            [dict get $ev direction] [dict get $ev mid] [dict get $ev channel]
    } -result {{{-op openPreview -pc gc:room -deviceId cam1} {-op closePreview -pc gc:room}} gc:room videoChannel {} preview {} {kind host id gc:room}}

test media-host-preview-names-its-room \
    {a preview opened for a room names it to the app, as a group call's createPeer does} \
    {*}$hc_env -body {
        ::tacky::media openPreview gc:room -command hc_pc_sink \
            -room room@muc.example.com -participant user@example.com/res
        lindex $::hc_cmds 0
    } -result {-op openPreview -pc gc:room -deviceId {} -room room@muc.example.com -participant user@example.com/res}

test media-host-preview-error-comes-back-on-the-preview \
    {the app's refusal to open the camera reaches the preview's callback, not a pc's} \
    {*}$hc_env -body {
        set ::hc_pv {}
        ::tacky::media openPreview gc:room -command {apply {ev {lappend ::hc_pv $ev}}}
        set ::hc_events {}
        ::tacky::media::host::event {pc gc:room type error op openPreview reason NotAllowedError fatal 1}
        ::tacky::media::host::event {pc gc:room type deviceFallback kind camera id cam9 reason gone}
        list [lmap ev $::hc_pv {dict get $ev type}] \
            [dict get [lindex $::hc_pv 1] reason] [dict get [lindex $::hc_pv 1] fatal] \
            [llength $::hc_events]
    } -result {{videoChannel error deviceFallback} NotAllowedError 1 0}
