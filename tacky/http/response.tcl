# response.tcl - the answer's bytes, parsed (sourced by http.tcl): the
# response head (status line and headers), how the body is framed, and the
# body decoders. Pure procedures over bytes and dicts, no channel and no
# state of their own, so each can be fed any split of the bytes (the unit
# suites feed them byte by byte). Not here: reading from the socket and
# where the body goes (receive.tcl). Errors are Abort (transfer.tcl) in the
# words below, which are the transfer's error.
#
# A parsed head is a dict {status N headers {name value ...}}: names lower
# case, values trimmed, repeats kept in order (a lookup takes the first),
# a line without a colon dropped.
#
# A decoder is a dict, made by DecoderNew and advanced by DecoderFeed:
#
#   framing  chunked, length (Content-Length) or close (to the end of the
#            connection, what `Connection: close` promises)
#   left     length: the body bytes still to come; chunked: the bytes
#            still to come of the current chunk
#   state    chunked only: size (a chunk-size line is next), data, crlf
#            (the line ending a chunk), trailer (one line, then the end)
#            or end
#   pending  bytes held back: chunked only, a line not yet whole

namespace eval ::tacky::http {
    # The end of a chunked body's line, as bytes (ChunkLine).
    variable CRLF_BYTES [binary format a2 \r\n]
    # The end of a head, as bytes for the same reason (receive.tcl ReadHead):
    # what came of the body with the head goes on as bytes.
    variable HEAD_END [binary format a4 \r\n\r\n]
}

# The status line and headers of a head's TEXT (without the blank line),
# or Abort with "not an HTTP response: ..." or "bad status line: ...".
proc ::tacky::http::ParseHead {text} {
    set lines [SplitCrlf $text]
    set statusLine [lindex $lines 0]
    set sp [string first " " $statusLine]
    set version [if {$sp >= 0} {string range $statusLine 0 $sp-1} else {string cat $statusLine}]
    if {![string match HTTP/1.* $version]} { Abort "not an HTTP response: \"$statusLine\"" }
    set code [lindex [split [string range $statusLine $sp+1 end] " "] 0]
    if {$sp < 0 || ![regexp {^[0-9]{1,5}$} $code] || $code > 65535} {
        Abort "bad status line: \"$statusLine\""
    }
    return [dict create status [scan $code %d] headers [ParseHeaders [lrange $lines 1 end]]]
}

# Header LINES -> {name value ...}, as the head's dict has them.
proc ::tacky::http::ParseHeaders {lines} {
    set headers {}
    foreach line $lines {
        set colon [string first : $line]
        if {$colon < 0} continue
        lappend headers [string tolower [string trim [string range $line 0 $colon-1]]] \
            [string trim [string range $line $colon+1 end]]
    }
    return $headers
}

# TEXT split at each CRLF (a bare LF is part of a line).
proc ::tacky::http::SplitCrlf {text} {
    set out {}
    while {[set i [string first \r\n $text]] >= 0} {
        lappend out [string range $text 0 $i-1]
        set text [string range $text $i+2 end]
    }
    lappend out $text
    return $out
}

# The first value of header NAME (lower case), "" when absent.
proc ::tacky::http::Header {headers name} {
    foreach {k v} $headers {
        if {$k eq $name} { return $v }
    }
    return ""
}

# A Retry-After header's VALUE (RFC 9110 §10.2.3) as whole seconds from
# NOW (clock seconds): delta-seconds as given, an HTTP-date as the seconds
# until it (0 once past), at most a day; "" when VALUE is neither.
proc ::tacky::http::RetryAfter {value {now ""}} {
    set value [string trim $value]
    if {$value eq ""} { return "" }
    if {$now eq ""} { set now [tacky::clock seconds] }
    if {[regexp {^[0-9]{1,10}$} $value]} {
        return [expr {min([scan $value %d], 86400)}]
    }
    if {[catch {clock scan $value -format {%a, %d %b %Y %H:%M:%S GMT} -gmt 1} at]} {
        return ""
    }
    return [expr {min(max($at - $now, 0), 86400)}]
}

# How a body is framed, from the answer's headers: {chunked} when
# Transfer-Encoding names chunked (whatever else it names), else {length N}
# for a Content-Length that is a number, else {close}: a length that is no
# number is none.
proc ::tacky::http::Framing {headers} {
    if {[string match *chunked* [string tolower [Header $headers transfer-encoding]]]} {
        return chunked
    }
    set length [string trim [Header $headers content-length]]
    if {[regexp {^[0-9]+$} $length] && $length < 2**64} {
        return [list length [expr {$length}]]
    }
    return close
}

# A decoder for FRAMING (Framing's answer).
proc ::tacky::http::DecoderNew {framing} {
    set left [expr {[lindex $framing 0] eq "length" ? [lindex $framing 1] : 0}]
    return [dict create framing [lindex $framing 0] left $left state size pending ""]
}

