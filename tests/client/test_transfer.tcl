# The transfer object (tacky/xmpp/client/httptransfer.tcl): the
# request/cancel API over its three backends. The host backend against the
# captured emit stream and the two notifies, the same frames through
# tacky::core::wire's JSON front, `none`, and the builtin backend (Tacky's own
# client, tacky/http) with the `http request` verb over it -- against an
# in-process HTTP server.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire


proc until {script {ms 4000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        after 20 {set ::_tick 1}
        vwait ::_tick
    }
    return 1
}

# The backend under the tacky front end, and its transfer object.
proc the_backend {} { return [info object namespace ::tacky]::backend }
proc transfer {args} { [the_backend] transfer {*}$args }

# The last `file <Event>` captured, as its args dict.
proc last_event {name} {
    set out ""
    foreach e $::_emitted {
        if {[lindex $e 0] eq "file" && [lindex $e 1] eq "<$name>"} { set out [lrange $e 2 end] }
    }
    return $out
}
proc count_events {name} {
    llength [lsearch -all -index 1 [lsearch -all -inline -index 0 $::_emitted file] <$name>]
}

set host [tacky_env -capture-emit 1 -backend-args {-transfer host}]
set none [tacky_env -stub-emit 1 -backend-args {-transfer none}]
set memory [tacky_env -capture-emit 1 -backend-args {-transfer memory}]
set sealed [tacky_env -capture-emit 1 -backend-args {-transfer memory -transfer-sealed 1}]

# --- the host backend -------------------------------------------------------

