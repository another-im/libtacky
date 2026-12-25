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
# max_bytes for a file sink and at most MEMORY_BOUND for memory, a
# resume's counted over the whole file. A file sink that ends in an error
# holds whatever had arrived: the caller removes it, or resumes it (the
# done's validator and offset, transfer.tcl ResumeInfo; spec.tcl offset).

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
    variable HEAD_END
    variable MAX_INTERIM
    while 1 {
        set buf [Get $t buf]
        set end [string first $HEAD_END $buf]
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
    if {[Get $t sink] eq "file"} {
        set total [FileAnswer $t $status $total]
    }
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

# A file sink's answer judged, for a resume (spec.tcl offset) and for the
# done's resume fields (transfer.tcl ResumeInfo): STATUS and its headers ->
# the whole body's length, 0 while unknown, as progress counts it (TOTAL,
# the framing's, is this answer's). A 200 is the whole body from the start;
# a 206 to a resume continues the file at the offset its Content-Range
# must start at, and only when it names the validator the kept bytes were
# asked under or none (RFC 9110 §15.3.7.3: parts are combined only under
# one strong validator; a server that honours Range but not If-Range would
# splice two versions) and its end can be told (a length, its own or
# Content-Range's: a read to the close of unknown length cannot tell a
# cut body from a whole one); with an offset anything else (a 416, an
# error page) goes to memory, the file left as it was.
proc ::tacky::http::FileAnswer {t status total} {
    set offset [Get $t offset]
    set headers [Get $t rheaders]
    if {$offset > 0 && $status == 206} {
        lassign [ContentRange [Header $headers content-range]] first last whole
        if {$first eq "" || $first != $offset} {
            Abort "bad Content-Range: \"[Header $headers content-range]\" for bytes=$offset-"
        }
        if {![SameValidator [Get $t if_range] $headers]} {
            Abort "bad Content-Range: the 206 names another validator than \"[Get $t if_range]\""
        }
        set framing [lindex [Framing $headers] 0]
        if {$whole eq "" && $framing eq "close"} {
            Abort "bad Content-Range: \"[Header $headers content-range]\" of no length, read to the close"
        }
        Put $t base $offset
        if {$whole eq ""} {
            set whole [expr {$framing eq "length" ? $offset + $total : ""}]
        }
        Put $t length $whole
    } elseif {$status == 200 || ($offset == 0 && $status == 206)} {
        Put $t length [expr {[lindex [Framing $headers] 0] eq "length" ? $total : ""}]
    } elseif {$offset > 0} {
        if {$status == 416} {
            lassign [ContentRange [Header $headers content-range]] - - whole
            Put $t length $whole
        }
        Put $t sink memory
        return $total
    } else {
        return $total
    }
    Put $t kept 1
    Put $t validator [Validator $headers]
    return [expr {[Get $t length] eq "" ? 0 : [Get $t length]}]
}

# 1 when a 206's HEADERS may continue bytes kept under validator V (what
# was sent as If-Range): it names V as its ETag or its Last-Modified, or
# names neither (nothing to compare; the Content-Range check holds).
proc ::tacky::http::SameValidator {v headers} {
    if {$v eq ""} { return 1 }
    set etag [Header $headers etag]
    set date [Header $headers last-modified]
    if {$etag eq "" && $date eq ""} { return 1 }
    expr {$v eq $etag || $v eq $date}
}

# What a resume sends as If-Range (RFC 9110 §13.1.5): the answer's ETag
# when it is a strong one, else its Last-Modified, else "".
proc ::tacky::http::Validator {headers} {
    set etag [Header $headers etag]
    if {$etag ne "" && ![string match W/* $etag] && ![regexp {[\x00-\x1f\x7f]} $etag]} {
        return $etag
    }
    set date [Header $headers last-modified]
    if {$date ne "" && ![regexp {[\x00-\x1f\x7f]} $date]} { return $date }
    return ""
}

# A Content-Range VALUE (RFC 9110 §14.4) -> {FIRST LAST WHOLE}: a 206's
# `bytes FIRST-LAST/WHOLE` (WHOLE "" for `*`), a 416's `bytes */WHOLE`
# ({"" "" WHOLE}); {"" "" ""} for anything else.
proc ::tacky::http::ContentRange {value} {
    set value [string trim $value]
    if {[regexp {^bytes\s+([0-9]{1,18})-([0-9]{1,18})/([0-9]{1,18}|\*)$} $value -> a b w]} {
        set a [scan $a %lld]
        set b [scan $b %lld]
        set w [expr {$w eq "*" ? "" : [scan $w %lld]}]
        if {$b < $a || ($w ne "" && $b >= $w)} { return [list "" "" ""] }
        return [list $a $b $w]
    }
    if {[regexp {^bytes\s+\*/([0-9]{1,18})$} $value -> w]} {
        return [list "" "" [scan $w %lld]]
    }
    return [list "" "" ""]
}

# The file sink: created or truncated, or for a 206 to a resume opened at
# its offset, the bytes past it cut (the file must hold the offset).
proc ::tacky::http::OpenSink {t} {
    set path [Get $t path]
    set base [Get $t base]
    if {$base > 0} {
        if {[catch {::open $path {WRONLY BINARY}} f]} {
            Abort "cannot write $path: [PosixReason $f]"
        }
        Put $t out $f
        if {[catch {
            if {[file size $path] < $base} { error "it holds fewer than $base bytes" }
            chan truncate $f $base
            chan seek $f $base
        } err]} {
            Abort "cannot resume $path: $err"
        }
        return
    }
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
    if {![string length $bytes]} return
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
    if {$bound > 0 && [Get $t base] + $received > $bound} { Abort "too large" }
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
    if {$bound > 0} { set want [expr {min($want, $bound - [Get $t base] - [Get $t received] + 1)}] }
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

# A download's progress is its body's, counted from where it is written
# in the file (a resume's offset; TOTAL the whole length); a PUT's or
# POST's answer is a few bytes nobody counts, and `0 of 0` after the
# upload's `n of n` would read as the transfer starting over.
proc ::tacky::http::BodyProgress {t received total} {
    if {[Get $t method] eq "GET"} { Progress $t [expr {[Get $t base] + $received}] $total }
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
    # A resumed body read to the close must reach the length its
    # Content-Range named: a connection cut early is no whole file.
    set length [Get $t length]
    if {[Get $t base] > 0 && $length ne "" && [Get $t base] + $received != $length} {
        Abort "truncated body"
    }
    BodyProgress $t $received [expr {$total == 0 ? [Get $t base] + $received : $total}]
    set body ""
    if {[Get $t sink] eq "memory"} {
        set body [encoding convertfrom -profile replace utf-8 [Get $t collected]]
    }
    Finish $t [Get $t status] "" $body [Render [Get $t cur]]
}
