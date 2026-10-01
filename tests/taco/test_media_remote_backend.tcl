# The remote media backend on its own, below taco_calls: the knobs it leaves
# to the page, the questions it answers itself, and the data channel's
# close. The call flows over it are test_calls_remote.tcl's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tackymedia
package require tackymedia::remote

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
    {device, volume and camera choices tell the page nothing and fail nothing} \
    {*}$rb_env -body {
        ::tacky::media setLocalDescription p1
        set ::rb_page {}
        ::tacky::media setAudioDevice p1 -kind capture -id mic1
        ::tacky::media setAudioVolume p1 -kind playback -volume 0.3
        ::tacky::media setVideoDevice p1 -id cam1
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
