# tacky/http/spec.tcl and request.tcl's checks: the spec `start` takes
# (defaults, the body kind, the sink, every refusal with its errorcode),
# the caller's headers and content type, the trust anchor, and the request
# head as it goes on the wire. Pure procedures, no event loop.

source [file join [file dirname [info script]] helpers.tcl]

# The errorcode's class and name of SCRIPT's error ({TACKY NAME}, {TCL
# CLASS}), or OK.
proc code_of {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return OK }
    set ec [dict get $opts -errorcode]
    if {[lindex $ec 0] eq "TACKY"} { return [list [lindex $ec 1] [lindex $ec 3] $msg] }
    return [list [lrange $ec 0 1] $msg]
}
proc spec {args} { ::tacky::http::CheckSpec [dict create id a method GET url https://h/ {*}$args] }

test http-spec-defaults {a minimal spec gets every key's default, no body and a memory sink} -body {
    set s [spec]
    list [lsort [dict keys $s]] [dict get $s timeout_ms] [dict get $s headers] \
        [dict get $s body_kind] [dict get $s sink]
} -result {{body body_kind ca_file headers id if_range max_bytes method offset path proxy public redirect_allowed secret_body sink timeout_ms tls_overrides type url} 0 {} none memory}

test http-spec-body-and-sink {the body a method sends and where its answer goes} -body {
    lmap {method path body} {
        GET "" ""  GET /f ""  PUT /f ""  PUT "" text  POST "" ""  POST "" text  POST /f ""  POST /f text
    } {
        set s [spec method $method path $path body $body]
        list $method [dict get $s body_kind] [dict get $s sink]
    }
} -result {{GET none memory} {GET none file} {PUT file memory} {PUT bytes memory} {POST bytes memory} {POST bytes memory} {POST file memory} {POST bytes memory}}

test http-spec-refusals {what start refuses, with its errorcode and words} -body {
    join [lmap script {
        {::tacky::http::CheckSpec "a b c"}
        {::tacky::http::CheckSpec {method GET url https://h/}}
        {spec id ""}
        {spec url ""}
        {spec method HEAD}
        {spec method get}
        {spec method PUT}
        {spec method PUT path /f body text}
        {spec timeout_ms soon}
        {spec timeout_ms 1.5}
        {spec max_bytes 18446744073709551616}
        {spec max_bytes -1}
        {spec timeout_ms -5}
        {spec headers {a}}
        {spec offset -1}
        {spec offset 10}
        {spec offset 10 method PUT path /f}
        {spec offset 10 path /f}
        {spec max_bytes 9223372036854775807 colour blue}
    } { code_of $script }] \n
} -result {{TCL VALUE} {missing value to go with key}
tacky::http ARG {spec: id and url are required}
tacky::http ARG {spec: id and url are required}
tacky::http ARG {spec: id and url are required}
tacky::http ARG {spec: method must be GET, PUT or POST, not "HEAD"}
tacky::http ARG {spec: method must be GET, PUT or POST, not "get"}
tacky::http ARG {spec: a PUT needs a path or a body}
tacky::http ARG {spec: a PUT needs a path or a body}
{TCL VALUE} {expected integer but got "soon"}
{TCL VALUE} {expected integer but got "1.5"}
{TCL VALUE} {integer value too large to represent}
tacky::http ARG {spec: max_bytes must not be negative, got -1}
tacky::http ARG {spec: timeout_ms must not be negative, got -5}
{TCL VALUE} {missing value to go with key}
tacky::http ARG {spec: offset must not be negative, got -1}
tacky::http ARG {spec: an offset needs a GET with a path}
tacky::http ARG {spec: an offset needs a GET with a path}
OK
OK}

test http-spec-the-api-raises-with-the-package-errorcode {open, start and close raise {TACKY tacky::http CODE NAME}} -body {
    set h [::tacky::http::open -command list]
    set r [list [catch {::tacky::http::open -nope 1} m o] [dict get $o -errorcode] \
        [catch {::tacky::http::start $h {id a method HEAD url https://h/}} m o] [dict get $o -errorcode] \
        [catch {::tacky::http::start nosuch {}} m o] [dict get $o -errorcode] $m]
    ::tacky::http::close $h
    lappend r [catch {::tacky::http::close $h} m o] [dict get $o -errorcode]
} -result {1 {TACKY tacky::http 1 ARG} 1 {TACKY tacky::http 1 ARG} 1 {TACKY tacky::http -1 BAD_HANDLE} {no such http handle "nosuch"} 1 {TACKY tacky::http -1 BAD_HANDLE}}

proc headers_err {headers {type ""}} {
    if {[catch {::tacky::http::CheckHeaders $headers $type} m]} { return $m }
    return ok
}

test http-spec-headers {a header name is a token, the client's own names are refused in any case, a value or the type has no control byte} -body {
    list [headers_err {X-Token_1.2!~ v Authorization "Bearer x" X-Utf8 "vé"}] \
        [headers_err {"X Space" v}] [headers_err {"" v}] [headers_err [list "X:\r\nY" v]] \
        [lmap name {Host content-length CONNECTION Content-Type Transfer-Encoding TE Trailer Upgrade Expect} {
            headers_err [list $name v]
        }] \
        [headers_err [list X "a\r\nb"]] [headers_err [list X "a\tb"]] [headers_err [list X "a\x7f"]] \
        [headers_err {} "text/plain\r\nX: 1"] [headers_err {} "text/plain; charset=utf-8"]
} -result [list ok {bad header name "X Space"} {bad header name ""} "bad header name \"X:\r\nY\"" \
    {{header Host is the client's own} {header content-length is the client's own} {header CONNECTION is the client's own} {header Content-Type is the client's own} {header Transfer-Encoding is the client's own} {header TE is the client's own} {header Trailer is the client's own} {header Upgrade is the client's own} {header Expect is the client's own}} \
    {control byte in the value of header X} {control byte in the value of header X} {control byte in the value of header X} \
    {control byte in the content type} ok]

test http-spec-ca-file {a trust anchor must read and hold a CERTIFICATE block; none is fine} -setup {
    set words [spit [file join [temporaryDirectory] words.pem] "no certificate\n"]
    set pem [spit [file join [temporaryDirectory] one.pem] "x\n  -----BEGIN CERTIFICATE-----  \nAAAA\n-----END CERTIFICATE-----\n"]
} -body {
    list [catch {::tacky::http::CheckCaFile ""}] [catch {::tacky::http::CheckCaFile $pem}] \
        [catch {::tacky::http::CheckCaFile $words} m] [string match "ca_file *words.pem: pem: no CERTIFICATE block" $m] \
        [catch {::tacky::http::CheckCaFile /nonexistent-http-spec/ca.pem} m] $m
} -cleanup { file delete $words $pem } -result {0 0 1 1 1 {ca_file /nonexistent-http-spec/ca.pem: no such file or directory}}

proc P {s} { ::tacky::http::ParseUrl $s }

test http-spec-request-head {the request head: the client's three headers, the caller's in the order given, the body's length and type} -body {
    list [::tacky::http::RequestHead GET [P https://h/a?b] {} none 0 ""] \
        [::tacky::http::RequestHead PUT [P {https://[::1]:8443/s}] {A 1 B 2} file 10 image/png] \
        [::tacky::http::RequestHead POST [P http://127.0.0.1:81/t] {} bytes 0 ""]
} -result [list "GET /a?b HTTP/1.1\r\nHost: h\r\nUser-Agent: tacky\r\nConnection: close\r\n\r\n" \
    "PUT /s HTTP/1.1\r\nHost: \[::1\]:8443\r\nUser-Agent: tacky\r\nConnection: close\r\nA: 1\r\nB: 2\r\nContent-Length: 10\r\nContent-Type: image/png\r\n\r\n" \
    "POST /t HTTP/1.1\r\nHost: 127.0.0.1:81\r\nUser-Agent: tacky\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"]