test transfer-host-request-emits {a request is one file <Transfer> event with every field} \
    {*}$host -body {
        set ::_res NONE
        set tok [transfer request -method GET -url https://up.example/a.png \
            -file /tmp/a.png.part -timeout 12345 -max-bytes 4096 \
            -headers {Authorization {Bearer x}} \
            -command {apply {{tok r} {set ::_res $r}}}]
        set ev [last_event Transfer]
        list $tok [dict get $ev -id] [dict get $ev -method] [dict get $ev -url] \
            [dict get $ev -path] [dict get $ev -type] [dict get $ev -headers] \
            [dict get $ev -timeout_ms] [dict get $ev -max_bytes] [dict get $ev -ca_file] \
            [dict get $ev -body] $::_res
    } -result {t1 t1 GET https://up.example/a.png /tmp/a.png.part {} {Authorization {Bearer x}} 12345 4096 {} {} NONE}

test transfer-host-put-fields {a PUT carries its Content-Type and reads -file} \
    {*}$host -body {
        set src [makeFile "payload" put.bin]
        set tok [transfer request -method PUT -url https://up.example/slot -file $src \
            -type image/png -command {apply {{tok r} {}}}]
        set ev [last_event Transfer]
        set res [list [dict get $ev -method] [dict get $ev -type] [expr {[dict get $ev -path] eq $src}]]
        removeFile put.bin
        set res
    } -result {PUT image/png 1}

test transfer-host-done-ok {transfer_done with a status completes the request as ok, any status} \
    {*}$host -body {
        set ::_res {}
        set tok [transfer request -method GET -url https://h/x -file /tmp/x \
            -command {apply {{tok r} {lappend ::_res $tok $r}}}]
        tacky file transfer_done -id $tok -status 404 -error ""
        # a second answer for a finished token is ignored
        tacky file transfer_done -id $tok -status 200 -error ""
        set ::_res
    } -result {t1 {status ok code 404}}

test transfer-host-done-carries-the-answering-url {a done with -url puts the URL that answered in the result; without one the dict is as it was} \
    {*}$host -body {
        set ::_res {}
        set tok [transfer request -method GET -url https://h/x -file /tmp/x \
            -command {apply {{tok r} {lappend ::_res $r}}}]
        tacky file transfer_done -id $tok -status 200 -error "" -url https://elsewhere.example/y
        set tok2 [transfer request -method GET -url https://h/x -file /tmp/x \
            -command {apply {{tok r} {lappend ::_res $r}}}]
        tacky file transfer_done -id $tok2 -status 200 -error ""
        set ::_res
    } -result {{status ok code 200 url https://elsewhere.example/y} {status ok code 200}}

test transfer-host-done-error {transfer_done with an error is status error, code 0, the reason in both keys} \
    {*}$host -body {
        set ::_res {}
        set tok [transfer request -method GET -url https://h/x -file /tmp/x \
            -command {apply {{tok r} {set ::_res $r}}}]
        tacky file transfer_done -id $tok -status 0 -error "TLS handshake failed"
        set ::_res
    } -result {status error code 0 message {TLS handshake failed} error {TLS handshake failed}}

test transfer-host-progress {transfer_progress reaches -progress as token, received, total} \
    {*}$host -body {
        set ::_prog {}
        set tok [transfer request -method GET -url https://h/x -file /tmp/x \
            -progress {apply {{tok r t} {lappend ::_prog [list $tok $r $t]}}} \
            -command {apply {{tok r} {}}}]
        tacky file transfer_progress -id $tok -received 10 -total 100
        tacky file transfer_progress -id $tok -received 100 -total 100
        tacky file transfer_progress -id nosuch -received 1 -total 1
        set ::_prog
    } -result {{t1 10 100} {t1 100 100}}

test transfer-host-cancel {cancel emits <TransferCancel> and completes with error/cancelled, once} \
    {*}$host -body {
        set ::_res {}
        set tok [transfer request -method GET -url https://h/x -file /tmp/x \
            -command {apply {{tok r} {lappend ::_res $r}}}]
        transfer cancel $tok
        transfer cancel $tok
        tacky file transfer_done -id $tok -status 200 -error ""
        list [dict get [last_event TransferCancel] -id] [count_events TransferCancel] $::_res
    } -result {t1 1 {{status error code 0 message cancelled error cancelled}}}

test transfer-host-timeout {a host that never answers: the timeout fires here, with a <TransferCancel>} \
    {*}$host -body {
        set ::_res NONE
        set tok [transfer request -method GET -url https://h/x -file /tmp/x -timeout 60 \
            -command {apply {{tok r} {set ::_res $r}}}]
        until {$::_res ne "NONE"}
        list [dict get $::_res status] [dict get $::_res error] [dict get [last_event TransferCancel] -id]
    } -result {error timeout t1}

test transfer-host-forget {forget stops a transfer with no callback at all} \
    {*}$host -body {
        set ::_res NONE
        set tok [transfer request -method GET -url https://h/x -file /tmp/x -timeout 60 \
            -command {apply {{tok r} {set ::_res $r}}}]
        transfer forget $tok
        after 120 {set ::_tick 1}; vwait ::_tick
        list $::_res [dict get [last_event TransferCancel] -id]
    } -result {NONE t1}

test transfer-host-ca-file {the tls_ca_file setting rides on every <Transfer> as ca_file} \
    {*}$host -body {
        set pem [makeFile "-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----\n" corp.pem]
        tacky setting set -key tls_ca_file -value $pem
        transfer request -method GET -url https://h/x -file /tmp/x -command {apply {{tok r} {}}}
        set with [dict get [last_event Transfer] -ca_file]
        tacky setting set -key tls_ca_file -value ""
        transfer request -method GET -url https://h/y -file /tmp/y -command {apply {{tok r} {}}}
        set without [dict get [last_event Transfer] -ca_file]
        removeFile corp.pem
        list [expr {$with eq $pem}] $without
    } -result {1 {}}

test transfer-request-validation {a request checks its arguments before touching a backend} \
    {*}$host -body {
        set out {}
        foreach args {
            {-method HEAD -url u -file f -command c}
            {-method GET -url u -body b -command c}
            {-method PUT -url u -command c}
            {-method POST -url u -file f -body b -command c}
            {-method GET -url u -file f}
            {-method GET -url u -file f -command c -timeout x}
            {-method GET -url u -file f -command c -headers {odd}}
            {-method GET -url u -file f -command c -headers {X "a\nb"}}
            {-method GET -url u -file f -command c -bogus 1}
        } {
            lappend out [catch {transfer request {*}$args}]
        }
        list $out [count_events Transfer]
    } -result {{1 1 1 1 1 1 1 1 1} 0}

test transfer-host-post-in-memory {a POST without -file rides the event with its body and the answer comes back in the result} \
    {*}$host -body {
        set ::_res NONE
        set tok [transfer request -method POST -url https://broker/v1/token -body {{"a":1}} \
            -type application/json -command {apply {{tok r} {set ::_res $r}}}]
        set ev [last_event Transfer]
        tacky file transfer_done -id $tok -status 200 -error "" -body {{"jid":"x"}}
        list [dict get $ev -method] [dict get $ev -body] [dict get $ev -path] $::_res
    } -result {POST {{"a":1}} {} {status ok code 200 body {{"jid":"x"}}}}

# --- none ---------------------------------------------------------------------

test transfer-none-refuses {-transfer none fails every request at once} \
    {*}$none -body {
        list [catch {transfer request -method GET -url https://h/x -file /tmp/x \
            -command {apply {{tok r} {}}}} err] $err [transfer backend]
    } -result {1 {no transfer backend} none}

# --- memory --------------------------------------------------------------------

test transfer-memory-hands-text-exchanges-to-the-host {-transfer memory: a GET without -file and a POST with -body are file <Transfer> events, answered with their body} \
    {*}$memory -body {
        set ::_res {}
        set get [transfer request -method GET -url https://h/page -headers {Accept text/html} \
            -command {apply {{tok r} {lappend ::_res $r}}}]
        set ev1 [last_event Transfer]
        set post [transfer request -method POST -url https://h/token -body a=1 \
            -type application/x-www-form-urlencoded -command {apply {{tok r} {lappend ::_res $r}}}]
        set ev2 [last_event Transfer]
        tacky file transfer_done -id $get -status 200 -error "" -body <form/>
        tacky file transfer_done -id $post -status 400 -error "" -body {{"error":"x"}}
        list [dict get $ev1 -method] [dict get $ev1 -path] [dict get $ev1 -headers] \
            [dict get $ev2 -method] [dict get $ev2 -body] [dict get $ev2 -type] $::_res [transfer backend]
    } -result {GET {} {Accept text/html} POST a=1 application/x-www-form-urlencoded {{status ok code 200 body <form/>} {status ok code 400 body {{"error":"x"}}}} memory}

foreach {mode fixture} [list memory $memory host $host] {
    test transfer-$mode-refuses-a-requests-proxy "http request -proxy under -transfer $mode, where the host moves the exchange and no proxy can be kept to: an error and no <Transfer>; without one it goes to the host" \
        {*}$fixture -body {
            [tacky_backend] http request -method GET -url https://a.example/x -command list
            set plain [count_events Transfer]
            catch {[tacky_backend] http request -method GET -url https://a.example/x \
                -proxy socks5://127.0.0.1:1080 -command list} err
            list $plain [count_events Transfer] $err
        } -result {1 1 {a proxy cannot carry the host's transfer}}
}

test transfer-memory-refuses-files {-transfer memory: a transfer of a file fails at once and nothing is emitted} \
    {*}$memory -body {
        set n [count_events Transfer]
        list [catch {transfer request -method GET -url https://h/x -file /tmp/x \
            -command {apply {{tok r} {}}}} err] $err \
            [catch {transfer request -method PUT -url https://h/x -file /tmp/x \
                -command {apply {{tok r} {}}}} err2] $err2 \
            [expr {[count_events Transfer] - $n}]
    } -result {1 {no transfer backend} 1 {no transfer backend} 0}

test transfer-memory-cancel {-transfer memory: a cancel is the host's <TransferCancel>} \
    {*}$memory -body {
        set ::_res {}
        set tok [transfer request -method GET -url https://h/x -command {apply {{tok r} {set ::_res $r}}}]
        transfer cancel $tok
        list [dict get [last_event TransferCancel] -id] [dict get $::_res error]
    } -result {t1 cancelled}

test transfer-memory-leaves-uploads-to-the-page {-transfer memory, as none, is a build whose page uploads (message HostUploads 0); host and builtin upload themselves} \
    -body {
        set out {}
        foreach mode {memory none host builtin} {
            set e [tacky_env -mock conn -account user@example.com -backend-args [list -transfer $mode]]
            eval [dict get $e -setup]
            lappend out [$::_client message HostUploads]
            eval [dict get $e -cleanup]
        }
        set out
    } -result {0 0 1 1}

# --- memory with sealed files (-transfer-sealed 1) --------------------------------

test transfer-sealed-files-go-to-the-host {-transfer memory -transfer-sealed 1: a sealed PUT and GET of a file are file <Transfer> events naming the path, progress and done as the host backend's, the url that answered in the result} \
    {*}$sealed -body {
        set ::_res {}
        set ::_prog {}
        set src [makeFile "ciphertext" sealed.bin]
        set put [transfer request -method PUT -url https://up.example/put/a -file $src -sealed 1 \
            -type application/octet-stream -headers {X-A b} \
            -progress {apply {{tok r t} {lappend ::_prog $tok $r $t}}} \
            -command {apply {{tok r} {lappend ::_res $tok $r}}}]
        set ev1 [last_event Transfer]
        set get [transfer request -method GET -url https://up.example/get/a -file /tmp/a.part -sealed 1 \
            -max-bytes 100 -command {apply {{tok r} {lappend ::_res $tok $r}}}]
        set ev2 [last_event Transfer]
        tacky file transfer_progress -id $put -received 5 -total 10
        tacky file transfer_done -id $put -status 201 -error "" -url https://up.example/put/a
        tacky file transfer_done -id $get -status 200 -error ""
        removeFile sealed.bin
        list [dict get $ev1 -method] [expr {[dict get $ev1 -path] eq $src}] [dict get $ev1 -type] \
            [dict get $ev1 -headers] [dict get $ev2 -method] [dict get $ev2 -path] [dict get $ev2 -max_bytes] \
            $::_prog $::_res
    } -result {PUT 1 application/octet-stream {X-A b} GET /tmp/a.part 100 {t1 5 10} {t1 {status ok code 201 url https://up.example/put/a} t2 {status ok code 200}}}

test transfer-sealed-only-the-sealed-file {-transfer-sealed 1 moves a sealed file only: a file not marked sealed is refused at once as before, and a sealed one is refused without -transfer-sealed} \
    -body {
        set out {}
        foreach args {{-transfer memory -transfer-sealed 1} {-transfer memory}} {
            set e [tacky_env -capture-emit 1 -backend-args $args]
            eval [dict get $e -setup]
            set n [count_events Transfer]
            set row {}
            foreach mark {0 1} {
                lappend row [catch {transfer request -method GET -url https://h/x -file /tmp/x \
                    -sealed $mark -command {apply {{tok r} {}}}} err] $err
            }
            lappend row [expr {[count_events Transfer] - $n}]
            lappend out $row
            eval [dict get $e -cleanup]
        }
        set out
    } -result {{1 {no transfer backend} 0 t1 1} {1 {no transfer backend} 1 {no transfer backend} 0}}

test transfer-sealed-keeps-the-host-rules {a sealed transfer keeps the host backend's refusals: -public is refused, and -sealed must be a boolean} \
    {*}$sealed -body {
        list [catch {transfer request -method GET -url https://h/x -file /tmp/x -sealed 1 -public 1 \
                -command {apply {{tok r} {}}}} err] $err \
            [catch {transfer request -method GET -url https://h/x -file /tmp/x -sealed maybe \
                -command {apply {{tok r} {}}}} err2] $err2
    } -result {1 {a public-only transfer needs the builtin transfer backend} 1 {transfer request: -sealed must be a boolean}}

test transfer-sealed-cancel-and-timeout {a sealed transfer is withdrawn with <TransferCancel> on a cancel and on its timeout} \
    {*}$sealed -body {
        set ::_res {}
        set a [transfer request -method GET -url https://h/a -file /tmp/a -sealed 1 \
            -command {apply {{tok r} {lappend ::_res [dict get $r error]}}}]
        transfer cancel $a
        set c1 [dict get [last_event TransferCancel] -id]
        set b [transfer request -method GET -url https://h/b -file /tmp/b -sealed 1 -timeout 30 \
            -command {apply {{tok r} {lappend ::_res [dict get $r error]}}}]
        until {[llength $::_res] == 2}
        list $c1 [dict get [last_event TransferCancel] -id] $::_res
    } -result {t1 t2 {cancelled timeout}}

test transfer-sealed-keeps-the-pages-uploads {-transfer-sealed 1 leaves message HostUploads at 0: the page keeps uploading every file it uploads today} \
    -body {
        set e [tacky_env -mock conn -account user@example.com -backend-args {-transfer memory -transfer-sealed 1}]
        eval [dict get $e -setup]
        set out [list [$::_client message HostUploads] [[the_backend] transfer cget -sealed-files]]
        eval [dict get $e -cleanup]
        set out
    } -result {0 1}

test transfer-sealed-bad-value {a -transfer-sealed that is no boolean is refused at construction} -body {
    catch {tacky_driver create ::t3 -media-backend remote -transfer memory -transfer-sealed maybe} err
    catch {::t3 destroy}
    set err
} -match glob -result {*-transfer-sealed must be 0 or 1*}

test transfer-bad-backend {an unknown -transfer is refused at construction} -body {
    catch {tacky_driver create ::t2 -media-backend remote -transfer carrier} err
    catch {::t2 destroy}
    set err
} -match glob -result {*-transfer must be builtin, host, memory or none*}

# --- the same frames through tackyd-json ---------------------------------------

test transfer-json-frames {the event is JSON with numbers and an object, the notify routes back} \
    -setup {
        set ::jsonFrames {}
        ::tacky::core::wire::install_emit {apply {{json} {lappend ::jsonFrames $json}}}
        set ::jdir [file join [temporaryDirectory] tj-[pid]]
        file mkdir $::jdir
        tacky_type create ::tacky::backend -media-backend remote -transient 1 -transfer host \
            -config-dir $::jdir -data-dir $::jdir -cache-dir $::jdir
    } -cleanup {
        catch {::tacky::backend destroy}
        catch {rename ::tacky {}}
        file delete -force $::jdir
    } -body {
        set ::_res NONE
        set tok [::tacky::backend transfer request -method GET -url https://h/x -file /tmp/x \
            -timeout 5000 -max-bytes 10 -headers {X-One 1} \
            -command {apply {{tok r} {set ::_res $r}}}]
        set ev [lsearch -inline $::jsonFrames {*"Transfer"*}]
        ::tacky::core::wire::dispatch [format {["file","transfer_progress",{"id":"%s","received":5,"total":10}]} $tok]
        ::tacky::core::wire::dispatch [format {["file","transfer_done",{"id":"%s","status":200,"error":""}]} $tok]
        set d [lindex [::tacky::core::json::parse $ev] 3]
        list [string match {*"timeout_ms":5000*"max_bytes":10*} $ev] \
            [string match {*"headers":\{"X-One":"1"\}*} $ev] [dict get $d id] $::_res
    } -result {1 1 t1 {status ok code 200}}

# --- the builtin backend, against an in-process HTTP server ---------------------

set ::_http_seen {}
proc http_start {} {
    set ::_http_conns {}
    set srv [socket -server http_accept -myaddr 127.0.0.1 0]
    return [list $srv [lindex [fconfigure $srv -sockname] 2]]
}
proc http_stop {srv} {
    foreach c $::_http_conns { catch {close $c} }
    catch {close $srv}
}
proc http_accept {ch addr port} {
    lappend ::_http_conns $ch
    set ::_http($ch) ""
    fconfigure $ch -translation binary -blocking 0
    fileevent $ch readable [list http_read $ch]
}
proc http_read {ch} {
    append ::_http($ch) [read $ch]
    if {[eof $ch]} { catch {close $ch}; return }
    set d $::_http($ch)
    set i [string first "\r\n\r\n" $d]
    if {$i < 0} return
    set head [string range $d 0 $i-1]
    set body [string range $d $i+4 end]
    regexp {^(\S+) (\S+)} $head -> method path
    set clen 0
    regexp -nocase {Content-Length: (\d+)} $head -> clen
    if {[string length $body] < $clen} return
    fileevent $ch readable {}
    lappend ::_http_seen [list $method $path [string range $body 0 $clen-1] $head]
    switch -glob -- $path {
        /ok* {
            set out [string repeat "hello-from-server." 5000]
            puts -nonewline $ch "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: [string length $out]\r\nConnection: close\r\n\r\n$out"
        }
        /put* { puts -nonewline $ch "HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
        /echo* {
            # The body back, as a broker would answer a token request.
            set out "echo:[string range $body 0 $clen-1]"
            puts -nonewline $ch "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: [string length $out]\r\nConnection: close\r\n\r\n$out"
        }
        /chunked* {
            puts -nonewline $ch "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n"
        }
        /slow* {
            # A body that never ends: for cancel.
            puts -nonewline $ch "HTTP/1.1 200 OK\r\nContent-Length: 100000000\r\nConnection: close\r\n\r\nstart"
            flush $ch
            return
        }
        /busy* { puts -nonewline $ch "HTTP/1.1 503 Service Unavailable\r\nRetry-After: 7\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
        default { puts -nonewline $ch "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
    }
    flush $ch
    catch {close $ch}
}

set builtin [tacky_env -stub-emit 1 -backend-args {-transfer builtin}]

test transfer-builtin-get {a GET lands the body in -file with ok 200, the headers sent, progress reported} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set out [file join [temporaryDirectory] builtin-get.part]
        set ::_res NONE; set ::_prog {}
        transfer request -method GET -url http://127.0.0.1:$port/ok -file $out \
            -headers {Authorization {Bearer x}} \
            -progress {apply {{tok r t} {lappend ::_prog [list $r $t]}}} \
            -command {apply {{tok r} {set ::_res $r}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        http_stop $srv
        set body [viewFile builtin-get.part]
        file delete $out
        set seen [lindex $::_http_seen end]
        list $arrived [dict remove $::_res url] [expr {[dict get $::_res url] eq "http://127.0.0.1:$port/ok"}] [string length $body] [string match {*Authorization: Bearer x*} [lindex $seen 3]] \
            [expr {[lindex $::_prog end] eq [list [string length $body] [string length $body]]}] [transfer backend]
    } -result {1 {status ok code 200} 1 90000 1 1 builtin}

test transfer-builtin-put {a PUT sends the file with Content-Length and Content-Type} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set src [makeFile [string repeat "0123456789" 1000] builtin-put.bin]
        set ::_res NONE
        transfer request -method PUT -url http://127.0.0.1:$port/put -file $src -type image/png \
            -command {apply {{tok r} {set ::_res $r}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        http_stop $srv
        removeFile builtin-put.bin
        lassign [lindex $::_http_seen end] method path body head
        list $arrived [dict remove $::_res url] [expr {[dict get $::_res url] eq "http://127.0.0.1:$port/put"}] $method [string length $body] \
            [string match {*Content-Length: 10001*} $head] [string match {*Content-Type: image/png*} $head]
    } -result {1 {status ok code 201} 1 PUT 10001 1 1}

test transfer-builtin-post-memory {a POST with -body and no -file answers with the response text as body} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set ::_res NONE
        transfer request -method POST -url http://127.0.0.1:$port/echo -body {{"code":"abc"}} \
            -type application/json -command {apply {{tok r} {set ::_res $r}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        http_stop $srv
        lassign [lindex $::_http_seen end] method path body head
        # The body holds quotes and braces, so it is compared as a value,
        # not through the list's string form.
        list $arrived [dict get $::_res status] [dict get $::_res code] \
            [expr {[dict get $::_res body] eq {echo:{"code":"abc"}}}] \
            $method [string match {*Content-Type: application/json*} $head]
    } -result {1 ok 200 1 POST 1}

test transfer-builtin-chunked-get-memory {a chunked answer to a GET without -file is reassembled in memory} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set ::_res NONE
        transfer request -method GET -url http://127.0.0.1:$port/chunked \
            -command {apply {{tok r} {set ::_res $r}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        http_stop $srv
        list $arrived [dict remove $::_res url] [expr {[dict get $::_res url] eq "http://127.0.0.1:$port/chunked"}]
    } -result {1 {status ok code 200 body {hello world}} 1}

test transfer-builtin-404 {a 404 is a completed exchange: status ok, code 404} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set out [file join [temporaryDirectory] builtin-404.part]
        set ::_res NONE
        transfer request -method GET -url http://127.0.0.1:$port/missing -file $out \
            -command {apply {{tok r} {set ::_res $r}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        http_stop $srv
        file delete $out
        list $arrived [dict remove $::_res url] [expr {[dict get $::_res url] eq "http://127.0.0.1:$port/missing"}]
    } -result {1 {status ok code 404} 1}

# M5 of the gateway review: a 503's Retry-After reaches the result
# as `retry_after`, which file.tcl's download waits before asking again.
test transfer-builtin-503-carries-retry-after {a 503 with Retry-After: 7 completes as status ok, code 503, retry_after 7} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set out [file join [temporaryDirectory] builtin-503.part]
        set ::_res NONE
        transfer request -method GET -url http://127.0.0.1:$port/busy -file $out \
            -command {apply {{tok r} {set ::_res $r}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        http_stop $srv
        file delete $out
        list $arrived [dict remove $::_res url]
    } -result {1 {status ok code 503 retry_after 7}}

test transfer-builtin-cancel {cancel ends the request as cancelled} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set out [file join [temporaryDirectory] builtin-slow.part]
        set ::_res NONE; set ::_prog {}
        set tok [transfer request -method GET -url http://127.0.0.1:$port/slow -file $out \
            -progress {apply {{tok r t} {lappend ::_prog [list $r $t]}}} \
            -command {apply {{tok r} {set ::_res $r}}}]
        until {[llength $::_prog] > 0} 10000
        transfer cancel $tok
        after 200 {set ::_tick 1}; vwait ::_tick
        http_stop $srv
        file delete $out
        list [dict get $::_res status] [dict get $::_res error] [lindex $::_prog 0 1]
    } -result {error cancelled 100000000}

test transfer-builtin-max-bytes {a GET past -max-bytes ends "too large" after the Content-Length was reported} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set out [file join [temporaryDirectory] builtin-big.part]
        set ::_res NONE; set ::_prog {}
        transfer request -method GET -url http://127.0.0.1:$port/slow -file $out -max-bytes 4096 \
            -progress {apply {{tok r t} {lappend ::_prog [list $r $t]}}} \
            -command {apply {{tok r} {set ::_res $r}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        http_stop $srv
        file delete $out
        list $arrived [dict get $::_res status] [dict get $::_res error] [lindex $::_prog 0 1]
    } -result {1 error {too large} 100000000}

test transfer-builtin-refused {a closed port fails with status error and code 0} \
    {*}$builtin -body {
        lassign [http_start] srv port
        http_stop $srv
        set out [file join [temporaryDirectory] builtin-refused.part]
        set ::_res NONE
        transfer request -method GET -url http://127.0.0.1:$port/ok -file $out \
            -command {apply {{tok r} {set ::_res $r}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        list $arrived [dict get $::_res status] [dict get $::_res code] [expr {[dict get $::_res error] ne ""}]
    } -result {1 error 0 1}

test transfer-builtin-timeout {a server that never finishes: the request ends "timeout"} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set out [file join [temporaryDirectory] builtin-timeout.part]
        set ::_res NONE
        transfer request -method GET -url http://127.0.0.1:$port/slow -file $out -timeout 300 \
            -command {apply {{tok r} {set ::_res $r}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        http_stop $srv
        file delete $out
        list $arrived [dict get $::_res status] [dict get $::_res error]
    } -result {1 error timeout}

test transfer-builtin-bad-url {an unusable URL fails through the callback, after the token is held} \
    {*}$builtin -body {
        set ::_res NONE
        set tok [transfer request -method GET -url "ftp://nowhere/x" \
            -command {apply {{tok r} {set ::_res $r}}}]
        set arrived [until {$::_res ne "NONE"} 4000]
        list $tok $arrived [dict get $::_res status] [expr {[dict get $::_res error] ne ""}]
    } -result {t1 1 error 1}

test transfer-builtin-done-url-reaches-the-result {the builtin client's done frame's url lands in the result, and an error's empty url does not} \
    {*}$builtin -body {
        set ::_res {}
        set tok [transfer request -method GET -url http://127.0.0.1:1/never -file /tmp/never.part \
            -command {apply {{tok r} {lappend ::_res $r}}}]
        [the_backend] transfer OnHttpEvents h [list \
            [dict create type done id $tok status 200 error "" body "" url http://127.0.0.1:1/after]]
        set tok2 [transfer request -method GET -url http://127.0.0.1:1/never -file /tmp/never.part \
            -command {apply {{tok r} {lappend ::_res $r}}}]
        [the_backend] transfer OnHttpEvents h [list \
            [dict create type done id $tok2 status 0 error "refused" body "" url ""]]
        set ::_res
    } -result {{status ok code 200 url http://127.0.0.1:1/after} {status error code 0 message refused error refused}}

# A done frame whose TLS refused the certificate carries the verifier's
# report (connect.tcl's Handshake, CERTPIN): the user of the transfer's
# account is asked, or the installation's when the transfer has no account,
# before the transfer completes as the error it is. A report for a token no
# longer held asks nobody.
proc tr_cert_report {host} {
    return [dict create host $host reason unknown_issuer sha256 [string repeat ab 32] \
        subject CN=$host issuer CN=nobody not_before 0 not_after 0 detail "not trusted"]
}

test transfer-builtin-refused-certificate-asks-the-accounts-user \
    {a refused certificate on a builtin transfer is that account's <CertificateUntrusted>, or the installation's with no account, and then the transfer's error} \
    {*}[tacky_env -mock conn -capture-emit 1 -account user@test.example.com -backend-args {-transfer builtin}] -body {
        set ::_res {}
        set cb {apply {{tok r} {lappend ::_res [dict get $r status] [dict get $r error]}}}
        set t1 [transfer request -method GET -url https://127.0.0.1:1/a -command $cb]
        set t2 [transfer request -method GET -url https://127.0.0.1:1/b -command $cb \
            -acc user@test.example.com]
        foreach {tok host} [list $t1 one.example $t2 two.example] {
            [the_backend] transfer OnHttpEvents h [list [dict create type done id $tok status 0 \
                error "certificate refused" body "" url "" certificate [tr_cert_report $host]]]
        }
        # Gone already: nobody is asked again.
        [the_backend] transfer OnHttpEvents h [list [dict create type done id $t1 status 0 \
            error "certificate refused" body "" url "" certificate [tr_cert_report late.example]]]
        set s [lmap e $::_emitted {
            if {[lrange $e 0 1] ne {setting <CertificateUntrusted>}} continue
            set a [lrange $e 2 end]; list [dict get $a -source] [dict get $a -host] [dict get $a -reason]
        }]
        set a [lmap e $::_emitted {
            if {[lrange $e 0 1] ne {account <CertificateUntrusted>}} continue
            set a [lrange $e 2 end]; list [dict get $a -acc] [dict get $a -host] [dict get $a -sha256]
        }]
        list $s $a $::_res
    } -result [list {{https one.example unknown_issuer}} \
        [list [list user@test.example.com two.example [string repeat ab 32]]] \
        {error {certificate refused} error {certificate refused}}]

test transfer-request-refuses-a-bad-max-bytes {-max-bytes that is not a non-negative integer is refused before any backend, under builtin and host alike} \
    {*}$builtin -body {
        set cb {apply {{tok r} {}}}
        list [catch {transfer request -method GET -url http://127.0.0.1:1/x -max-bytes abc -command $cb} m1] $m1 \
             [catch {transfer request -method GET -url http://127.0.0.1:1/x -max-bytes -1 -command $cb} m2] $m2
    } -result {1 {transfer request: -max-bytes must be a non-negative integer} 1 {transfer request: -max-bytes must be a non-negative integer}}

test transfer-request-refuses-a-bad-offset {-offset is a non-negative integer, for a GET with -file only} \
    {*}$builtin -body {
        set cb {apply {{tok r} {}}}
        list [catch {transfer request -method GET -url http://127.0.0.1:1/x -file /tmp/x -offset -1 -command $cb} m1] $m1 \
             [catch {transfer request -method GET -url http://127.0.0.1:1/x -offset 10 -command $cb} m2] $m2 \
             [catch {transfer request -method PUT -url http://127.0.0.1:1/x -file /tmp/x -offset 10 -command $cb} m3] $m3
    } -result {1 {transfer request: -offset must be a non-negative integer} 1 {transfer request: -offset needs a GET with -file} 1 {transfer request: -offset needs a GET with -file}}

set hostEnv [tacky_env -capture-emit 1 -backend-args {-transfer host}]
test transfer-host-backend-drops-an-offset {the host backend cannot ask for a range: a resume's GET goes to the host whole, with no offset in its event} \
    {*}$hostEnv -body {
        set tok [transfer request -method GET -url https://h/x -file /tmp/x -offset 10 -if-range {"v1"} \
            -command {apply {{tok r} {}}}]
        set ev [last_event Transfer]
        transfer forget $tok
        list [dict get $ev -path] [dict exists $ev -offset] [dict exists $ev -if_range]
    } -result {/tmp/x 0 0}

# --- `http request`: the verb a host makes its small exchanges with -----------

# Called on the backend itself, as `transfer` above is: the tacky front end
# replaces -command with its own callback route, which the stubbed emit of
# this fixture never delivers; the JSON test below goes through that route.
proc http {args} { [the_backend] http {*}$args }

test transfer-http-request-verb {http request answers -command with {status body}, and -onerror with the reason} \
    {*}$builtin -body {
        lassign [http_start] srv port
        set ::_res NONE; set ::_err NONE
        http request -method POST -url http://127.0.0.1:$port/echo -body {{"grant":"x"}} \
            -type application/json -headers {X-One 1} \
            -command {apply {{r} {set ::_res $r}}} -onerror {apply {{e} {set ::_err $e}}}
        set arrived [until {$::_res ne "NONE"} 10000]
        set head [lindex [lindex $::_http_seen end] 3]
        http_stop $srv
        http request -method GET -url http://127.0.0.1:$port/echo \
            -command {apply {{r} {set ::_res $r}}} -onerror {apply {{e} {set ::_err $e}}}
        set failed [until {$::_err ne "NONE"} 10000]
        list $arrived [dict get $::_res status] [expr {[dict get $::_res body] eq {echo:{"grant":"x"}}}] \
            [string match {*X-One: 1*} $head] $failed [expr {$::_err ne ""}] \
            [catch {http request -url http://h/ -command c -bogus 1}] \
            [catch {http request -method GET -command c}]
    } -result {1 200 1 1 1 1 1 1}

test transfer-http-request-json {the same verb through tackyd-json: a typed result, an error frame for a failure} \
    -setup {
        set ::jsonFrames {}
        ::tacky::core::wire::install_emit {apply {{json} {lappend ::jsonFrames $json}}}
        set ::jdir [file join [temporaryDirectory] tj-http-[pid]]
        file mkdir $::jdir
        tacky_type create ::tacky::backend -media-backend remote -transient 1 -transfer builtin \
            -config-dir $::jdir -data-dir $::jdir -cache-dir $::jdir
    } -cleanup {
        catch {::tacky::backend destroy}
        catch {rename ::tacky {}}
        file delete -force $::jdir
    } -body {
        lassign [http_start] srv port
        ::tacky::core::wire::dispatch [format {["http","request",{"method":"POST","url":"http://127.0.0.1:%d/echo","body":"{\"a\":1}","type":"application/json","headers":{"X-Two":"2"},"timeout_ms":5000},7]} $port]
        set got [until {[lsearch -glob $::jsonFrames {*"result",7,*}] >= 0} 10000]
        http_stop $srv
        set frame [lsearch -inline -glob $::jsonFrames {*"result",7,*}]
        ::tacky::core::wire::dispatch [format {["http","request",{"method":"GET","url":"http://127.0.0.1:%d/echo"},8]} $port]
        set failed [until {[lsearch -glob $::jsonFrames {*"error",8,*}] >= 0} 10000]
        set d [lindex [::tacky::core::json::parse $frame] 2]
        # A request the transfer object refuses before any socket (a PUT
        # with neither -file nor -body, a CR in a header) is an error frame
        # on the same token, not a background error and not a hang.
        ::tacky::core::wire::dispatch [format {["http","request",{"method":"PUT","url":"http://127.0.0.1:%d/put"},9]} $port]
        ::tacky::core::wire::dispatch [format {["http","request",{"method":"GET","url":"http://127.0.0.1:%d/echo","headers":{"X-Bad":"a\r\nInjected: 1"}},10]} $port]
        set refused [until {[lsearch -glob $::jsonFrames {*"error",9,*}] >= 0
            && [lsearch -glob $::jsonFrames {*"error",10,*}] >= 0} 4000]
        list $got [string match {*"status":200*} $frame] [expr {[dict get $d body] eq {echo:{"a":1}}}] $failed $refused
    } -result {1 1 1 1 1}
