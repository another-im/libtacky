package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# tacky_bg::report is what every boot of backend installs as bgerror (tacky::core::wire, tacky_init).
# Drive it directly: provoking a real background error would need a real bug.

proc _bgLogCapture {record} {
    lappend ::_bgLog $record
}

# Reporting from inside the log sink is the reentrant case.
proc _bgLogReenter {record} {
    lappend ::_bgLog $record
    set ::errorInfo reenter-trace
    ::tacky_bg::report reenter
}

set bgenv [tacky_env -capture-emit 1 -extra-setup {
    set ::_bgLog {}
    set ::_bgSavedLogproc [jlog cget -logproc]
    jlog configure -logproc _bgLogCapture
    set ::tacky_bg::lastEmit {}
    set ::tacky_bg::reporting 0
} -extra-cleanup {
    jlog configure -logproc $::_bgSavedLogproc
    set ::tacky_bg::lastEmit {}
    unset -nocomplain ::_bgLog ::_bgSavedLogproc
}]

test bgerror-logs-and-emits {a background error is logged and handed to the frontend} \
    {*}$bgenv -body {
        set ::errorInfo "boom\n    while executing"
        ::tacky_bg::report boom
        set emit [lindex $::_emitted 0]
        set eargs [lrange $emit 2 end]
        list [llength $::_bgLog] [llength $::_emitted] \
            [lrange $emit 0 1] [dict get $eargs -message] \
            [string match "boom*while executing" [dict get $eargs -errorinfo]]
    } -result {1 1 {error <Background>} boom 1}

test bgerror-suppresses-a-repeat {a repeat is logged but not emitted twice} \
    {*}$bgenv -body {
        set ::errorInfo boom
        ::tacky_bg::report boom
        ::tacky_bg::report boom
        ::tacky_bg::report other
        list [llength $::_bgLog] [llength $::_emitted]
    } -result {3 2}

