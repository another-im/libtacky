# tacky/http/response.tcl's chunked decoder walked by position (the
# performance audit of 2026-11-22, F03): the bytes stay bytes, and every
# answer is the one the decoder that cut its buffer per chunk gave.

source [file join [file dirname [info script]] helpers.tcl]

# F03

# The decoder as it was before (b6a88d6f), the reference: it cut the rest
# of its buffer off after every chunk and every line.
proc pf_old_feed {decoder bytes eof} {
    set buf [dict get $decoder pending]$bytes
    set data ""
    while {$buf ne ""} {
        if {[dict get $decoder state] eq "data"} {
            set take [expr {min([dict get $decoder left], [string length $buf])}]
            append data [string range $buf 0 $take-1]
            set buf [string range $buf $take end]
            dict incr decoder left -$take
            if {[dict get $decoder left] == 0} { dict set decoder state crlf }
            continue
        }
        lassign [pf_old_line $buf] kind text buf
        if {$kind eq "more"} break
        if {$kind eq "error"} { return [::tacky::http::Fed $decoder $data error $text] }
        lassign [::tacky::http::ChunkLineRead $decoder $text] decoder reason
        if {$reason ne ""} { return [::tacky::http::Fed $decoder $data error $reason] }
        if {[dict get $decoder state] eq "end"} {
            dict set decoder pending ""
            return [::tacky::http::Fed $decoder $data done]
        }
    }
    dict set decoder pending $buf
    if {$eof} { return [::tacky::http::Fed $decoder $data error "truncated chunked body"] }
    return [::tacky::http::Fed $decoder $data more]
}
proc pf_old_line {buf} {
    set bound $::tacky::http::LINE_BOUND
    set i [string first \r\n $buf]
    if {$i < 0} {
        if {[string length $buf] > $bound} { return [list error "bad chunked body" $buf] }
        return [list more "" $buf]
    }
    if {$i >= $bound} { return [list error "bad chunked body" $buf] }
    set line [encoding convertfrom -profile replace utf-8 [string range $buf 0 $i-1]]
    return [list line $line [string range $buf $i+2 end]]
}

# Every answer of FEED (a DecoderFeed-shaped command) for WIRE cut at CUTS,
# the last piece with eof: {decoder data end error} per piece, until done
# or error.
proc pf_run {feed wire cuts} {
    set dec [::tacky::http::DecoderNew chunked]
    set out {}
    set from 0
    lappend cuts [string length $wire]
    set n [llength $cuts]
    set i 0
    foreach to $cuts {
        incr i
        set fed [{*}$feed $dec [string range $wire $from [expr {$to - 1}]] [expr {$i == $n}]]
        set from $to
        set dec [dict get $fed decoder]
        lappend out [list $dec [dict get $fed data] [dict get $fed end] [dict get $fed error]]
        if {[dict get $fed end] ne "more"} break
    }
    return $out
}

# A chunked wire of random chunks, now and then broken: a bad size, a
# missing CRLF, a line past the bound, a truncation, extensions, bytes
# after the end, an upper-case size.
proc pf_wire {seed} {
    expr {srand($seed)}
    set w ""
    set chunks [expr {int(rand() * 8)}]
    for {set c 0} {$c < $chunks} {incr c} {
        set len [expr {int(rand() * 40)}]
        set body [binary format c* [lmap _ [lrepeat $len x] {expr {int(rand() * 256)}}]]
        set size [format [expr {rand() < 0.5 ? "%x" : "%X"}] $len]
        if {rand() < 0.2} { append size ";ext=v" }
        if {rand() < 0.03} { set size zz }
        if {rand() < 0.02} { set size [string repeat 0 1100]1 }
        if {$len == 0} { set size 1; set body x }
        append w $size\r\n$body
        append w [expr {rand() < 0.04 ? "XY" : "\r\n"}]
    }
    append w 0\r\n\r\n
    if {rand() < 0.3} { append w "trailing bytes" }
    if {rand() < 0.2} { set w [string range $w 0 end-[expr {int(rand() * 10)}]] }
    return [encoding convertto iso8859-1 $w]
}

test perf-f03-the-chunked-decoder-answers-as-before-for-every-split \
    {for 300 random chunked wires, good and broken, fed whole, byte by byte and in random cuts, every answer (decoder, data, end, error) is the old decoder's} \
    -body {
        set diffs {}
        for {set seed 1} {$seed <= 300} {incr seed} {
            set wire [pf_wire $seed]
            set n [string length $wire]
            set cutsets [list {} [lsearch -all [lrepeat [expr {max($n - 1, 0)}] x] x]]
            set cuts {}
            set at 0
            while {[set at [expr {$at + 1 + int(rand() * 13)}]] < $n} { lappend cuts $at }
            lappend cutsets $cuts
            foreach cs $cutsets {
                set cs [lmap c $cs { expr {$c + 1} }]
                set cs [lsearch -all -inline -not -exact $cs $n]
                set new [pf_run ::tacky::http::DecoderFeed $wire $cs]
                set old [pf_run pf_old_feed $wire $cs]
                if {$new ne $old} { lappend diffs $seed }
            }
        }
        lsort -unique $diffs
    } -result {}

test perf-f03-a-chunked-body-stays-bytes \
    {the data and the bytes held back of a chunked body fed as bytes stay a byte array: the line search does not turn the buffer into a string} \
    -body {
        set body [binary format c* [lmap i [lsearch -all [lrepeat 600 x] x] {expr {$i & 255}}]]
        set wire ""
        for {set i 0} {$i < 600} {incr i 100} {
            append wire [format %x 100]\r\n[string range $body $i [expr {$i + 99}]]\r\n
        }
        append wire "0\r\npartial trailer"
        set wire [encoding convertto iso8859-1 $wire]
        set fed [::tacky::http::DecoderFeed [::tacky::http::DecoderNew chunked] $wire 0]
        set rep [::tcl::unsupported::representation [dict get $fed data]]
        set pending [::tcl::unsupported::representation [dict get [dict get $fed decoder] pending]]
        list same=[expr {[dict get $fed data] eq $body}] end=[dict get $fed end] \
            data=[string match "value is a bytearray*" $rep] \
            pending=[string match "value is a bytearray*" $pending]
    } -result {same=1 end=more data=1 pending=1}

# The pieces of the body as Sink holds them when it counts them.
proc pf_piece args {
    upvar 1 bytes piece
    lappend ::pf_pieces [string match "*no string representation*" [::tcl::unsupported::representation $piece]]
}

test perf-a-body-into-memory-stays-bytes \
    {no piece of an answer kept in memory is made a text of on its way there: one of bytes past ASCII cost six times the rest of its way} \
    -setup {
        reset_events
        set ::pf_pieces {}
        trace add execution ::tacky::http::Received enter pf_piece
        set h [::tacky::http::open -command record]
    } -body {
        set out {}
        # Several of each: how much of a body comes with its head is chance.
        foreach kind {bytes chunked} {
            for {set i 0} {$i < 8} {incr i} {
                ::tacky::http::start $h [list id $kind$i method GET url [loopback_url /$kind/100000]]
                set answer [wait_done $kind$i]
                lappend out [list $kind [dict get $answer status] [string length [dict get $answer body]]]
            }
            lappend out [lsort -unique $::pf_pieces]
            set ::pf_pieces {}
        }
        lsort -unique $out
    } -cleanup {
        trace remove execution ::tacky::http::Received enter pf_piece
        ::tacky::http::close $h
        loopback_stop
    } -result {1 {bytes 200 100000} {chunked 200 100000}}

cleanupTests
