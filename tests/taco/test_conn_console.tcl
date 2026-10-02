# The XML console and the connection report, end to end: the real tackycore
# extension and Rust session, a loopback socket, and the in-process peer
# (fakepeer.tcl) doing SCRAM-SHA-256 for real. What the console shows is the
# session's rendering (tacky-xmpp's console.rs): every element both ways,
# credentials redacted, a huge one cut, sizes counted whole; and what `conn
# status` reports of the link is what was negotiated. serverinfo.tcl's side
# of both is test_serverinfo.tcl's.
package require tcltest
namespace import ::tcltest::*
package require taco
package require tacky::fakepeer

proc until {script {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        set ::_tick_[incr ::_tickn] 0
        after 20 [list set ::_tick_$::_tickn 1]
        vwait ::_tick_$::_tickn
    }
    return 1
}

set common {
    -setup {
        fakepeer create ::peer
        peer configure -domain 127.0.0.1
        set ::_tready {}
        set ::_tstanzas {}
        set ::_lines {}
        jlog configure -logproc {apply {{msg} {}}}
        conn c \
            -host 127.0.0.1 -port [peer port] \
            -username me -password secret -resource desk \
            -connect-timeout 5000 -allow-plain 1 \
            -onready   {apply {{resumed} {lappend ::_tready $resumed}}} \
            -onstanza  {apply {{stanza} {lappend ::_tstanzas $stanza}}} \
            -onconsole {apply {{dir xml bytes} {lappend ::_lines [list $dir $xml $bytes]}}}
    }
    -cleanup {
        catch {c destroy}
        catch {peer destroy}
        jlog configure -logproc ""
    }
}

# The console lines, {dir xml bytes} each, whose xml matches the pattern.
proc lines_matching {pattern} {
    lsearch -all -inline -glob -index 1 $::_lines $pattern
}

test conncon-off-by-default {a session nobody turned the console on for reports no element} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        c write [j message -to you@127.0.0.1 -id out1 {j body -body hello}]
        peer wait stanza
        peer send message -from you@127.0.0.1/p -id in1 {j body -body hi}
        until {[llength $::_tstanzas] > 0}
        llength $::_lines
    } -result 0

test conncon-shows-the-negotiation-with-the-credentials-redacted \
    {turned on before the connect, the console shows SASL, the bind and the stream management both ways, the SCRAM messages redacted and the password nowhere} \
    {*}$common \
    -body {
        c console 1
        c connect
        until {[llength $::_tready] > 0}
        set auth [lindex [lines_matching {<auth *}] 0]
        set challenge [lindex [lines_matching {<challenge *}] 0]
        set response [lindex [lines_matching {<response *}] 0]
        set success [lindex [lines_matching {<success *}] 0]
        set leaked [lsearch -all -glob -index 1 $::_lines *secret*]
        # SCRAM's client-first carries the user name in clear before base64:
        # n,,n=me,r=... is biwsbj1tZSxy... on the wire.
        set raw [lsearch -all -glob -index 1 $::_lines *biwsbj1tZSxy*]
        list [lindex $auth 0] [string match {*mechanism=?SCRAM-SHA-256?*\[redacted\]*} [lindex $auth 1]] \
            [lindex $challenge 0] [string match {*\[redacted\]*} [lindex $challenge 1]] \
            [lindex $response 0] [string match {*\[redacted\]*} [lindex $response 1]] \
            [lindex $success 0] [string match {*\[redacted\]*} [lindex $success 1]] \
            $leaked $raw \
            [llength [lines_matching {<?xml*<stream:stream*}]] \
            [expr {[llength [lsearch -all -inline -index 0 [lines_matching {<stream:stream *}] in]] >= 2}] \
            [llength [lines_matching {*<enable *}]] [llength [lines_matching {*<enabled *}]]
    } -result {out 1 in 1 out 1 in 1 {} {} 2 1 1 1}

