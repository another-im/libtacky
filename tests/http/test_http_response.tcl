# tacky/http/response.tcl: the response head (status lines, header lines
# good and malformed), the body's framing, and the decoders fed whole, byte
# by byte and in odd splits. Pure procedures, no event loop.

source [file join [file dirname [info script]] helpers.tcl]

proc head {text} { ::tacky::http::ParseHead $text }
proc head_err {text} { if {[catch {head $text} m]} { return $m }; return "" }

test http-response-status-lines {the status line: version, code and reason; what is no status line} -body {
    list [dict get [head "HTTP/1.1 200 OK"] status] [dict get [head "HTTP/1.0 404 Not Found"] status] \
        [dict get [head "HTTP/1.1 599"] status] [dict get [head "HTTP/1.1 204 "] status] \
        [dict get [head "HTTP/1.1 007 odd"] status] \
        [head_err "HTTP/1.1 OK"] [head_err "HTTP/1.1"] [head_err "HTTP/2 200 OK"] \
        [head_err "SMTP 220 hi"] [head_err ""] [head_err "HTTP/1.1 99999 big"] \
        [head_err "HTTP/1.1 123456 long"] [head_err "HTTP/1.1 -1 neg"]
} -result {200 404 599 204 7 {bad status line: "HTTP/1.1 OK"} {bad status line: "HTTP/1.1"} {not an HTTP response: "HTTP/2 200 OK"} {not an HTTP response: "SMTP 220 hi"} {not an HTTP response: ""} {bad status line: "HTTP/1.1 99999 big"} {bad status line: "HTTP/1.1 123456 long"} {bad status line: "HTTP/1.1 -1 neg"}}

test http-response-header-lines {names lower case, values trimmed, repeats kept in order, lines without a colon dropped, the first value wins a lookup} -body {
    set h [dict get [head [join {
        "HTTP/1.1 200 OK" "Content-Type:  text/plain " "X-Thing: a" "x-thing: b" "broken line"
        "" "  Spaced Name : v " "Empty:" ":no name" "Colons: a:b:c" "Bare\nLF: kept"
    } \r\n]] headers]
    list $h [::tacky::http::Header $h x-thing] [::tacky::http::Header $h missing] \
        [::tacky::http::Header $h colons]
} -result [list [list content-type text/plain x-thing a x-thing b "spaced name" v empty "" "" "no name" colons a:b:c "bare\nlf" kept] a {} a:b:c]

test http-response-retry-after {Retry-After as seconds from now: delta-seconds, an HTTP-date counted down (0 once past), a day at most; anything else none} -body {
    set now [clock scan "2026-11-11 12:00:00" -format "%Y-%m-%d %H:%M:%S" -gmt 1]
    lmap v {"7" " 120 " "0" "999999" "Wed, 11 Nov 2026 12:00:30 GMT" "Wed, 11 Nov 2026 11:00:00 GMT"
            "Thu, 12 Nov 2026 13:00:00 GMT" "" "soon" "-5" "1.5"} {
        ::tacky::http::RetryAfter $v $now
    }
} -result {7 120 0 86400 30 0 86400 {} {} {} {}}

test http-response-framing {chunked whatever else Transfer-Encoding names; a numeric Content-Length; otherwise to the close} -body {
    lmap headers {
        {transfer-encoding chunked} {transfer-encoding "gzip, CHUNKED" content-length 5}
        {content-length 5} {content-length " 12 "} {content-length lots} {content-length -1}
        {content-length 18446744073709551615} {content-length 18446744073709551616}
        {} {transfer-encoding gzip}
    } { ::tacky::http::Framing $headers }
} -result {chunked chunked {length 5} {length 12} close close {length 18446744073709551615} close close close}

# Feed DECODER the PIECES in turn, the last with eof EOF -> {data end error}
# once it says done or error, or after the last piece.
proc feed {framing pieces eof} {
    set dec [::tacky::http::DecoderNew $framing]
    set data ""
    set n [llength $pieces]
    set i 0
    foreach piece $pieces {
        incr i
        set fed [::tacky::http::DecoderFeed $dec $piece [expr {$i == $n ? $eof : 0}]]
        set dec [dict get $fed decoder]
        append data [dict get $fed data]
        if {[dict get $fed end] ne "more"} {
            return [list $data [dict get $fed end] [dict get $fed error]]
        }
    }
    return [list $data more ""]
}
# BYTES cut into pieces of SIZE bytes (1: byte by byte).
proc split_every {bytes size} {
    set out {}
    for {set i 0} {$i < [string length $bytes]} {incr i $size} {
        lappend out [string range $bytes $i [expr {$i + $size - 1}]]
    }
    return $out
}
# The decoder's answer for WIRE fed whole, byte by byte, and in pieces of
# 2, 3, 5 and 7 bytes: one result when they agree, else all of them.
proc every_split {framing wire eof} {
    set results [list [feed $framing [list $wire] $eof]]
    foreach size {1 2 3 5 7} { lappend results [feed $framing [split_every $wire $size] $eof] }
    if {[llength [lsort -unique $results]] == 1} { return [lindex $results 0] }
    return $results
}

