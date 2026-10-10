# Backend selection: tacky_type's -media-backend names the backend this build
# was made for -- webrtc, datachannel, host, remote, or auto for whichever of
# webrtc and datachannel the build carries. No default, no stored preference,
# and no fallback (the user, 2026-10-05: one native backend per build, never
# both): a backend that will not open leaves media unavailable and the
# tacky_type constructs all the same (2026-10-10; test_media_unavailable.tcl
# has the rest), while a -media-backend naming no backend is an error. datachannel's implementation in the binding (tacky::media::rtc) is
# made present here by tests/client/mock_rtc.tcl and absent by the adapter's
# own flag (`Have`, which Compiled reads), so every case runs on a webrtc
# build too; the ones that need a native backend for real are under
# `nativeMedia`.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::media

# Make the datachannel binding count as there (1: tests/client/mock_rtc.tcl in
# its place) or not (0: the adapter told it did not load, as in a build made
# for webrtc), and put back what it was.
package require tacky::mockrtc
proc mb_datachannel {present} {
    set ::mb_saved $::tacky::media::native::Have
    if {$present} { mockrtc::install; return }
    set ::tacky::media::native::Have 0
}
proc mb_restore {} {
    mockrtc::uninstall
    if {$::mb_saved ne ""} { set ::tacky::media::native::Have $::mb_saved }
    set ::mb_saved ""
}
set ::mb_saved ""

# The log lines a construction writes.
proc mb_log {record} { lappend ::mb_lines [dict get $record -text] }
proc mb_logging {script} {
    set ::mb_lines {}
    set saved [jlog cget -logproc]
    jlog configure -logproc mb_log
    try { uplevel 1 $script } finally { jlog configure -logproc $saved }
    return $::mb_lines
}

set ::mb_webrtc_beside [file join [file dirname [info nameofexecutable]] \
    libtackymedia_webrtc[info sharedlibextension]]
testConstraint noWebrtcBesideExe [expr {![file exists $::mb_webrtc_beside]}]

# The fixture runs on the backend tests/client/helpers.tcl picks.
set media_backend_env [tacky_env -capture-emit 1]

test media-backend-is-the-one-named {the fixture's backend is what runs, and datachannel is registered} \
    {*}$media_backend_env -body {
        list [expr {[tacky media backend] eq [tacky_test_backend]}] \
            [expr {"datachannel" in [tacky media list]}]
    } -result {1 1}

test media-backend-opening-is-quiet {a backend that opens emits nothing} \
    {*}$media_backend_env -body {
        set out {}
        foreach e $::_emitted {
            if {[lindex $e 0] eq "media"} { lappend out $e }
        }
        set out
    } -result {}

test media-backend-capabilities {the native backend reports what it can do} \
    -constraints nativeMedia {*}$media_backend_env -body {
        list [expr {[tacky media backend] eq [tacky_native_backend]}] \
            [dict get [tacky media capabilities] audioDevices]
    } -result {1 1}

test media-backend-selection-is-before-clients \
    {a backend is open by the time a call could start} \
    {*}$media_backend_env -body {
        expr {[::tacky::media backend] ne ""}
    } -result 1

# tacky_env always builds the default tacky_type, so these construct their own.
test media-backend-explicit-datachannel {naming datachannel selects it} -setup {
    mb_datachannel 1
} -body {
    tacky_type create ::tacky_mb -transient 1 -media-backend datachannel
    set got [::tacky_mb media backend]
    ::tacky_mb destroy
    set got
} -cleanup mb_restore -result datachannel

test media-backend-is-required {a tacky_type with no backend named does not construct} -body {
    catch {tacky_type create ::tacky_mb -transient 1} err
    catch {::tacky_mb destroy}
    set err
} -match glob -result {*-media-backend is required: webrtc, datachannel, host, remote, auto}

test media-backend-native-alone-is-not-a-choice \
    {-media native says nothing about the backend, so it is still required} -body {
    catch {tacky_type create ::tacky_mb -transient 1 -media native} err
    catch {::tacky_mb destroy}
    set err
} -match glob -result {*-media-backend is required: webrtc, datachannel, host, remote, auto}

