# ::tacky::xmpp::sce (tacky/xmpp/base/sce.tcl): the XEP-0420 envelope OMEMO 2
# encrypts -- wrap, serialize, parse, unwrap -- against the package alone,
# no client: round trips, every refusal, hostile input, and the vectors of a
# second implementation (fixtures/sce: Python's ElementTree and slixmpp's
# serializer, two of QXmpp's test strings; gen_vectors.py says how they were
# made), both ways.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::sce

set FIX [file join [file dirname [file normalize [info script]]] fixtures sce]
set R romeo@montague.lit
set J juliet@capulet.lit
set ROOM verona@rooms.capulet.lit

proc sce_code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    set ec [dict get $opts -errorcode]
    if {[lindex $ec 0] ne "TACKY_SCE"} { return "not TACKY_SCE: $ec $msg" }
    return [lindex $ec 1]
}
proc sce_bytes {xml} { encoding convertto utf-8 $xml }
# An envelope with the affixes given, the rest standard; a value of "-"
# leaves that affix out.
proc sce_env {args} {
    array set a {content {<body xmlns='jabber:client'>hi</body>} rpad xyz
        time 2026-10-10T08:00:00Z to juliet@capulet.lit from romeo@montague.lit extra {}}
    array set a $args
    set x "<envelope xmlns='urn:xmpp:sce:1'>"
    if {$a(content) ne "-"} { append x "<content>$a(content)</content>" }
    if {$a(rpad) ne "-"} { append x "<rpad>$a(rpad)</rpad>" }
    if {$a(time) ne "-"} { append x "<time stamp='$a(time)'/>" }
    if {$a(to) ne "-"} { append x "<to jid='$a(to)'/>" }
    if {$a(from) ne "-"} { append x "<from jid='$a(from)'/>" }
    append x $a(extra) "</envelope>"
    return [sce_bytes $x]
}
# The nodes as {ns}tag, ';'-joined, as vectors.txt writes them.
proc sce_tags {nodes} {
    join [lmap n $nodes { string cat "{" [dict get $n ns] "}" [dict get $n tag] }] \;
}
proc sce_read {path} {
    set f [open $path rb]; set d [read $f]; close $f; return $d
}

# -- wrap ----------------------------------------------------------------------

test sce-wrap-builds-the-envelope-omemo-2-needs {wrap gives envelope/content and the four affixes, bare JIDs} -body {
    set e [::tacky::xmpp::sce::wrap [list [j body -ns jabber:client -body hi]] \
                 -to $J/balcony -from $R/garden]
    list [dict get $e tag] [dict get $e ns] \
        [lmap c [dict get $e children] { dict get $c tag }] \
        [dict get [lindex [dict get $e children] 3] attrs jid] \
        [dict get [lindex [dict get $e children] 4] attrs jid] \
        [sce_tags [dict get [lindex [dict get $e children] 0] children]]
} -result {envelope urn:xmpp:sce:1 {content rpad time to from} juliet@capulet.lit romeo@montague.lit {{jabber:client}body}}

test sce-wrap-stamps-now-in-utc {the time affix is now, as YYYY-MM-DDThh:mm:ssZ} -body {
    set e [::tacky::xmpp::sce::wrap {} -to $J -from $R]
    set stamp [dict get [lindex [dict get $e children] 2] attrs stamp]
    set t [clock scan $stamp -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    list [regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} $stamp] [expr {abs($t - [clock seconds]) <= 2}]
} -result {1 1}

test sce-wrap-pads-0-to-200-random-base64-characters {rpad's length varies within 0..200, its characters from the base64 alphabet} -body {
    set lens {}
    set bad 0
    for {set i 0} {$i < 300} {incr i} {
        set e [::tacky::xmpp::sce::wrap {} -to $J -from $R]
        set pad [dict get [lindex [dict get $e children] 1] body]
        lappend lens [string length $pad]
        if {![regexp {^[A-Za-z0-9+/]*$} $pad]} { incr bad }
    }
    set lens [lsort -integer -unique $lens]
    list $bad [expr {[lindex $lens 0] >= 0 && [lindex $lens end] <= 200}] [expr {[llength $lens] > 50}]
} -result {0 1 1}

