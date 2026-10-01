# jlog's native-logger levels applied late (applynative), and the `log`
# module's getnativelevel and setfile as a front end reaches them through
# ::tacky. test_jlog.tcl covers the instance methods themselves.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# The webrtc logger belongs to a library loaded later, if at all; in this
# build it is not there, so a test can stand in for it arriving.
testConstraint noWebrtcLogger [expr {[info commands ::tacky::media::webrtc::set-log-level] eq ""}]

set late {
    -setup {
        jlog_type create jprobe -logproc {apply {{opts} {}}}
        set ::webrtc_calls {}
    }
    -cleanup {
        catch {rename ::tacky::media::webrtc::set-log-level {}}
        catch {jprobe setnativelevel -level none}
        jprobe destroy
        unset -nocomplain ::webrtc_calls
    }
}

# The library registering its log command after the level was asked for.
proc webrtc_arrives {} {
    namespace eval ::tacky::media::webrtc {}
    proc ::tacky::media::webrtc::set-log-level {args} { lappend ::webrtc_calls $args }
}

test jlog-applynative-hands-a-late-library-its-level {a level asked for before the library loaded reaches it once applynative runs} \
    -constraints noWebrtcLogger {*}$late -body {
        jprobe setnativelevel -source webrtc -level debug
        set before $::webrtc_calls
        webrtc_arrives
        jprobe applynative -source webrtc
        list $before $::webrtc_calls [jprobe getLevel ::webrtc]
    } -result {{} {{debug {::jprobe nativeLog webrtc}}} verbose}

test jlog-applynative-skips-sources-left-at-none {applynative with no -source touches only the sources that were given a level} \
    -constraints noWebrtcLogger {*}$late -body {
        webrtc_arrives
        jprobe applynative
        set untouched $::webrtc_calls
        jprobe setnativelevel -source webrtc -level warning
        set ::webrtc_calls {}
        jprobe applynative
        list $untouched $::webrtc_calls [jprobe getnativelevel -source rtcma]
    } -result {{} {{warning {::jprobe nativeLog webrtc}}} none}

test jlog-applynative-rejects-an-unknown-source {applynative names the sources it knows when given another} \
    {*}$late -body {
        jprobe applynative -source telepathy
    } -returnCodes error -match glob -result {unknown native log source "telepathy": must be one of libdatachannel, rtcma*}

# -- the log module through ::tacky -------------------------------------------

set module_common [tacky_env -extra-setup {
    set ::sink [jlog cget -logproc]
} -extra-cleanup {
    jlog setnativelevel -level none
    jlog setfile -path ""
    jlog configure -logproc $::sink
    unset -nocomplain ::sink
    catch {removeDirectory log-module}
}]

test log-getnativelevel-through-tacky {the log module reads back the native level it set, per source} \
    {*}$module_common -body {
        tacky log setnativelevel -source rtcma -level info
        list [tacky log getnativelevel -source rtcma] [tacky log getnativelevel -source libdatachannel]
    } -result {info none}

test log-getnativelevel-needs-a-source {the log module has no single native level to report either} \
    {*}$module_common -body {
        tacky log getnativelevel
    } -returnCodes error -match glob -result {-source is required*}

test log-setfile-through-tacky-writes-there {setfile from a front end sends later records to that file, created private} \
    {*}$module_common -body {
        set dir [makeDirectory log-module]
        set path [file join $dir sub front.log]
        tacky log setfile -path $path
        tacky log write -level error -text "from the front end" -obj gui.test
        set fh [open $path r]; set text [read $fh]; close $fh
        list [tacky log getfile] [string match "*gui.test: from the front end*" $text] \
            [expr {$::tcl_platform(platform) ne "unix"
                   || [format %o [expr {[file attributes $path -permissions] & 0o777}]] eq "600"}]
    } -result [list [file join [temporaryDirectory] log-module sub front.log] 1 1]

test log-setfile-empty-through-tacky {an empty path from a front end puts the log back on stderr} \
    {*}$module_common -body {
        set dir [makeDirectory log-module]
        tacky log setfile -path [file join $dir front.log]
        tacky log setfile -path ""
        list [tacky log getfile] [lindex [jlog cget -logproc] end]
    } -result {{} stderrWriter}
