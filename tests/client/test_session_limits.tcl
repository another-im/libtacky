# XEP-0478 stream limits in the Tcl session (stream.tcl's Limits, the check
# in session.tcl's send), over mock_stream.tcl, which refuses a send past
# the limit the session set as the core does: the server's <max-bytes/> is
# set on each dial's stream from the features in force (the post-auth set
# over the pre-auth one), 256 KiB when none is advertised, a stanza over it
# is refused to its caller with nothing written, a resumed stream sets it
# again, and a component's stream is never limited.
package require tcltest
namespace import ::tcltest::*
package require tacky::sessionrig

set NS_LIMITS urn:xmpp:stream-limits:0
proc limits {n} { return "<limits xmlns='$::NS_LIMITS'><max-bytes>$n</max-bytes><idle-seconds>1800</idle-seconds></limits>" }
set MECHS "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>PLAIN</mechanism></mechanisms>"

# The pre-auth features PRE and the post-auth ones POST (both beside what
# the rig's sign-in needs), up to Ready.
proc signin {pre post} {
    set ::rig::Server(post) "$::rig::PostFeatures$post"
    mockstream::features [rig::h] "$::MECHS$pre"
    rig::drain
}
proc ready {pre post args} {
    set S [rig::new {*}$args]
    rig::open
    signin $pre $post
    rig::events
    rig::wire
    return $S
}
# A message whose text on the wire is exactly N bytes.
proc sized {id n} {
    set m [rig::msg $id]
    set bare [string length [tacky::core::xml::write $m]]
    dict set m children [list [dict create tag body ns jabber:client attrs {} \
        body [string repeat x [expr {$n - $bare + [string length $id]}]] tail {} children {}]]
    if {[string length [tacky::core::xml::write $m]] != $n} { error "sized: not $n bytes" }
    return $m
}
# The session's send: {code errorcode-name message}; a refusal over the
# server's limit is named ARG TOO_LARGE (the errorcode's fourth and fifth
# words), one the stream could not write ARG alone.
proc try_send {S node} {
    set c [catch {tacky::xmpp::session::send $S $node} msg opts]
    set name [expr {$c ? [lrange [dict get $opts -errorcode] 3 end] : ""}]
    return [list $c $name $msg]
}
proc drop {} { mockstream::closed [rig::h] eof "gone"; rig::drain }

test limits-advertised-max-bytes-refuses-over-and-sends-under {max-bytes 4096 after authentication: a 5000-byte stanza is refused to the caller with the stream's words and nothing written, a 4000-byte one goes out} -body {
    set S [ready "" [limits 4096]]
    set out [list [mockstream::limit [rig::h]]]
    lassign [try_send $S [sized big 5000]] c name msg
    lappend out $c $name [string match "*5000 bytes written, over the 4096*" $msg] \
        [string match *id='big'* [rig::wire]]
    lassign [try_send $S [sized fits 4000]] c
    lappend out $c [string match *id='fits'* [rig::wire]] [rig::st state]
} -result {4096 1 {ARG TOO_LARGE} 1 0 0 1 connected}

test limits-the-refusal-names-the-element {the refusal's words name the element by tag, type and id, at the call on a ready stream, held while down, and at the flush} -body {
    set S [ready "" [limits 8192] -autoreconnect 1 -backoff {100}]
    set iq [dict create tag iq ns jabber:client attrs {type result id d2} body "" tail "" \
        children [list [dict create tag query ns urn:test attrs {} body [string repeat x 9000] tail "" children {}]]]
    set out [list [lindex [try_send $S $iq] 2]]
    drop
    lappend out [lindex [try_send $S [sized held-big 9000]] 2]
    rig::events
    try_send $S [sized held-mid 6000]
    rig::advance 100
    rig::open
    signin "" [limits 4096]
    set r [lsearch -inline -index 1 [rig::notable] refused]
    lappend out [expr {$r eq "" ? "" : [dict get $r text]}]
    list [string match "send: the <iq type='result' id='d2'/> element is * bytes written, over the 8192 *" [lindex $out 0]] \
        [string match "send: the <message id='held-big'/> element is 9000 bytes written, over the 8192 *" [lindex $out 1]] \
        [string match "send: the <message id='held-mid'/> element is 6000 bytes written, over the 4096 *" [lindex $out 2]]
} -result {1 1 1}

test limits-the-post-auth-limit-replaces-the-pre-auth-one {the limit in force once signed in is the post-authentication features', higher or lower than the pre-authentication one} -body {
    ready [limits 2048] [limits 8192]
    set a [mockstream::limit [rig::h]]
    ready [limits 100000] [limits 3000]
    list $a [mockstream::limit [rig::h]]
} -result {8192 3000}