test media-backend-remote-spelling {-media remote is -media-backend remote} -body {
    tacky_type create ::tacky_mb -transient 1 -media remote
    set got [::tacky_mb media backend]
    ::tacky_mb destroy
    ::tacky::media close
    tacky_media_reopen
    set got
} -result remote

test media-backend-unknown-is-an-error {an unknown backend is refused with the list} -body {
    catch {tacky_type create ::tacky_mb -transient 1 -media-backend nosuchbackend} err
    catch {::tacky_mb destroy}
    set err
} -match glob -result {*media backend nosuchbackend would not open: not a media backend (one of webrtc, datachannel, host, remote, auto)}

test media-backend-missing-webrtc-is-unavailable-not-a-fallback \
    {webrtc with no library leaves media unavailable, though datachannel is there} -setup {
    mb_datachannel 1
} -body {
    set rc [catch {tacky_type create ::tacky_mb -transient 1 \
        -media-backend webrtc -webrtc-lib /nonexistent/libtackymedia_webrtc.so} err]
    catch {::tacky_mb destroy}
    set st [::tacky::media status]
    list $rc [dict get $st reason] \
        [dict get $st requested] [dict get $st fallback] [dict get $st backend] [::tacky::media backend]
} -cleanup {mb_restore; tacky_media_reopen} -result {0 {no library at /nonexistent/libtackymedia_webrtc.so} webrtc 0 {} {}}

test media-backend-missing-datachannel-is-unavailable-not-a-fallback \
    {datachannel with its binding absent leaves media unavailable and opens no webrtc} -setup {
    mb_datachannel 0
} -body {
    set rc [catch {tacky_type create ::tacky_mb -transient 1 -media-backend datachannel} err]
    catch {::tacky_mb destroy}
    set st [::tacky::media status]
    list $rc [dict get $st reason] [dict get $st fallback] [::tacky::media backend]
} -cleanup {mb_restore; tacky_media_reopen} -result {0 {its native binding is not in this build} 0 {}}

test media-backend-bare-webrtc-name-is-the-linkers \
    {a -webrtc-lib with no directory is not probed for but loaded, the dynamic linker searching for it; one it cannot find is the linker's error, and the backend does not open} \
    -constraints nativeMedia -body {
    set rc [catch {tacky_type create ::tacky_mb -transient 1 \
        -media-backend webrtc -webrtc-lib libtackymedia_webrtc_nowhere.so} err]
    catch {::tacky_mb destroy}
    list $rc [dict get [::tacky::media status] reason] [::tacky::media backend]
} -cleanup tacky_media_reopen -match glob -result {0 {libtackymedia_webrtc_nowhere.so: cannot open shared object file*} {}}

test media-backend-primary-is-no-fallback \
    {the backend named opens as itself, not as a fallback} -setup {
    mb_datachannel 1
} -body {
    tacky_type create ::tacky_mb -transient 1 -media-backend datachannel
    set st [::tacky_mb media status]
    set got [list [dict get $st backend] [dict get $st requested] [dict get $st fallback]]
    ::tacky_mb destroy
    set got
} -cleanup mb_restore -result {datachannel datachannel 0}

test media-backend-old-names-are-datachannel \
    {the first name, another-rtc and rtc, the old names, open datachannel with one warning per process} -setup {
    mb_datachannel 1
    set ::tacky_media::OldNameWarned 0
} -body {
    set lines [mb_logging {
        tacky_type create ::tacky_mb -transient 1 -media-backend another-rtc
        set a [list [::tacky_mb media backend] [dict get [::tacky_mb media status] requested]]
        ::tacky_mb destroy
        tacky_type create ::tacky_mb -transient 1 -media-backend rtc
        set b [::tacky_mb media backend]
        ::tacky_mb destroy
        tacky_type create ::tacky_mb -transient 1 -media-backend fartc
        set c [list [::tacky_mb media backend] [dict get [::tacky_mb media status] requested]]
        ::tacky_mb destroy
    }]
    set warned [llength [lsearch -all -glob $lines {*-media-backend * is the old name of datachannel*}]]
    list $a $b $c $warned
} -cleanup mb_restore -result {{datachannel datachannel} datachannel {datachannel datachannel} 1}