test sce-wrap-can-leave-time-and-rpad-out {-time 0 and -rpad 0 drop those affixes} -body {
    set e [::tacky::xmpp::sce::wrap {} -to $J -from $R -time 0 -rpad 0]
    lmap c [dict get $e children] { dict get $c tag }
} -result {content to from}

test sce-wrap-stamps-milliseconds-and-a-given-time {-time ms writes ..:ss.mmmZ; -at writes that time, not now; unwrap reads it back to the microsecond as exact, a whole-second stamp as not; -time and -at refuse other values} -body {
    set at 1794454230350123
    set e [::tacky::xmpp::sce::wrap {} -to $J -from $R -time ms -at $at]
    set ms [dict get [lindex [dict get $e children] 2] attrs stamp]
    set e [::tacky::xmpp::sce::wrap {} -to $J -from $R -at $at]
    set s [dict get [lindex [dict get $e children] 2] attrs stamp]
    set e [::tacky::xmpp::sce::wrap {} -to $J -from $R -time ms]
    set now [dict get [lindex [dict get $e children] 2] attrs stamp]
    set back [lmap t [list $ms $s 2004-01-25T05:05:00.1234567Z] {
        set u [::tacky::xmpp::sce::unwrap [sce_env time $t] -from $R -to $J]
        list [dict get $u time] [dict get $u time_us] [dict get $u time_exact]
    }]
    list $ms $s [regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$} $now] $back \
        [dict get [::tacky::xmpp::sce::unwrap [sce_env time -] -from $R -to $J] time_us] \
        [sce_code { ::tacky::xmpp::sce::wrap {} -to $J -from $R -time us }] \
        [sce_code { ::tacky::xmpp::sce::wrap {} -to $J -from $R -at soon }]
} -result {2026-11-12T03:30:30.350Z 2026-11-12T03:30:30Z 1 {{1794454230 1794454230350000 1} {1794454230 1794454230000000 0} {1075007100 1075007100123456 1}} {} USAGE USAGE}

test sce-wrap-refuses-a-bad-jid {-to and -from must be JIDs} -body {
    list [sce_code { ::tacky::xmpp::sce::wrap {} -to "" -from $R }] \
        [sce_code { ::tacky::xmpp::sce::wrap {} -to $J -from "a b@c" }] \
        [sce_code { ::tacky::xmpp::sce::wrap {} -to $J }]
} -result {BAD_JID BAD_JID BAD_JID}

test sce-wrap-refuses-content-without-a-namespace {a body must say jabber:client; the envelope's own namespace does not count} -body {
    list [sce_code { ::tacky::xmpp::sce::wrap [list [j body -body hi]] -to $J -from $R }] \
        [sce_code { ::tacky::xmpp::sce::wrap [list [j envelope -ns urn:xmpp:sce:1]] -to $J -from $R }]
} -result {NO_NAMESPACE NO_NAMESPACE}