# A trace blanks a value where the call names it, and everywhere else it
# turns up too: an error's own message quoting the text it choked on, a
# command further down that got the value as a plain argument, a key quoted
# bare. A value shorter than four characters is left where it is not named
# (it would shred the trace), and a `$var` in a frame's source text is not
# a value.
test bgerror-redacts-a-sensitive-value-wherever-it-is-quoted {the values of -body, -password and an aesgcm key are blanked in the message and every frame, short values and source text kept} \
    {*}$bgenv -body {
        set frag [string repeat ab 44]
        set ::errorInfo "expected integer but got \"wherefore art thou\"
    while executing
\"incr n \$body\"
    (procedure \"Count\" line 2)
    invoked from within
\"Count {wherefore art thou} hunter2-pw $frag\"
    invoked from within
\"::tacky::backend message send -acc a@b -chat r@m -body {wherefore art thou} -command x\"
    (\"after\" script)
    invoked from within
\"::tacky::core::wire::dispatch {\[\"account\",\"add\",{\"acc\":\"a@b\",\"password\":\"hunter2-pw\",\"url\":\"aesgcm://h/x#$frag\",\"desc\":\"ok\"},3\]}\"
    invoked from within
\"j body -body \$text -tag ok\""
        ::tacky_bg::report "expected integer but got \"wherefore art thou\" (got \"ok\")"
        set eargs [lrange [lindex $::_emitted 0] 2 end]
        set all [list [dict get $eargs -message] [dict get $eargs -errorinfo] $::_bgLog]
        list [regexp {wherefore|hunter2|abab} $all] \
            [string match {expected integer but got "\[redacted\]" (got "ok")} [dict get $eargs -message]] \
            [string match {*Count {\[redacted\]} \[redacted\] \[redacted\]*} [dict get $eargs -errorinfo]] \
            [string match {*incr n $body*} [dict get $eargs -errorinfo]]
    } -result {0 1 1 1}

# A <MethodError>'s trace may not hold the call's arguments at all (only
# tacky_call's own frame, in its source text), while its message quotes one:
# the values come from the call itself.
test methoderror-redacts-the-calls-values-from-its-arguments {tacky_call blanks a -body value its error message quotes though no frame names it} \
    {*}$bgenv -body {
        proc ::_bgCountingTaco {args} {
            error "expected integer but got \"[dict get [lrange $args 2 end] -body]\""
        }
        tacky_call ::_bgCountingTaco message send -acc a@b -chat r@m \
            -body {to be or not to be} -command {list}
        rename ::_bgCountingTaco {}
        set eargs [lrange [lindex $::_emitted 0] 2 end]
        list [regexp {to be or not} [list [dict get $eargs -message] [dict get $eargs -errorinfo]]] \
            [dict get $eargs -message]
    } -result {0 {expected integer but got "[redacted]"}}

test bgerror-does-not-recurse {a report raised while reporting is not re-entered} \
    {*}$bgenv -body {
        jlog configure -logproc _bgLogReenter
        set ::errorInfo boom
        ::tacky_bg::report boom
        list [llength $::_bgLog] [llength $::_emitted]
    } -result {1 1}

# The re-entered report has no log to go to and writes its trace to stderr,
# which a daemon's host may well keep: blanked like the rest. In a child, to
# read its stderr.
test bgerror-reentered-trace-is-redacted-on-stderr {a report raised while reporting writes its trace to stderr without the secrets, the text or the key} \
    -setup {
        set root [file normalize [file join [file dirname [info script]] .. ..]]
        set child [makeFile [subst -nocommands -nobackslashes {
            lappend auto_path [file join $root tacky] [file join $root tacky stubs] \
                {*}[glob -nocomplain -type d [file join $root _build/ext *]]
            package require tacky::xmpp::client
            set ::tacky_bg::reporting 1
            set ::errorInfo "boom\n    invoked from within\n\"::tacky::backend message send -chat r@m -body SECRET1 -password SECRET2 -url aesgcm://h/x#[string repeat ab 44]\""
            ::tacky_bg::report boom
        }] bg-reenter.tcl]
        set errfile [file join [temporaryDirectory] bg-reenter.err]
    } -body {
        exec [info nameofexecutable] $child 2> $errfile
        set err [viewFile bg-reenter.err]
        list [regexp {SECRET|abab} $err] [string match "*-body <redacted>*aesgcm://h/x#<redacted>*" $err]
    } -cleanup {
        removeFile bg-reenter.tcl
        file delete -force $errfile
    } -result {0 1}

# A component is handed its shared secret as -secret (tacky::xmpp::component), and
# an account its password as -password; a throw beneath them puts the whole command in
# errorInfo (review 2026-09-24, finding 5).
test bgerror-redacts-secrets {-secret/-password/-passphrase values and JSON secret fields are blanked in the log and on the wire} \
    {*}$bgenv -body {
        set ::errorInfo "couldn't execute \"/nonexistent/helper\": no such file or directory
    while executing
\"open |\[list {*}\$options(-command) 2>@stderr\] r+\"
    invoked from within
\"::tacky::xmpp::component new -domain example.org -secret {correct horse battery} -command {apply {{h e} {puts \"component: \$e\"}}}\"
    invoked from within
\"::tacky::backend account add -acc a@b -password hunter2 -command x\"
    (\"after\" script)
\[\"storage\",\"unlock\",{\"acc\":\"a@b\",\"secret\":\"hunter2\"},3\]"
        ::tacky_bg::report {storage unlock -secret hunter2 failed}
        set info [dict get [lrange [lindex $::_emitted 0] 2 end] -errorinfo]
        set msg [dict get [lrange [lindex $::_emitted 0] 2 end] -message]
        set logged [join $::_bgLog \n]
        list [string match "*correct horse*" $info] [string match "*hunter2*" $info] \
            [string match "*hunter2*" $msg] [string match "*hunter2*" $logged] \
            [string match "*correct horse*" $logged] \
            [string match "*-secret <redacted> -command*" $info] \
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
\"::tacky::backend account add -acc a@b -token tok-SECRET1 -fast_token SECRET2 -command x\"
    invoked from within
\"::tacky::backend storage unlock -key SECRET3 -deviceKey SECRET4\"
    invoked from within
\"::tacky::core::wire::dispatch {\[\"storage\",\"unlock\",{\"key\":\"SECRET5\",\"deviceKey\":\"SECRET6\",\"token\":\"SECRET7\"},3\]}\""
        ::tacky_bg::report boom
        set info [dict get [lrange [lindex $::_emitted 0] 2 end] -errorinfo]
        list [regexp {SECRET} $info] [regexp {SECRET} [join $::_bgLog \n]] \
            [string match "*-token <redacted> -fast_token <redacted> -command x*" $info] \
            [string match {*"key":"<redacted>","deviceKey":"<redacted>","token":"<redacted>"*} $info]
    } -result {0 0 1 1}

# A split store's presence key K2 (2026-10-20) travels as -mainKey and
# -mainDeviceKey beside K1's -key and -deviceKey, in unlock, split, set_pin
# and set_device_key, option and JSON key alike; until the review of
# 2026-10-20 it reached the trace in the clear where K1 beside it was
# blanked. Each value is long enough to be looked for elsewhere too, so a
# frame further down that got K2 as a plain argument is blanked as well.
test bgerror-redacts-the-main-tier-keys {-mainKey and -mainDeviceKey and their JSON keys are blanked, and their values wherever they recur} \
    {*}$bgenv -body {
        set ::errorInfo "boom
    (procedure \"::tacky::core::keyring::set_slot\" line 1)
    invoked from within
\"::tacky::core::keyring::set_slot /c/data.keys device SECRET9 x\"
    invoked from within
\"::tacky::backend storage unlock -key SECRET1 -mainKey SECRET9 -mainDeviceKey SECRET9\"
    invoked from within
\"::tacky::backend storage split -pin 123456 -deviceKey SECRET3 -mainDeviceKey SECRET4\"
    invoked from within
\"::tacky::core::wire::dispatch {\[\"storage\",\"unlock\",{\"key\":\"SECRET5\",\"mainKey\":\"SECRET6\",\"mainDeviceKey\":\"SECRET7\"},3\]}\""
        ::tacky_bg::report boom
        set info [dict get [lrange [lindex $::_emitted 0] 2 end] -errorinfo]
        list [regexp {SECRET} $info] [regexp {SECRET} [join $::_bgLog \n]] \
            [string match "*unlock -key <redacted> -mainKey <redacted> -mainDeviceKey <redacted>*" $info] \
            [string match "*-deviceKey <redacted> -mainDeviceKey <redacted>*" $info] \
            [string match {*"key":"<redacted>","mainKey":"<redacted>","mainDeviceKey":"<redacted>"*} $info] \
            [string match {*data.keys device \[redacted\] x*} $info]
    } -result {0 0 1 1 1 1}

# An account's proxy carries its login (account.tcl, proxy.tcl): the URL
# `account set` takes and the route dict conn takes, option and JSON key.
test bgerror-redacts-the-proxy-login {-proxy and its JSON key are blanked, the login nowhere in the trace} \
    {*}$bgenv -body {
        set ::errorInfo "boom
    invoked from within
\"::tacky::backend account set -acc a@b -proxy socks5://alice:SECRET1@proxy.example:1080 -command x\"
    invoked from within
\"conn configure -proxy {host 127.0.0.1 port 9050 username u password SECRET2}\"
    invoked from within
\"::tacky::core::wire::dispatch {\[\"account\",\"set\",{\"acc\":\"a@b\",\"proxy\":\"socks5://bob:SECRET3@p:1080\"},3\]}\""
        ::tacky_bg::report {set failed for socks5://alice:SECRET1@proxy.example:1080}
        set rec [lrange [lindex $::_emitted 0] 2 end]
        set info [dict get $rec -errorinfo]
        list [regexp {SECRET} $info] [regexp {SECRET} [dict get $rec -message]] \
            [regexp {SECRET} [join $::_bgLog \n]] \
            [string match "*-proxy <redacted> -command x*" $info] \
            [string match {*"proxy":"<redacted>"*} $info]
    } -result {0 0 0 1 1}

# An OAuth sign-in (XEP-0493) carries the access and refresh tokens as
# options (`account add`, the connection's -oauth-token), and a token
# endpoint's answer and request name them and the PKCE verifier as JSON
# keys and form fields: blanked alike, and wherever else they are quoted.
test bgerror-redacts-oauth-tokens {-oauth_token, -oauth_refresh_token, -oauth-token, an authorization -code (not return -code), -oauth_client_secret and the access_token, refresh_token, code_verifier and client_secret JSON keys are blanked} \
    {*}$bgenv -body {
        set ::errorInfo "boom near OAUTHSECRET6
    invoked from within
\"::tacky::backend account add -acc a@b -oauth_token OAUTHSECRET1 -oauth_refresh_token OAUTHSECRET2 -command x\"
    invoked from within
\"conn ::c -host b -oauth-token OAUTHSECRET3 -autoreconnect 0\"
    invoked from within
\"::tacky::backend account oauth_finish -acc a@b -code OAUTHSECRET7 -state st\"
    invoked from within
\"return -code error boom\"
    invoked from within
\"TokenAnswer {status 200 body {{\"access_token\":\"OAUTHSECRET4\",\"refresh_token\":\"OAUTHSECRET5\",\"code_verifier\":\"OAUTHSECRET6\",\"client_secret\":\"OAUTHSECRET8\"}}}\"
    invoked from within
\"::tacky::backend account add -acc a@b -oauth_client_secret OAUTHSECRET9 -command x\""
        ::tacky_bg::report boom
        set info [dict get [lrange [lindex $::_emitted 0] 2 end] -errorinfo]
        list [regexp {OAUTHSECRET} $info] [regexp {OAUTHSECRET} [join $::_bgLog \n]] \
            [string match "*-oauth_token <redacted> -oauth_refresh_token <redacted> -command x*" $info] \
            [string match "*-oauth-token <redacted> -autoreconnect*" $info] \
            [string match {*"access_token":"<redacted>","refresh_token":"<redacted>"*} $info] \
            [string match "*-code <redacted> -state st*" $info] \
            [string match "*return -code error boom*" $info] \
            [string match "*-oauth_client_secret <redacted> -command x*" $info]
    } -result {0 0 1 1 1 1 1 1}

# A message's text is the user's, and under OMEMO it is end-to-end
# plaintext the server never sees: a `message send` or `edit` that throws
# beneath it puts -body in errorInfo (an `after` script, the embedded
# backend's frame), and a `send_file` its -desc. Blanked like a secret, in
# the log and in the event, braces and escaped quotes and all.
test bgerror-redacts-message-text {-body and -desc values and their JSON keys are blanked} \
    {*}$bgenv -body {
        set ::errorInfo "boom
    invoked from within
\"::tacky::backend message send -acc a@b -chat r@m -body {wherefore {art} thou SECRET1} -command x\"
    (\"after\" script)
    invoked from within
\"::tacky::backend message edit -acc a@b -chat r@m -body SECRET2\"
    invoked from within
\"::tacky::core::wire::dispatch {\[\"message\",\"send_file\",{\"acc\":\"a@b\",\"desc\":\"SECRET3 \\\"q\\\"\",\"url\":\"aesgcm://h/x#[string repeat ab 44]\"},3\]}\"
    invoked from within
\"::tacky::core::wire::dispatch {\[\"message\",\"send\",{\"acc\":\"a@b\",\"chat\":\"r@m\",\"body\":\"SECRET4\"},4\]}\""
        ::tacky_bg::report boom
        set info [dict get [lrange [lindex $::_emitted 0] 2 end] -errorinfo]
        list [regexp {SECRET|wherefore|abab} $info] [regexp {SECRET|wherefore|abab} [join $::_bgLog \n]] \
            [string match "*-body <redacted> -command x*" $info] \
            [string match {*"desc":"<redacted>","url":"aesgcm://h/x#<redacted>"*} $info] \
            [string match {*"body":"<redacted>"*} $info]
    } -result {0 0 1 1 1}

# errorInfo quotes a value as `list` would: in braces when they balance, to
# any depth, and with backslashes when they do not. A regular expression
# allowing one level of braces left `{ if (x) { y } } SECRET}` and
# `:\}\ face\ SECRET` in the trace, and recorded only the short first
# token as the value to blank elsewhere.
test bgerror-redacts-a-body-with-nested-braces {a -body value holding two levels of braces is blanked whole, where it is named and where the message quotes it} \
    {*}$bgenv -body {
        set text "fn() { if (x) { y } } SECRETTEXT"
        set ::errorInfo "expected integer but got \"$text\"
    invoked from within
\"::tacky::backend message send -acc a@b -chat r@m -body [list $text] -command x\""
        ::tacky_bg::report "expected integer but got \"$text\""
        set eargs [lrange [lindex $::_emitted 0] 2 end]
        set info [dict get $eargs -errorinfo]
        list [regexp {SECRETTEXT|if \(x\)} [list [dict get $eargs -message] $info $::_bgLog]] \
            [string match "*-body <redacted> -command x*" $info] \
            [dict get $eargs -message]
    } -result {0 1 {expected integer but got "[redacted]"}}

test bgerror-redacts-a-body-with-an-unbalanced-brace {a -body value that list writes with backslashes is blanked whole, where it is named and where the message quotes it} \
    {*}$bgenv -body {
        set text "smiley :\} face SECRETTEXT"
        set ::errorInfo "expected integer but got \"$text\"
    invoked from within
\"::tacky::backend message send -acc a@b -chat r@m -body [list $text] -command x\""
        ::tacky_bg::report "expected integer but got \"$text\""
        set eargs [lrange [lindex $::_emitted 0] 2 end]
        set info [dict get $eargs -errorinfo]
        list [regexp {SECRETTEXT|smiley} [list [dict get $eargs -message] $info $::_bgLog]] \
            [string match "*-body <redacted> -command x*" $info] \
            [dict get $eargs -message]
    } -result {0 1 {expected integer but got "[redacted]"}}

test bgerror-redacts-a-json-value-as-it-reads {a body a JSON frame carries with \u escapes is blanked where the message quotes it decoded} \
    {*}$bgenv -body {
        set ::errorInfo "expected integer but got \"café SECRETTEXT\"
    invoked from within
\"::tacky::core::wire::dispatch {\[\"message\",\"send\",{\"acc\":\"a@b\",\"chat\":\"r@m\",\"body\":\"caf\\u00e9 SECRETTEXT\"},4\]}\""
        ::tacky_bg::report "expected integer but got \"café SECRETTEXT\""
        set eargs [lrange [lindex $::_emitted 0] 2 end]
        set info [dict get $eargs -errorinfo]
        list [regexp {SECRETTEXT|caf} [list [dict get $eargs -message] $info $::_bgLog]] \
            [string match {*"body":"<redacted>"*} $info] \
            [dict get $eargs -message]
    } -result {0 1 {expected integer but got "[redacted]"}}

# A synchronous error answered as <MethodError> (tacky_call, for a frame whose
# -command has no -onerror) carries the call's trace: the password of the
# call it names must not ride along.
test methoderror-trace-is-redacted {tacky_call's <MethodError> blanks the secrets its -errorinfo and -message name} \
    {*}$bgenv -body {
        proc ::_bgThrowingTaco {args} { error "cannot add with -password $::_bgPw" }
        set ::_bgPw hunter2
        tacky_call ::_bgThrowingTaco account add -acc a@b -password hunter2 -command {list}
        rename ::_bgThrowingTaco {}
        set e [lindex $::_emitted 0]
        set eargs [lrange $e 2 end]
        list [lrange $e 0 1] [string match *hunter2* [dict get $eargs -errorinfo]] \
            [string match *hunter2* [dict get $eargs -message]] \
            [string match "*-password <redacted>*" [dict get $eargs -errorinfo]]
    } -result {{error <MethodError>} 0 0 1}

# The Fable review of r13, M5: a Matrix key backup's recovery key, typed by
# the user, is named -recovery_key, which the -key alternative never matched.
test methoderror-trace-blanks-a-recovery-key {a failing matrix backup_restore's <MethodError> carries no -recovery_key value in its -message or -errorinfo} \
    {*}$bgenv -body {
        set ::_bgRk "EsTc LW2K PGiF wKEo TGSs Q9Fv 8aZ1"
        proc ::_bgThrowingTaco {args} { error "MATRIX ARG not a recovery key: $::_bgRk" }
        tacky_call ::_bgThrowingTaco matrix backup_restore -acc a@b -recovery_key $::_bgRk -command {list}
        rename ::_bgThrowingTaco {}
        set eargs [lrange [lindex $::_emitted 0] 2 end]
        list [string match "*PGiF wKEo*" [dict get $eargs -errorinfo]] \
            [string match "*PGiF wKEo*" [dict get $eargs -message]] \
            [dict get $eargs -message]
    } -result {0 0 {MATRIX ARG not a recovery key: [redacted]}}
