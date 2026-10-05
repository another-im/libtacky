# ext/another_rtc/rtc: `package require another_rtc::rtc` loads the shared object
# beside this file (deps.mk installs both into _build/ext/another_rtc/rtc).
package ifneeded another_rtc::rtc 0.1.0 \
    [list load [file join $dir "rtc[info sharedlibextension]"] Anotherrtc]