test sce-wrap-refuses-server-processed-elements {hints, stanza-id, addresses and eme stay outside the envelope} -body {
    lmap n [list [j store -ns urn:xmpp:hints] [j stanza-id -ns urn:xmpp:sid:0 -id x] \
                [j addresses -ns http://jabber.org/protocol/address] \
                [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2]] {
        sce_code { ::tacky::xmpp::sce::wrap [list $n] -to $J -from $R }
    }
} -result {FORBIDDEN FORBIDDEN FORBIDDEN FORBIDDEN}

test sce-wrap-allows-origin-id {origin-id is the client's, not a server-processed stanza-id} -body {
    set e [::tacky::xmpp::sce::wrap [list [j origin-id -ns urn:xmpp:sid:0 -id o]] -to $J -from $R]
    sce_tags [dict get [lindex [dict get $e children] 0] children]
} -result {{urn:xmpp:sid:0}origin-id}

test sce-wrap-refuses-bad-usage {unknown options, odd options, a non-node} -body {
    list [sce_code { ::tacky::xmpp::sce::wrap {} -to $J -from $R -bogus 1 }] \
        [sce_code { ::tacky::xmpp::sce::wrap {} -to $J -from }] \
        [sce_code { ::tacky::xmpp::sce::wrap {notanode} -to $J -from $R }]
} -result {USAGE USAGE USAGE}

# -- serialize / parse -------------------------------------------------------------

test sce-serialize-gives-utf8-bytes-with-explicit-namespaces {every content child carries its xmlns; text is UTF-8} -body {
    set e [::tacky::xmpp::sce::wrap [list [j body -ns jabber:client -body "caf\u00e9 \U1F44B"] \
                 [j x -ns jabber:x:oob { j url -body u }]] -to $J -from $R -time 0 -rpad 0]
    set b [::tacky::xmpp::sce::serialize $e]
    list [string equal $b [encoding convertto utf-8 [encoding convertfrom utf-8 $b]]] \
        [string first [encoding convertto utf-8 "<body xmlns='jabber:client'>caf\u00e9 \U1F44B</body>"] $b] \
        [expr {[string first "<x xmlns='jabber:x:oob'><url>u</url></x>" $b] > 0}] \
        [string range $b 0 32]
} -result {1 42 1 {<envelope xmlns='urn:xmpp:sce:1'>}}

test sce-round-trip-through-bytes {wrap, serialize, unwrap give the content back, byte for byte} -body {
    set nodes [list [j body -ns jabber:client -body "a <b> & 'c' \"d\" \u0416"] \
                   [j reply -ns urn:xmpp:reply:0 -id m1 -to $J/x] \
                   [j x -ns jabber:x:oob { j url -body https://e.org/?a&b }]]
    set e [::tacky::xmpp::sce::wrap $nodes -to $J -from $R]
    set r [::tacky::xmpp::sce::unwrap [::tacky::xmpp::sce::serialize $e] -from $R/phone -to $J]
    set again [::tacky::xmpp::sce::serialize [dict create tag c ns urn:t attrs {} body {} tail {} children [dict get $r content]]]
    set want [::tacky::xmpp::sce::serialize [dict create tag c ns urn:t attrs {} body {} tail {} children $nodes]]
    list [string equal $again $want] [dict get $r from] [dict get $r to] [dict get $r rpad_ok] \
        [expr {abs([dict get $r time] - [clock seconds]) <= 2}] [dict get $r dropped]
} -result {1 romeo@montague.lit juliet@capulet.lit 1 1 {}}

test sce-round-trip-through-a-node {unwrap takes a parsed node as well as bytes} -body {
    set e [::tacky::xmpp::sce::wrap [list [j body -ns jabber:client -body x]] -to $ROOM -from $R]
    set node [::tacky::xmpp::sce::parse [::tacky::xmpp::sce::serialize $e]]
    set r [::tacky::xmpp::sce::unwrap $node -from $R -to $ROOM -groupchat 1]
    list [sce_tags [dict get $r content]] [dict get $r to]
} -result {{{jabber:client}body} verona@rooms.capulet.lit}

test sce-round-trip-of-an-empty-content {an envelope with nothing in it opens to no content} -body {
    set e [::tacky::xmpp::sce::wrap {} -to $J -from $R]
    dict get [::tacky::xmpp::sce::unwrap [::tacky::xmpp::sce::serialize $e] -from $R -to $J] content
} -result {}

test sce-parse-reads-utf8-bytes {non-ASCII arrives as the characters it encodes} -body {
    set n [::tacky::xmpp::sce::parse [sce_bytes "<a xmlns='urn:t'>\u041f\u0440\u0438 \U1F44B</a>"]]
    expr {[dict get $n body] eq "\u041f\u0440\u0438 \U1F44B"}
} -result 1

# -- unwrap's refusals ----------------------------------------------------------------

test sce-unwrap-accepts-the-standard-envelope {the reference envelope opens} -body {
    set r [::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J]
    list [sce_tags [dict get $r content]] [dict get $r time]
} -result {{{jabber:client}body} 1791619200}

test sce-unwrap-refuses-what-is-not-an-envelope {another root, the old sce:0 namespace; no namespace at all the parser refuses} -body {
    list [sce_code { ::tacky::xmpp::sce::unwrap [sce_bytes "<message xmlns='jabber:client'/>"] -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_bytes "<envelope xmlns='urn:xmpp:sce:0'><content/></envelope>"] -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_bytes "<envelope><content/></envelope>"] -from $R -to $J }]
} -result {NOT_ENVELOPE NOT_ENVELOPE MALFORMED}

test sce-unwrap-refuses-missing-required-parts {content and rpad are required, and from in a group chat} -body {
    list [sce_code { ::tacky::xmpp::sce::unwrap [sce_env content -] -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env rpad -] -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env from - to $ROOM] -from $R -to $ROOM -groupchat 1 }]
} -result {NO_CONTENT NO_RPAD NO_FROM}

