package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client

# The words tacky::core::net::ws gives a dial that failed, read by the calls'
# <Warning> (tacky/xmpp/calls/livekit.tcl Refused): the real client against a
# listener here. test_matrixrtc.tcl and test_muxvoice.tcl say what is told of it.

# What `Refused` makes of a dial the listener answers with $line, or hangs up on.
proc ld_dial {line} {
    set srv [socket -server [list apply {{line ch args} {
        fconfigure $ch -blocking 0 -translation crlf
        fileevent $ch readable [list apply {{line ch} {
            if {[gets $ch got] < 0 && ![eof $ch]} return
            if {$got ne "" && ![eof $ch]} return
            if {$line ne ""} { puts $ch "HTTP/1.1 $line\nContent-Length: 0\nConnection: close\n" }
            close $ch
        }} $line $ch]
    }} $line] -myaddr 127.0.0.1 0]
    set ::ld_said ""
    tacky::core::net::ws::connect ws://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/rtc \
        -command {apply {{h r} { set ::ld_said $r }}}
    set late [after 10000 {set ::ld_said late}]
    vwait ::ld_said
    after cancel $late
    close $srv
    list [::tacky_matrixrtc::Refused $::ld_said] [::tacky_muxvoice::Refused $::ld_said]
}

test livekit-dial-refused-by-http {the HTTP status a media server answers a dial with is read off tacky-core's words, on MatrixRTC and voice channels alike; one that hangs up has none} -body {
    lmap line {"500 Internal Server Error" "401 Unauthorized" "503 Nonsense" "200 OK" ""} { ld_dial $line }
} -result [concat [lmap status {500 401 503 200} {
    lrepeat 2 [list code sfu-refused status $status]
}] {{{} {}}}]
