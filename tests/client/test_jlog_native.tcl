# jlog's native-logger levels applied late (applynative), and the `log`
# module's get_native_level and set_file as a front end reaches them through
# ::tacky. test_jlog.tcl covers the instance methods themselves.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# Every native source's level goes through the native backends' adapter
# (tacky::media::native), which backend requires only once a native backend is
# asked for; until then it is not here, so a test can stand in for it
# arriving with the webrtc library.
testConstraint noNativeAdapter [expr {[info commands ::tacky::media::native::set-log-level] eq ""}]

set late {
    -setup {
        jlog_type create jprobe -logproc {apply {{opts} {}}}
        set ::webrtc_calls {}
    }
    -cleanup {
        catch {rename ::tacky::media::native::set-log-level {}}
        catch {jprobe set_native_level -level none}
        jprobe destroy
        unset -nocomplain ::webrtc_calls
    }
}

# The adapter arriving after the level was asked for; what it is asked
# for webrtc is recorded.
proc webrtc_arrives {} {
    namespace eval ::tacky::media::native {}
    proc ::tacky::media::native::set-log-level {source args} {
        if {$source eq "webrtc"} { lappend ::webrtc_calls $args }
    }
}

test jlog-applynative-hands-a-late-library-its-level {a level asked for before the library loaded reaches it once applynative runs} \
    -constraints noNativeAdapter {*}$late -body {
        jprobe set_native_level -source webrtc -level debug
        set before $::webrtc_calls
        webrtc_arrives
        jprobe applynative -source webrtc
        list $before $::webrtc_calls [jprobe getLevel ::webrtc]
    } -result {{} {{debug {::jprobe nativeLog webrtc}}} verbose}

test jlog-applynative-skips-sources-left-at-none {applynative with no -source touches only the sources that were given a level} \
    -constraints noNativeAdapter {*}$late -body {
        webrtc_arrives
        jprobe applynative
        set untouched $::webrtc_calls
        jprobe set_native_level -source webrtc -level warning
        set ::webrtc_calls {}
        jprobe applynative
        list $untouched $::webrtc_calls [jprobe get_native_level -source rtcma]
    } -result {{} {{warning {::jprobe nativeLog webrtc}}} none}

test jlog-applynative-rejects-an-unknown-source {applynative names the sources it knows when given another} \
    {*}$late -body {
        jprobe applynative -source telepathy
    } -returnCodes error -match glob -result {unknown native log source "telepathy": must be one of libdatachannel, rtcma*}

# -- the log module through ::tacky -------------------------------------------

set module_common [tacky_env -extra-setup {
    set ::sink [jlog cget -logproc]
} -extra-cleanup {
    jlog set_native_level -level none
    jlog set_file -path ""
    jlog configure -logproc $::sink
    unset -nocomplain ::sink
    catch {removeDirectory log-module}
}]

test log-get_native_level-through-tacky {the log module reads back the native level it set, per source} \
    {*}$module_common -body {
        tacky log set_native_level -source rtcma -level info
        list [tacky log get_native_level -source rtcma] [tacky log get_native_level -source libdatachannel]
    } -result {info none}

test log-get_native_level-needs-a-source {the log module has no single native level to report either} \
    {*}$module_common -body {
        tacky log get_native_level
    } -returnCodes error -match glob -result {-source is required*}

test log-set_file-through-tacky-writes-there {set_file from a front end sends later records to that file, created private} \
    {*}$module_common -body {
        set dir [makeDirectory log-module]
        set path [file join $dir sub front.log]
        tacky log set_file -path $path
        tacky log write -level error -text "from the front end" -obj gui.test
        set fh [open $path r]; set text [read $fh]; close $fh
        list [tacky log get_file] [string match "*gui.test: from the front end*" $text] \
            [expr {$::tcl_platform(platform) ne "unix"
                   || [format %o [expr {[file attributes $path -permissions] & 0o777}]] eq "600"}]
    } -result [list [file join [temporaryDirectory] log-module sub front.log] 1 1]

test log-set_file-empty-through-tacky {an empty path from a front end puts the log back on stderr} \
    {*}$module_common -body {
        set dir [makeDirectory log-module]
        tacky log set_file -path [file join $dir front.log]
        tacky log set_file -path ""
        list [tacky log get_file] [lindex [jlog cget -logproc] end]
    } -result {{} stderrWriter}
