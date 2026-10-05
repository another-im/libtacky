# Backend selection: taco_type's -media-backend names the backend this build
# was made for -- webrtc, another-rtc, host, remote, or auto for whichever of
# webrtc and another-rtc the build carries. No default, no stored preference,
# and no fallback (the user, 2026-10-05: one native backend per build, never
# both): a backend that will not open is a taco_type that does not
# construct. The another-rtc natives are made present or absent here by their
# lib/stubs flag (`stub`, which Compiled reads), so every case runs on a
# webrtc build too; the ones that need them for real are under `anotherRtc`.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tackymedia

# Make the another-rtc natives count as there (1: tests/taco/mock_rtc.tcl in
# their place) or not (0: their lib/stubs flag set), and put back what they
# were.
package require tacky::mockrtc
proc mb_another_rtc {present} {
    set ::mb_saved {}
    if {$present} { mockrtc::install; return }
    foreach ns {rtc audio video} {
        set v ::tacky::media::datachannel::${ns}::stub
        if {[info exists $v]} { dict set ::mb_saved $v [set $v] } else { dict set ::mb_saved $v "" }
        set $v 1
    }
}
proc mb_restore {} {
    mockrtc::uninstall
    dict for {v was} $::mb_saved {
        if {$was eq ""} { unset -nocomplain $v } else { set $v $was }
    }
    set ::mb_saved {}
}
set ::mb_saved {}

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
    libtacky_webrtc[info sharedlibextension]]
testConstraint noWebrtcBesideExe [expr {![file exists $::mb_webrtc_beside]
    && "webrtc" ni [::tacky::media available]}]

# The fixture runs on the backend tests/taco/helpers.tcl picks.
set media_backend_env [tacky_env -capture-emit 1]

test media-backend-is-the-one-named {the fixture's backend is what runs, and another-rtc is registered} \
    {*}$media_backend_env -body {
        list [expr {[tacky media backend] eq [tacky_test_backend]}] \
            [expr {"another-rtc" in [tacky media list]}]
    } -result {1 1}

test media-backend-opening-is-quiet {a backend that opens emits nothing} \
    {*}$media_backend_env -body {
        set out {}
        foreach e $::_emitted {
            if {[lindex $e 0] eq "media"} { lappend out $e }
        }
        set out
    } -result {}

test media-backend-capabilities {another-rtc reports what it can do} \
    -constraints anotherRtc {*}$media_backend_env -body {
        list [tacky media backend] [dict get [tacky media capabilities] audioDevices]
    } -result {another-rtc 1}

test media-backend-selection-is-before-clients \
    {a backend is open by the time a call could start} \
    {*}$media_backend_env -body {
        expr {[::tacky::media backend] ne ""}
    } -result 1

# tacky_env always builds the default taco_type, so these construct their own.
test media-backend-explicit-another-rtc {naming another-rtc selects it} -setup {
    mb_another_rtc 1
} -body {
    taco_type create ::taco_mb -transient 1 -media-backend another-rtc
    set got [::taco_mb media backend]
    ::taco_mb destroy
    set got
} -cleanup mb_restore -result another-rtc

test media-backend-is-required {a taco_type with no backend named does not construct} -body {
    catch {taco_type create ::taco_mb -transient 1} err
    catch {::taco_mb destroy}
    set err
} -match glob -result {*-media-backend is required: webrtc, another-rtc, host, remote, auto}

test media-backend-native-alone-is-not-a-choice \
    {-media native says nothing about the backend, so it is still required} -body {
    catch {taco_type create ::taco_mb -transient 1 -media native} err
    catch {::taco_mb destroy}
    set err
} -match glob -result {*-media-backend is required: webrtc, another-rtc, host, remote, auto}

test media-backend-remote-spelling {-media remote is -media-backend remote} -body {
    taco_type create ::taco_mb -transient 1 -media remote
    set got [::taco_mb media backend]
    ::taco_mb destroy
    ::tacky::media close
    ::tacky::media open [tacky_test_backend]
    set got
} -result remote

test media-backend-unknown-is-an-error {an unknown backend is refused with the list} -body {
    catch {taco_type create ::taco_mb -transient 1 -media-backend nosuchbackend} err
    catch {::taco_mb destroy}
    set err
} -match glob -result {*media backend nosuchbackend would not open: not a media backend (one of webrtc, another-rtc, host, remote, auto)}

test media-backend-missing-webrtc-is-an-error-not-a-fallback \
    {webrtc with no library does not construct, though another-rtc is there} -setup {
    mb_another_rtc 1
} -body {
    set rc [catch {taco_type create ::taco_mb -transient 1 \
        -media-backend webrtc -webrtc-lib /nonexistent/libtacky_webrtc.so} err]
    catch {::taco_mb destroy}
    set st [::tacky::media status]
    list $rc [string match {*media backend webrtc would not open: no library at /nonexistent/libtacky_webrtc.so} $err] \
        [dict get $st requested] [dict get $st fallback] [dict get $st backend]
} -cleanup mb_restore -result {1 1 webrtc 0 {}}

