# Backend selection: taco_type's -media-backend names the backend this build
# was made for. No default, no stored preference; the one fallback is the
# other in-process backend when both are compiled in and the named one will
# not initialise (the user's ruling, 2026-09-29), and a backend that opens
# neither way is a taco_type that does not construct.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tackymedia

# The fixture names datachannel, the backend linked into every build.
set media_backend_env [tacky_env -capture-emit 1]

test media-backend-is-the-one-named {the fixture's datachannel is what runs} \
    {*}$media_backend_env -body {
        list [tacky media backend] [expr {"datachannel" in [tacky media list]}]
    } -result {datachannel 1}

test media-backend-opening-is-quiet {a backend that opens emits nothing} \
    {*}$media_backend_env -body {
        set out {}
        foreach e $::_emitted {
            if {[lindex $e 0] eq "media"} { lappend out $e }
        }
        set out
    } -result {}

test media-backend-capabilities {datachannel reports what it can do} \
    {*}$media_backend_env -body {
        dict get [tacky media capabilities] audioDevices
    } -result 1

test media-backend-selection-is-before-clients \
    {a backend is open by the time a call could start} \
    {*}$media_backend_env -body {
        expr {[::tacky::media backend] ne ""}
    } -result 1

# tacky_env always builds the default taco_type, so these construct their own.
test media-backend-explicit-datachannel {naming datachannel selects it} -body {
    taco_type create ::taco_mb -transient 1 -media-backend datachannel
    set got [::taco_mb media backend]
    ::taco_mb destroy
    set got
} -result datachannel

test media-backend-is-required {a taco_type with no backend named does not construct} -body {
    catch {taco_type create ::taco_mb -transient 1} err
    catch {::taco_mb destroy}
    set err
} -match glob -result {*-media-backend is required: datachannel, webrtc, host or remote}

test media-backend-native-alone-is-not-a-choice \
    {-media native says nothing about the backend, so it is still required} -body {
    catch {taco_type create ::taco_mb -transient 1 -media native} err
    catch {::taco_mb destroy}
    set err
} -match glob -result {*-media-backend is required: datachannel, webrtc, host or remote}

test media-backend-remote-spelling {-media remote is -media-backend remote} -body {
    taco_type create ::taco_mb -transient 1 -media remote
    set got [::taco_mb media backend]
    ::taco_mb destroy
    ::tacky::media close
    ::tacky::media open datachannel
    set got
} -result remote

test media-backend-unknown-is-an-error {an unknown backend is not fallen back from} -body {
    catch {taco_type create ::taco_mb -transient 1 -media-backend nosuchbackend} err
    catch {::taco_mb destroy}
    set err
} -match glob -result {*media backend nosuchbackend would not open: not in this build}

test media-backend-missing-webrtc-falls-back \
    {webrtc with no library runs on the datachannel fallback, and says so} -body {
    taco_type create ::taco_mb -transient 1 \
        -media-backend webrtc -webrtc-lib /nonexistent/libtacky_webrtc.so
    set st [::taco_mb media status]
    set got [list [::taco_mb media backend] [dict get $st requested] \
        [dict get $st fallback] [dict get $st reason]]
    ::taco_mb destroy
    set got
} -result {datachannel webrtc 1 {no library at /nonexistent/libtacky_webrtc.so}}

test media-backend-bare-webrtc-name-is-the-linkers \
    {a -webrtc-lib with no directory is not probed for but loaded, the dynamic linker searching for it; one it cannot find is the reason the fallback opens} -body {
    taco_type create ::taco_mb -transient 1 \
        -media-backend webrtc -webrtc-lib libtacky_webrtc_nowhere.so
    set st [::taco_mb media status]
    set got [list [::taco_mb media backend] [dict get $st requested] \
        [dict get $st fallback] [dict get $st reason]]
    ::taco_mb destroy
    set got
} -match glob -result {datachannel webrtc 1 {couldn't load file "libtacky_webrtc_nowhere.so": *}}

test media-backend-primary-is-no-fallback \
    {the backend named opens as itself, not as a fallback} -body {
    taco_type create ::taco_mb -transient 1 -media-backend datachannel
    set st [::taco_mb media status]
    set got [list [dict get $st backend] [dict get $st fallback]]
    ::taco_mb destroy
    set got
} -result {datachannel 0}

test media-backend-rtc-is-datachannel \
    {rtc, the backend's name until 2026-09-29, still selects it} -body {
    taco_type create ::taco_mb -transient 1 -media-backend rtc
    set got [::taco_mb media backend]
    ::taco_mb destroy
    set got
} -result datachannel

test media-backend-backends-lists-the-build \
    {backends names what this build carries and which one is open} \
    {*}$media_backend_env -body {
        dict get [tacky media backends] datachannel
    } -result open

test media-backend-neither-opens-is-an-error \
    {with the datachannel natives absent too, a missing webrtc is a start that fails} -setup {
    set ::mb_had [info exists ::tacky::media::datachannel::rtc::stub]
    if {$::mb_had} { set ::mb_was $::tacky::media::datachannel::rtc::stub }
    set ::tacky::media::datachannel::rtc::stub 1
} -body {
    catch {taco_type create ::taco_mb -transient 1 \
        -media-backend webrtc -webrtc-lib /nonexistent/libtacky_webrtc.so} err
    catch {::taco_mb destroy}
    set err
} -cleanup {
    if {$::mb_had} {
        set ::tacky::media::datachannel::rtc::stub $::mb_was
    } else {
        unset ::tacky::media::datachannel::rtc::stub
    }
} -match glob -result {*media backend webrtc would not open: no library at /nonexistent/libtacky_webrtc.so}

test media-backend-failure-emits-nothing {a failed open is an error, not an event} \
    {*}[tacky_env -capture-emit 1] -body {
        catch {taco_type create ::taco_mb -transient 1 -media-backend nosuchbackend}
        catch {::taco_mb destroy}
        set out {}
        foreach e $::_emitted {
            if {[lindex $e 0] eq "media"} { lappend out $e }
        }
        set out
    } -result {}

# What ran before this decision was a stored preference; it is not read any
# more, so an old value in a store changes nothing.
proc media_pref_env {} {
    return [tacky_env -stub-emit 1 -extra-setup {
        set ::media_pref_dir [makeDirectory media-pref]
    } -extra-cleanup {
        removeDirectory media-pref
    }]
}

test media-backend-old-setting-is-ignored \
    {a media_backend setting left by an older build does not pick the backend} \
    {*}[media_pref_env] -body {
        taco_type create ::taco_mb -transient 1 -config-dir $::media_pref_dir -media-backend datachannel
        ::taco_mb setting set -key media_backend -value host
        ::taco_mb destroy
        taco_type create ::taco_mb -transient 1 -config-dir $::media_pref_dir -media-backend datachannel
        set got [::taco_mb media backend]
        ::taco_mb destroy
        set got
    } -result datachannel
