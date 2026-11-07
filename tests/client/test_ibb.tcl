# tacky_ibb (XEP-0047 over IQ, the floor of a Jingle file transfer): two real
# clients -- juliet (c) and romeo (d) -- each on a mock conn, this file playing
# both servers by carrying every stanza one wrote for the other. Nothing under
# the module is mocked: the IQs go through the real iq module on both ends.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::ibbt {
    variable JBARE juliet@capulet.lit
    variable JFULL juliet@capulet.lit/balcony
    variable RBARE romeo@montague.lit
    variable RFULL romeo@montague.lit/garden
    variable NS http://jabber.org/protocol/ibb
    variable Events   ;# who -> list of {event -sid S ...}
    variable Wire     ;# who -> stanzas it wrote for the other
    variable Acks     ;# sid -> the last send/open/close callback
}

set ::ibbt::common [tacky_env -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony} \
    -extra-setup {
        tacky_client d -host montague.lit -port 5222 -username romeo -password pass -resource garden
        foreach {cl full} [list c $::ibbt::JFULL d $::ibbt::RFULL] {
            $cl conn configure -bound-jid $full
            $cl conn fire_ready 0
            $cl conn clear
        }
        array unset ::ibbt::Events
        array set ::ibbt::Events {c {} d {}}
        array unset ::ibbt::Wire
        array set ::ibbt::Wire {c {} d {}}
        array unset ::ibbt::Acks
        array set ::ibbt::Acks {}
    } -extra-cleanup {
        catch {d destroy}
    }]

# The servers: every <iq/> or <message/> a client wrote for the other user is
# fed to that user with the sender's full JID stamped on. What a client wrote
# for its own server (no `to`, or a bare domain) is dropped: presence, disco,
# nothing a bytestream needs.
proc ::ibbt::pump {{rounds 40}} {
    variable Wire
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach {src dst dstBare} [list c d $::ibbt::RBARE d c $::ibbt::JBARE] {
            set stanzas [$src conn get_written]
            $src conn clear
            foreach s $stanzas {
                if {[dict get $s tag] ni {iq message}} continue
                set to ""
                if {[dict exists $s attrs to]} { set to [dict get $s attrs to] }
                if {$to eq "" || [string first @ $to] < 0} continue
                if {[jid bare $to] ne $dstBare} continue
                dict set s attrs from [$src cget -jid]
                lappend Wire($src) $s
                $dst conn feed $s
                set moved 1
            }
        }
        update
    }
}

proc ::ibbt::ev {who event args} {
    lappend ::ibbt::Events($who) [list $event {*}$args]
}

# A handler that takes every stream it is offered.
proc ::ibbt::accepting {who event args} {
    ::ibbt::ev $who $event {*}$args
    if {$event eq "open"} {
        $who ibb accept -sid [dict get $args -sid]
    }
}

proc ::ibbt::ack {sid args} { set ::ibbt::Acks($sid) $args }

# Events of one kind, for one sid, on one side.
proc ::ibbt::events {who event {sid ""}} {
    set out {}
    foreach e $::ibbt::Events($who) {
        if {[lindex $e 0] ne $event} continue
        if {$sid ne "" && [dict get [lrange $e 1 end] -sid] ne $sid} continue
        lappend out $e
    }
    return $out
}

# The bytes a side received on a stream, in seq order as delivered.
proc ::ibbt::received {who sid} {
    set out ""
    foreach e [::ibbt::events $who data $sid] {
        append out [dict get [lrange $e 1 end] -bytes]
    }
    return $out
}

# Deterministic test bytes: every value 0..255 in turn, $n of them.
proc ::ibbt::bytes {n} {
    set l {}
    for {set i 0} {$i < $n} {incr i} { lappend l [expr {$i % 256}] }
    return [binary format c* $l]
}

