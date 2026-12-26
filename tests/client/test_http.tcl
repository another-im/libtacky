# The wire's HTTP verbs (tacky/xmpp/client/http.tcl): `http
# upload`, `http download`, `http request` and `http cancel` with the
# `http <Progress>` event, over the builtin transfer backend -- the verbs
# every host but the browser tab makes its HTTP with. Against an in-process
# HTTP server on 127.0.0.1, and https against tacky-core's tls-test-server
# for the certificate answers (an account's, the installation's).
package require tcltest
namespace import ::tcltest::*

# Writes a value the schema's bounds would refuse (`setting set` checks
# them since the settings table): the readers' own leniency for a value a
# store holds from before, or one written by hand, is what is tested.
proc ::unchecked {script} {
    set saved $::tacky::core::wire::settings
    set ::tacky::core::wire::settings {}
    try { uplevel 1 $script } finally { set ::tacky::core::wire::settings $saved }
}
package require tacky::testhelpers
package require tacky::core::wire

proc until {script {ms 5000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        after 20 {set ::_tick 1}
        vwait ::_tick
    }
    return 1
}
proc pump {ms} { after $ms {set ::_pumped 1}; vwait ::_pumped }

proc the_backend {} { return [info object namespace ::tacky]::backend }
proc http {args} { [the_backend] http {*}$args }

# One verb, its -command and -onerror recorded: {ok VALUE} or {error REASON}
# once it answered, NONE until then.
proc call {verb args} {
    set ::_res NONE
    http $verb {*}$args -command {apply {{r} {set ::_res [list ok $r]}}} \
        -onerror {apply {{e} {set ::_res [list error $e]}}}
}
proc answer {{ms 10000}} {
    until {$::_res ne "NONE"} $ms
    return $::_res
}

# The http <Progress> emits captured so far for $id, as {loaded total}.
proc progress_of {id} {
    set out {}
    foreach e $::_emitted {
        if {[lrange $e 0 1] eq {http <Progress>} && [dict get [lrange $e 2 end] -id] eq $id} {
            lappend out [list [dict get [lrange $e 2 end] -loaded] [dict get [lrange $e 2 end] -total]]
        }
    }
    return $out
}
proc emitted {module event} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq $module && [lindex $e 1] eq $event} { lappend out [lrange $e 2 end] }
    }
    return $out
}

# --- the server -------------------------------------------------------------

set ::BIN ""
for {set i 0} {$i < 256} {incr i} { append ::BIN [binary format c $i] }

