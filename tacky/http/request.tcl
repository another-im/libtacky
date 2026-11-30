# request.tcl - the request (sourced by http.tcl): the checks of what the
# caller asked to send, the request head, and the body writer. The head is
# one buffered write; the body goes out a CHUNK at a time, a text body from
# a writable handler, a file body by `fcopy -size CHUNK -command`, so no
# step moves more than CHUNK bytes in one turn of the event loop and a file
# is never held in memory. Not here: reading the answer (receive.tcl).
#
# The head is always
#
#   METHOD TARGET HTTP/1.1
#   Host: HOST[:PORT]
#   User-Agent: tacky
#   Connection: close
#   the caller's headers, sorted by name, to the origin only
#   Range: bytes=N- and If-Range: V, a resume's (spec.tcl offset), to
#   every hop
#   Content-Length: N and Content-Type: T, when there is a body
#
# and nothing else: no Accept, no Accept-Encoding, no Expect.

# The caller's headers and the content type, before any byte goes out: a
# name is an RFC 9110 token, a value has no control byte (nothing can end
# the line or the head early), and the names this library writes itself,
# or that would change how the request is framed or what the connection
# becomes, are not the caller's.
proc ::tacky::http::CheckHeaders {headers type} {
    foreach {name value} $headers {
        if {![regexp {^[A-Za-z0-9!#$%&'*+.^_`|~-]+$} $name]} { Abort "bad header name \"$name\"" }
        if {[string tolower $name] in {host content-length content-type connection
                transfer-encoding te trailer upgrade expect}} {
            Abort "header $name is the client's own"
        }
        if {[regexp {[\x00-\x1f\x7f]} $value]} { Abort "control byte in the value of header $name" }
    }
    if {[regexp {[\x00-\x1f\x7f]} $type]} { Abort "control byte in the content type" }
}

# A trust anchor is read before anything else, whatever the scheme: a
# missing one, or one with no certificate in it, is the transfer's error.
# The certificates themselves are the TLS library's to judge.
proc ::tacky::http::CheckCaFile {ca} {
    if {$ca eq ""} return
    if {[catch {
        set f [::open $ca r]
        try { set pem [read $f] } finally { chan close $f }
    } err]} {
        Abort "ca_file $ca: [PosixReason $err]"
    }
    foreach line [split $pem \n] {
        if {[string trim $line] eq "-----BEGIN CERTIFICATE-----"} return
    }
    Abort "ca_file $ca: pem: no CERTIFICATE block"
}

# The reason of the last POSIX error as the C library words it, lower case;
# MSG otherwise.
proc ::tacky::http::PosixReason {msg} {
    if {[lindex $::errorCode 0] eq "POSIX"} { return [lindex $::errorCode 2] }
    return $msg
}

# The request head, as text: METHOD to the parsed URL U, with HEADERS (the
# caller's, or none away from the origin) and, when BODY_KIND is not none,
# the body's SIZE and TYPE.
proc ::tacky::http::RequestHead {method u headers bodyKind size type} {
    set head "$method [dict get $u target] HTTP/1.1\r\n"
    append head "Host: [HostHeader $u]\r\nUser-Agent: tacky\r\nConnection: close\r\n"
    foreach {name value} $headers { append head "$name: $value\r\n" }
    if {$bodyKind ne "none"} {
        append head "Content-Length: $size\r\n"
        if {$type ne ""} { append head "Content-Type: $type\r\n" }
    }
    return $head\r\n
}

# The step after the connection is ready (connect.tcl): the head goes out,
# then the body, if any, then the answer is read. The caller's headers go
# to the origin it named and nowhere else: a slot's bearer re-sent to
# whatever host a redirect names is the bearer handed to that host.
proc ::tacky::http::SendHead {t} {
    set u [Get $t cur]
    set headers [expr {[SameOrigin [Get $t origin] $u] ? [Get $t headers] : {}}]
    # A resume asks for the rest on every hop: a redirect to a mirror is
    # where the bytes come from, and the range and validator are no secret.
    if {[Get $t offset] > 0} {
        lappend headers Range "bytes=[Get $t offset]-"
        if {[Get $t if_range] ne ""} { lappend headers If-Range [Get $t if_range] }
    }
    set head [RequestHead [Get $t method] $u $headers [Get $t body_kind] [Get $t size] [Get $t type]]
    set s [Get $t sock]
    if {[catch {puts -nonewline $s [encoding convertto utf-8 $head]; flush $s} err]} {
        Abort "sending: $err"
    }
    Put $t sent 0
    switch -- [Get $t body_kind] {
        none  { StartRead $t }
        bytes {
            Put $t phase send
            fileevent $s writable [list [namespace current]::Step $t SendText]
        }
        file  {
            Put $t phase send
            SendFileChunk $t
        }
    }
}

# A text body: one CHUNK per writable socket whose buffer has drained, so a
# cancel or a deadline is seen between chunks and the socket's buffer never
# holds more than one.
proc ::tacky::http::SendText {t} {
    variable CHUNK
    set s [Get $t sock]
    if {[chan pending output $s] > 0} {
        if {[catch {flush $s} err]} { Abort "sending: $err" }
        return
    }
    set sent [Get $t sent]
    if {$sent >= [Get $t size]} {
        fileevent $s writable {}
        StartRead $t
        return
    }
    set data [string range [Get $t bytes] $sent [expr {$sent + $CHUNK - 1}]]
    if {[catch {puts -nonewline $s $data; flush $s} err]} { Abort "sending: $err" }
    Progress $t [Put $t sent [expr {$sent + [string length $data]}]] [Get $t size]
}

# A file body: the next CHUNK of it, copied by Tcl in the background; the
# answer is read once all of it has gone.
proc ::tacky::http::SendFileChunk {t} {
    variable CHUNK
    set want [expr {min($CHUNK, [Get $t size] - [Get $t sent])}]
    if {$want <= 0} {
        StartRead $t
        return
    }
    fcopy [Get $t src] [Get $t sock] -size $want \
        -command [list [namespace current]::Step $t FileChunkSent $want]
}

# fcopy's report on one chunk of a file body.
proc ::tacky::http::FileChunkSent {t want copied {error ""}} {
    if {$error ne ""} { Abort "sending: $error" }
    if {$copied < $want} {
        Abort "reading the body: [Get $t path] ended before its [Get $t size] bytes"
    }
    Progress $t [Put $t sent [expr {[Get $t sent] + $copied}]] [Get $t size]
    SendFileChunk $t
}