# Open a stream from $src to $dstFull, stream $bytes in blocks of $block, and
# close it, pumping between every IQ. Returns the list of callback answers
# (open, one per block, close).
proc ::ibbt::stream {src dstFull sid bytes {block 4096}} {
    set answers {}
    set ::ibbt::Acks($sid) ""
    $src ibb open -to $dstFull -sid $sid -block-size $block -command [list ::ibbt::ack $sid]
    ::ibbt::pump
    lappend answers $::ibbt::Acks($sid)
    if {[lindex $::ibbt::Acks($sid) 0] ne "ok"} { return $answers }
    set n [string length $bytes]
    for {set off 0} {$off < $n} {incr off $block} {
        set ::ibbt::Acks($sid) ""
        $src ibb send -sid $sid -bytes [string range $bytes $off [expr {$off + $block - 1}]] \
            -command [list ::ibbt::ack $sid]
        ::ibbt::pump
        lappend answers $::ibbt::Acks($sid)
        if {[lindex $::ibbt::Acks($sid) 0] ne "ok"} { return $answers }
    }
    set ::ibbt::Acks($sid) ""
    $src ibb close -sid $sid -command [list ::ibbt::ack $sid]
    ::ibbt::pump
    lappend answers $::ibbt::Acks($sid)
    return $answers
}

# The stanza condition of the last error IQ $who wrote for the other.
proc ::ibbt::lastError {who} {
    set cond ""
    foreach s $::ibbt::Wire($who) {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "error"} continue
        set cond [xsearch $s error * -get tag]
    }
    return $cond
}

# The sids of the <close/>s $who sent the other side.
proc ::ibbt::closes {who} {
    set out {}
    foreach s $::ibbt::Wire($who) {
        set sid [xsearch $s close -ns $::ibbt::NS -get @sid]
        if {$sid ne ""} { lappend out $sid }
    }
    return $out
}

# ---- caps ---------------------------------------------------------------

test ibb-feature-advertised {the client claims the IBB feature in its caps} \
    {*}$::ibbt::common -body {
        set vars {}
        foreach f [dict get [c caps BuildQueryNode] children] {
            if {[dict get $f tag] eq "feature"} { lappend vars [dict get $f attrs var] }
        }
        expr {$::ibbt::NS in $vars}
    } -result 1

# ---- opens --------------------------------------------------------------

test ibb-open-without-handler-is-refused {an <open/> for a sid nobody expects is not-acceptable} \
    {*}$::ibbt::common -body {
        set answers [::ibbt::stream c $::ibbt::RFULL nobody-asked [::ibbt::bytes 10]]
        list $answers [::ibbt::lastError d] [::ibbt::events d open]
    } -result {{{err not-acceptable}} not-acceptable {}}

test ibb-open-is-offered-then-refused {a registered handler sees the open and may refuse it} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::ev d]
        set ::ibbt::Acks(s1) ""
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        set offered $::ibbt::Events(d)
        d ibb refuse -sid s1
        ::ibbt::pump
        list $offered $::ibbt::Acks(s1) [::ibbt::lastError d]
    } -result [list [list [list open -sid s1 -from $::ibbt::JFULL -block-size 4096]] {err not-acceptable} not-acceptable]

test ibb-open-refuses-the-message-form {stanza='message' is not spoken} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        d conn feed [j iq -type set -id o1 -from $::ibbt::JFULL -to $::ibbt::RFULL {
            j open -ns $::ibbt::NS -block-size 4096 -sid s1 -stanza message
        }]
        ::ibbt::pump
        list [::ibbt::lastError d] [::ibbt::events d open]
    } -result {not-acceptable {}}

test ibb-open-refuses-an-oversized-block {a block-size above 65535 is resource-constraint} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        d conn feed [j iq -type set -id o1 -from $::ibbt::JFULL -to $::ibbt::RFULL {
            j open -ns $::ibbt::NS -block-size 70000 -sid s1
        }]
        ::ibbt::pump
        ::ibbt::lastError d
    } -result resource-constraint

# ---- a transfer, both ways -------------------------------------------------

test ibb-transfer-100k-both-ways {100 KiB crosses in 4 KiB blocks each way, byte for byte} \
    {*}$::ibbt::common -body {
        set payload [::ibbt::bytes 102400]
        d ibb handler -sid j2r -command [list ::ibbt::accepting d]
        set answers [::ibbt::stream c $::ibbt::RFULL j2r $payload]
        set toRomeo [list \
            [lsort -unique $answers] \
            [llength [::ibbt::events d data j2r]] \
            [expr {[::ibbt::received d j2r] eq $payload}] \
            [llength [::ibbt::events d close j2r]] \
            [dict get [lrange [lindex [::ibbt::events d data j2r] end] 1 end] -seq]]
        # And back: romeo streams to juliet on a stream of his own.
        c ibb handler -sid r2j -command [list ::ibbt::accepting c]
        set answers2 [::ibbt::stream d $::ibbt::JFULL r2j $payload]
        set toJuliet [list \
            [lsort -unique $answers2] \
            [llength [::ibbt::events c data r2j]] \
            [expr {[::ibbt::received c r2j] eq $payload}] \
            [llength [::ibbt::events c close r2j]]]
        list $toRomeo $toJuliet [::ibbt::events d error] [::ibbt::events c error]
    } -result {{ok 25 1 1 24} {ok 25 1 1} {} {}}