proc srv_start {} {
    set ::_seen {}
    set ::_conns {}
    set srv [socket -server srv_accept -myaddr 127.0.0.1 0]
    set ::_port [lindex [fconfigure $srv -sockname] 2]
    return $srv
}
proc srv_stop {srv} {
    foreach c $::_conns { catch {close $c} }
    catch {close $srv}
}
proc srv_accept {ch addr port} {
    lappend ::_conns $ch
    set ::_buf($ch) ""
    fconfigure $ch -translation binary -blocking 0
    fileevent $ch readable [list srv_read $ch]
}
proc srv_reply {ch status headers body} {
    set head "HTTP/1.1 $status\r\nContent-Length: [string length $body]\r\nConnection: close\r\n"
    foreach {k v} $headers { append head "$k: $v\r\n" }
    puts -nonewline $ch "$head\r\n$body"
}
proc srv_read {ch} {
    append ::_buf($ch) [read $ch]
    if {[eof $ch]} { catch {close $ch}; return }
    set d $::_buf($ch)
    set i [string first "\r\n\r\n" $d]
    if {$i < 0} return
    set head [string range $d 0 $i-1]
    set body [string range $d $i+4 end]
    regexp {^(\S+) (\S+)} $head -> method path
    set clen 0
    regexp -nocase {Content-Length: (\d+)} $head -> clen
    if {[string length $body] < $clen} return
    fileevent $ch readable {}
    set body [string range $body 0 $clen-1]
    lappend ::_seen [list $method $path $body $head]
    switch -glob -- $path {
        /ok* {
            srv_reply $ch "200 OK" {Content-Type image/png} [string repeat "hello-from-server." 5000]
        }
        /bin* { srv_reply $ch "200 OK" {} $::BIN }
        /busyonce* {
            # 503 with Retry-After 1 the first time, the file after
            if {[incr ::_busy($path)] == 1} {
                srv_reply $ch "503 Service Unavailable" {Retry-After 1} "busy"
            } else {
                srv_reply $ch "200 OK" {} "the file"
            }
        }
        /busy429* { srv_reply $ch "429 Too Many Requests" {} "slow down" }
        /put* { srv_reply $ch "201 Created" {} "" }
        /echo* { srv_reply $ch "200 OK" {} "echo:[string length $body]" }
        /same* { srv_reply $ch "307 Temporary Redirect" [list Location /put-after] "" }
        /other* {
            srv_reply $ch "307 Temporary Redirect" [list Location http://localhost:$::_port/put-other] ""
        }
        /local* {
            srv_reply $ch "302 Found" [list Location http://localhost:$::_port/ok] ""
        }
        /hold* { return }
        /slow* {
            puts -nonewline $ch "HTTP/1.1 200 OK\r\nContent-Length: 100000000\r\nConnection: close\r\n\r\nstart"
            flush $ch
            return
        }
        default { srv_reply $ch "404 Not Found" {} "no such thing" }
    }
    flush $ch
    catch {close $ch}
}

set plainEnv [tacky_env -capture-emit 1]
set accEnv [tacky_env -capture-emit 1 -account user@127.0.0.1]

proc scratch_left {} {
    set dir [file join [[the_backend] cget -cache-dir] http]
    llength [glob -nocomplain -directory $dir *]
}

# --- upload -------------------------------------------------------------------

test http-upload-puts-a-file-with-its-headers-and-reports-progress {an upload of a file is a PUT with the file's bytes, the headers and type asked for, answered with the status and the URL, and http <Progress> carries the host's id} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set src [makeFile [string repeat "0123456789" 20000] up.bin]
        call upload -id u1 -url http://127.0.0.1:$::_port/put -path $src \
            -headers {Authorization {Bearer x}} -type image/png
        set r [answer]
        srv_stop $srv
        removeFile up.bin
        lassign [lindex $::_seen end] method path body head
        list [lindex $r 0] [dict get [lindex $r 1] status] \
            [expr {[dict get [lindex $r 1] url] eq "http://127.0.0.1:$::_port/put"}] \
            $method [string length $body] [string match {*Authorization: Bearer x*} $head] \
            [string match {*Content-Type: image/png*} $head] [lindex [progress_of u1] end]
    } -result {ok 201 1 PUT 200001 1 1 {200001 200001}}

test http-upload-takes-a-content-type-header-as-its-type {a Content-Type among the headers (as a slot's list or a page's object carries it) becomes the body's type rather than a refused header; -type wins when both are named} \
    {*}$plainEnv -body {
        set srv [srv_start]
        call upload -id ct1 -url http://127.0.0.1:$::_port/put -data abc \
            -headers {content-TYPE image/webp X-Slot yes}
        set r1 [answer]
        set h1 [lindex $::_seen end 3]
        call upload -id ct2 -url http://127.0.0.1:$::_port/put -data abc \
            -headers {Content-Type image/webp} -type application/octet-stream
        set r2 [answer]
        set h2 [lindex $::_seen end 3]
        srv_stop $srv
        list [lindex $r1 0] [regexp -all -nocase {content-type} $h1] \
            [string match {*Content-Type: image/webp*} $h1] [string match {*X-Slot: yes*} $h1] \
            [lindex $r2 0] [string match {*Content-Type: application/octet-stream*} $h2] \
            [regexp -all -nocase {content-type} $h2]
    } -result {ok 1 1 1 ok 1 1}

test http-upload-sends-bytes-exactly-and-keeps-no-scratch-file {-data is sent byte for byte (any byte, not text) with POST, and the scratch file it crossed through is gone once the upload answered} \
    {*}$plainEnv -body {
        set srv [srv_start]
        call upload -id u2 -method POST -url http://127.0.0.1:$::_port/echo -data $::BIN
        set r [answer]
        srv_stop $srv
        lassign [lindex $::_seen end] method path body head
        list [lindex $r 0] [dict get [lindex $r 1] status] [dict get [lindex $r 1] body] \
            $method [expr {$body eq $::BIN}] [scratch_left]
    } -result {ok 200 echo:256 POST 1 0}

test http-upload-follows-a-redirect-only-within-its-origin {an upload redirected within its origin is repeated there; one sent to another host is refused and that host is never dialed} \
    {*}$plainEnv -body {
        set srv [srv_start]
        call upload -id u3 -url http://127.0.0.1:$::_port/same -data abc
        set same [answer]
        call upload -id u4 -url http://127.0.0.1:$::_port/other -data abc
        set other [answer]
        srv_stop $srv
        list [lindex $same 0] [dict get [lindex $same 1] status] \
            [expr {[dict get [lindex $same 1] url] eq "http://127.0.0.1:$::_port/put-after"}] \
            [lindex $other 0] [string match "redirect refused: http://localhost:*/put-other" [lindex $other 1]] \
            [lmap s $::_seen {lindex $s 1}]
    } -result {ok 201 1 error 1 {/same /put-after /other}}

test http-upload-with-a-secret-goes-within-its-origin {an upload of a secret, said or seen, is repeated within its origin and refused at a redirect to another, with nothing sent there} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set src [makeFile opaque secret-up.txt]
        set out [lmap more [list {-data opaque -secret_body 1} {-data code=x} [list -path $src -secret_body 1]] {
            lmap path {/same /other} {
                set ::_seen {}
                call upload -id s1 -url http://127.0.0.1:$::_port$path {*}$more
                set r [answer]
                list [lindex $r 0] [string match "redirect refused: http://localhost:*" [lindex $r 1]] [llength $::_seen]
            }
        }]
        srv_stop $srv
        removeFile secret-up.txt
        list $out [scratch_left] \
            [catch {http upload -id s2 -url http://127.0.0.1:1/ -data x -secret_body maybe -command list} m] $m
    } -result {{{{ok 0 2} {error 1 1}} {{ok 0 2} {error 1 1}} {{ok 0 2} {error 1 1}}} 0 1 {http upload: -secret_body must be a boolean}}

test http-upload-scratch-file-is-the-users-and-goes-with-the-upload {the scratch file of -data is readable by the user alone, and is gone once the upload is cancelled, fails to connect or cannot be started, and when its bytes cannot be written} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set dir [file join [[the_backend] cget -cache-dir] http]
        call upload -id c1 -url http://127.0.0.1:$::_port/hold -data code=x
        until {[llength $::_seen] == 1}
        set files [glob -nocomplain -directory $dir *]
        set mode [lmap f $files { string range [file attributes $f -permissions] end-2 end }]
        http cancel -id c1
        set out [list [answer] [scratch_left]]
        srv_stop $srv
        call upload -id c2 -url http://127.0.0.1:$::_port/put -data code=x
        lappend out [lindex [answer] 0] [scratch_left]
        lappend out [catch {http upload -id c3 -url http://127.0.0.1:1/ -data code=x -command list -headers {A "b\nc"}}] [scratch_left]
        lappend out [catch {http upload -id c4 -url http://127.0.0.1:1/ -data "code=\u0416" -secret_body 1 -command list}] [scratch_left]
        list $mode {*}$out
    } -result {600 {error cancelled} 0 error 0 1 0 1 0}

test http-upload-refuses-what-it-cannot-send {an upload needs an id and exactly one of -path and -data, a readable file, PUT or POST, and data within the bound} \
    {*}$plainEnv -body {
        set u http://127.0.0.1:1/x
        set cb {apply {{r} {}}}
        lmap script [list \
            [list http upload -url $u -data a -command $cb] \
            [list http upload -id a -url $u -command $cb] \
            [list http upload -id a -url $u -data a -path /etc/hostname -command $cb] \
            [list http upload -id a -url $u -path /nonexistent/file -command $cb] \
            [list http upload -id a -url $u -data a -method GET -command $cb] \
        ] { catch $script m; set m }
    } -result {{http upload: -id is required} {http upload: exactly one of -path and -data} {http upload: exactly one of -path and -data} {http upload: -path is not a readable file: /nonexistent/file} {http upload: -method must be PUT or POST}}

test http-upload-refuses-an-empty-file {an upload of a -path of no bytes is refused before anything is dialed} \
    {*}$plainEnv -body {
        set f [file join [file tempdir tacky-http-empty] empty.bin]
        close [open $f wb]
        try {
            list [catch {http upload -id a -url http://127.0.0.1:1/x -path $f -command c} m] \
                [string match "http upload: -path is an empty file: *empty.bin" $m]
        } finally {
            file delete -force [file dirname $f]
        }
    } -result {1 1}

test http-upload-data-over-the-bound-is-refused {-data above DATA_BOUND is refused before anything is written or dialed} \
    {*}$plainEnv -body {
        set keep $::tacky_http::DATA_BOUND
        set ::tacky_http::DATA_BOUND 4
        try {
            list [catch {http upload -id a -url http://127.0.0.1:1/x -data 12345 -command c} m] $m
        } finally {
            set ::tacky_http::DATA_BOUND $keep
        }
    } -result {1 {http upload: -data is over 4 bytes; name a -path}}

# --- download -----------------------------------------------------------------

test http-download-writes-the-path-and-answers-its-size {a download to a path writes the body there and answers status, size, the URL and the path, with progress to the end} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set out [file join [temporaryDirectory] dl-ok.bin]
        call download -id d1 -url http://127.0.0.1:$::_port/ok -path $out
        set r [lindex [answer] 1]
        srv_stop $srv
        set size [file size $out]
        file delete $out
        list [dict get $r status] [dict get $r size] $size [expr {[dict get $r path] eq $out}] \
            [dict get $r data] [lindex [progress_of d1] end]
    } -result {200 90000 90000 1 {} {90000 90000}}

test http-download-into-the-answer-is-byte-exact {without a path the body comes back as data, byte for byte, and no scratch file stays} \
    {*}$plainEnv -body {
        set srv [srv_start]
        call download -id d2 -url http://127.0.0.1:$::_port/bin
        set r [lindex [answer] 1]
        srv_stop $srv
        list [dict get $r status] [dict get $r size] [expr {[dict get $r data] eq $::BIN}] \
            [dict get $r path] [scratch_left]
    } -result {200 256 1 {} 0}

test http-download-keeps-nothing-for-an-error-status {a 404 is answered with its status, size 0 and no path, and the error page is not left at the path} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set out [file join [temporaryDirectory] dl-404.bin]
        call download -id d3 -url http://127.0.0.1:$::_port/missing -path $out
        set r [answer]
        srv_stop $srv
        list [lindex $r 0] [dict get [lindex $r 1] status] [dict get [lindex $r 1] size] \
            [dict get [lindex $r 1] path] [file exists $out]
    } -result {ok 404 0 {} 0}

test http-download-stops-at-the-size-cap {a body announced over -max_bytes ends "too large" and nothing stays at the path} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set out [file join [temporaryDirectory] dl-big.bin]
        call download -id d4 -url http://127.0.0.1:$::_port/slow -path $out -max_bytes 4096
        set r [answer]
        srv_stop $srv
        list {*}$r [file exists $out]
    } -result {error {too large} 0}

test http-download-into-the-answer-is-bounded {without a path the cap is DATA_BOUND even when -max_bytes names none} \
    {*}$plainEnv -body {
        set keep $::tacky_http::DATA_BOUND
        set ::tacky_http::DATA_BOUND 100
        try {
            set srv [srv_start]
            call download -id d5 -url http://127.0.0.1:$::_port/bin
            set r [answer]
            srv_stop $srv
            list {*}$r [scratch_left]
        } finally {
            set ::tacky_http::DATA_BOUND $keep
        }
    } -result {error {too large} 0}

# M-11 of the tackygram 0.5 audit: a host's download (an app's attachment)
# answered 429 or 503 is asked again as file.tcl's own are; it never was.
test http-download-503-is-asked-again-after-retry-after \
    {a download answered 503 with Retry-After 1 is asked again after about a second and answers the file; nothing of the 503's body stays} \
    {*}$plainEnv -body {
        set srv [srv_start]
        array unset ::_busy
        set out [file join [temporaryDirectory] dl-busy.bin]
        set t0 [clock milliseconds]
        call download -id d7 -url http://127.0.0.1:$::_port/busyonce -path $out
        set r [answer]
        set waited [expr {[clock milliseconds] - $t0}]
        srv_stop $srv
        set ch [open $out rb]; set got [read $ch]; close $ch
        file delete -- $out
        list [lindex $r 0] [dict get [lindex $r 1] status] $got [llength $::_seen] \
            [expr {$waited >= 900 && $waited < 5000}]
    } -result {ok 200 {the file} 2 1}

test http-download-429-gives-up-after-two-retries \
    {a download answered 429 every time is asked three times in all, then answers the 429 with nothing kept; into the answer the same} \
    {*}$plainEnv -body {
        set keep $::tacky_http::RETRY_BASE_MS
        set ::tacky_http::RETRY_BASE_MS 20
        try {
            set srv [srv_start]
            set out [file join [temporaryDirectory] dl-429.bin]
            call download -id d8 -url http://127.0.0.1:$::_port/busy429 -path $out
            set r [answer]
            set first [list [lindex $r 0] [dict get [lindex $r 1] status] [llength $::_seen] [file exists $out]]
            set ::_seen {}
            call download -id d9 -url http://127.0.0.1:$::_port/busy429
            set r [answer]
            srv_stop $srv
            list $first [dict get [lindex $r 1] status] [llength $::_seen] [scratch_left]
        } finally {
            set ::tacky_http::RETRY_BASE_MS $keep
        }
    } -result {{ok 429 3 0} 429 3 0}

test http-download-cancel-while-waiting-to-ask-again \
    {a cancel while a 503'd download waits to be asked again answers "cancelled", asks nothing more and keeps nothing} \
    {*}$plainEnv -body {
        set keep $::tacky_http::RETRY_BASE_MS
        set ::tacky_http::RETRY_BASE_MS 60000
        try {
            set srv [srv_start]
            call download -id d10 -url http://127.0.0.1:$::_port/busy429
            until {[llength $::_seen] == 1}
            pump 100
            http cancel -id d10
            set r [answer]
            pump 100
            srv_stop $srv
            list {*}$r [llength $::_seen] [scratch_left]
        } finally {
            set ::tacky_http::RETRY_BASE_MS $keep
        }
    } -result {error cancelled 1 0}

test http-cancel-ends-a-download-by-its-id {http cancel names the host's id: the download answers "cancelled" and leaves nothing at the path; an id not running is nothing to do} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set out [file join [temporaryDirectory] dl-cancel.bin]
        call download -id d6 -url http://127.0.0.1:$::_port/slow -path $out
        until {[llength [progress_of d6]] > 0}
        http cancel -id d6
        set r [answer]
        http cancel -id d6
        http cancel -id nosuch
        srv_stop $srv
        list {*}$r [file exists $out] [lindex [progress_of d6] 0 1]
    } -result {error cancelled 0 100000000}

test http-download-without-a-deadline-ends-when-it-stalls {with no -timeout_ms a transfer runs while bytes move, and STALL_MS without progress ends it "stalled"} \
    {*}$plainEnv -body {
        set keep $::tacky_http::STALL_MS
        set ::tacky_http::STALL_MS 300
        try {
            set srv [srv_start]
            call download -id d7 -url http://127.0.0.1:$::_port/slow -path [file join [temporaryDirectory] dl-stall.bin]
            set r [answer]
            srv_stop $srv
            set r
        } finally {
            set ::tacky_http::STALL_MS $keep
        }
    } -result {error stalled}

test http-download-with-a-deadline-ends-at-it {-timeout_ms is the whole transfer's deadline} \
    {*}$plainEnv -body {
        set srv [srv_start]
        call download -id d8 -url http://127.0.0.1:$::_port/slow -timeout_ms 300 \
            -path [file join [temporaryDirectory] dl-deadline.bin]
        set r [answer]
        srv_stop $srv
        set r
    } -result {error timeout}

# --- the rules every verb shares ------------------------------------------------

test http-refuses-plain-http-off-this-machine {https anywhere, plain http only to this machine; any other scheme is refused, and so is an account that does not exist or an id already running} \
    {*}$plainEnv -body {
        set cb {apply {{r} {}}}
        set out {}
        foreach u {http://example.com/x ftp://example.com/x http://127.0.0.1.example.org/x
                   http://user@evil.example/x} {
            catch {http download -id x -url $u -command $cb} m
            lappend out $m
        }
        foreach u {http://127.0.0.1:1/x http://localhost:1/x {http://[::1]:1/x} https://example.com/x} {
            lappend out [tacky_http_url_refusal $u]
        }
        catch {http request -method GET -url https://example.com/x -acc nobody@example.com -command $cb} m
        lappend out $m
        set srv [srv_start]
        http download -id same -url http://127.0.0.1:$::_port/slow -path [file join [temporaryDirectory] dl-same.bin] -command $cb
        catch {http upload -id same -url http://127.0.0.1:$::_port/put -data a -command $cb} m
        lappend out $m
        http cancel -id same
        pump 100
        srv_stop $srv
        set out
    } -result {{http download: plain http only to this machine: http://example.com/x} {http download: only https URLs: ftp://example.com/x} {http download: plain http only to this machine: http://127.0.0.1.example.org/x} {http download: plain http only to this machine: http://user@evil.example/x} {} {} {} {} {no such account: nobody@example.com} {http upload: same is already running}}

test http-origins-compare-scheme-host-and-port {an upload's redirect rule: the same scheme, host and default-filled port} -body {
    list [tacky_http_same_origin https://a.example/x https://A.example:443/y] \
         [tacky_http_same_origin https://a.example/x http://a.example/x] \
         [tacky_http_same_origin https://a.example/x https://a.example:8443/x] \
         [tacky_http_same_origin https://a.example/x https://b.example/x] \
         [tacky_http_same_origin {https://[::1]:5/x} {https://[::1]:5/y}] \
         [tacky_http_same_origin nonsense nonsense]
} -result {1 0 0 0 1 0}

test http-request-answers-status-body-and-url {http request answers {status body url} for any completed exchange and takes -acc and -id} \
    {*}$accEnv -body {
        set srv [srv_start]
        call request -method POST -url http://127.0.0.1:$::_port/echo -body hello -type text/plain \
            -acc user@127.0.0.1 -id r1
        set r [lindex [answer] 1]
        srv_stop $srv
        list [dict get $r status] [dict get $r body] \
            [expr {[dict get $r url] eq "http://127.0.0.1:$::_port/echo"}] [progress_of r1]
    } -result {200 echo:5 1 {}}

test http-request-keeps-a-secret-body-with-its-origin {-secret_body, and a JSON body with an OAuth secret without it, end the request at a redirect to another origin with nothing sent there; any other body follows it} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set out [lmap more {{-body opaque -secret_body 1} {-body {{"code":"x"}} -type application/json} {-body opaque}} {
            set ::_seen {}
            call request -method POST -url http://127.0.0.1:$::_port/other {*}$more
            set r [answer]
            list [lindex $r 0] [llength $::_seen]
        }]
        srv_stop $srv
        list $out [catch {http request -method POST -url http://127.0.0.1:1/ -secret_body maybe -command list} m] $m
    } -result {{{error 1} {error 1} {ok 2}} 1 {http request: -secret_body must be a boolean}}

# --- an automatic fetch: the account's domain, redirects included ---------------

# A SOCKS5 proxy taking no login, on the event loop: each request is
# connected to this machine's port asked for and copied both ways. ::_asked
# collects the HOST:PORT it was asked for. -> {socket url}.
proc socks_start {} {
    set ::_asked {}
    set s [socket -server socks_accept -myaddr 127.0.0.1 0]
    return [list $s socks5://127.0.0.1:[lindex [fconfigure $s -sockname] 2]]
}
proc socks_accept {ch addr port} {
    fconfigure $ch -translation binary -blocking 1 -buffering none
    binary scan [read $ch 2] cucu - n
    read $ch $n
    puts -nonewline $ch [binary format cucu 5 0]
    binary scan [read $ch 4] cucucucu - - - atyp
    if {$atyp == 3} {
        binary scan [read $ch 1] cu len
        set host [read $ch $len]
    } else {
        binary scan [read $ch 4] cucucucu a b c d
        set host $a.$b.$c.$d
    }
    binary scan [read $ch 2] Su target
    lappend ::_asked $host:$target
    set up [socket 127.0.0.1 $target]
    fconfigure $up -translation binary -buffering none -blocking 0
    puts -nonewline $ch [binary format cucucucucucucucuS 5 0 0 1 127 0 0 1 0]
    fconfigure $ch -blocking 0
    set done [list apply {{a b args} { catch {close $a}; catch {close $b} }} $ch $up]
    fcopy $ch $up -command $done
    fcopy $up $ch -command $done
}

test http-request-of-no-account-goes-through-its-proxy {-proxy takes a request of no account, and the redirect it follows, through that SOCKS5 proxy with the host named to it; a PUT's body goes the same way; empty is none} \
    {*}$plainEnv -body {
        set srv [srv_start]
        lassign [socks_start] socks proxy
        call request -method GET -url http://localhost:$::_port/local -proxy $proxy
        set out [dict get [lindex [answer] 1] status]
        call request -method PUT -url http://localhost:$::_port/put -body abc -proxy $proxy
        lappend out [dict get [lindex [answer] 1] status]
        set asked $::_asked
        call request -method GET -url http://127.0.0.1:$::_port/echo -proxy ""
        lappend out [dict get [lindex [answer] 1] status]
        close $socks
        srv_stop $srv
        list $out [expr {$asked eq [lrepeat 3 localhost:$::_port]}] [llength $::_asked] \
            [lmap r $::_seen { lrange $r 0 1 }]
    } -result {{200 201 200} 1 3 {{GET /local} {GET /ok} {PUT /put} {GET /echo}}}

test http-request-with-a-bad-or-dead-proxy-is-never-sent-directly {a -proxy that is none is refused as `account add` refuses it, beside -acc too, and one nobody listens at fails the request; the server hears of none of them, and the words name no login} \
    {*}$accEnv -body {
        set srv [srv_start]
        set out {}
        foreach {proxy more} {
            http://127.0.0.1:8080 {}
            socks5://127.0.0.1 {}
            { } {}
            socks5://alice:s3cret@proxy.example:0 {-acc user@127.0.0.1}
        } {
            catch {call request -method GET -url http://127.0.0.1:$::_port/ok -proxy $proxy {*}$more} err
            lappend out $err
        }
        lassign [socks_start] socks proxy
        close $socks
        call request -method GET -url http://127.0.0.1:$::_port/ok -proxy [string map {// //alice:s3cret@} $proxy]
        set dead [answer]
        srv_stop $srv
        list $out [lindex $dead 0] [string match "cannot connect to *" [lindex $dead 1]] \
            [string match *s3cret* $dead] $::_seen
    } -result {{{Invalid proxy: it must start with socks5://} {Invalid proxy: no port} {Invalid proxy: it must start with socks5://} {Invalid proxy: the port must be 1 to 65535}} error 1 0 {}}

test http-request-with-an-account-takes-the-accounts-route {with -acc the account's route applies and -proxy does not: an account that dials directly sends its request directly} \
    {*}$accEnv -body {
        set srv [srv_start]
        lassign [socks_start] socks proxy
        call request -method GET -url http://127.0.0.1:$::_port/ok -acc user@127.0.0.1 -proxy $proxy
        set status [dict get [lindex [answer] 1] status]
        close $socks
        srv_stop $srv
        list $status $::_asked
    } -result {200 {}}

test http-download-auto-keeps-to-the-accounts-domain {-auto 1 fetches only within the account's domain, judges every redirect before dialing it, and needs -acc} \
    {*}$accEnv -body {
        [the_backend] setting set -key attachment_autofetch -value anyone
        set srv [srv_start]
        set cb {apply {{r} {}}}
        catch {http download -id a0 -url http://127.0.0.1:$::_port/ok -auto 1 -command $cb} m0
        call download -id a1 -url http://127.0.0.1:$::_port/ok -acc user@127.0.0.1 -auto 1
        set ok [answer]
        catch {http download -id a2 -url http://localhost:$::_port/ok -acc user@127.0.0.1 -auto 1 \
            -command $cb} m2
        call download -id a3 -url http://127.0.0.1:$::_port/local -acc user@127.0.0.1 -auto 1
        set redirected [answer]
        [the_backend] setting set -key attachment_autofetch -value ""
        srv_stop $srv
        list $m0 [lindex $ok 0] [dict get [lindex $ok 1] size] $m2 [lindex $redirected 0] \
            [string match "redirect refused: http://localhost:*/ok" [lindex $redirected 1]] \
            [lmap s $::_seen {lindex $s 1}]
    } -result {{http download: -auto needs -acc} ok 90000 {autofetch refused: localhost is outside the account's domain} error 1 {/ok /local}}

test http-download-auto-follows-the-foreign-setting {attachment_autofetch_foreign 1 lets an automatic fetch reach any host of the public internet, for a sender the policy admits: plain http and this machine stay out of reach (the final audit of 2026-10-27, M5)} \
    {*}$plainEnv -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        until {[[the_backend] account exists -acc user@example.com]}
        set srv [srv_start]
        set cb {apply {{r} {}}}
        [the_backend] setting set -key attachment_autofetch -value anyone
        catch {http download -id f1 -url http://127.0.0.1:$::_port/ok -acc user@example.com -auto 1 -command $cb} m
        [the_backend] setting set -key attachment_autofetch_foreign -value 1
        call download -id f2 -url http://127.0.0.1:$::_port/ok -acc user@example.com -auto 1
        set r [answer]
        call download -id f3 -url https://127.0.0.1:$::_port/ok -acc user@example.com -auto 1
        set r3 [answer]
        [the_backend] setting set -key attachment_autofetch_foreign -value 0
        [the_backend] setting set -key attachment_autofetch -value ""
        srv_stop $srv
        list $m [lindex $r 0] [string match "*public-only fetch is https only*" [lindex $r 1]] \
            [lindex $r3 0] [string match "*has no public address*" [lindex $r3 1]] [llength $::_seen]
    } -result {{autofetch refused: 127.0.0.1 is outside the account's domain} error 1 error 1 0}

# The web page routes its fetches through `http download -auto`, which judged
# only the host: `attachment_autofetch` never, and contacts, were ignored
# (the files audit). It keeps file download -auto's gate now.
test http-download-auto-follows-the-autofetch-policy {never refuses an automatic fetch even on the account's domain; under contacts a foreign host needs a sender who is a contact} \
    {*}$plainEnv -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        until {[[the_backend] account exists -acc user@example.com]}
        set c [[the_backend] client user@example.com]
        $c roster StoreItem [j item -jid alice@example.org -subscription both]
        set srv [srv_start]
        set cb {apply {{r} {}}}
        set res {}
        [the_backend] setting set -key attachment_autofetch -value never
        catch {http download -id p1 -url https://up.example.com/ok -acc user@example.com -auto 1 \
            -command $cb} m
        lappend res $m
        [the_backend] setting set -key attachment_autofetch -value ""
        [the_backend] setting set -key attachment_autofetch_foreign -value 1
        foreach from {"" mallory@example.org} {
            catch {http download -id p2 -url http://127.0.0.1:$::_port/ok -acc user@example.com -auto 1 \
                -from $from -command $cb} m
            lappend res $m
        }
        # A contact passes the policy; the dial is still public-only (M5).
        call download -id p3 -url http://127.0.0.1:$::_port/ok -acc user@example.com -auto 1 \
            -from alice@example.org/phone
        lappend res [lindex [answer] 0]
        [the_backend] setting set -key attachment_autofetch_foreign -value 0
        srv_stop $srv
        set res
    } -result {{autofetch refused: attachment_autofetch is never} {autofetch refused: no sender named (attachment_autofetch is contacts)} {autofetch refused: mallory@example.org is not a mutual contact (attachment_autofetch is contacts)} error}

# Since 1.2.5 `contacts` means a mutual contact (subscription both; the
# user, 2026-11-09) for `attachment_autofetch`, as file.tcl's gate has it.
# So does a sticker's own policy (http-download-sticker-contacts-are-mutual).
test http-download-auto-contacts-are-mutual {under contacts an automatic fetch needs a sender at subscription both; to and from are refused, a sticker from them too} \
    {*}$plainEnv -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        until {[[the_backend] account exists -acc user@example.com]}
        set c [[the_backend] client user@example.com]
        foreach sub {both to from} {
            $c roster StoreItem [j item -jid $sub@example.org -subscription $sub]
        }
        set u https://upload.example.com/x.png
        set res {}
        foreach sub {both to from} {
            lappend res $sub=[[the_backend] http AutofetchRefusal user@example.com $u $sub@example.org/phone]
        }
        foreach sub {both to from} {
            lappend res sticker-$sub=[[the_backend] http StickerRefusal user@example.com $u $sub@example.org]
        }
        join $res \n
    } -result {both=
to=to@example.org/phone is not a mutual contact (attachment_autofetch is contacts)
from=from@example.org/phone is not a mutual contact (attachment_autofetch is contacts)
sticker-both=
sticker-to=to@example.org is not a mutual contact (attachment_autofetch_stickers is contacts)
sticker-from=from@example.org is not a mutual contact (attachment_autofetch_stickers is contacts)}

# Since 1.3.0-beta6 a sender the user trusts for auto-download (file
# trust_sender) passes `contacts` as a contact does, a file's and a
# sticker's alike (autofetch.tcl AdmitsSender).
test http-download-auto-trusted-sender {a sender trusted for auto-download passes the contacts policy for a file and a sticker; untrusted again, refused} \
    {*}$plainEnv -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        until {[[the_backend] account exists -acc user@example.com]}
        set c [[the_backend] client user@example.com]
        set u https://upload.example.com/x.png
        $c file trust_sender -jid stranger@example.org
        set res [list [[the_backend] http AutofetchRefusal user@example.com $u stranger@example.org/phone] \
            [[the_backend] http StickerRefusal user@example.com $u stranger@example.org]]
        $c file untrust_sender -jid stranger@example.org
        lappend res [[the_backend] http AutofetchRefusal user@example.com $u stranger@example.org/phone]
    } -result {{} {} {stranger@example.org/phone is not a mutual contact (attachment_autofetch is contacts)}}

# --- an automatic sticker fetch (attachment_autofetch_stickers) -----------------

# The sticker catalogue's service on our own server counts as a contact
# for stickers too (since 1.2.2, the user, 2026-11-08); another server's
# service does not.
test http-download-sticker-own-server-service {a sticker from our own server's pubsub service passes the contacts policy; another server's service's and a stranger of ours' are refused} \
    {*}$plainEnv -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        until {[[the_backend] account exists -acc user@example.com]}
        [the_backend] client user@example.com
        set u https://upload.example.com/s.webp
        set res {}
        foreach from {pubsub.example.com pubsub.example.org stranger@example.com} {
            lappend res [[the_backend] http StickerRefusal user@example.com $u $from]
        }
        join $res \n
    } -result {
pubsub.example.org is not a mutual contact (attachment_autofetch_stickers is contacts)
stranger@example.com is not a mutual contact (attachment_autofetch_stickers is contacts)}

# Since 1.2.5 a sticker's `contacts` is a mutual contact too (subscription
# both; the user, 2026-11-09: "yes, stickers too"); our own server's
# sticker service and the account itself still pass.
test http-download-sticker-contacts-are-mutual {under attachment_autofetch_stickers contacts a sticker needs a sender at subscription both; to and from are refused; our own server's service and ourselves pass} \
    {*}$plainEnv -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        until {[[the_backend] account exists -acc user@example.com]}
        set c [[the_backend] client user@example.com]
        foreach sub {both to from} {
            $c roster StoreItem [j item -jid $sub@example.org -subscription $sub]
        }
        set u https://stickers.example.org/s.webp
        set res {}
        foreach from {both@example.org to@example.org from@example.org/phone
                      pubsub.example.com user@example.com/other} {
            lappend res $from=[[the_backend] http StickerRefusal user@example.com $u $from]
        }
        join $res \n
    } -result {both@example.org=
to@example.org=to@example.org is not a mutual contact (attachment_autofetch_stickers is contacts)
from@example.org/phone=from@example.org/phone is not a mutual contact (attachment_autofetch_stickers is contacts)
pubsub.example.com=
user@example.com/other=}

test http-download-sticker-follows-its-own-policy {a sticker is judged by attachment_autofetch_stickers (contacts by default since 1.2.2, anyone, never; the older everyone and an unknown value are contacts), not by attachment_autofetch or the foreign-host setting, and needs -auto; under contacts a stranger's sticker on our own server is refused too (audit L1)} \
    {*}$plainEnv -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        until {[[the_backend] account exists -acc user@example.com]}
        set c [[the_backend] client user@example.com]
        $c roster StoreItem [j item -jid alice@example.org -subscription both]
        set cb {apply {{r} {}}}
        set res {}
        set u https://stickers.example.org/s.webp
        catch {http download -id s0 -url $u -acc user@example.com -sticker 1 -command $cb} m
        lappend res $m
        # Unset: contacts. attachment_autofetch plays no part.
        lappend res [[the_backend] http StickerRefusal user@example.com $u mallory@example.org]
        lappend res [[the_backend] http StickerRefusal user@example.com $u alice@example.org/phone]
        [the_backend] setting set -key attachment_autofetch -value anyone
        lappend res [[the_backend] http StickerRefusal user@example.com $u mallory@example.org]
        [the_backend] setting set -key attachment_autofetch -value never
        lappend res [[the_backend] http StickerRefusal user@example.com $u alice@example.org]
        [the_backend] setting set -key attachment_autofetch -value ""
        [the_backend] setting set -key attachment_autofetch_stickers -value anyone
        lappend res [[the_backend] http StickerRefusal user@example.com $u mallory@example.org]
        foreach v {everyone sometimes contacts} {
            unchecked {[the_backend] setting set -key attachment_autofetch_stickers -value $v}
            lappend res [[the_backend] http StickerRefusal user@example.com $u mallory@example.org]
        }
        lappend res [[the_backend] http StickerRefusal user@example.com $u alice@example.org/phone]
        lappend res [[the_backend] http StickerRefusal user@example.com https://upload.example.com/s.webp mallory@example.org]
        [the_backend] setting set -key attachment_autofetch_stickers -value never
        catch {http download -id s1 -url $u -acc user@example.com -auto 1 -sticker 1 -from alice@example.org -command $cb} m
        lappend res $m
        [the_backend] setting set -key attachment_autofetch_stickers -value ""
        lappend res [[the_backend] http StickerRefusal user@example.com http://stickers.example.org/s.webp alice@example.org]
        join $res \n
    } -result {http download: -sticker needs -auto
mallory@example.org is not a mutual contact (attachment_autofetch_stickers is contacts)

mallory@example.org is not a mutual contact (attachment_autofetch_stickers is contacts)


mallory@example.org is not a mutual contact (attachment_autofetch_stickers is contacts)
mallory@example.org is not a mutual contact (attachment_autofetch_stickers is contacts)
mallory@example.org is not a mutual contact (attachment_autofetch_stickers is contacts)

mallory@example.org is not a mutual contact (attachment_autofetch_stickers is contacts)
autofetch refused: attachment_autofetch_stickers is never
a sticker is fetched over https only}

test http-download-sticker-dials-no-local-address {an automatic sticker fetch is made to the public internet only: a URL on this machine is never dialled} \
    {*}$plainEnv -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        until {[[the_backend] account exists -acc user@example.com]}
        set srv [srv_start]
        # anyone: the policy lets it through, the dial rule is what is tried.
        [the_backend] setting set -key attachment_autofetch_stickers -value anyone
        call download -id s2 -url https://127.0.0.1:$::_port/ok -acc user@example.com -auto 1 -sticker 1
        set r [answer]
        call download -id s3 -url https://localhost:$::_port/ok -acc user@example.com -auto 1 -sticker 1
        set r2 [answer]
        [the_backend] setting set -key attachment_autofetch_stickers -value ""
        srv_stop $srv
        list [lindex $r 0] [string match "*has no public address*" [lindex $r 1]] \
            [lindex $r2 0] [string match "*has no public address*" [lindex $r2 1]] [llength $::_seen]
    } -result {error 1 error 1 0}

test http-download-sealed-dials-no-local-address {a ciphertext a gateway named by url (DownloadSealed) is fetched from the account's own server wherever that is, and from any other host at a public address only, a redirect's too; another download goes where the user says} \
    {*}$plainEnv -body {
        foreach a {user@example.com user@localhost} {
            tacky account add -acc $a
            tacky_account_on $a
            until {[[the_backend] account exists -acc $a]}
        }
        set srv [srv_start]
        set out {}
        foreach {verb url acc} [list \
                DownloadSealed https://127.0.0.1:$::_port/ok user@example.com \
                DownloadSealed https://localhost:$::_port/ok user@example.com \
                DownloadSealed http://localhost:$::_port/ok user@localhost \
                download http://127.0.0.1:$::_port/ok user@example.com] {
            call $verb -id s[incr n] -url $url -acc $acc
            lassign [answer] how what
            lappend out $how [string match "*has no public address*" $what]
        }
        srv_stop $srv
        lappend out [llength $::_seen] [[the_backend] http SealedHop user@example.com https://files.example.com/a] \
            [[the_backend] http SealedHop user@example.com https://files.example.net/a]
    } -result {error 1 error 1 ok 0 ok 0 2 1 public}

test http-download-sticker-hash-mismatch {a sticker body that does not hash to what its sender's share advertised is a mismatch; another sender's hash, or none, judges nothing} \
    {*}$plainEnv -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        until {[[the_backend] account exists -acc user@example.com]}
        set c [[the_backend] client user@example.com]
        set f [file tempfile path]
        puts -nonewline $f "not the sticker"
        close $f
        set u https://stickers.example.org/s.webp
        set good [binary encode base64 [hash_digest sha-256 "not the sticker"]]
        $c file ExpectHashes -url $u -hashes [list [list sha-256 [binary encode base64 [hash_digest sha-256 "the sticker"]]]] -from alice@example.org
        $c file ExpectHashes -url https://stickers.example.org/t.webp -hashes [list [list sha-256 $good]] -from alice@example.org
        set res [list \
            [[the_backend] http Mismatch [list user@example.com $u alice@example.org] $path] \
            [[the_backend] http Mismatch [list user@example.com $u mallory@example.org] $path] \
            [[the_backend] http Mismatch [list user@example.com https://stickers.example.org/t.webp alice@example.org] $path] \
            [[the_backend] http Mismatch {} $path]]
        file delete $path
        set res
    } -result {1 0 0 0}

# --- the same verbs as frames --------------------------------------------------

test http-verbs-as-json-frames {upload's data and download's data cross as base64, the answers are typed, <Progress> carries numbers and cancel is a notify} \
    -setup {
        set ::jsonFrames {}
        ::tacky::core::wire::install_emit {apply {{json} {lappend ::jsonFrames $json}}}
        set ::jdir [file join [temporaryDirectory] tj-httpverbs-[pid]]
        file mkdir $::jdir
        tacky_type create ::tacky::backend -media-backend remote -transient 1 -transfer builtin \
            -config-dir $::jdir -data-dir $::jdir -cache-dir $::jdir
    } -cleanup {
        catch {::tacky::backend destroy}
        catch {rename ::tacky {}}
        file delete -force $::jdir
    } -body {
        set srv [srv_start]
        set b64 [binary encode base64 $::BIN]
        ::tacky::core::wire::dispatch [format {["http","upload",{"id":"j1","method":"POST","url":"http://127.0.0.1:%d/echo","data":"%s"},1]} $::_port $b64]
        ::tacky::core::wire::dispatch [format {["http","download",{"id":"j2","url":"http://127.0.0.1:%d/bin","max_bytes":0},2]} $::_port]
        ::tacky::core::wire::dispatch [format {["http","download",{"id":"j3","url":"http://127.0.0.1:%d/slow","path":"%s"},3]} $::_port [file join $::jdir slow.bin]]
        until {[lsearch -glob $::jsonFrames {*"Progress"*"j3"*}] >= 0}
        ::tacky::core::wire::dispatch {["http","cancel",{"id":"j3"}]}
        set got [until {[lsearch -glob $::jsonFrames {*"result",1,*}] >= 0
            && [lsearch -glob $::jsonFrames {*"result",2,*}] >= 0
            && [lsearch -glob $::jsonFrames {*"error",3,*}] >= 0}]
        srv_stop $srv
        set up [lindex [::tacky::core::json::parse [lsearch -inline -glob $::jsonFrames {*"result",1,*}]] 2]
        set dl [lsearch -inline -glob $::jsonFrames {*"result",2,*}]
        set cancelled [lindex [::tacky::core::json::parse [lsearch -inline -glob $::jsonFrames {*"error",3,*}]] 2]
        set prog [lsearch -inline -glob $::jsonFrames {*"Progress"*"j3"*}]
        set echo [lsearch -inline -index 1 $::_seen /echo]
        list $got [lindex $echo 0] [expr {[lindex $echo 2] eq $::BIN}] [dict get $up status] \
            [string match {*"status":200,*"size":256*} $dl] \
            [expr {[binary decode base64 [dict get [lindex [::tacky::core::json::parse $dl] 2] data]] eq $::BIN}] \
            $cancelled [regexp {"loaded":\d+,"total":100000000} $prog]
    } -result {1 POST 1 200 1 1 cancelled 1}

# --- https: the account's certificate answers, the installation's -----------------

testConstraint coreTls [expr {![catch {package require tacky::core}] && [info commands ::tacky::core::net::tls::import] ne ""}]
set tlsServerBin ""
if {[info exists ::env(TLS_TEST_SERVER)] && [file executable $::env(TLS_TEST_SERVER)]} {
    set tlsServerBin $::env(TLS_TEST_SERVER)
} else {
    # The cargo target dir: the build's (CARGO_TARGET_DIR, which deps.mk
    # exports and the container build sets to _build/linux/target), else
    # the checkout's target/, else the container build's.
    set tackyRoot [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    set targets {}
    if {[info exists ::env(CARGO_TARGET_DIR)]} { lappend targets $::env(CARGO_TARGET_DIR) }
    lappend targets [file join $tackyRoot target] [file join $tackyRoot _build linux target]
    foreach target $targets {
        foreach profile {debug release} {
            set b [file join $target $profile examples tls-test-server]
            if {[file executable $b]} { set tlsServerBin $b; break }
        }
        if {$tlsServerBin ne ""} break
    }
}
set tlsPort ""
set tlsCert [file join [temporaryDirectory] tls-http-[pid].pem]
if {[testConstraint coreTls] && $tlsServerBin ne ""} {
    set tlsPipe [open |[list $tlsServerBin --cert $tlsCert] r+]
    fconfigure $tlsPipe -buffering line
    if {[gets $tlsPipe line] > 0 && [regexp {^port (\d+)$} $line -> tlsPort]} {
        testConstraint tlsServer 1
    }
}
proc surl {path} { return https://localhost:$::tlsPort$path }

test http-https-uses-the-accounts-certificate-answers {a download of an account refused by the verifier is that account's <CertificateUntrusted>, and the account's pin then lets the same download through} \
    -constraints tlsServer {*}$accEnv -body {
        call download -id t1 -url [surl /hello] -acc user@127.0.0.1
        set refused [answer]
        set ev [lindex [emitted account <CertificateUntrusted>] end]
        [the_backend] account trust_certificate -acc user@127.0.0.1 -host localhost -sha256 [dict get $ev -sha256]
        call download -id t2 -url [surl /hello] -acc user@127.0.0.1
        set r [answer]
        call download -id t3 -url [surl /hello]
        set other [answer]
        list [lindex $refused 0] [dict get $ev -acc] [dict get $ev -host] [dict get $ev -source] \
            [lindex $r 0] [dict get [lindex $r 1] status] [dict get [lindex $r 1] data] \
            [lindex $other 0] [llength [emitted setting <CertificateUntrusted>]]
    } -result {error user@127.0.0.1 localhost https ok 200 {hello over tls} error 1}

test http-https-request-of-no-account-uses-the-installations-answers {a request of no account refused by the verifier is the installation's <CertificateUntrusted>, and setting trust_certificate lets it through} \
    -constraints tlsServer {*}$plainEnv -body {
        call request -method GET -url [surl /hello]
        set refused [answer]
        set ev [lindex [emitted setting <CertificateUntrusted>] end]
        [the_backend] setting trust_certificate -host localhost -sha256 [dict get $ev -sha256]
        call request -method GET -url [surl /hello]
        set r [answer]
        [the_backend] setting untrust_certificate -host localhost
        list [lindex $refused 0] [dict get $ev -host] [lindex $r 0] [dict get [lindex $r 1] status] \
            [dict get [lindex $r 1] body]
    } -result {error localhost ok 200 {hello over tls}}

test http-upload-keeps-a-secret-off-an-excepted-certificate {over a certificate only the user's exception let through, an upload whose -data carries an OAuth secret, in a form or in JSON, or that is said to be one, -path's file too, fails as `http request` does with nothing sent and no scratch file left; any other goes up, a file nobody spoke for whatever is in it, and over a pin all do} \
    -constraints tlsServer {*}$plainEnv -body {
        call request -method GET -url [surl /hello]
        answer
        set sha [dict get [lindex [emitted setting <CertificateUntrusted>] end] -sha256]
        [the_backend] setting ignore_certificate_errors -host localhost
        set src [makeFile refresh_token=r secret-up.txt]
        set big [string repeat x 200000]
        set cases [list \
            {-data grant_type=authorization_code&code=x} \
            {-data {{"a":[{"client_secret":"x"}]}}} \
            [list -data [encoding convertto utf-8 "\uFEFF{\"code\":1}"]] \
            [list -data $big&code=x] \
            {-data opaque -secret_body 1} \
            [list -path $src -secret_body 1] \
            {-data opaque} \
            {-data {{"grant_type":"code"}}} \
            [list -data $::BIN] \
            [list -path $src]]
        set refused "the server's certificate is accepted only by an exception; no credential is sent over it"
        set go {{} {
            upvar cases cases refused refused
            set n 0
            lmap case $cases {
                set id e[incr n]-[incr ::_round]
                call upload -id $id -method POST -url [surl /echo] {*}$case
                set r [answer]
                if {[lindex $r 1] eq $refused} { string cat refused [llength [progress_of $id]] } else { dict get [lindex $r 1] status }
            }
        }}
        set over [apply $go]
        call request -method POST -url [surl /echo] -body code=x
        lappend over [expr {[answer] eq [list error $refused]}]
        [the_backend] setting trust_certificate -host localhost -sha256 $sha
        set pinned [apply $go]
        [the_backend] setting untrust_certificate -host localhost
        removeFile secret-up.txt
        list $over $pinned [scratch_left]
    } -result {{refused0 refused0 refused0 refused0 refused0 refused0 200 200 200 200 1} {200 200 200 200 200 200 200 200 200 200} 0}

if {[info exists tlsPipe]} { catch {close $tlsPipe} }
file delete $tlsCert
