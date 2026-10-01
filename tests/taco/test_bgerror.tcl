package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# taco_bg::report is what the daemon and the backend thread install as bgerror.
# Drive it directly: provoking a real background error would need a real bug.

proc _bgLogCapture {record} {
    lappend ::_bgLog $record
}

# Reporting from inside the log sink is the reentrant case.
proc _bgLogReenter {record} {
    lappend ::_bgLog $record
    set ::errorInfo reenter-trace
    ::taco_bg::report reenter
}

set bgenv [tacky_env -capture-emit 1 -extra-setup {
    set ::_bgLog {}
    set ::_bgSavedLogproc [jlog cget -logproc]
    jlog configure -logproc _bgLogCapture
    set ::taco_bg::lastEmit {}
    set ::taco_bg::reporting 0
} -extra-cleanup {
    jlog configure -logproc $::_bgSavedLogproc
    set ::taco_bg::lastEmit {}
    unset -nocomplain ::_bgLog ::_bgSavedLogproc
}]

test bgerror-logs-and-emits {a background error is logged and handed to the frontend} \
    {*}$bgenv -body {
        set ::errorInfo "boom\n    while executing"
        ::taco_bg::report boom
        set emit [lindex $::_emitted 0]
        set eargs [lrange $emit 2 end]
        list [llength $::_bgLog] [llength $::_emitted] \
            [lrange $emit 0 1] [dict get $eargs -message] \
            [string match "boom*while executing" [dict get $eargs -errorinfo]]
    } -result {1 1 {error <Background>} boom 1}

test bgerror-suppresses-a-repeat {a repeat is logged but not emitted twice} \
    {*}$bgenv -body {
        set ::errorInfo boom
        ::taco_bg::report boom
        ::taco_bg::report boom
        ::taco_bg::report other
        list [llength $::_bgLog] [llength $::_emitted]
    } -result {3 2}

test bgerror-frontend-side-logs-and-dispatches \
    {the transport's own reporter logs over the wire and dispatches locally} \
    {*}$bgenv -body {
        set ::_bgSeen {}
        tacky listen error <Background> {apply {{eargs} {lappend ::_bgSeen $eargs}}}
        set ::errorInfo boom-trace
        tacky bgerror boom
        list [llength $::_bgLog] [llength $::_bgSeen] \
            [dict get [lindex $::_bgSeen 0] -message] \
            [dict get [lindex $::_bgSeen 0] -errorinfo]
    } -result {1 1 boom boom-trace}

test bgerror-does-not-recurse {a report raised while reporting is not re-entered} \
    {*}$bgenv -body {
        jlog configure -logproc _bgLogReenter
        set ::errorInfo boom
        ::taco_bg::report boom
        list [llength $::_bgLog] [llength $::_emitted]
    } -result {1 1}

# The directory is handed its shared secret as -secret (directory.tcl), and
# an account its password as -password; a throw beneath them puts the whole command in
# errorInfo (review 2026-09-24, finding 5).
test bgerror-redacts-secrets {-secret/-password/-passphrase values and JSON secret fields are blanked in the log and on the wire} \
    {*}$bgenv -body {
        set ::errorInfo "couldn't execute \"/nonexistent/helper\": no such file or directory
    while executing
\"open |\[list {*}\$options(-command) 2>@stderr\] r+\"
    invoked from within
\"::taco_directory create dir -domain example.org -secret {correct horse battery} -onerror {apply {{e} {puts \"directory failed: \$e\"}}}\"
    invoked from within
\"::taco account add -acc a@b -password hunter2 -command x\"
    (\"after\" script)
\[\"storage\",\"unlock\",{\"acc\":\"a@b\",\"secret\":\"hunter2\"},3\]"
        ::taco_bg::report {storage unlock -secret hunter2 failed}
        set info [dict get [lrange [lindex $::_emitted 0] 2 end] -errorinfo]
        set msg [dict get [lrange [lindex $::_emitted 0] 2 end] -message]
        set logged [join $::_bgLog \n]
        list [string match "*correct horse*" $info] [string match "*hunter2*" $info] \
            [string match "*hunter2*" $msg] [string match "*hunter2*" $logged] \
            [string match "*correct horse*" $logged] \
            [string match "*-secret <redacted> -onerror*" $info] \
            [string match "*-password <redacted> -command*" $info] \
            [string match {*"secret":"<redacted>"*} $info] \
            [string match "*/nonexistent/helper*" $info]
    } -result {0 0 0 0 0 1 1 1 1}

# `account add` carries a FAST token, `storage unlock` the key and device key
# (review 2026-09-28 L3): the same blanking, option and JSON key alike.
test bgerror-redacts-tokens-and-keys {-token, -fast_token, -key and -deviceKey and their JSON keys are blanked} \
    {*}$bgenv -body {
        set ::errorInfo "boom
    invoked from within
\"::taco account add -acc a@b -token tok-SECRET1 -fast_token SECRET2 -command x\"
    invoked from within
\"::taco storage unlock -key SECRET3 -deviceKey SECRET4\"
    invoked from within
\"::tacky::wire::dispatch {\[\"storage\",\"unlock\",{\"key\":\"SECRET5\",\"deviceKey\":\"SECRET6\",\"token\":\"SECRET7\"},3\]}\""
        ::taco_bg::report boom
        set info [dict get [lrange [lindex $::_emitted 0] 2 end] -errorinfo]
        list [regexp {SECRET} $info] [regexp {SECRET} [join $::_bgLog \n]] \
            [string match "*-token <redacted> -fast_token <redacted> -command x*" $info] \
            [string match {*"key":"<redacted>","deviceKey":"<redacted>","token":"<redacted>"*} $info]
    } -result {0 0 1 1}

# A synchronous error answered as <MethodError> (taco_call, for a frame whose
# -command has no -onerror) carries the call's trace: the password of the
# call it names must not ride along.
test methoderror-trace-is-redacted {taco_call's <MethodError> blanks the secrets its -errorinfo and -message name} \
    {*}$bgenv -body {
        proc ::_bgThrowingTaco {args} { error "cannot add with -password $::_bgPw" }
        set ::_bgPw hunter2
        taco_call ::_bgThrowingTaco account add -acc a@b -password hunter2 -command {list}
        rename ::_bgThrowingTaco {}
        set e [lindex $::_emitted 0]
        set eargs [lrange $e 2 end]
        list [lrange $e 0 1] [string match *hunter2* [dict get $eargs -errorinfo]] \
            [string match *hunter2* [dict get $eargs -message]] \
            [string match "*-password <redacted>*" [dict get $eargs -errorinfo]]
    } -result {{error <MethodError>} 0 0 1}
