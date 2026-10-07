# tacky::core::wire's argv handling and boot: the directory role's secrets (the
# component password, the broker token) come in through a file or the
# environment and never have to be on the command line, where every user of
# the host reads them (::tacky::core::wire::fill_secrets); ::tacky::core::wire::boot is
# what every host calls to bring backend up behind its sink.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::core::wire

set secretFile [makeFile "hunter2\n" tackyd-secret.txt]
set tokenFile [makeFile "tok-123" tackyd-token.txt]

proc clearEnv {} {
    foreach v {TACKYD_DIRECTORY_SECRET TACKYD_DIRECTORY_TOKEN} {
        catch {unset ::env($v)}
    }
}

test tackyd-1.1 {no roles, no secrets: the args pass through untouched} -setup clearEnv -body {
    ::tacky::core::wire::fill_secrets {-transient 1 -config-dir /tmp/x}
} -result {-transient 1 -config-dir /tmp/x}

test tackyd-1.2 {the directory secret from a file lands in the -directory dict} -setup clearEnv -body {
    set args [::tacky::core::wire::fill_secrets [list -directory-secret-file $secretFile \
        -directory {domain people.test host 127.0.0.1 port 5347 name {My Directory}}]]
    list [lsearch -exact $args -directory-secret-file] [dict get [lindex $args 1] secret] \
        [dict get [lindex $args 1] name]
} -result {-1 hunter2 {My Directory}}

test tackyd-1.3 {the environment supplies the secret and is scrubbed afterwards} -setup clearEnv -body {
    set ::env(TACKYD_DIRECTORY_SECRET) fromenv
    set args [::tacky::core::wire::fill_secrets {-directory {domain people.test host 127.0.0.1 port 5347}}]
    list [dict get [lindex $args 1] secret] [info exists ::env(TACKYD_DIRECTORY_SECRET)]
} -result {fromenv 0}

test tackyd-1.4 {a secret already in the dict wins over the environment} -setup clearEnv -body {
    set ::env(TACKYD_DIRECTORY_SECRET) fromenv
    set args [::tacky::core::wire::fill_secrets {-directory {domain people.test secret onargv}}]
    dict get [lindex $args 1] secret
} -result onargv

test tackyd-1.5 {the directory takes its secret and token, from a file and the environment} -setup clearEnv -body {
    set ::env(TACKYD_DIRECTORY_SECRET) dsec
    set args [::tacky::core::wire::fill_secrets [list -directory-token-file $tokenFile \
        -directory {domain people.test host 127.0.0.1 port 5347 broker http://localhost:8080}]]
    set cfg [lindex $args 1]
    list [lindex $args 0] [dict get $cfg secret] [dict get $cfg token] [dict get $cfg broker]
} -result {-directory dsec tok-123 http://localhost:8080}

test tackyd-1.6 {a secret for a role that is not configured is dropped, not passed to backend} -setup clearEnv -body {
    set ::env(TACKYD_DIRECTORY_SECRET) unused
    list [::tacky::core::wire::fill_secrets {-transient 1}] [info exists ::env(TACKYD_DIRECTORY_SECRET)]
} -result {{-transient 1} 0}

test tackyd-1.7 {a missing secret file is an error that names the option} -setup clearEnv -body {
    catch {::tacky::core::wire::fill_secrets {-directory-secret-file /nonexistent/secret -directory {domain people.test}}} err
    string match "-directory-secret-file /nonexistent/secret: *" $err
} -result 1

test tackyd-1.8 {::tacky::core::wire::split_argv still hands the file options to the backend side} -body {
    lindex [::tacky::core::wire::split_argv {--debug-level info --directory-secret-file /run/s -directory {domain x}}] 1
} -result {-directory-secret-file /run/s -directory {domain x}}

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
    clearEnv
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
    clearEnv
}
proc bootSink {msg} { lappend ::bootFrames $msg }

test tackyd-3.1 {boot creates backend with the backend options, the debug flags taken off and the secret filled} -setup bootSetup -body {
    set ::env(TACKYD_DIRECTORY_SECRET) from-env
    ::tacky::core::wire::boot bootSink --transient 1 --debug-level [jlog cget -defaultlevel] \
        -directory {domain people.test}
    list $::bootCreated [info exists ::env(TACKYD_DIRECTORY_SECRET)]
} -cleanup bootCleanup -result {{create ::tacky::backend {-transient 1 -directory {domain people.test secret from-env}}} 0}

test tackyd-3.2 {boot installs the sink before backend exists, so the constructor's events reach the host} -setup bootSetup -body {
    ::tacky::core::wire::boot bootSink -transient 1
    set ::bootFrames
} -cleanup bootCleanup -result {{["event","account","Added",{"acc":"a@b"}]}}

test tackyd-3.3 {a secret file boot cannot read stops it before backend is created} -setup bootSetup -body {
    set ::bootCreated none
    list [catch {::tacky::core::wire::boot bootSink -directory-secret-file /nonexistent/secret} err] $err $::bootCreated
} -cleanup bootCleanup -match glob -result {1 {-directory-secret-file /nonexistent/secret: *} none}

removeFile tackyd-secret.txt
removeFile tackyd-token.txt