test conncon-sizes-are-the-elements-whole \
    {each outbound line's size is its text's, as written to the wire; an inbound one's is the element written out again} \
    {*}$common \
    -body {
        c console 1
        c connect
        until {[llength $::_tready] > 0}
        set ::_lines {}
        c write [j message -to you@127.0.0.1 -id out1 {j body -body héllo}]
        peer wait stanza
        peer send message -from you@127.0.0.1/p -id in1 {j body -body hé}
        until {[llength $::_tstanzas] > 0}
        until {[llength [lines_matching {*in1*}]] > 0}
        set out [lindex [lines_matching {<message*out1*}] 0]
        set in [lindex [lines_matching {<message*in1*}] 0]
        list [lindex $out 0] [expr {[lindex $out 2] == [string length [encoding convertto utf-8 [lindex $out 1]]]}] \
            [lindex $in 0] [expr {[lindex $in 2] == [string length [encoding convertto utf-8 [lindex $in 1]]]}]
    } -result {out 1 in 1}

test conncon-a-huge-element-is-cut-and-counted-whole \
    {an inbound stanza over 64 KiB is cut there with a marker, and its size is the whole element's} \
    {*}$common \
    -body {
        c console 1
        c connect
        until {[llength $::_tready] > 0}
        set ::_lines {}
        peer send message -from you@127.0.0.1/p -id big {j body -body [string repeat x 100000]}
        until {[llength [lines_matching {<message*big*}]] > 0}
        lassign [lindex [lines_matching {<message*big*}] 0] dir xml bytes
        list $dir [expr {$bytes > 100000}] [expr {[string length $xml] < 65536 + 64}] \
            [regexp "\\\[truncated: 65536 of $bytes bytes shown\\\]$" $xml]
    } -result {in 1 1 1}

test conncon-a-password-change-is-redacted \
    {an XEP-0077 password change written while the console is on shows the username and hides the password} \
    {*}$common \
    -body {
        c console 1
        c connect
        until {[llength $::_tready] > 0}
        set ::_lines {}
        c write [j iq -type set -id pw1 -to 127.0.0.1 {
            j query -ns jabber:iq:register {
                j username -body me
                j password -body hunter2-new
            }
        }]
        peer wait stanza
        until {[llength [lines_matching {*pw1*}]] > 0}
        set x [lindex [lines_matching {*pw1*}] 0 1]
        list [string match *hunter2-new* $x] [string match {*<password>\[redacted\]</password>*} $x] \
            [string match *<username>me</username>* $x]
    } -result {0 1 1}

test conncon-off-stops-the-lines \
    {turned off mid-session, nothing more is reported either way} \
    {*}$common \
    -body {
        c console 1
        c connect
        until {[llength $::_tready] > 0}
        set before [llength $::_lines]
        c console 0
        c write [j message -to you@127.0.0.1 -id out2 {j body -body x}]
        peer wait stanza
        peer send message -from you@127.0.0.1/p -id in2 {j body -body y}
        until {[llength $::_tstanzas] > 0}
        list [expr {$before > 0}] [expr {[llength $::_lines] == $before}]
    } -result {1 1}

test conncon-on-mid-session-sees-what-follows \
    {turned on after the session is up, the console reports the next stanzas} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        c console 1
        peer send message -from you@127.0.0.1/p -id later {j body -body z}
        until {[llength [lines_matching {*later*}]] > 0}
        lindex [lines_matching {*later*}] 0 0
    } -result in

test conncon-status-reports-the-link-as-negotiated \
    {conn status's link names the transport, the endpoint dialled and the SASL mechanism, and says nothing of a TLS there was not} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        set l [dict get [c status] link]
        set since [c connected_since]
        list [dict get $l transport] [dict get $l host] [expr {[dict get $l port] == [peer port]}] \
            [dict get $l endpoint_source] [dict get $l tls_version] [dict get $l cipher] \
            [dict get $l sasl_mechanism] [dict get $l channel_binding] \
            [dict get $l sasl2] [dict get $l fast] [dict get $l bind2] [dict get $l resumed] \
            [expr {abs([clock milliseconds] - $since) < 10000}]
    } -result {tcp 127.0.0.1 1 manual {} {} SCRAM-SHA-256 {} 0 0 0 0 1}
