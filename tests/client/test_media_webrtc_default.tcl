# Where tacky_media looks for libtackymedia_webrtc.so when -webrtc-lib names none:
# beside the running executable, which is where every package puts it. The
# rest of backend selection is test_media_backend.tcl's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::media

set ::wd_expected [file join [file dirname [info nameofexecutable]] \
    libtackymedia_webrtc[info sharedlibextension]]

# This interpreter's tclsh has no webrtc library beside it; a machine that
# put one there would open it, which is another test.
testConstraint noWebrtcBesideExe [expr {![file exists $::wd_expected]}]

test media-webrtc-default-lib-is-beside-the-executable \
    {with no -webrtc-lib the library is looked for next to the executable} \
    -constraints noWebrtcBesideExe -body {
        set rc [catch {tacky_type create ::tacky_wd -transient 1 -media-backend webrtc}]
        catch {::tacky_wd destroy}
        set st [::tacky::media status]
        list $rc [dict get $st fallback] [dict get $st reason]
    } -cleanup tacky_media_reopen -result [list 0 0 "no library at $::wd_expected"]

test media-webrtc-default-failure-registers-nothing \
    {a webrtc that is not there does not register itself, and nothing opens in its place} \
    -constraints noWebrtcBesideExe -body {
        # The webrtc lane's cleanup (tacky_media_reopen) registers the real
        # library, so what counts is what this failed open registered.
        set before [expr {"webrtc" in [::tacky::media available]}]
        catch {tacky_type create ::tacky_wd -transient 1 -media-backend webrtc}
        catch {::tacky_wd destroy}
        list [::tacky::media backend] \
            [expr {[expr {"webrtc" in [::tacky::media available]}] - $before}]
    } -cleanup tacky_media_reopen -result {{} 0}
