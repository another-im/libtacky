# receive.tcl - reading the answer (sourced by http.tcl): the response
# head off the socket, interim answers read past, a redirect handed to
# redirect.tcl, then the body into its sink, memory or file. The bytes'
# meaning is response.tcl's; this file moves them. Each readable event
# reads at most CHUNK bytes; a file sink with Content-Length or
# read-to-close framing is filled by `fcopy -size CHUNK -command` instead,
# a CHUNK per turn, and a chunked body goes through the decoder whatever
# its sink.
#
# The bounds: a head past HEAD_BOUND is "response head too large"; a body
# past the transfer's bound is "too large", judged on Content-Length
# before any of it is read and on the count as it arrives; the bound is
# max_bytes for a file sink and at most MEMORY_BOUND for memory. A file
# sink that ends in an error holds whatever had arrived: the caller removes
# it.

# The answer is next: wait for its bytes.
proc ::tacky::http::StartRead {t} {
    Put $t phase head
    fileevent [Get $t sock] readable [list [namespace current]::Step $t Readable]
}

# A readable socket, in the head or the body phase.
proc ::tacky::http::Readable {t} {
    variable CHUNK
    set s [Get $t sock]
    if {[catch {read $s $CHUNK} data]} { Abort "receiving: $data" }
    set eof [eof $s]
    if {[Get $t phase] eq "head"} {
        Append $t buf $data
        ReadHead $t $eof
    } else {
        Consume $t $data $eof
    }
}

# The heads in the buffer: interim ones read past, the final one judged
# (a redirect, or the body next). Waits for more while a head is not whole.
proc ::tacky::http::ReadHead {t eof} {
    variable HEAD_BOUND
    variable MAX_INTERIM
    while 1 {
        set buf [Get $t buf]
        set end [string first \r\n\r\n $buf]
        if {$end < 0} {
            if {[string length $buf] > $HEAD_BOUND} { Abort "response head too large" }
            if {$eof} { Abort "no response" }
            return
        }
        if {$end + 4 > $HEAD_BOUND + 1} { Abort "response head too large" }
        Put $t buf [string range $buf $end+4 end]
        set head [ParseHead [encoding convertfrom -profile replace utf-8 [string range $buf 0 $end-1]]]
        set status [dict get $head status]
        # An interim answer (100 Continue unasked, 103 Early Hints) is not
        # the answer; 101 would switch protocols, which nothing here asked.
        if {$status < 100 || $status >= 200} break
        if {$status == 101} { Abort "unexpected 101 Switching Protocols" }
        if {[Bump $t interim] > $MAX_INTERIM} { Abort "too many interim responses" }
    }
    Put $t status $status
    Put $t rheaders [dict get $head headers]
    set location [Header [dict get $head headers] location]
    if {$status in {301 302 303 307 308} && $location ne ""} {
        Redirect $t $location
        return
    }
    BodyStart $t $eof
}

# The final head is in: the body's framing, bound and sink, then whatever
# of the body came with the head.
proc ::tacky::http::BodyStart {t eof} {
    variable MEMORY_BOUND
    # 204 and 304 have no body whatever their headers say (RFC 9112 §6.3),
    # nor does a status below 200 that gets this far: read to the close,
    # a server that kept the socket open held the transfer until it closed
    # (and for ever with no timeout).
    set status [Get $t status]
    if {$status in {204 304} || $status < 200} {
        set framing {length 0}
    } else {
        set framing [Framing [Get $t rheaders]]
    }
    set total [expr {[lindex $framing 0] eq "length" ? [lindex $framing 1] : 0}]
    set max [Get $t max_bytes]
    if {[Get $t sink] eq "memory"} {
        set bound [expr {$max == 0 ? $MEMORY_BOUND : min($max, $MEMORY_BOUND)}]
    } else {
        set bound $max
    }
    Put $t phase body
    Put $t bound $bound
    Put $t total $total
    Put $t received 0
    Put $t collected ""
    Put $t decoder [DecoderNew $framing]
    BodyProgress $t 0 $total
    if {$bound > 0 && $total > $bound} { Abort "too large" }
    if {[Get $t sink] eq "file"} { OpenSink $t }
    set lead [Get $t buf]
    Put $t buf ""
    if {![Consume $t $lead $eof]} return
    if {[Get $t sink] eq "file" && [lindex $framing 0] ne "chunked"} {
        # The rest of the body is fcopy's, straight from the socket.
        fileevent [Get $t sock] readable {}
        CopyBody $t
    }
}

