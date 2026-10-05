# ext/another_rtc/audio: `package require another_rtc::audio` loads the shared object
# beside this file (deps.mk installs both into _build/ext/another_rtc/audio).
package ifneeded another_rtc::audio 0.1.0 \
    [list load [file join $dir "rtcma[info sharedlibextension]"] Anotherrtcaudio]