# Feed DECODER the BYTES that arrived, EOF 1 when the connection has ended.
# -> {decoder D data BYTES end more|done|error error TEXT}: the decoder to
# feed next, the body bytes these gave (deliver them before judging `end`),
# and whether the body is whole (`done`; bytes past its end are dropped),
# needs more (`more`) or is broken (`error`, with the reason).
proc ::tacky::http::DecoderFeed {decoder bytes eof} {
    switch -- [dict get $decoder framing] {
        length  { return [FeedLength $decoder $bytes $eof] }
        close   { return [Fed $decoder $bytes [expr {$eof ? "done" : "more"}]] }
        chunked { return [FeedChunked $decoder $bytes $eof] }
    }
}

# DecoderFeed's answer.
proc ::tacky::http::Fed {decoder data end {error ""}} {
    return [dict create decoder $decoder data $data end $end error $error]
}

# A Content-Length body: up to `left` bytes, the rest dropped.
proc ::tacky::http::FeedLength {decoder bytes eof} {
    set left [dict get $decoder left]
    set take [expr {min($left, [string length $bytes])}]
    set left [expr {$left - $take}]
    dict set decoder left $left
    set data [string range $bytes 0 $take-1]
    if {$left == 0} { return [Fed $decoder $data done] }
    if {$eof} { return [Fed $decoder $data error "truncated body"] }
    return [Fed $decoder $data more]
}

# A chunked body (RFC 9112 §7.1): the chunks' data, until the last chunk
# and one trailer line. BUF is walked by position and cut once, for
# `pending`: cutting the rest off after every chunk copied it each time
# (a body in small chunks fed at once was quadratic).
proc ::tacky::http::FeedChunked {decoder bytes eof} {
    set buf [dict get $decoder pending]$bytes
    set n [string length $buf]
    set pos 0
    set data ""
    while {$pos < $n} {
        if {[dict get $decoder state] eq "data"} {
            set take [expr {min([dict get $decoder left], $n - $pos)}]
            append data [string range $buf $pos [expr {$pos + $take - 1}]]
            incr pos $take
            dict incr decoder left -$take
            if {[dict get $decoder left] == 0} { dict set decoder state crlf }
            continue
        }
        lassign [ChunkLine $buf $pos] kind text next
        if {$kind eq "more"} break
        if {$kind eq "error"} { return [Fed $decoder $data error $text] }
        set pos $next
        lassign [ChunkLineRead $decoder $text] decoder reason
        if {$reason ne ""} { return [Fed $decoder $data error $reason] }
        if {[dict get $decoder state] eq "end"} {
            dict set decoder pending ""
            return [Fed $decoder $data done]
        }
    }
    dict set decoder pending [string range $buf $pos end]
    if {$eof} { return [Fed $decoder $data error "truncated chunked body"] }
    return [Fed $decoder $data more]
}

# The next line of a chunked body in BUF from POS -> {line TEXT NEXT} (the
# line without its CRLF, and where what follows it starts), {more "" POS}
# while it has not all arrived, or {error REASON POS} when it is too long
# to be one. The CRLF looked for is bytes: a string needle would turn the
# whole buffer into a string, a copy per line.
proc ::tacky::http::ChunkLine {buf pos} {
    variable LINE_BOUND
    variable CRLF_BYTES
    set i [string first $CRLF_BYTES $buf $pos]
    if {$i < 0} {
        if {[string length $buf] - $pos > $LINE_BOUND} {
            return [list error "bad chunked body" $pos]
        }
        return [list more "" $pos]
    }
    if {$i - $pos >= $LINE_BOUND} { return [list error "bad chunked body" $pos] }
    set line [encoding convertfrom -profile replace utf-8 [string range $buf $pos $i-1]]
    return [list line $line [expr {$i + 2}]]
}

# What a whole LINE means in the decoder's state -> {decoder reason}: a
# size line starts a chunk (or, size 0, the trailer), a chunk's closing
# line asks for the next size, the trailer line ends the body (state end).
# reason is "" or why the line is no size.
proc ::tacky::http::ChunkLineRead {decoder line} {
    switch -- [dict get $decoder state] {
        size {
            lassign [ChunkSize $line] size reason
            if {$reason ne ""} { return [list $decoder $reason] }
            dict set decoder left $size
            dict set decoder state [expr {$size == 0 ? "trailer" : "data"}]
        }
        crlf    { dict set decoder state size }
        trailer { dict set decoder state end }
    }
    return [list $decoder ""]
}

# The size a chunk-size LINE names -> {size ""}, or {"" REASON}.
# Extensions after `;` are ignored; more than 16 hex digits is no size.
proc ::tacky::http::ChunkSize {line} {
    set hex [string trim [lindex [split $line \;] 0]]
    if {![regexp {^[0-9A-Fa-f]+$} $hex] || [string length [string trimleft $hex 0]] > 16} {
        return [list "" "bad chunk size \"$hex\""]
    }
    return [list [scan $hex %llx] ""]
}