test sce-unwrap-accepts-a-1to1-envelope-without-from {XEP-0384's from affix is a SHOULD: a 1:1 envelope without one opens, its from "", its content read; a present wrong one is still refused} -body {
    set r [::tacky::xmpp::sce::unwrap [sce_env from -] -from $R -to $J]
    list [dict get $r from] [sce_tags [dict get $r content]] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env from mallory@evil.lit] -from $R -to $J }]
} -result {{} {{jabber:client}body} FROM_MISMATCH}

test sce-unwrap-accepts-an-empty-or-long-rpad {an empty rpad is still one; a longer one than ours is never refused} -body {
    list [dict get [::tacky::xmpp::sce::unwrap [sce_env rpad ""] -from $R -to $J] rpad_ok] \
        [dict get [::tacky::xmpp::sce::unwrap [sce_env rpad [string repeat x 5000]] -from $R -to $J] rpad_ok]
} -result {1 1}

test sce-unwrap-refuses-a-spoofed-from {from must be the sender's bare JID} -body {
    list [sce_code { ::tacky::xmpp::sce::unwrap [sce_env from mallory@evil.lit] -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env from ""] -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env from "not a jid"] -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env from montague.lit] -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env extra {<from jid='x@y'/>} from -] -from $R -to $J }]
} -result {FROM_MISMATCH FROM_MISMATCH FROM_MISMATCH FROM_MISMATCH FROM_MISMATCH}

test sce-unwrap-compares-prepared-bare-jids {case and a resource do not matter} -body {
    dict get [::tacky::xmpp::sce::unwrap [sce_env from ROMEO@Montague.LIT/garden to Juliet@CAPULET.lit/b] \
                  -from romeo@montague.lit/x -to JULIET@capulet.lit] from
} -result romeo@montague.lit

test sce-unwrap-refuses-a-to-that-is-not-us {to must be the stanza's addressee} -body {
    list [sce_code { ::tacky::xmpp::sce::unwrap [sce_env to nurse@capulet.lit] -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env to ""] -from $R -to $J }]
} -result {TO_MISMATCH TO_MISMATCH}

test sce-unwrap-catches-a-group-message-turned-private {a group message names the room in to, which is not us} -body {
    sce_code { ::tacky::xmpp::sce::unwrap [sce_env to $ROOM] -from $R -to $J }
} -result TO_MISMATCH

test sce-unwrap-catches-a-private-message-turned-group {a group chat envelope must have to} -body {
    list [sce_code { ::tacky::xmpp::sce::unwrap [sce_env to -] -from $R -to $ROOM -groupchat 1 }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env to $J] -from $R -to $ROOM -groupchat 1 }]
} -result {NO_TO TO_MISMATCH}

test sce-unwrap-accepts-a-missing-to-in-1to1 {XEP-0384 requires to only in a group chat} -body {
    dict get [::tacky::xmpp::sce::unwrap [sce_env to -] -from $R -to $J] to
} -result {}

test sce-unwrap-refuses-a-repeated-affix {each affix and content at most once} -body {
    lmap extra {<rpad>a</rpad> {<time stamp='2026-10-10T08:00:00Z'/>} {<to jid='juliet@capulet.lit'/>}
                {<from jid='romeo@montague.lit'/>} <content/>} {
        sce_code { ::tacky::xmpp::sce::unwrap [sce_env extra $extra] -from $R -to $J }
    }
} -result {DUPLICATE DUPLICATE DUPLICATE DUPLICATE DUPLICATE}

test sce-unwrap-ignores-other-affixes {elements of other namespaces or names beside content are extensions} -body {
    set r [::tacky::xmpp::sce::unwrap [sce_env extra "<nonce xmlns='urn:example'>1</nonce><from xmlns='urn:other' jid='x@y'/><unknown/>"] -from $R -to $J]
    dict get $r from
} -result romeo@montague.lit

test sce-unwrap-reads-xep-0082-times {Z, offsets and fractions; no time is ""} -body {
    lmap t {2004-01-25T05:05:00Z 2004-01-25T06:05:00+01:00 2004-01-25T00:35:00-04:30
            2004-01-25T05:05:00.999Z 2024-02-29T00:00:00Z 2016-12-31T23:59:60Z -} {
        dict get [::tacky::xmpp::sce::unwrap [sce_env time $t] -from $R -to $J] time
    }
} -result {1075007100 1075007100 1075007100 1075007100 1709164800 1483228799 {}}