set CHUNKED "3\r\nabc\r\n10\r\n0123456789abcdef\r\n1;ext=x\r\nz\r\n0\r\n\r\n"

test http-response-chunked-any-split {a chunked body decodes the same whole, byte by byte and in odd splits; bytes past its end are dropped} -body {
    list [every_split chunked $CHUNKED 0] [every_split chunked "${CHUNKED}garbage" 0] \
        [every_split chunked "0\r\n\r\n" 0] [every_split chunked "A\r\n0123456789\r\n0\r\nX-Sum: 1\r\n\r\n" 0]
} -result {{abc0123456789abcdefz done {}} {abc0123456789abcdefz done {}} {{} done {}} {0123456789 done {}}}

test http-response-chunked-needs-more {a chunked body cut anywhere before its end asks for more, and is truncated at the close} -body {
    set out {}
    foreach cut {1 3 5 8 20 30 33} {
        set wire [string range $::CHUNKED 0 $cut-1]
        lappend out [lindex [every_split chunked $wire 0] 1] [lrange [every_split chunked $wire 1] 1 2]
    }
    set out
} -result {more {error {truncated chunked body}} more {error {truncated chunked body}} more {error {truncated chunked body}} more {error {truncated chunked body}} more {error {truncated chunked body}} more {error {truncated chunked body}} more {error {truncated chunked body}}}

test http-response-chunked-errors {a size that is no hex number, too many digits, a line past the bound} -body {
    list [every_split chunked "zz\r\nabc\r\n0\r\n\r\n" 0] \
        [every_split chunked "10000000000000000\r\nab" 0] \
        [lindex [every_split chunked "FFFFFFFFFFFFFFFF\r\nab" 0] 1] \
        [every_split chunked "0000000000000000003\r\nabc\r\n0\r\n\r\n" 0] \
        [lrange [feed chunked [list [string repeat 1 1025]] 0] 1 2] \
        [lrange [feed chunked [list "[string repeat 1 1030]\r\n"] 0] 1 2] \
        [expr {[lrange [feed chunked [list "[string repeat 1 1023]\r\n"] 0] 1 2]
            eq [list error "bad chunk size \"[string repeat 1 1023]\""]}] \
        [every_split chunked "3\r\nabc\r\n\r\n" 0]
} -result {{{} error {bad chunk size "zz"}} {{} error {bad chunk size "10000000000000000"}} more {abc done {}} {error {bad chunked body}} {error {bad chunked body}} 1 {abc error {bad chunk size ""}}}

test http-response-length-any-split {a Content-Length body is its length whatever the split; more is dropped, less is truncated at the close} -body {
    set wire 0123456789
    list [every_split {length 10} $wire 0] [every_split {length 4} $wire 0] \
        [lrange [every_split {length 12} $wire 0] 1 2] [every_split {length 12} $wire 1] \
        [feed {length 0} {""} 0] [feed {length 0} {abc} 1]
} -result {{0123456789 done {}} {0123 done {}} {more {}} {0123456789 error {truncated body}} {{} done {}} {{} done {}}}

test http-response-close-any-split {a body to the close is everything until the end} -body {
    list [every_split close "until the end" 0] [every_split close "until the end" 1] [feed close {""} 1]
} -result {{{until the end} more {}} {{until the end} done {}} {{} done {}}}

test http-response-split-crlf {heads split at CRLF only; a bare LF stays in its line} -body {
    list [::tacky::http::SplitCrlf "a\r\nb\nc\r\n"] [::tacky::http::SplitCrlf ""] [::tacky::http::SplitCrlf "x"]
} -result [list [list a "b\nc" ""] [list ""] [list x]]

test http-response-content-range {a 206's Content-Range as {first last whole} (whole "" for *), a 416's as {"" "" whole}; anything else, a last before the first or past the whole, none} -body {
    lmap v {"bytes 100-199/200" "bytes  0-0/1" "bytes 70000-199999/*" "bytes */70000"
            "bytes 5-4/10" "bytes 0-10/10" "items 0-1/2" "bytes 1-2" "" "bytes */*"
            "bytes 1234567890123456789-1234567890123456790/*"} {
        ::tacky::http::ContentRange $v
    }
} -result {{100 199 200} {0 0 1} {70000 199999 {}} {{} {} 70000} {{} {} {}} {{} {} {}} {{} {} {}} {{} {} {}} {{} {} {}} {{} {} {}} {{} {} {}}}

test http-response-validator {If-Range's validator: a strong ETag first, else Last-Modified, else none; a weak ETag is never one} -body {
    lmap h {
        {etag {"v1"} last-modified {Sun, 29 Nov 2026 10:00:00 GMT}}
        {etag {W/"weak"} last-modified {Sun, 29 Nov 2026 10:00:00 GMT}}
        {etag {W/"weak"}}
        {last-modified {Sun, 29 Nov 2026 10:00:00 GMT}}
        {}
    } { ::tacky::http::Validator $h }
} -result {{"v1"} {Sun, 29 Nov 2026 10:00:00 GMT} {} {Sun, 29 Nov 2026 10:00:00 GMT} {}}
