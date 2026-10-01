# lenpipe (lib/lenpipe/lenpipe.tcl), the framing tackyd-json reads its host's
# requests with: `<byte length>\n<utf-8 payload>`. A frame it cannot read must
# end the reader the way EOF does, once, instead of leaving it throwing on
# every readable event and never seeing the EOF behind it.
package require tcltest
namespace import ::tcltest::*
package require lenpipe

proc lpSetup {} {
    set ::lpGot {}
    set ::lpEof 0
    set ::lpBg {}
    if {[info commands ::bgerror] ne ""} { rename ::bgerror ::_lpSavedBgerror }
    proc ::bgerror {msg} { lappend ::lpBg $msg }
    lassign [chan pipe] ::lpR ::lpW
    chan configure $::lpW -translation binary -buffering none
    lenpipe create ::lp $::lpR -maxlength 1000 \
        -onmessage {lappend ::lpGot} -oneof {incr ::lpEof}
}

proc lpCleanup {} {
    catch {::lp destroy}
    catch {close $::lpW}
    rename ::bgerror {}
    if {[info commands ::_lpSavedBgerror] ne ""} { rename ::_lpSavedBgerror ::bgerror }
}

# Write raw bytes, then run the loop until the reader ends or $ms pass.
proc lpFeed {bytes {ms 500}} {
    puts -nonewline $::lpW $bytes
    set deadline [expr {[clock milliseconds] + $ms}]
    while {!$::lpEof && [clock milliseconds] < $deadline} {
        set ::lpTick 0
        after 10 {set ::lpTick 1}
        vwait ::lpTick
    }
    update
}

proc lpFrame {text} {
    set b [encoding convertto utf-8 $text]
    return "[string length $b]\n$b"
}

set lp {-setup lpSetup -cleanup lpCleanup}

test lenpipe-frames-are-read-by-byte-length \
    {two frames, one of them non-ASCII, arrive whole and in order} \
    {*}$lp -body {
        lpFeed "[lpFrame {["a"]}][lpFrame "\[\"é€\"\]"]" 100
        list $::lpGot $::lpEof
    } -result [list [list {["a"]} "\[\"é€\"\]"] 0]

test lenpipe-a-length-that-is-not-a-number-ends-the-reader-once \
    {a garbage length line (a character count cut a frame short) is reported and ends the reader like EOF} \
    {*}$lp -body {
        lpFeed "[lpFrame {["ok"]}]x9\n{}[lpFrame {["after"]}]"
        list $::lpGot $::lpEof [llength $::lpBg] [string match {lenpipe: bad length line "x9"*} [lindex $::lpBg 0]]
    } -result {{{["ok"]}} 1 1 1}

test lenpipe-a-stray-newline-is-a-desync-not-a-hang \
    {an empty length line ends the reader instead of throwing on every event} \
    {*}$lp -body {
        lpFeed "\n[lpFrame {["late"]}]"
        list $::lpGot $::lpEof [llength $::lpBg]
    } -result {{} 1 1}

test lenpipe-a-length-over-the-cap-ends-the-reader \
    {a length above -maxlength is refused before anything is buffered for it} \
    {*}$lp -body {
        lpFeed "99999999999\nxx"
        list $::lpGot $::lpEof [llength $::lpBg]
    } -result {{} 1 1}

test lenpipe-a-length-line-with-no-newline-in-sight-ends-the-reader \
    {more than 64 bytes with no newline cannot be a length line} \
    {*}$lp -body {
        lpFeed [string repeat 7 100]
        list $::lpEof [llength $::lpBg]
    } -result {1 1}

test lenpipe-a-payload-that-is-not-utf8-arrives-with-the-replacement-character \
    {invalid UTF-8 in a payload is decoded with U+FFFD, and the next frame still arrives} \
    {*}$lp -body {
        lpFeed "3\na\xffb[lpFrame {["next"]}]" 100
        list $::lpGot $::lpEof $::lpBg
    } -result [list [list "a�b" {["next"]}] 0 {}]