test ibb-transfer-honours-the-block-size {a 100 KiB stream at 1000-byte blocks is 103 blocks} \
    {*}$::ibbt::common -body {
        set payload [::ibbt::bytes 102400]
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        set answers [::ibbt::stream c $::ibbt::RFULL s1 $payload 1000]
        list [lsort -unique $answers] [llength [::ibbt::events d data s1]] \
            [expr {[::ibbt::received d s1] eq $payload}] \
            [dict get [lrange [lindex [::ibbt::events d open s1] 0] 1 end] -block-size]
    } -result {ok 103 1 1000}

test ibb-send-refuses-a-block-over-size {a block larger than negotiated is a caller error, nothing sent} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -block-size 16 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        set caught [catch {c ibb send -sid s1 -bytes [::ibbt::bytes 17]} msg]
        list $caught [string match "*exceeds block-size*" $msg] [llength [::ibbt::events d data s1]]
    } -result {1 1 0}

test ibb-send-one-block-in-flight {a second send before the ack is a caller error} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        c ibb send -sid s1 -bytes abc
        set caught [catch {c ibb send -sid s1 -bytes def} msg]
        ::ibbt::pump
        list $caught [string match "*in flight*" $msg] [::ibbt::received d s1]
    } -result {1 1 abc}

# ---- what ends a stream -------------------------------------------------------

test ibb-wrong-seq-ends-the-stream {a block out of order is unexpected-request, a <close/> to the sender and an error event} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        # A block that skips ahead, as a sender that lost one would send.
        d conn feed [j iq -type set -id x1 -from $::ibbt::JFULL -to $::ibbt::RFULL {
            j data -ns $::ibbt::NS -sid s1 -seq 5 -body [binary encode base64 abc]
        }]
        ::ibbt::pump
        set errs [::ibbt::events d error s1]
        # XEP-0047 2.2: the recipient MUST close the stream, so the sender's
        # side of it is gone too.
        list [::ibbt::lastError d] [llength $errs] \
            [string match "*out of order*" [dict get [lrange [lindex $errs 0] 1 end] -reason]] \
            [::ibbt::closes d] [catch {c ibb send -sid s1 -bytes abc}]
    } -result {unexpected-request 1 1 s1 1}

test ibb-data-from-a-stranger-is-refused {only the opener may fill the stream} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        d conn feed [j iq -type set -id x1 -from mallory@capulet.lit/x -to $::ibbt::RFULL {
            j data -ns $::ibbt::NS -sid s1 -seq 0 -body [binary encode base64 abc]
        }]
        # The answer goes to mallory, whom the servers here do not carry:
        # read it off romeo's connection before the pump drops it.
        set toMallory {}
        foreach s [d conn get_written] {
            if {[dict get $s tag] eq "iq" && [xsearch $s -get @type] eq "error"} {
                lappend toMallory [xsearch $s -get @to] [xsearch $s error * -get tag]
            }
        }
        ::ibbt::pump
        # The stream is still juliet's.
        c ibb send -sid s1 -bytes abc -command [list ::ibbt::ack s1]
        ::ibbt::pump
        list $toMallory [::ibbt::received d s1] [::ibbt::events d error]
    } -result {{mallory@capulet.lit/x not-authorized} abc {}}

test ibb-open-from-another-than-the-named-peer-is-refused {a handler that names its peer is not offered a stream anyone else opens} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -peer mallory@capulet.lit/x -command [list ::ibbt::accepting d]
        set answers [::ibbt::stream c $::ibbt::RFULL s1 [::ibbt::bytes 10]]
        list $answers [::ibbt::lastError d] [::ibbt::events d open]
    } -result {{{err not-acceptable}} not-acceptable {}}

test ibb-open-from-the-named-peer-is-offered {a handler that names its peer takes that peer's stream} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -peer $::ibbt::JFULL -command [list ::ibbt::accepting d]
        ::ibbt::stream c $::ibbt::RFULL s1 abc
        ::ibbt::received d s1
    } -result abc

