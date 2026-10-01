# Device and camera enumeration asked without a callback: an in-process
# backend answers in the same frame, and the list comes back as the
# method's result. Runs on rtc over tacky::mockrtc, whose extensions report
# one mic, one output and one camera.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mockrtc

# Installed before the fixture opens rtc, so the backend counts rtc-ma and
# rtc-mv as present and declares the device capabilities.
mockrtc::install

set enum_env [tacky_env -stub-emit 1]

test audio-enumerate-returns-the-devices \
    {without -command the backend's device list is the result} \
    {*}$enum_env -body {
        set devs [tacky audio enumerate_devices]
        list [lmap d [dict get $devs capture] {dict get $d id}] \
             [lmap d [dict get $devs playback] {dict get $d id}]
    } -result {mic1 out1}

test audio-enumerate-asks-the-extension-once \
    {one enumeration is one question to rtc-ma} \
    {*}$enum_env -body {
        mockrtc::reset
        tacky audio enumerate_devices
        llength [mockrtc::calls ::tacky::media::datachannel::audio::enumerate-devices]
    } -result 1

test video-enumerate-returns-the-cameras \
    {without -command the backend's camera list is the result} \
    {*}$enum_env -body {
        lmap cam [tacky video enumerate_cameras] {
            list [dict get $cam id] [dict get $cam name]
        }
    } -result {{cam1 {Mock cam}}}

# The volume is stored as the user sets it and read back by every later
# get_volume, which the wire types as a double: what is not a finite number is
# refused before it is stored.
test audio-set-volume-refuses-what-is-not-a-finite-number \
    {1e999, NaN and abc are refused and the stored volume stays as it was} \
    {*}$enum_env -body {
        tacky audio set_volume -kind playback -volume 0.5
        set refused [lmap v {1e999 NaN abc ""} {
            catch {tacky audio set_volume -kind playback -volume $v}
        }]
        list $refused [tacky audio get_volume -kind playback]
    } -result {{1 1 1 1} 0.5}

mockrtc::uninstall