test sce-unwrap-refuses-a-bad-time {not a XEP-0082 DateTime, or a day that does not exist} -body {
    lmap t {yesterday 2026-10-10T08:00:00 2026-10-10 2026-02-30T00:00:00Z 2026-13-01T00:00:00Z
            2026-10-10T24:00:00Z 2026-10-10T08:61:00Z 2026-10-10T08:00:00+25:00 "" 1791619200} {
        sce_code { ::tacky::xmpp::sce::unwrap [sce_env time $t] -from $R -to $J }
    }
} -result {BAD_TIME BAD_TIME BAD_TIME BAD_TIME BAD_TIME BAD_TIME BAD_TIME BAD_TIME BAD_TIME BAD_TIME}

test sce-unwrap-refuses-a-time-without-a-stamp {<time/> needs its stamp} -body {
    sce_code { ::tacky::xmpp::sce::unwrap [sce_env time - extra <time/>] -from $R -to $J }
} -result BAD_TIME

test sce-unwrap-checks-the-time-against-the-stanza {with -stamp, more than -skew (3600 by default) away is refused} -body {
    set t 1791619200
    list [dict get [::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp [expr {$t + 3600}]] time] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp [expr {$t + 3601}] }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp [expr {$t - 3601}] }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp [expr {$t + 61}] -skew 60 }] \
        [dict get [::tacky::xmpp::sce::unwrap [sce_env time -] -from $R -to $J -stamp 0] time]
} -result {1791619200 TIME_SKEW TIME_SKEW TIME_SKEW {}}

test sce-unwrap-bounds-the-time-behind-the-stanza-apart {-behind bounds how far the <time> may be before the stanza's, -skew how far after; a negative -behind leaves the past unbounded} -body {
    set t 1791619200
    list [dict get [::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp [expr {$t + 7200}] -skew 60 -behind 7200] time] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp [expr {$t + 7201}] -skew 60 -behind 7200 }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp [expr {$t - 61}] -skew 60 -behind 7200 }] \
        [dict get [::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp [expr {$t + 400 * 86400}] -behind -1] time] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp [expr {$t - 3601}] -behind -1 }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp $t -behind soon }]
} -result {1791619200 TIME_SKEW TIME_SKEW 1791619200 TIME_SKEW USAGE}

test sce-unwrap-refuses-bad-usage {its own -from/-to must be JIDs, options known and typed} -body {
    list [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to "x y@z" }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -bogus 1 }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -stamp soon }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -skew 1.5 }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to $J -groupchat maybe }] \
        [sce_code { ::tacky::xmpp::sce::unwrap [sce_env] -from $R -to }]
} -result {BAD_JID BAD_JID USAGE USAGE USAGE USAGE USAGE}

# -- content filtering ----------------------------------------------------------------

