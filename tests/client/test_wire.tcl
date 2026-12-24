# tacky::core::wire's argv handling and boot: ::tacky::core::wire::split_argv
# takes the debug flags off, -x and --x alike; ::tacky::core::wire::boot is
# what every host calls to bring backend up behind its sink.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::core::wire

test tackyd-1.1 {::tacky::core::wire::split_argv hands every option that is no debug flag to the backend side} -body {
    lindex [::tacky::core::wire::split_argv {--debug-level info --config-dir /run/s -transient 1}] 1
} -result {-config-dir /run/s -transient 1}

proc wireBgLog {record} { lappend ::wireBgLog $record }

test tackyd-2.1 {loading tacky::core::wire installs the bgerror that logs: a real background error reaches jlog} -setup {
    set ::wireBgLog {}
    set saved [jlog cget -logproc]
    jlog configure -logproc wireBgLog
    set ::tacky_bg::lastEmit {}
} -body {
    after 0 {error "wire background failure"}
    update
    list [llength $::wireBgLog] [string match "*wire background failure*" [lindex $::wireBgLog 0]]
} -cleanup {
    jlog configure -logproc $saved
    set ::tacky_bg::lastEmit {}
} -result {1 1}

# tacky_type stands in for the real one: what boot hands it, and that the
# sink already answers when the constructor emits.
proc bootSetup {} {
    set ::bootFrames {}
    rename ::tacky_type ::bootRealTacoType
    proc ::tacky_type {create name args} {
        set ::bootCreated [list $create $name $args]
        tacky emit account <Added> -acc a@b
    }
}
proc bootCleanup {} {
    rename ::tacky_type {}
    rename ::bootRealTacoType ::tacky_type
}
proc bootSink {msg} { lappend ::bootFrames $msg }

test tackyd-3.1 {boot creates backend with the backend options, the debug flags taken off} -setup bootSetup -body {
    ::tacky::core::wire::boot bootSink --transient 1 --debug-level [jlog cget -defaultlevel] \
        -config-dir /tmp/x
    set ::bootCreated
} -cleanup bootCleanup -result {create ::tacky::backend {-transient 1 -config-dir /tmp/x}}

test tackyd-3.2 {boot installs the sink before backend exists, so the constructor's events reach the host} -setup bootSetup -body {
    ::tacky::core::wire::boot bootSink -transient 1
    set ::bootFrames
} -cleanup bootCleanup -result {{["event","account","Added",{"acc":"a@b"}]}}

test tackyd-3.3 {boot takes -error-detail for the wire, 0 unless given, and hands the backend no such option} -setup bootSetup -body {
    lmap opts {{} {--error-detail 1} {-error-detail 0} {-error-detail yes} {-error-detail junk}} {
        ::tacky::core::wire::boot bootSink -transient 1 {*}$opts
        list $::tacky::core::wire::error_detail $::bootCreated
    }
} -cleanup {
    bootCleanup
    set ::tacky::core::wire::error_detail 0
} -result [lmap on {0 1 0 1 0} { list $on {create ::tacky::backend {-transient 1}} }]