test media-backend-missing-another-rtc-is-an-error-not-a-fallback \
    {another-rtc with its natives absent does not construct and opens no webrtc} -setup {
    mb_another_rtc 0
} -body {
    set rc [catch {taco_type create ::taco_mb -transient 1 -media-backend another-rtc} err]
    catch {::taco_mb destroy}
    list $rc [string match {*media backend another-rtc would not open: its native extensions are not in this build} $err] \
        [dict get [::tacky::media status] fallback]
} -cleanup mb_restore -result {1 1 0}

test media-backend-bare-webrtc-name-is-the-linkers \
    {a -webrtc-lib with no directory is not probed for but loaded, the dynamic linker searching for it; one it cannot find is the linker's error, and the backend does not open} -body {
    set rc [catch {taco_type create ::taco_mb -transient 1 \
        -media-backend webrtc -webrtc-lib libtacky_webrtc_nowhere.so} err]
    catch {::taco_mb destroy}
    list $rc $err
} -match glob -result {1 {*media backend webrtc would not open: couldn't load file "libtacky_webrtc_nowhere.so": *}}

test media-backend-primary-is-no-fallback \
    {the backend named opens as itself, not as a fallback} -setup {
    mb_another_rtc 1
} -body {
    taco_type create ::taco_mb -transient 1 -media-backend another-rtc
    set st [::taco_mb media status]
    set got [list [dict get $st backend] [dict get $st requested] [dict get $st fallback]]
    ::taco_mb destroy
    set got
} -cleanup mb_restore -result {another-rtc another-rtc 0}

test media-backend-old-names-are-another-rtc \
    {the first name, datachannel and rtc, the old names, open another-rtc with one warning per process} -setup {
    mb_another_rtc 1
    set ::taco_media::OldNameWarned 0
} -body {
    set lines [mb_logging {
        taco_type create ::taco_mb -transient 1 -media-backend datachannel
        set a [list [::taco_mb media backend] [dict get [::taco_mb media status] requested]]
        ::taco_mb destroy
        taco_type create ::taco_mb -transient 1 -media-backend rtc
        set b [::taco_mb media backend]
        ::taco_mb destroy
        taco_type create ::taco_mb -transient 1 -media-backend fartc
        set c [list [::taco_mb media backend] [dict get [::taco_mb media status] requested]]
        ::taco_mb destroy
    }]
    set warned [llength [lsearch -all -glob $lines {*-media-backend * is the old name of another-rtc*}]]
    list $a $b $c $warned
} -cleanup mb_restore -result {{another-rtc another-rtc} another-rtc {another-rtc another-rtc} 1}

test media-backend-auto-takes-the-named-webrtc-library \
    {auto with -webrtc-lib is webrtc, and that library missing is the error} -setup {
    mb_another_rtc 1
} -body {
    catch {taco_type create ::taco_mb -transient 1 \
        -media-backend auto -webrtc-lib /nonexistent/libtacky_webrtc.so} err
    catch {::taco_mb destroy}
    list [string match {*media backend webrtc would not open: no library at /nonexistent/libtacky_webrtc.so} $err] \
        [dict get [::tacky::media status] requested]
} -cleanup mb_restore -result {1 auto}

test media-backend-auto-without-webrtc-is-another-rtc \
    {auto with no webrtc library beside the executable opens another-rtc} \
    -constraints noWebrtcBesideExe -setup {
    mb_another_rtc 1
} -body {
    taco_type create ::taco_mb -transient 1 -media-backend auto
    set st [::taco_mb media status]
    set got [list [dict get $st backend] [dict get $st requested] [dict get $st fallback]]
    ::taco_mb destroy
    set got
} -cleanup mb_restore -result {another-rtc auto 0}

test media-backend-auto-with-neither-names-both \
    {auto with neither backend in the build does not construct, and says why for each} \
    -constraints noWebrtcBesideExe -setup {
    mb_another_rtc 0
} -body {
    catch {taco_type create ::taco_mb -transient 1 -media-backend auto} err
    catch {::taco_mb destroy}
    set err
} -cleanup mb_restore -match glob -result "*media backend auto would not open: neither webrtc (no library at $::mb_webrtc_beside) nor another-rtc (its native extensions are not in this build) is in this build"

test media-backend-backends-lists-the-build \
    {backends names the open backend as open} \
    {*}$media_backend_env -body {
        dict get [tacky media backends] [tacky media backend]
    } -result open

test media-backend-backends-leaves-out-absent-natives \
    {another-rtc on the lib/stubs stand-ins is not in this build} -setup {
    mb_another_rtc 0
} -body {
    dict exists [::tacky::media backends] another-rtc
} -cleanup mb_restore -result 0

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
        mb_another_rtc 1
    } -extra-cleanup {
        mb_restore
        removeDirectory media-pref
    }]
}

test media-backend-old-setting-is-ignored \
    {a media_backend setting left by an older build does not pick the backend} \
    {*}[media_pref_env] -body {
        taco_type create ::taco_mb -transient 1 -config-dir $::media_pref_dir -media-backend another-rtc
        ::taco_mb setting set -key media_backend -value host
        ::taco_mb destroy
        taco_type create ::taco_mb -transient 1 -config-dir $::media_pref_dir -media-backend another-rtc
        set got [::taco_mb media backend]
        ::taco_mb destroy
        set got
    } -result another-rtc
