# loopback_server.tcl - a plain HTTP/1.1 server for the tests/http suites,
# run as a child process so that its work never shows in the event loop of
# the suite that measures its own (test_http_parallel.tcl):
#
#   tclsh loopback_server.tcl      prints `port N`, exits when stdin ends
#
# Listens on 127.0.0.1, an ephemeral port. One request per connection; the
# connection is closed after the answer. Every body is written a piece at a
# time from a writable handler, so many downloads at once are served side
# by side.
#
#   GET /bytes/N        200, N bytes of a..z repeating, Content-Length
#   GET /chunked/N      200, the same bytes chunked, 16 KiB a chunk
#   GET /close/N        200, the same bytes, no length: the body ends with
#                       the connection
#   GET /drip/N         200, Content-Length N, 1000 bytes every 20 ms
#   GET /headers        200, the request head as the body
#   GET /redirect?to=U  302 to U
#   GET /status/S       S (204 or 304) with no length, the socket left open
#   PUT|POST /sink      200, "LENGTH CRC32" of the request body
#   anything else       404

set PIECE 65536
set CHUNKED_PIECE 16384
set ALPHABET abcdefghijklmnopqrstuvwxyz
set PATTERN [string repeat $ALPHABET [expr {$PIECE / 26 + 2}]]

# N bytes of the pattern from byte OFFSET of the body (N <= PIECE).
proc pattern {offset n} {
    set at [expr {$offset % 26}]
    string range $::PATTERN $at [expr {$at + $n - 1}]
}

proc accept {chan addr port} {
    fconfigure $chan -blocking 0 -translation binary -buffering full -buffersize $::PIECE
    set ::conn($chan) [dict create buf "" length 0 got 0 crc 0 state head]
    fileevent $chan readable [list on_read $chan]
}

proc drop {chan} {
    catch {close $chan}
    unset -nocomplain ::conn($chan)
}

proc on_read {chan} {
    if {![info exists ::conn($chan)]} return
    if {[catch {read $chan} data]} { drop $chan; return }
    set c $::conn($chan)
    switch -- [dict get $c state] {
        head {
            dict append c buf $data
            set ::conn($chan) $c
            set end [string first \r\n\r\n [dict get $c buf]]
            if {$end >= 0} { on_head $chan $end }
        }
        body {
            on_body $chan $data
        }
    }
    if {[info exists ::conn($chan)] && [eof $chan]} { drop $chan }
}

proc on_head {chan end} {
    set c $::conn($chan)
    set buf [dict get $c buf]
    set head [string range $buf 0 [expr {$end + 3}]]
    set rest [string range $buf [expr {$end + 4}] end]
    lassign [split [lindex [split $head \r] 0] " "] method target
    set length 0
    regexp -nocase {\nContent-Length: *([0-9]+)} $head -> length
    dict set c head $head
    dict set c length $length
    dict set c state body
    dict set c buf ""
    set ::conn($chan) $c
    if {$method in {PUT POST}} {
        on_body $chan $rest
        return
    }
    route $chan $method $target $head
}

proc on_body {chan data} {
    set c $::conn($chan)
    set want [expr {[dict get $c length] - [dict get $c got]}]
    set data [string range $data 0 [expr {$want - 1}]]
    dict incr c got [string length $data]
    dict set c crc [zlib crc32 $data [dict get $c crc]]
    set ::conn($chan) $c
    if {[dict get $c got] == [dict get $c length]} {
        dict set c state answered
        set ::conn($chan) $c
        answer $chan 200 "[dict get $c got] [dict get $c crc]"
    }
}

proc route {chan method target head} {
    if {[regexp {^/redirect\?to=(.*)$} $target -> to]} {
        send_head $chan "302 Found" "Location: $to\r\nContent-Length: 0"
        finish $chan
        return
    }
    if {[regexp {^/status/(204|304)$} $target -> code]} {
        # No length and no close: the socket stays open after the head, as
        # a server that ignores our Connection: close leaves it.
        send_head $chan "$code Status" ""
        return
    }
    if {$target eq "/headers"} {
        answer $chan 200 $head
        return
    }
    if {[regexp {^/(bytes|chunked|close|drip)/([0-9]+)$} $target -> kind n]} {
        switch -- $kind {
            bytes   { send_head $chan "200 OK" "Content-Length: $n" }
            chunked { send_head $chan "200 OK" "Transfer-Encoding: chunked" }
            close   { send_head $chan "200 OK" "" }
            drip    { send_head $chan "200 OK" "Content-Length: $n" }
        }
        dict set ::conn($chan) kind $kind
        dict set ::conn($chan) left $n
        dict set ::conn($chan) offset 0
        if {$kind eq "drip"} {
            after 20 [list drip $chan]
        } else {
            fileevent $chan writable [list on_writable $chan]
        }
        return
    }
    answer $chan 404 "not found"
}

proc send_head {chan status extra} {
    set head "HTTP/1.1 $status\r\nConnection: close\r\n"
    if {$extra ne ""} { append head $extra\r\n }
    catch {puts -nonewline $chan $head\r\n; flush $chan}
}

proc answer {chan code text} {
    send_head $chan "$code Status" "Content-Length: [string length $text]"
    catch {puts -nonewline $chan $text; flush $chan}
    finish $chan
}

# The answer is out: close once it has drained (a non-blocking close
# flushes in the background).
proc finish {chan} {
    fileevent $chan writable {}
    fileevent $chan readable {}
    catch {close $chan}
    unset -nocomplain ::conn($chan)
}

# The next piece of a /bytes, /chunked or /close body.
proc on_writable {chan} {
    if {![info exists ::conn($chan)]} return
    if {[chan pending output $chan] > 0} { catch {flush $chan}; return }
    set c $::conn($chan)
    set left [dict get $c left]
    if {$left == 0} {
        if {[dict get $c kind] eq "chunked"} { catch {puts -nonewline $chan "0\r\n\r\n"} }
        finish $chan
        return
    }
    set n [expr {min($left, [dict get $c kind] eq "chunked" ? $::CHUNKED_PIECE : $::PIECE)}]
    set data [pattern [dict get $c offset] $n]
    if {[dict get $c kind] eq "chunked"} { set data [format %x $n]\r\n$data\r\n }
    if {[catch {puts -nonewline $chan $data; flush $chan}]} { drop $chan; return }
    dict incr c offset $n
    dict incr c left -$n
    set ::conn($chan) $c
}

proc drip {chan} {
    if {![info exists ::conn($chan)]} return
    set c $::conn($chan)
    set n [expr {min(1000, [dict get $c left])}]
    if {$n == 0 || [catch {puts -nonewline $chan [pattern [dict get $c offset] $n]; flush $chan}]} {
        finish $chan
        return
    }
    dict incr c offset $n
    dict incr c left -$n
    set ::conn($chan) $c
    after 20 [list drip $chan]
}

set listener [socket -server accept -myaddr 127.0.0.1 0]
puts "port [lindex [fconfigure $listener -sockname] 2]"
flush stdout
fileevent stdin readable {
    if {[gets stdin line] < 0 && [eof stdin]} { exit 0 }
}
vwait forever