test ibb-second-handler-for-a-held-sid-is-an-error {a handler for a sid already expected does not take the stream over} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        set second [catch {d ibb handler -sid s1 -command [list ::ibbt::ev other]} err]
        ::ibbt::stream c $::ibbt::RFULL s1 abc
        list $second $err [::ibbt::received d s1]
    } -result {1 {ibb handler: stream s1 is already expected} abc}

test ibb-close-mid-stream {a close after two blocks reaches the handler; more data is refused} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        foreach b {one two} {
            c ibb send -sid s1 -bytes $b
            ::ibbt::pump
        }
        set ::ibbt::Acks(s1) ""
        c ibb close -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        set closed $::ibbt::Acks(s1)
        d conn feed [j iq -type set -id x1 -from $::ibbt::JFULL -to $::ibbt::RFULL {
            j data -ns $::ibbt::NS -sid s1 -seq 2 -body [binary encode base64 abc]
        }]
        ::ibbt::pump
        list [::ibbt::received d s1] [llength [::ibbt::events d close s1]] $closed \
            [::ibbt::lastError d] [catch {c ibb send -sid s1 -bytes x}]
    } -result {onetwo 1 ok item-not-found 1}

test ibb-close-of-an-unknown-stream {a <close/> for a sid we do not hold is item-not-found} \
    {*}$::ibbt::common -body {
        d conn feed [j iq -type set -id x1 -from $::ibbt::JFULL -to $::ibbt::RFULL {
            j close -ns $::ibbt::NS -sid never
        }]
        ::ibbt::pump
        ::ibbt::lastError d
    } -result item-not-found

test ibb-disconnect-fails-open-streams {a dropped connection tells every open handler, once} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        d ibb handler -sid s2 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        d conn fire_disconnect "gone"
        ::ibbt::pump
        # s2 was only registered, never opened: nothing to report for it.
        list [::ibbt::events d error] [catch {d ibb accept -sid s1}]
    } -result {{{error -sid s1 -reason disconnected}} 1}

test ibb-forget-drops-a-handler {a forgotten sid is refused like any other} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        d ibb forget -sid s1
        set answers [::ibbt::stream c $::ibbt::RFULL s1 abc]
        list $answers [::ibbt::events d open]
    } -result {{{err not-acceptable}} {}}


# ---- the peer closes, the edges of a block ------------------------------------

test ibb-peer-closes-the-stream-we-send-on {a <close/> from the peer for our outgoing stream is acked, ends the stream and tells the sender} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1] \
            -events [list ::ibbt::ev c]
        ::ibbt::pump
        c ibb send -sid s1 -bytes abc
        ::ibbt::pump
        set ::ibbt::Wire(c) {}
        # romeo's side ends it: the stream juliet sends on.
        c conn feed [j iq -type set -id x1 -from $::ibbt::RFULL -to $::ibbt::JFULL {
            j close -ns $::ibbt::NS -sid s1
        }]
        set answer [lindex [c conn get_written] end]
        ::ibbt::pump
        list [xsearch $answer -get @type] [::ibbt::events c close s1] \
            [catch {c ibb send -sid s1 -bytes more}]
    } -result {result {{close -sid s1}} 1}

test ibb-close-of-our-stream-from-a-stranger-is-refused {only the peer we opened to may close our outgoing stream} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1] \
            -events [list ::ibbt::ev c]
        ::ibbt::pump
        c conn feed [j iq -type set -id x1 -from mallory@capulet.lit/x -to $::ibbt::JFULL {
            j close -ns $::ibbt::NS -sid s1
        }]
        set answer [lindex [c conn get_written] end]
        ::ibbt::pump
        c ibb send -sid s1 -bytes abc
        ::ibbt::pump
        list [xsearch $answer error * -get tag] [::ibbt::events c close] [::ibbt::received d s1]
    } -result {not-authorized {} abc}

# The instance's stream tables, for the wraparound: 65536 blocks would take
# the suite minutes.
proc ::ibbt::set_seq {who table sid seq} {
    upvar #0 [lindex [$who ibb info vars $table] 0] arr
    dict set arr($sid) seq $seq
}