test media-backend-auto-takes-the-named-webrtc-library \
    {auto with -webrtc-lib is webrtc, and that library missing is the error} -setup {
    mb_datachannel 1
} -body {
    catch {tacky_type create ::tacky_mb -transient 1 \
        -media-backend auto -webrtc-lib /nonexistent/libtackymedia_webrtc.so} err
    catch {::tacky_mb destroy}
    set st [::tacky::media status]
    list [dict get $st reason] [dict get $st requested] [::tacky::media backend]
} -cleanup {mb_restore; tacky_media_reopen} -result {{no library at /nonexistent/libtackymedia_webrtc.so} auto {}}

test media-backend-auto-without-webrtc-is-datachannel \
    {auto with no webrtc library beside the executable opens datachannel} \
    -constraints noWebrtcBesideExe -setup {
    mb_datachannel 1
} -body {
    tacky_type create ::tacky_mb -transient 1 -media-backend auto
    set st [::tacky_mb media status]
    set got [list [dict get $st backend] [dict get $st requested] [dict get $st fallback]]
    ::tacky_mb destroy
    set got
} -cleanup mb_restore -result {datachannel auto 0}

test media-backend-auto-with-neither-names-both \
    {auto with neither backend in the build leaves media unavailable, and says why for each} \
    -constraints noWebrtcBesideExe -setup {
    mb_datachannel 0
} -body {
    tacky_type create ::tacky_mb -transient 1 -media-backend auto
    ::tacky_mb destroy
    set st [::tacky::media status]
    list [dict get $st requested] [dict get $st reason] [::tacky::media backend]
} -cleanup {mb_restore; tacky_media_reopen} -result [list auto "neither webrtc (no library at $::mb_webrtc_beside) nor datachannel (its native binding is not in this build) is in this build" {}]

test media-backend-backends-lists-the-build \
    {backends names the open backend as open} \
    {*}$media_backend_env -body {
        dict get [tacky media backends] [tacky media backend]
    } -result open

test media-backend-backends-leaves-out-absent-natives \
    {datachannel without its binding is not in this build} -setup {
    mb_datachannel 0
} -body {
    dict exists [::tacky::media backends] datachannel
} -cleanup mb_restore -result 0

# What test_tackymedia_stubs.tcl asked of the lib/stubs stand-ins until they
# went (2026-10-07): a build without the binding loads the adapter and names
# the absence up front -- Compiled 0, `init` refusing with the reason -- and
# the mock put over it and taken off leaves it absent again.
test media-backend-adapter-without-binding-says-so \
    {the adapter over no binding is not compiled in, and init refuses datachannel with the reason} -setup {
    mb_datachannel 0
    set ::mb_was [::tacky::media backend]
} -body {
    set rc [catch {::tacky::media init -backend datachannel} err]
    list [::tacky::media::native::Compiled] $rc $err
} -cleanup {
    mb_restore
    if {[::tacky::media backend] eq "" && $::mb_was ne ""} { ::tacky::media open $::mb_was }
} -result {0 1 {its native binding is not in this build}}

test media-backend-mock-over-absent-binding-leaves-it-absent \
    {tests/client/mock_rtc.tcl put over a missing binding counts it present, and taken off leaves it missing} -setup {
    mb_datachannel 0
} -body {
    mockrtc::install
    set during [::tacky::media::native::Compiled]
    mockrtc::uninstall
    list $during [::tacky::media::native::Compiled]
} -cleanup mb_restore -result {1 0}

test media-backend-failure-emits-nothing {a failed open is an error, not an event} \
    {*}[tacky_env -capture-emit 1] -body {
        catch {tacky_type create ::tacky_mb -transient 1 -media-backend nosuchbackend}
        catch {::tacky_mb destroy}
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
        mb_datachannel 1
    } -extra-cleanup {
        mb_restore
        removeDirectory media-pref
    }]
}

test media-backend-old-setting-is-ignored \
    {a media_backend setting left by an older build does not pick the backend} \
    {*}[media_pref_env] -body {
        tacky_type create ::tacky_mb -transient 1 -config-dir $::media_pref_dir -media-backend datachannel
        ::tacky_mb setting set -key media_backend -value host
        ::tacky_mb destroy
        tacky_type create ::tacky_mb -transient 1 -config-dir $::media_pref_dir -media-backend datachannel
        set got [::tacky_mb media backend]
        ::tacky_mb destroy
        set got
    } -result datachannel