test limits-a-pre-auth-limit-holds-until-features-say-otherwise {before authentication the pre-auth features' limit is the stream's already} -body {
    set S [rig::new]
    rig::open
    set ::rig::Server(auto) 0
    mockstream::features [rig::h] "$::MECHS[limits 1500]"
    rig::drain
    mockstream::limit [rig::h]
} -result 1500

test limits-no-advertisement-is-the-256-KiB-fallback {features with no <limits/> set 262144: a stanza of 262144 bytes goes, one of 262145 is refused} -body {
    set S [ready "" ""]
    set out [list [mockstream::limit [rig::h]]]
    lassign [try_send $S [sized over 262145]] c name msg
    lappend out $c $name [string match "*262145 bytes written, over the 262144*" $msg]
    lassign [try_send $S [sized edge 262144]] c
    lappend out $c [string match *id='edge'* [rig::wire]]
} -result {262144 1 {ARG TOO_LARGE} 1 0 1}

test limits-a-max-bytes-that-is-no-count-is-the-fallback {an empty, zero, negative or non-numeric max-bytes is no limit advertised; one past the core's own 1 MiB is clamped to it} -body {
    set out {}
    foreach v {"" 0 -5 lots 1.5} {
        ready "" [limits $v]
        lappend out [mockstream::limit [rig::h]]
    }
    ready "" [limits 99999999999999999999]
    lappend out [mockstream::limit [rig::h]]
} -result {262144 262144 262144 262144 262144 1048576}

test limits-a-limits-element-in-another-namespace-is-ignored {only urn:xmpp:stream-limits:0 counts} -body {
    ready "" "<limits xmlns='urn:example:other'><max-bytes>100</max-bytes></limits>"
    mockstream::limit [rig::h]
} -result 262144

test limits-a-stanza-held-while-not-ready-is-checked-against-the-last-limit {sent while the stream is down, a stanza over the last stream's limit is refused at the call; one under it is held and goes out at the next Ready} -body {
    set S [ready "" [limits 4096] -autoreconnect 1 -backoff {100}]
    drop
    set out [try_send $S [sized held-big 5000]]
    lappend out {*}[lrange [try_send $S [sized held-ok 4000]] 0 0] [rig::st pending]
    rig::advance 100
    rig::open
    signin "" [limits 4096]
    lappend out [string match *id='held-ok'* [rig::wire]]
    lset out 2 [string match "*5000 bytes written, over the 4096*" [lindex $out 2]]
} -result {1 {ARG TOO_LARGE} 1 0 1 1}

test limits-a-pre-auth-limit-does-not-outlive-its-stream {a stream that advertises max-bytes 1 before authentication and ends there (a man in the middle on an excepted certificate) leaves the stanzas held while down checked against the last signed-in stream's limit, during its negotiation and after it (audit 2026-12-07 B4)} -body {
    set S [ready "" [limits 4096] -autoreconnect 1 -backoff {100}]
    drop
    rig::advance 100
    rig::open
    set ::rig::Server(auto) 0
    mockstream::features [rig::h] "$::MECHS[limits 1]"
    rig::drain
    set out [list [mockstream::limit [rig::h]] [lindex [try_send $S [sized during 4000]] 0]]
    drop
    lappend out [lindex [try_send $S [sized after 4000]] 0] [lrange [try_send $S [sized big 5000]] 0 1]
} -result {1 0 0 {1 {ARG TOO_LARGE}}}

test limits-a-held-stanza-the-next-stream-refuses-is-told {held under the last stream's 8192, a 6000-byte stanza meets the next stream's 4096 at the flush: nothing written, a refused event with its op, TOO_LARGE and send's words, the one under it still goes (audit 2026-10-27 core M2)} -body {
    set S [ready "" [limits 8192] -autoreconnect 1 -backoff {100}]
    drop
    rig::events
    set out [lindex [try_send $S [sized held-big 6000]] 0]
    lappend out [lindex [try_send $S [sized held-ok 3000]] 0] [rig::st pending]
    rig::advance 100
    rig::open
    signin "" [limits 4096]
    set wire [rig::wire]
    lappend out [string match *id='held-big'* $wire] [string match *id='held-ok'* $wire]
    set r [lsearch -inline -index 1 [rig::notable] refused]
    lappend out [expr {$r ne ""}]
    if {$r ne ""} {
        lappend out [xsearch [dict get $r node] -get @id] [string is integer -strict [dict get $r op]] \
            [dict get $r too_large] [string match "*6000 bytes written, over the 4096*" [dict get $r text]]
    }
    lappend out [rig::st pending]
} -result {0 0 2 0 1 1 held-big 1 1 1 0}

