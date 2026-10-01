# Where taco_media looks for libtacky_webrtc.so when -webrtc-lib names none:
# beside the running executable, which is where every package puts it. The
# rest of backend selection is test_media_backend.tcl's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tackymedia

set ::wd_expected [file join [file dirname [info nameofexecutable]] \
    libtacky_webrtc[info sharedlibextension]]

# This interpreter's tclsh has no webrtc backend beside it; a machine that
# put one there would load it, which is another test.
testConstraint noWebrtcBesideExe [expr {![file exists $::wd_expected]
    && "webrtc" ni [::tacky::media available]}]

test media-webrtc-default-lib-is-beside-the-executable \
    {with no -webrtc-lib the library is looked for next to the executable} \
    -constraints noWebrtcBesideExe -body {
        taco_type create ::taco_wd -transient 1 -media-backend webrtc
        set st [::taco_wd media status]
        ::taco_wd destroy
        list [dict get $st fallback] [dict get $st reason]
    } -result [list 1 "no library at $::wd_expected"]

test media-webrtc-default-failure-registers-nothing \
    {a webrtc that is not there does not register itself; the fallback opens instead} \
    -constraints noWebrtcBesideExe -body {
        taco_type create ::taco_wd -transient 1 -media-backend webrtc
        set got [list [::tacky::media backend] [expr {"webrtc" in [::tacky::media available]}]]
        ::taco_wd destroy
        set got
    } -result {datachannel 0}