test sce-unwrap-drops-server-processed-and-unqualified-elements {hints, stanza-id, addresses, eme, a nested envelope and unqualified elements go; origin-id stays} -body {
    set content "<body xmlns='jabber:client'>kept</body><store xmlns='urn:xmpp:hints'/>\
        <stanza-id xmlns='urn:xmpp:sid:0' id='evil' by='juliet@capulet.lit'/><origin-id xmlns='urn:xmpp:sid:0' id='o'/>\
        <addresses xmlns='http://jabber.org/protocol/address'/><encryption xmlns='urn:xmpp:eme:0' namespace='x'/>\
        <envelope><content><body xmlns='jabber:client'>inner</body></content></envelope><body>unqualified</body><naked xmlns=''/>"
    set r [::tacky::xmpp::sce::unwrap [sce_env content $content] -from $R -to $J]
    list [sce_tags [dict get $r content]] [join [dict get $r dropped] " "]
} -result {{{jabber:client}body;{urn:xmpp:sid:0}origin-id} {{urn:xmpp:hints}store {urn:xmpp:sid:0}stanza-id {http://jabber.org/protocol/address}addresses {urn:xmpp:eme:0}encryption {urn:xmpp:sce:1}envelope {urn:xmpp:sce:1}body {}naked}}

test sce-unwrap-keeps-only-allowed-namespaces {-allowed narrows the content to those namespaces} -body {
    set content "<body xmlns='jabber:client'>a</body><x xmlns='jabber:x:oob'/><reply xmlns='urn:xmpp:reply:0' id='1'/>"
    set r [::tacky::xmpp::sce::unwrap [sce_env content $content] -from $R -to $J -allowed {jabber:client urn:xmpp:reply:0}]
    list [sce_tags [dict get $r content]] [join [dict get $r dropped] " "]
} -result {{{jabber:client}body;{urn:xmpp:reply:0}reply} {{jabber:x:oob}x}}

# -- hostile input ---------------------------------------------------------------------

test sce-parse-refuses-over-a-mebibyte {more than the stream's 1 MiB bound is refused before parsing} -body {
    set big [sce_env rpad [string repeat x 1048576]]
    list [sce_code { ::tacky::xmpp::sce::parse $big }] [sce_code { ::tacky::xmpp::sce::unwrap $big -from $R -to $J }]
} -result {TOO_LARGE TOO_LARGE}

test sce-parse-refuses-invalid-utf8 {bytes that are not UTF-8, or text that is not bytes} -body {
    list [sce_code { ::tacky::xmpp::sce::parse "<a xmlns='u'>\xff\xfe</a>" }] \
        [sce_code { ::tacky::xmpp::sce::parse "<a xmlns='u'>\xc3</a>" }] \
        [sce_code { ::tacky::xmpp::sce::parse "<a xmlns='u'>\xed\xa0\x80</a>" }] \
        [sce_code { ::tacky::xmpp::sce::parse "<a xmlns='u'>\u0416</a>" }]
} -result {NOT_UTF8 NOT_UTF8 NOT_UTF8 NOT_UTF8}

test sce-parse-refuses-entities-and-dtds {no DOCTYPE, so no entity expansion, external or internal} -body {
    list [sce_code { ::tacky::xmpp::sce::parse [sce_bytes {<!DOCTYPE e [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;">]><envelope xmlns='urn:xmpp:sce:1'>&b;</envelope>}] }] \
        [sce_code { ::tacky::xmpp::sce::parse [sce_bytes {<!DOCTYPE e SYSTEM "file:///etc/passwd"><envelope xmlns='urn:xmpp:sce:1'/>}] }] \
        [sce_code { ::tacky::xmpp::sce::parse [sce_bytes {<envelope xmlns='urn:xmpp:sce:1'>&undefined;</envelope>}] }]
} -result {MALFORMED MALFORMED MALFORMED}

test sce-parse-refuses-malformed-xml {truncated, two roots, comments, junk, empty, too deep} -body {
    set deep "[string repeat {<a xmlns='u'>} 200][string repeat </a> 200]"
    lmap x [list "<envelope xmlns='urn:xmpp:sce:1'>" "<a xmlns='u'/><b/>" "<a xmlns='u'><!-- c --></a>" \
               "not xml" "" "<a xmlns='u'><b></a>" "<a xmlns='u' x='1' x='2'/>" "<p:a/>" $deep] {
        sce_code { ::tacky::xmpp::sce::parse [sce_bytes $x] }
    }
} -result {MALFORMED MALFORMED MALFORMED MALFORMED MALFORMED MALFORMED MALFORMED MALFORMED MALFORMED}

test sce-unwrap-refuses-what-is-neither-xml-nor-a-node {random text, an empty value, a dict without a tag} -body {
    list [sce_code { ::tacky::xmpp::sce::unwrap "hello world" -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap "" -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap {ns urn:xmpp:sce:1 children {}} -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap {tag envelope ns urn:xmpp:sce:1 children {{x}}} -from $R -to $J }] \
        [sce_code { ::tacky::xmpp::sce::unwrap "\{unbalanced" -from $R -to $J }]
} -result {MALFORMED MALFORMED MALFORMED MALFORMED MALFORMED}

test sce-unwrap-reads-text-with-tag-words-as-xml {XML whose words look like a dict is still parsed as XML} -body {
    set r [::tacky::xmpp::sce::unwrap [sce_env content "<body xmlns='jabber:client'>tag envelope ns x</body>"] -from $R -to $J]
    dict get [lindex [dict get $r content] 0] body
} -result {tag envelope ns x}

test sce-serialize-refuses-a-broken-node {a node the writer refuses is TACKY_SCE MALFORMED} -body {
    sce_code { ::tacky::xmpp::sce::serialize {tag "" ns {} attrs {} children {} body {} tail {}} }
} -result MALFORMED

# -- the second implementation's vectors ---------------------------------------

test sce-vectors-from-python-and-qxmpp-read-as-they-should {every fixtures/sce/py_*.xml opens or is refused as vectors.txt says} -body {
    set bad {}
    set n 0
    set f [open [file join $FIX vectors.txt] r]
    fconfigure $f -encoding utf-8
    foreach line [split [string trim [read $f]] \n] {
        lassign [split $line |] name from to gc expected content
        set bytes [sce_read [file join $FIX py_$name.xml]]
        incr n
        if {[catch {::tacky::xmpp::sce::unwrap $bytes -from $from -to $to -groupchat $gc} r opts]} {
            set got [lindex [dict get $opts -errorcode] 1]
        } else {
            set got ok
            set want $content
            set c [sce_tags [dict get $r content]]
            set have [expr {$c eq "" ? "" : "$c;"}]time=[dict get $r time]
            if {$have ne $want} { lappend bad "$name: content $have, want $want" }
        }
        if {$got ne $expected} { lappend bad "$name: $got, want $expected" }
    }
    close $f
    list [expr {$n >= 30}] $bad
} -result {1 {}}

test sce-vector-text-survives-python {the Unicode vector's body is the characters Python wrote} -body {
    set r [::tacky::xmpp::sce::unwrap [sce_read [file join $FIX py_unicode.xml]] -from $R -to $J]
    expr {[dict get [lindex [dict get $r content] 0] body] eq "\u041f\u0440\u0438\u0432\u0435\u0442 \U1F44B \u2014 na\u00efve caf\u00e9 \"q\" 's'"}
} -result 1

test sce-vectors-qxmpp-time-with-an-offset {QXmpp's reader string: +01:00 is an hour before Z} -body {
    set r [::tacky::xmpp::sce::unwrap [sce_read [file join $FIX py_qxmpp_reader.xml]] \
               -from opportunity@mars.planet -to missioncontrol@houston.nasa.gov]
    clock format [dict get $r time] -format %Y-%m-%dT%H:%M:%SZ -gmt 1
} -result 2004-01-25T05:05:00Z

source [file join $FIX tacky_samples.tcl]

test sce-what-we-write-python-reads {each tacky_*.xml is what serialize writes today, and Python's check accepted those very bytes} -body {
    set verified {}
    set f [open [file join $FIX tacky_verified.txt] r]
    foreach line [split [string trim [read $f]] \n] {
        dict set verified [lindex $line 0] [lrange $line 1 2]
    }
    close $f
    set bad {}
    dict for {name node} [sce_samples] {
        set ours [::tacky::xmpp::sce::serialize $node]
        set file [sce_read [file join $FIX tacky_$name.xml]]
        if {$ours ne $file} { lappend bad "$name: serialize differs from the fixture" }
        lassign [dict get $verified $name] sha verdict
        if {[binary encode hex [::tacky::crypto::digest sha-256 $ours]] ne $sha} { lappend bad "$name: not the bytes Python checked" }
        if {![string match ok* $verdict]} { lappend bad "$name: Python said $verdict" }
    }
    list [dict size [sce_samples]] [dict size $verified] $bad
} -result {4 4 {}}

test sce-what-we-write-opens-here-too {the samples Python accepted open here with the same verdict} -body {
    set out {}
    foreach {name to gc} [list chat $J 0 unicode $J 0 groupchat $ROOM 1 empty $J 0] {
        set r [::tacky::xmpp::sce::unwrap [sce_read [file join $FIX tacky_$name.xml]] -from $R -to $to -groupchat $gc]
        set c [sce_tags [dict get $r content]]
        lappend out [expr {$c eq "" ? "" : "$c;"}]time=[dict get $r time]
    }
    join $out \n
} -result "{jabber:client}body;{jabber:x:oob}x;time=1791619200
{jabber:client}body;{urn:xmpp:reply:0}reply;time=1767323045
{jabber:client}body;{http://jabber.org/protocol/chatstates}active;time=1791619201
time=1791619202"
