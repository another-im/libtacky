# ext/another_rtc/video: `package require another_rtc::video` loads the shared
# object beside this file (deps.mk installs both into _build/ext/another_rtc/video);
# the Tk viewer `another_rtc::view` is offered only when its object was built
# (it needs Tk's headers, which not every image has).
package ifneeded another_rtc::video 0.1.0 \
    [list load [file join $dir "rtcmv[info sharedlibextension]"] Anotherrtcvideo]
if {[file exists [file join $dir "rtcmv_tk[info sharedlibextension]"]]} {
    package ifneeded another_rtc::view 0.1.0 \
        [list load [file join $dir "rtcmv_tk[info sharedlibextension]"] Anotherrtcview]
}