test limits-a-held-answer-the-next-stream-refuses-is-answered-policy-violation {an IQ result held under the last stream's 8192 that the next stream's 4096 refuses at the flush goes as the XEP-0478 error in its place, its requester told rather than left to time out; the refused event still names the result (interop #29 batch 7c, a disco#info under a small limit unanswered)} -body {
    set S [ready "" [limits 8192] -autoreconnect 1 -backoff {100}]
    drop
    rig::events
    set iq [dict create tag iq ns jabber:client attrs {type result id d2 to peer@example.test/fz} body "" tail "" \
        children [list [dict create tag query ns urn:test attrs {} body [string repeat x 6000] tail "" children {}]]]
    set out [lindex [try_send $S $iq] 0]
    rig::advance 100
    rig::open
    signin "" [limits 4096]
    set wire [rig::wire]
    lappend out [regexp {<iq xmlns='jabber:client' id='d2' to='peer@example.test/fz' type='error'><error type='modify'><policy-violation } $wire] \
        [string match *xxxxxxxx* $wire]
    set r [lsearch -inline -index 1 [rig::notable] refused]
    lappend out [expr {$r eq "" ? "" : [xsearch [dict get $r node] -get @type]}] [rig::st pending]
} -result {0 1 0 result 0}

test limits-a-node-the-writer-refuses-is-ARG-alone {a node the stream cannot write at all is ARG without the TOO_LARGE word, held or sent at once} -body {
    set bad [rig::msg bad]
    dict set bad children [list [dict create tag "no space" ns {} attrs {} body {} tail {} children {}]]
    set S [rig::new]
    set out [lrange [try_send $S $bad] 0 1]
    set S [ready "" [limits 4096]]
    lappend out {*}[lrange [try_send $S $bad] 0 1]
} -result {1 ARG 1 ARG}

test limits-before-any-features-a-held-stanza-meets-the-fallback {a stanza sent before the first connection is checked against 256 KiB} -body {
    set S [rig::new]
    lrange [try_send $S [sized early 300000]] 0 1
} -result {1 {ARG TOO_LARGE}}

test limits-a-resumed-stream-keeps-the-limit {after a resume the new stream carries the limit its features advertise, and a stanza over it is refused there too} -body {
    set S [ready "" [limits 4096] -autoreconnect 1 -backoff {100}]
    set first [rig::h]
    drop
    rig::advance 100
    rig::open
    signin "" [limits 4096]
    set evs [rig::notable]
    set r [lsearch -inline -index 1 $evs ready]
    list [expr {[rig::h] ne $first}] [dict get $r resumed] [mockstream::limit [rig::h]] \
        [lrange [try_send $S [sized after 5000]] 0 1] [lindex [try_send $S [sized ok 4000]] 0]
} -result {1 1 4096 {1 {ARG TOO_LARGE}} 0}

test limits-a-resumed-stream-without-limits-takes-the-fallback {a resumed stream whose features advertise nothing is held to 256 KiB, not to the last stream's higher limit} -body {
    set S [ready "" [limits 500000] -autoreconnect 1 -backoff {100}]
    drop
    rig::advance 100
    rig::open
    signin "" ""
    list [mockstream::limit [rig::h]] [lrange [try_send $S [sized after 300000]] 0 1]
} -result {262144 {1 {ARG TOO_LARGE}}}

test limits-features-after-ready-set-the-limit-again {the server's own features after Ready (once Bind 2's stood in) replace the limit} -body {
    set S [ready "" [limits 4096]]
    rig::el "<stream:features>[limits 9000]</stream:features>"
    list [mockstream::limit [rig::h]] [lindex [try_send $S [sized now 5000]] 0]
} -result {9000 0}

test limits-the-component-is-unaffected {a component's stream gets no limit, features or not, and a stanza past 256 KiB goes out} -body {
    set S [rig::new -mode component -domain comp.example.test -password s]
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h] {from comp.example.test id abc}
    rig::el "<stream:features>[limits 100]</stream:features>"
    rig::el "<handshake/>"
    rig::events
    rig::wire
    set out [list [mockstream::limit [rig::h]] [expr {"limit" in [mockstream::calls [rig::h]]}]]
    lappend out [lindex [try_send $S [sized big 300000]] 0] [string match *id='big'* [rig::wire]]
} -result {{} 0 0 1}

test limits-the-bare-stream-takes-the-limit-too {a bare stream (registration) is a client's: its features' limit is set} -body {
    set S [rig::new -mode bare]
    rig::open
    mockstream::features [rig::h] "<register xmlns='http://jabber.org/features/iq-register'/>[limits 5000]"
    rig::drain
    mockstream::limit [rig::h]
} -result 5000