test ibb-seq-wraps-from-65535-to-0 {the block after seq 65535 is seq 0, sent and taken} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        ::ibbt::set_seq c Out s1 65534
        ::ibbt::set_seq d In s1 65534
        foreach b {one two three} {
            set ::ibbt::Acks(s1) ""
            c ibb send -sid s1 -bytes $b -command [list ::ibbt::ack s1]
            ::ibbt::pump
            lappend acks $::ibbt::Acks(s1)
        }
        set seqs {}
        foreach e [::ibbt::events d data s1] { lappend seqs [dict get [lrange $e 1 end] -seq] }
        list $acks $seqs [::ibbt::received d s1] [::ibbt::events d error]
    } -result {{ok ok ok} {65534 65535 0} onetwothree {}}

test ibb-seq-past-65535-is-out-of-order {a block numbered 65536 is not the wrapped 0: the stream ends} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        ::ibbt::set_seq d In s1 0
        d conn feed [j iq -type set -id x1 -from $::ibbt::JFULL -to $::ibbt::RFULL {
            j data -ns $::ibbt::NS -sid s1 -seq 65536 -body [binary encode base64 abc]
        }]
        ::ibbt::pump
        list [::ibbt::lastError d] [llength [::ibbt::events d error s1]] [::ibbt::received d s1]
    } -result {unexpected-request 1 {}}

test ibb-data-that-is-not-base64-ends-the-stream {a block whose body is not base64 is bad-request and an error event} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        d conn feed [j iq -type set -id x1 -from $::ibbt::JFULL -to $::ibbt::RFULL {
            j data -ns $::ibbt::NS -sid s1 -seq 0 -body "not*base64!"
        }]
        ::ibbt::pump
        set errs [::ibbt::events d error s1]
        list [::ibbt::lastError d] [llength $errs] \
            [dict get [lrange [lindex $errs 0] 1 end] -reason] [::ibbt::received d s1]
    } -result {bad-request 1 {block is not base64} {}}

test ibb-data-larger-than-negotiated-ends-the-stream {a block over the opened block-size is bad-request and an error event} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -block-size 16 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        d conn feed [j iq -type set -id x1 -from $::ibbt::JFULL -to $::ibbt::RFULL {
            j data -ns $::ibbt::NS -sid s1 -seq 0 -body [binary encode base64 [::ibbt::bytes 17]]
        }]
        ::ibbt::pump
        set errs [::ibbt::events d error s1]
        list [::ibbt::lastError d] [dict get [lrange [lindex $errs 0] 1 end] -reason] \
            [::ibbt::received d s1]
    } -result {bad-request {block larger than the negotiated size} {}}

test ibb-an-error-to-a-block-closes-the-stream {a block the peer answers with an error ends our stream with a <close/> to the peer (XEP-0047 2.2), and the sender hears err with the condition} \
    {*}$::ibbt::common -body {
        d ibb handler -sid s1 -command [list ::ibbt::accepting d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        set ::ibbt::Acks(s1) ""
        c ibb send -sid s1 -bytes abc -command [list ::ibbt::ack s1]
        update
        set id [xsearch [lindex [c conn get_written] end] -get @id]
        c conn clear
        c conn feed [j iq -type error -id $id -from $::ibbt::RFULL -to $::ibbt::JFULL {
            j error -type cancel { j unexpected-request -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        set closes {}
        foreach s [c conn get_written] {
            set sid [xsearch $s close -ns $::ibbt::NS -get @sid]
            if {$sid ne ""} { lappend closes [xsearch $s -get @to] $sid }
        }
        list $::ibbt::Acks(s1) $closes [catch {c ibb send -sid s1 -bytes more}]
    } -result [list {err unexpected-request} [list $::ibbt::RFULL s1] 1]

test ibb-data-before-accept-is-refused {a block for a stream offered but not yet accepted is item-not-found and never delivered} \
    {*}$::ibbt::common -body {
        # A handler that does not answer the open.
        d ibb handler -sid s1 -command [list ::ibbt::ev d]
        c ibb open -to $::ibbt::RFULL -sid s1 -command [list ::ibbt::ack s1]
        ::ibbt::pump
        d conn feed [j iq -type set -id x1 -from $::ibbt::JFULL -to $::ibbt::RFULL {
            j data -ns $::ibbt::NS -sid s1 -seq 0 -body [binary encode base64 abc]
        }]
        ::ibbt::pump
        # The stream may still be accepted, and then takes seq 0.
        d ibb accept -sid s1
        ::ibbt::pump
        c ibb send -sid s1 -bytes def
        ::ibbt::pump
        list [::ibbt::lastError d] [llength [::ibbt::events d open s1]] [::ibbt::received d s1]
    } -result {item-not-found 1 def}