# The file sink, created or truncated.
proc ::tacky::http::OpenSink {t} {
    set path [Get $t path]
    if {[catch {::open $path {WRONLY CREAT TRUNC BINARY}} f]} {
        Abort "cannot write $path: [PosixReason $f]"
    }
    Put $t out $f
}

# BYTES of the body through the decoder into the sink; 1 while more of the
# body is to come, 0 once it is complete (the done is on its way).
proc ::tacky::http::Consume {t bytes eof} {
    set fed [DecoderFeed [Get $t decoder] $bytes $eof]
    Put $t decoder [dict get $fed decoder]
    Sink $t [dict get $fed data]
    switch -- [dict get $fed end] {
        done  { Complete $t; return 0 }
        error { Abort [dict get $fed error] }
    }
    return 1
}

# Body BYTES to the sink, counted against the bound before they are kept.
proc ::tacky::http::Sink {t bytes} {
    if {$bytes eq ""} return
    Received $t [string length $bytes]
    if {[Get $t sink] eq "file"} {
        if {[catch {puts -nonewline [Get $t out] $bytes} err]} {
            Abort "cannot write [Get $t path]: $err"
        }
    } else {
        Append $t collected $bytes
    }
    BodyProgress $t [Get $t received] [Get $t total]
}

# N more body bytes: "too large" past the bound.
proc ::tacky::http::Received {t n} {
    set received [Bump $t received $n]
    set bound [Get $t bound]
    if {$bound > 0 && $received > $bound} { Abort "too large" }
}

# The next piece of a file sink's body, socket to file by fcopy: at most a
# CHUNK, no more than a Content-Length has left, and one byte past the bound
# so that crossing it is seen.
proc ::tacky::http::CopyBody {t} {
    variable CHUNK
    set want $CHUNK
    set decoder [Get $t decoder]
    if {[dict get $decoder framing] eq "length"} {
        set want [expr {min($want, [dict get $decoder left])}]
    }
    set bound [Get $t bound]
    if {$bound > 0} { set want [expr {min($want, $bound - [Get $t received] + 1)}] }
    fcopy [Get $t sock] [Get $t out] -size $want \
        -command [list [namespace current]::Step $t BodyCopied]
}

# fcopy's report on one piece of a file sink's body.
proc ::tacky::http::BodyCopied {t copied {error ""}} {
    if {$error ne ""} { Abort "receiving: $error" }
    Received $t $copied
    BodyProgress $t [Get $t received] [Get $t total]
    set eof [eof [Get $t sock]]
    set decoder [Get $t decoder]
    if {[dict get $decoder framing] eq "length"} {
        dict incr decoder left -$copied
        Put $t decoder $decoder
        if {[dict get $decoder left] == 0} { Complete $t; return }
        if {$eof} { Abort "truncated body" }
    } elseif {$eof} {
        Complete $t
        return
    }
    CopyBody $t
}

# A download's progress is its body's; a PUT's or POST's answer is a few
# bytes nobody counts, and `0 of 0` after the upload's `n of n` would read
# as the transfer starting over.
proc ::tacky::http::BodyProgress {t received total} {
    if {[Get $t method] eq "GET"} { Progress $t $received $total }
}

# The body is whole: the file closed, the last progress, the done.
proc ::tacky::http::Complete {t} {
    set out [Get $t out]
    if {$out ne ""} {
        Put $t out ""
        if {[catch {chan close $out} err]} { Abort "cannot write: $err" }
    }
    set received [Get $t received]
    set total [Get $t total]
    BodyProgress $t $received [expr {$total == 0 ? $received : $total}]
    set body ""
    if {[Get $t sink] eq "memory"} {
        set body [encoding convertfrom -profile replace utf-8 [Get $t collected]]
    }
    Finish $t [Get $t status] "" $body [Render [Get $t cur]]
}
