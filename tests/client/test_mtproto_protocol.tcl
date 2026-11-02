# ::tacky::xmpp::mtproto (tacky/xmpp/mtproto.tcl): Telegram's secret chat
# protocol alone, two engines in one interpreter talking through a loop that
# hands each side's bodies to the other: the handshake from both roles, the
# sequence numbers with their exact fields, holes and Resend, what a peer can
# send that must abort, re-keying every way it starts and ends, TTL, deletes,
# layers, the TL codec's every constructor, and a thousand messages with
# holes and re-keys, and tacky-crypto's vectors (fixtures/mtproto, gen.py)
# through the whole path. The interop with a real Telegram client is manual.
package require tcltest
namespace import ::tcltest::*
package require tacky::crypto
package require tacky::xmpp::mtproto
fconfigure stdout -encoding utf-8
fconfigure stderr -encoding utf-8

namespace eval ::t {
    # core.telegram.org/mtproto/security_guidelines' known good prime, g 3.
    variable P [binary decode hex [join {
        C71CAEB9C6B1C9048E6C522F70F13F73980D40238E3E21C14934D037563D930F
        48198A0AA7C14058229493D22530F4DBFA336F6E0AC925139543AED44CCE7C37
        20FD51F69458705AC68CD4FE6B6B13ABDC9746512969328454F18FAF8C595F64
        2477FE96BB2A941D5BCD1D4AC8CC49880708FA9B378E3C4F3A9060BEE67CF9A4
        A4A695811051907E162753B56B0F6B410DBA74D8A84B2A14B3144E0EF1284754
        FD17ED950D5965B4B9DD46582DB1178D169C6BC465B0D6FF9CA3928FEF5B9AE4
        E418FC15E83EBEA0F87FA9FF5EED70050DED2849F47BF959D956850CE929851F
        0D8115F635B105EE2E4E15D04B2454BF6F4FADF034B10403119CD8E3B92FCC5B
    } ""]]
    variable G 3
    variable NOW 1800000000
    # a is the creator, b the recipient
    variable S
    array set S {}
    # the NotifyLayer bodies of the last `fresh`
    variable first
    array set first {}
    # the received items of the last pump, as {side item} pairs
    variable log {}
}

proc ::t::other {side} { expr {$side eq "a" ? "b" : "a"} }

# A new pair with keys; nothing delivered yet: first(a) and first(b) hold
# each side's NotifyLayer.
proc ::t::fresh {} {
    variable S
    variable P
    variable G
    variable NOW
    variable first
    set S(a) [::tacky::xmpp::mtproto::create -role creator -p $P -g $G -random [::tacky::crypto::random 256]]
    set S(b) [::tacky::xmpp::mtproto::create -role recipient -p $P -g $G -peer_value [dict get $S(a) g_a]]
    lassign [::tacky::xmpp::mtproto::accept $S(b) [dict get $S(a) g_a] $NOW] S(b) first(b)
    lassign [::tacky::xmpp::mtproto::established $S(a) [dict get $S(b) g_a] [dict get $S(b) fp] $NOW] S(a) first(a)
}

# A ready pair whose NotifyLayers are delivered both ways.
proc ::t::ready {} {
    variable first
    fresh
    pump b a $first(b)
    pump a b $first(a)
}

# Deliver `bodies` from `from` to `to`, then their answers back, until
# nothing is left to send. Returns the receive items as {side item} pairs.
proc ::t::pump {from to bodies} {
    variable S
    variable NOW
    set out {}
    set queue [list $to $bodies]
    while {[llength $queue]} {
        set queue [lassign $queue dst msgs]
        foreach b $msgs {
            lassign [::tacky::xmpp::mtproto::receive $S($dst) [dict get $b data] $NOW] S($dst) items
            foreach it $items {
                lappend out [list $dst $it]
                if {[llength [dict get $it send]]} {
                    lappend queue [other $dst] [dict get $it send]
                }
            }
        }
    }
    return $out
}

# side sends MSG; -> its body
proc ::t::send {side msg} {
    variable S
    lassign [::tacky::xmpp::mtproto::send $S($side) $msg] S($side) data rid seq
    dict create data $data random_id $rid seq_out $seq service 0
}
proc ::t::text {side body} {
    send $side [dict create _ decryptedMessage message $body]
}
proc ::t::service {side action} {
    send $side [dict create _ decryptedMessageService action $action]
}

# The kinds (or, for messages, the texts) the items of `res` show on `side`.
proc ::t::texts {res side} {
    set out {}
    foreach pr $res {
        lassign $pr s it
        if {$s eq $side && [dict get $it kind] eq "message"} { lappend out [dict get $it msg message] }
    }
    return $out
}
proc ::t::kinds {res side} {
    set out {}
    foreach pr $res {
        lassign $pr s it
        if {$s ne $side} continue
        set k [dict get $it kind]
        if {$k in {dropped abort}} { append k :[dict get $it reason] }
        if {$k eq "service"} { append k :[string map {decryptedMessageAction ""} [dict get $it msg action _]] }
        lappend out $k
    }
    return $out
}
proc ::t::actions {res side} {
    set out {}
    foreach pr $res {
        lassign $pr s it
        if {$s eq $side && [dict get $it kind] eq "service"} {
            lappend out [string map {decryptedMessageAction ""} [dict get $it msg action _]]
        }
    }
    return $out
}

# The envelope a body of `side` carries, opened with that side's key.
proc ::t::env {side body} {
    variable S
    set st $S($side)
    set data [dict get $body data]
    binary scan $data w fp
    set key [expr {$fp == [dict get $st fp] ? [dict get $st key] : [dict get $st prev_key]}]
    set x [expr {[dict get $st role] eq "creator" ? 0 : 8}]
    ::tacky::xmpp::mtproto::tl::decode [::tacky::crypto::mtproto::open $key $x \
        [string range $data 8 23] [string range $data 24 end]]
}

# A body of `side` with an envelope of our own making, under its key.
proc ::t::forge {side in out msg {layer 144}} {
    variable S
    set st $S($side)
    set x [expr {[dict get $st role] eq "creator" ? 0 : 8}]
    set tl [::tacky::xmpp::mtproto::tl::encode [dict create _ decryptedMessageLayer \
        random_bytes [::tacky::crypto::random 15] layer $layer in_seq_no $in out_seq_no $out message $msg]]
    dict create data [binary format w [dict get $st fp]][::tacky::crypto::mtproto::seal [dict get $st key] $x $tl] \
        random_id [dict get $msg random_id] seq_out $out service 0
}

proc ::t::d {side key} {
    variable S
    dict get [::tacky::xmpp::mtproto::describe $S($side)] $key
}

proc ::t::code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [lrange [dict get $opts -errorcode] 0 1]
}

# ---------------------------------------------------------------------------
# The handshake
# ---------------------------------------------------------------------------

test mtproto-protocol-both-roles-agree-on-the-key \
    {the creator and the recipient reach one key: the same fingerprint (the recipient's announced one checked by the creator), the same 36-byte key hash, state ready on both, the exponent forgotten} -body {
    ::t::fresh
    list [::t::d a state] [::t::d b state] [expr {[::t::d a fp] == [::t::d b fp]}] \
        [string length [::t::d a key_hash]] [expr {[::t::d a key_hash] eq [::t::d b key_hash]}] \
        [dict get $::t::S(a) a] [dict get $::t::S(b) a] [::t::d a role] [::t::d b role]
} -result {ready ready 1 36 1 {} {} creator recipient}

test mtproto-protocol-create-states-and-values \
    {create: the creator is requested and the recipient offered, each with a 256-byte public value of its own, sequence counters at their parities} -body {
    set a [::tacky::xmpp::mtproto::create -role creator -p $::t::P -g 3]
    set b [::tacky::xmpp::mtproto::create -role recipient -p $::t::P -g 3]
    list [dict get $a state] [dict get $b state] [string length [dict get $a g_a]] \
        [expr {[dict get $a g_a] ne [dict get $b g_a]}] \
        [dict get $a seq_out_next] [dict get $a seq_in_expected] \
        [dict get $b seq_out_next] [dict get $b seq_in_expected]
} -result {requested offered 256 1 1 0 0 1}

test mtproto-protocol-a-wrong-fingerprint-is-refused \
    {established with a fingerprint that is not the key's raises {MTPROTO FINGERPRINT} and leaves the chat requested} -body {
    set a [::tacky::xmpp::mtproto::create -role creator -p $::t::P -g 3]
    set b [::tacky::xmpp::mtproto::create -role recipient -p $::t::P -g 3]
    lassign [::tacky::xmpp::mtproto::accept $b [dict get $a g_a] 1] b
    list [::t::code {::tacky::xmpp::mtproto::established $a [dict get $b g_a] [expr {[dict get $b fp] ^ 1}] 1}] \
        [dict get $a state]
} -result {{MTPROTO FINGERPRINT} requested}

test mtproto-protocol-peer-values-out-of-range-are-refused \
    {a g_a or g_b of 1, of p - 1, or below 2^1984 is refused {MTPROTO DH}, at create, accept and established} -body {
    set a [::tacky::xmpp::mtproto::create -role creator -p $::t::P -g 3]
    set b [::tacky::xmpp::mtproto::create -role recipient -p $::t::P -g 3]
    binary scan $::t::P H* ph
    set pm1 [binary decode hex [format %0512llx [expr {"0x$ph" - 1}]]]
    list [::t::code {::tacky::xmpp::mtproto::accept $b \x01}] \
        [::t::code {::tacky::xmpp::mtproto::accept $b $pm1}] \
        [::t::code {::tacky::xmpp::mtproto::established $a [binary format x200I 5] 0}] \
        [::t::code {::tacky::xmpp::mtproto::create -role recipient -p $::t::P -g 3 -peer_value \x02}]
} -result {{MTPROTO DH} {MTPROTO DH} {MTPROTO DH} {MTPROTO DH}}

test mtproto-protocol-a-bad-dh-config-is-refused \
    {a p that is not the safe prime, or a g whose condition p fails, is refused at create} -body {
    set bad [string replace $::t::P end end \x01]
    list [::t::code {::tacky::xmpp::mtproto::create -role creator -p $bad -g 3}] \
        [::t::code {::tacky::xmpp::mtproto::create -role creator -p $::t::P -g 2}] \
        [::t::code {::tacky::xmpp::mtproto::create -role creator -p $::t::P -g 8}] \
        [::t::code {::tacky::xmpp::mtproto::create -role nobody -p $::t::P -g 3}]
} -result {{MTPROTO DH} {MTPROTO DH} {MTPROTO DH} {MTPROTO ARG}}

test mtproto-protocol-state-errors \
    {accept on a creator, established on a recipient, send and set_ttl before the key: {MTPROTO STATE}} -body {
    set a [::tacky::xmpp::mtproto::create -role creator -p $::t::P -g 3]
    set b [::tacky::xmpp::mtproto::create -role recipient -p $::t::P -g 3]
    list [::t::code {::tacky::xmpp::mtproto::accept $a [dict get $b g_a]}] \
        [::t::code {::tacky::xmpp::mtproto::established $b [dict get $a g_a] 0}] \
        [::t::code {::tacky::xmpp::mtproto::send $a {_ decryptedMessage message hi}}] \
        [::t::code {::tacky::xmpp::mtproto::set_ttl $b 5}]
} -result {{MTPROTO STATE} {MTPROTO STATE} {MTPROTO STATE} {MTPROTO STATE}}

test mtproto-protocol-notify-layer-at-establishment \
    {each side's first body is NotifyLayer 144 (a service message, written at layer 46 while the peer's is unknown); once delivered both know 144 and write it} -body {
    ::t::fresh
    set ea [::t::env a [lindex $::t::first(a) 0]]
    set eb [::t::env b [lindex $::t::first(b) 0]]
    set before [list [::t::d a layer] [::t::d a peer_layer]]
    ::t::pump b a $::t::first(b)
    ::t::pump a b $::t::first(a)
    list [dict get $ea layer] [dict get $ea message action] [dict get [lindex $::t::first(a) 0] service] \
        [dict get $eb layer] [dict get $eb message action layer] \
        $before [::t::d a layer] [::t::d a peer_layer] [::t::d b peer_layer]
} -result {46 {_ decryptedMessageActionNotifyLayer layer 144} 1 46 144 {46 46} 144 144 144}

# ---------------------------------------------------------------------------
# Sequence numbers
# ---------------------------------------------------------------------------

test mtproto-protocol-seq-numbers-carry-the-exact-fields \
    {ten messages each way, alternating after the NotifyLayers: the creator writes out 1,3,..,21 and in 0,2,..,20; the recipient out 0,2,..,20 and in 1 then 5,7,..,23; everything arrives in order} -body {
    ::t::fresh
    set fa [list [::t::env a [lindex $::t::first(a) 0]]]
    set fb [list [::t::env b [lindex $::t::first(b) 0]]]
    ::t::pump b a $::t::first(b)
    ::t::pump a b $::t::first(a)
    set got {}
    for {set i 0} {$i < 10} {incr i} {
        set m [::t::text a "a$i"]
        lappend fa [::t::env a $m]
        lappend got {*}[::t::texts [::t::pump a b [list $m]] b]
        set m [::t::text b "b$i"]
        lappend fb [::t::env b $m]
        lappend got {*}[::t::texts [::t::pump b a [list $m]] a]
    }
    list [lmap e $fa {dict get $e out_seq_no}] [lmap e $fa {dict get $e in_seq_no}] \
        [lmap e $fb {dict get $e out_seq_no}] [lmap e $fb {dict get $e in_seq_no}] \
        [llength $got] [lindex $got 0] [lindex $got end]
} -result {{1 3 5 7 9 11 13 15 17 19 21} {0 2 4 6 8 10 12 14 16 18 20} {0 2 4 6 8 10 12 14 16 18 20} {1 5 7 9 11 13 15 17 19 21 23} 20 a0 b9}

test mtproto-protocol-a-hole-is-asked-for-and-filled \
    {a message lost: the next ones are held, one Resend asks for exactly the hole, the sender re-seals it with the same seq and random_id, and the held messages drain in order} -body {
    ::t::ready
    set m1 [::t::text a one]
    set m2 [::t::text a two]
    set m3 [::t::text a three]
    set m4 [::t::text a four]
    set r [::t::pump a b [list $m2 $m3]]
    # the Resend went back to a, whose copy of m1 was delivered by the pump
    set resendEnv {}
    foreach pr $r {
        lassign $pr s it
        if {$s eq "b" && [dict get $it kind] eq "held" && [llength [dict get $it send]]} {
            set resendEnv [::t::env b [lindex [dict get $it send] 0]]
        }
    }
    set r2 [::t::pump a b [list $m4]]
    list [::t::kinds $r b] [::t::kinds $r a] [::t::texts $r b] \
        [dict get $resendEnv message action] [expr {[dict get $resendEnv message action start_seq_no] == [dict get $m1 seq_out]}] \
        [dict get $::t::S(b) gap_since] [::t::texts $r2 b] [llength [dict get $::t::S(b) held]]
} -result {{held held message message message} service:Resend {one two three} {_ decryptedMessageActionResend start_seq_no 3 end_seq_no 3} 1 0 four 0}

test mtproto-protocol-a-wrong-parity-aborts \
    {an envelope whose out_seq_no has our parity (or whose in_seq_no has the peer's) aborts the chat with reason seq} -body {
    ::t::ready
    set m [::t::forge a 2 4 [dict create _ decryptedMessage random_id 77 ttl 0 message x]]
    set r1 [::t::pump a b [list $m]]
    set s1 [::t::d b state]
    ::t::ready
    set m [::t::forge a 3 3 [dict create _ decryptedMessage random_id 78 ttl 0 message x]]
    set r2 [::t::pump a b [list $m]]
    list [::t::kinds $r1 b] $s1 [::t::d b reason] [::t::kinds $r2 b]
} -result {abort:seq ended seq abort:seq}

test mtproto-protocol-an-in-seq-no-past-what-we-sent-aborts \
    {the peer acknowledging a message of ours we never sent (in_seq_no beyond our next out) aborts with seq} -body {
    ::t::ready
    set m [::t::forge a 10 3 [dict create _ decryptedMessage random_id 79 ttl 0 message x]]
    ::t::kinds [::t::pump a b [list $m]] b
} -result {abort:seq}

test mtproto-protocol-a-falling-in-seq-no-aborts \
    {a message whose in_seq_no is below the previous one's aborts with seq} -body {
    ::t::ready
    ::t::pump b a [list [::t::text b x] [::t::text b y]]
    ::t::pump a b [list [::t::forge a 4 3 [dict create _ decryptedMessage random_id 80 ttl 0 message x]]]
    set r [::t::pump a b [list [::t::forge a 2 5 [dict create _ decryptedMessage random_id 81 ttl 0 message y]]]]
    ::t::kinds $r b
} -result {abort:seq}

test mtproto-protocol-a-second-hole-is-asked-for-too \
    {AUDIT 2026-10-25 #10: while one hole is open, a message that leaves another hole is held and the new hole asked for with a Resend of its own; once both are filled everything drains in order and no hole is left} -body {
    ::t::ready
    set m [lmap i {0 1 2 3 4 5} {::t::text a m$i}]
    set ask {}
    set kinds {}
    foreach n {1 2 4} {
        lassign [::tacky::xmpp::mtproto::receive $::t::S(b) [dict get [lindex $m $n] data] $::t::NOW] ::t::S(b) items
        foreach it $items {
            lappend kinds [dict get $it kind]
            foreach body [dict get $it send] {
                set e [::t::env b $body]
                lappend ask [list [dict get $e message action start_seq_no] [dict get $e message action end_seq_no]]
            }
        }
    }
    set expect [list [list [dict get [lindex $m 0] seq_out] [dict get [lindex $m 0] seq_out]] \
        [list [dict get [lindex $m 3] seq_out] [dict get [lindex $m 3] seq_out]]]
    set filled [::t::pump a b [list [lindex $m 0] [lindex $m 3] [lindex $m 5]]]
    list $kinds [expr {$ask eq $expect}] [::t::texts $filled b] [::t::d b state] \
        [dict get $::t::S(b) gap_since] [llength [dict get $::t::S(b) held]]
} -result {{held held held} 1 {m0 m1 m2 m3 m4 m5} ready 0 0}

test mtproto-protocol-the-gap-timer-aborts-after-120-seconds \
    {a hole nobody fills: tick at 119 s does nothing, at 120 s it aborts with gap} -body {
    ::t::ready
    set m1 [::t::text a one]
    set m2 [::t::text a two]
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) [dict get $m2 data] 1000] ::t::S(b) items
    lassign [::tacky::xmpp::mtproto::tick $::t::S(b) 1119] ::t::S(b) t1
    lassign [::tacky::xmpp::mtproto::tick $::t::S(b) 1120] ::t::S(b) t2
    list [lmap i $items {dict get $i kind}] $t1 [lmap i $t2 {set _ [dict get $i kind]/[dict get $i reason]}] [::t::d b state]
} -result {held {} abort/gap ended}

test mtproto-protocol-the-held-queue-is-bounded \
    {64 messages held behind one hole, the 65th aborts with gap} -body {
    ::t::ready
    ::t::text a lost
    set kinds {}
    for {set i 0} {$i < 65} {incr i} {
        set m [::t::text a m$i]
        lassign [::tacky::xmpp::mtproto::receive $::t::S(b) [dict get $m data] $::t::NOW] ::t::S(b) items
        lappend kinds [dict get [lindex $items end] kind]
    }
    list [llength [lsearch -all $kinds held]] [lindex $kinds end] [::t::d b reason]
} -result {64 abort gap}

test mtproto-protocol-a-duplicate-is-dropped \
    {the same body twice: the second is dropped as a duplicate; a held one twice too; nothing moves} -body {
    ::t::ready
    set m1 [::t::text a one]
    set r1 [::t::pump a b [list $m1 $m1]]
    set m2 [::t::text a two]
    set m3 [::t::text a three]
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) [dict get $m3 data] $::t::NOW] ::t::S(b) i1
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) [dict get $m3 data] $::t::NOW] ::t::S(b) i2
    list [::t::kinds $r1 b] [lmap i $i1 {dict get $i kind}] [lmap i $i2 {set _ [dict get $i kind]/[dict get $i reason]}]
} -result {{message dropped:duplicate} held dropped/duplicate}

test mtproto-protocol-a-repeated-random-id-is-dropped-but-counted \
    {a new envelope with a random_id already seen is dropped as a duplicate, yet its seq number counts: the next message is no hole} -body {
    ::t::ready
    set m1 [::t::send a {_ decryptedMessage random_id 4242 message one}]
    set m2 [::t::send a {_ decryptedMessage random_id 4242 message again}]
    set m3 [::t::text a three]
    ::t::kinds [::t::pump a b [list $m1 $m2 $m3]] b
} -result {message dropped:duplicate message}

test mtproto-protocol-unknown-keys-and-broken-bytes-are-dropped \
    {a body under a fingerprint nobody holds, one with a flipped byte, one too short: dropped (key, crypto, crypto); the chat goes on} -body {
    ::t::ready
    set m [::t::text a one]
    set data [dict get $m data]
    set other [binary format w 12345][string range $data 8 end]
    set flipped [string replace $data 30 30 [format %c [expr {[scan [string index $data 30] %c] ^ 1}]]]
    set out {}
    foreach d [list $other $flipped [string range $data 0 30]] {
        lassign [::tacky::xmpp::mtproto::receive $::t::S(b) $d $::t::NOW] ::t::S(b) items
        lappend out [dict get [lindex $items 0] reason]
    }
    lappend out {*}[::t::texts [::t::pump a b [list $m]] b]
} -result {key crypto crypto one}

test mtproto-protocol-an-unknown-message-type-is-dropped-but-counted \
    {an envelope whose message is a constructor we do not know is dropped (unknown) and still takes its seq number} -body {
    ::t::ready
    set m1 [::t::forge a 2 3 [dict create _ unknown id 0x12345678 raw [binary format i 7] random_id 0]]
    set m2 [::t::forge a 2 5 [dict create _ decryptedMessage random_id 82 ttl 0 message after]]
    set r [::t::pump a b [list $m1 $m2]]
    list [::t::kinds $r b] [::t::texts $r b]
} -result {{dropped:unknown message} after}

# A body of `side` whose envelope's TL is patched by `map` (string map over
# the encoded bytes) before it is sealed.
proc ::t::forgeRaw {side in out msg map {randomBytes 15}} {
    variable S
    set st $S($side)
    set x [expr {[dict get $st role] eq "creator" ? 0 : 8}]
    set tl [string map $map [::tacky::xmpp::mtproto::tl::encode [dict create _ decryptedMessageLayer \
        random_bytes [::tacky::crypto::random $randomBytes] layer 144 in_seq_no $in out_seq_no $out message $msg]]]
    dict create data [binary format w [dict get $st fp]][::tacky::crypto::mtproto::seal [dict get $st key] $x $tl] \
        random_id [dict get $msg random_id] seq_out $out service 0
}

test mtproto-protocol-a-message-that-does-not-parse-still-takes-its-seq \
    {AUDIT 2026-10-25 #9: a message with an entity of a constructor we do not know (not at the tail) is dropped (parse) yet takes its seq number: the next message is no hole, nothing is held, no Resend goes out, and the gap timer has nothing to abort} -body {
    ::t::ready
    set bold [binary format iu 0xbd610bc9]
    set m1 [::t::forgeRaw a 2 3 [dict create _ decryptedMessage random_id 91 ttl 0 message x \
        entities [list [dict create _ messageEntityBold offset 0 length 1]] reply_to_random_id 5] \
        [list $bold [binary format iu 0x12345678]]]
    set m2 [::t::forge a 2 5 [dict create _ decryptedMessage random_id 92 ttl 0 message after]]
    set r [::t::pump a b [list $m1 $m2]]
    lassign [::tacky::xmpp::mtproto::tick $::t::S(b) [expr {$::t::NOW + 200}]] ::t::S(b) later
    list [::t::kinds $r b] [::t::texts $r b] [::t::actions $r a] [::t::d b state] [llength $later]
} -result {{dropped:parse message} after {} ready 0}

test mtproto-protocol-an-envelope-with-short-random-bytes-is-dropped-but-counted \
    {AUDIT 2026-10-25 #12: an envelope with fewer than 15 random bytes is dropped (random_bytes), as Telegram's apps drop it, and still takes its seq number} -body {
    ::t::ready
    set m1 [::t::forgeRaw a 2 3 [dict create _ decryptedMessage random_id 93 ttl 0 message short] {} 4]
    set m2 [::t::forge a 2 5 [dict create _ decryptedMessage random_id 94 ttl 0 message after]]
    set r [::t::pump a b [list $m1 $m2]]
    list [::t::kinds $r b] [::t::texts $r b]
} -result {{dropped:random_bytes message} after}

test mtproto-protocol-a-stored-state-is-checked-as-it-comes-back \
    {AUDIT 2026-10-25 #11: restore answers a whole state of this version as it is (one with no v but every key too), and fails closed for one missing a key, of a later version or not a dict: ended, reason state, no secret, and receive drops what comes instead of raising} -body {
    ::t::ready
    set st $::t::S(b)
    set m [::t::text a hi]
    set bad [dict remove $st held]
    set r [::tacky::xmpp::mtproto::restore $bad]
    lassign [::tacky::xmpp::mtproto::receive $r [dict get $m data] $::t::NOW] r2 items
    list [expr {[::tacky::xmpp::mtproto::restore $st] eq $st}] [dict get $st v] \
        [expr {[lsort -stride 2 [::tacky::xmpp::mtproto::restore [dict remove $st v]]] eq [lsort -stride 2 $st]}] \
        [dict get $r state] [dict get $r reason] [dict get $r key] [dict get $r role] \
        [lmap i $items {set _ [dict get $i kind]/[dict get $i reason]}] \
        [dict get [::tacky::xmpp::mtproto::restore [dict replace $st v 2]] reason] \
        [dict get [::tacky::xmpp::mtproto::restore "not a dict"] state]
} -result {1 1 1 ended state {} recipient dropped/ended state ended}

test mtproto-protocol-resend-reseals-what-is-kept \
    {resend re-seals stored envelopes (same seq, random_id and plaintext) under the current key; a range no longer kept or of the wrong parity is {MTPROTO RESEND}} -body {
    ::t::ready
    set m1 [::t::text a one]
    set m2 [::t::text a two]
    lassign [::tacky::xmpp::mtproto::resend $::t::S(a) [dict get $m1 seq_out] [dict get $m2 seq_out]] ::t::S(a) copies
    set e1 [::t::env a $m1]
    set c1 [::t::env a [lindex $copies 0]]
    list [llength $copies] [expr {$e1 eq $c1}] [expr {[dict get [lindex $copies 0] data] ne [dict get $m1 data]}] \
        [dict get [lindex $copies 1] random_id] [expr {[dict get [lindex $copies 1] random_id] == [dict get $m2 random_id]}] \
        [::t::code {::tacky::xmpp::mtproto::resend $::t::S(a) 41 41}] \
        [::t::code {::tacky::xmpp::mtproto::resend $::t::S(a) 2 2}]
} -match glob -result {2 1 1 * 1 {MTPROTO RESEND} {MTPROTO RESEND}}

test mtproto-protocol-a-resend-of-what-we-no-longer-hold-aborts \
    {the peer's Resend for a range we never sent aborts with resend} -body {
    ::t::ready
    set m [::t::service b {_ decryptedMessageActionResend start_seq_no 41 end_seq_no 43}]
    ::t::kinds [::t::pump b a [list $m]] a
} -result {service:Resend abort:resend}

test mtproto-protocol-a-resend-request-is-answered-while-held \
    {a Resend arriving behind a hole of ours is answered at once (copies sent), not when the hole closes, and not twice} -body {
    ::t::ready
    set a1 [::t::text a one]
    set lost [::t::text b lost]
    set req [::t::service b [dict create _ decryptedMessageActionResend start_seq_no [dict get $a1 seq_out] end_seq_no [dict get $a1 seq_out]]]
    lassign [::tacky::xmpp::mtproto::receive $::t::S(a) [dict get $req data] $::t::NOW] ::t::S(a) items
    set sends [dict get [lindex $items 0] send]
    # sends: a's Resend for b's hole, then the copy of a1
    set r [::t::pump b a [list $lost]]
    list [dict get [lindex $items 0] kind] [llength $sends] \
        [dict get [::t::env a [lindex $sends 0]] message action _] \
        [dict get [::t::env a [lindex $sends 1]] message message] [::t::kinds $r a]
} -result {held 2 decryptedMessageActionResend one {message service:Resend}}

test mtproto-protocol-ended-chats-drop-everything \
    {after an abort, receive drops (ended) and send refuses} -body {
    ::t::ready
    set m [::t::forge a 2 4 [dict create _ decryptedMessage random_id 83 ttl 0 message x]]
    ::t::pump a b [list $m]
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) [dict get [::t::text a y] data] $::t::NOW] ::t::S(b) items
    list [dict get [lindex $items 0] reason] [::t::code {::t::text b z}]
} -result {ended {MTPROTO STATE}}

# ---------------------------------------------------------------------------
# Re-keying
# ---------------------------------------------------------------------------

# The CommitKey and Noop counts and whether both sides hold one key.
proc ::t::rekeyed {res} {
    variable S
    list [llength [lsearch -all [actions $res b] CommitKey]] [llength [lsearch -all [actions $res a] Noop]] \
        [expr {[dict get $S(a) fp] == [dict get $S(b) fp]}]
}

test mtproto-protocol-rekey-after-100-sealed \
    {after 100 messages sealed under a key, the next tick asks for a new one: RequestKey, AcceptKey, CommitKey, Noop; one new key on both sides, the counters reset, the key hash unchanged} -body {
    ::t::ready
    set fp0 [::t::d a fp]
    set hash0 [::t::d a key_hash]
    for {set i 0} {$i < 98} {incr i} { ::t::pump a b [list [::t::text a m$i]] }
    lassign [::tacky::xmpp::mtproto::tick $::t::S(a) $::t::NOW] ::t::S(a) t1
    ::t::pump a b [list [::t::text a last]]
    lassign [::tacky::xmpp::mtproto::tick $::t::S(a) $::t::NOW] ::t::S(a) t2
    set r [::t::pump a b [dict get [lindex $t2 0] send]]
    list $t1 [dict get [lindex $t2 0] reason] [::t::actions $r b] [::t::actions $r a] [::t::rekeyed $r] \
        [expr {[::t::d a fp] != $fp0}] [expr {[::t::d a key_hash] eq $hash0}] [::t::d a use_out] [::t::d a exchange] [::t::d b exchange]
} -result {{} rekey {RequestKey CommitKey} {AcceptKey Noop} {1 1 1} 1 1 0 0 0}

test mtproto-protocol-rekey-when-a-week-old \
    {a key that sealed something and is older than a week: tick at +8 days re-keys; one that sealed nothing does not} -body {
    ::t::fresh
    set dt [expr {$::t::NOW + 8 * 86400}]
    # the NotifyLayers are sealed already; b's are not delivered yet
    set st $::t::S(a)
    dict set st use_out 0
    lassign [::tacky::xmpp::mtproto::tick $st $dt] st t0
    ::t::pump b a $::t::first(b)
    ::t::pump a b $::t::first(a)
    lassign [::tacky::xmpp::mtproto::tick $::t::S(a) [expr {$::t::NOW + 3600}]] ::t::S(a) t1
    lassign [::tacky::xmpp::mtproto::tick $::t::S(a) $dt] ::t::S(a) t2
    set r [::t::pump a b [dict get [lindex $t2 0] send]]
    list $t0 $t1 [dict get [lindex $t2 0] reason] [::t::rekeyed $r] [::t::d a key_created]
} -result {{} {} rekey {1 1 1} 1800000000}

test mtproto-protocol-rekey-after-120-opened \
    {the 120th message opened under a key starts a re-key from the receiving side, in that receive's send} -body {
    ::t::ready
    set r {}
    # a opened b's NotifyLayer already
    for {set i 0} {$i < 118} {incr i} { lappend r {*}[::t::pump b a [list [::t::text b m$i]]] }
    set before [list [::t::actions $r a] [::t::d a use_in]]
    set r [::t::pump b a [list [::t::text b m118]]]
    list $before [::t::kinds $r a] [::t::actions $r b] [::t::rekeyed $r]
} -result {{{} 119} {message service:AcceptKey service:Noop} {RequestKey CommitKey} {1 1 1}}

test mtproto-protocol-crossing-requests-the-smaller-id-yields \
    {both sides ask at once: the side with the smaller exchange_id drops its own and accepts the other's (reusing its g), the larger one ignores the smaller; one key results} -body {
    ::t::ready
    lassign [::tacky::xmpp::mtproto::rekey $::t::S(a)] ::t::S(a) da
    lassign [::tacky::xmpp::mtproto::rekey $::t::S(b)] ::t::S(b) db
    set ida [::t::d a exchange]
    set idb [::t::d b exchange]
    set ga [dict get $::t::S(a) exchange_g]
    set gb [dict get $::t::S(b) exchange_g]
    set small [expr {$ida < $idb ? "a" : "b"}]
    set rb [::t::pump a b [list [dict create data $da]]]
    set ra [::t::pump b a [list [dict create data $db]]]
    set accepts {}
    foreach pr [concat $rb $ra] {
        lassign $pr s it
        if {[dict get $it kind] eq "service" && [dict get $it msg action _] eq "decryptedMessageActionAcceptKey"} {
            set from [::t::other $s]
            lappend accepts $from [expr {[dict get $it msg action g_b] eq ($from eq "a" ? $ga : $gb)}]
        }
    }
    list [expr {[lindex $accepts 0] eq $small}] [lindex $accepts 1] [llength $accepts] \
        [expr {[dict get $::t::S(a) fp] == [dict get $::t::S(b) fp]}] [::t::d a exchange] [::t::d b exchange] \
        [::t::d a state] [::t::d b state]
} -result {1 1 2 1 0 0 ready ready}

test mtproto-protocol-equal-exchange-ids-both-drop \
    {a RequestKey whose exchange_id equals our own request's: ours is forgotten silently and nothing is answered} -body {
    ::t::ready
    lassign [::tacky::xmpp::mtproto::rekey $::t::S(a)] ::t::S(a) da
    lassign [::tacky::xmpp::mtproto::rekey $::t::S(b)] ::t::S(b) db
    dict set ::t::S(b) exchange_id [::t::d a exchange]
    set r [::t::pump a b [list [dict create data $da]]]
    list [::t::kinds $r b] [llength [dict get [lindex $r 0 1] send]] [::t::d b exchange]
} -result {service:RequestKey 0 0}

test mtproto-protocol-abort-key-forgets-the-exchange \
    {AbortKey for the exchange in flight makes the accepter forget its future key; one for another id changes nothing} -body {
    ::t::ready
    lassign [::tacky::xmpp::mtproto::rekey $::t::S(a)] ::t::S(a) da
    set id [::t::d a exchange]
    # b accepts; its AcceptKey is not delivered
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) $da $::t::NOW] ::t::S(b) items
    set f1 [expr {[dict get $::t::S(b) future_fp] != 0}]
    ::t::pump a b [list [::t::service a [dict create _ decryptedMessageActionAbortKey exchange_id [expr {$id ^ 1}]]]]
    set f2 [expr {[dict get $::t::S(b) future_fp] != 0}]
    ::t::pump a b [list [::t::service a [dict create _ decryptedMessageActionAbortKey exchange_id $id]]]
    list $f1 $f2 [dict get $::t::S(b) future_fp] [::t::d b exchange]
} -result {1 1 0 0}

test mtproto-protocol-a-wrong-accept-fingerprint-aborts-the-second-time \
    {an AcceptKey whose fingerprint is not the key's: AbortKey back and the exchange forgotten; the second time the chat aborts with fingerprint} -body {
    ::t::ready
    set out {}
    foreach round {1 2} {
        lassign [::tacky::xmpp::mtproto::rekey $::t::S(a)] ::t::S(a) da
        set id [::t::d a exchange]
        lassign [::tacky::crypto::mtproto::dh_keypair $::t::P 3 [string repeat \x00 256]] x gx
        set acc [::t::service b [dict create _ decryptedMessageActionAcceptKey exchange_id $id g_b $gx key_fingerprint 1]]
        lassign [::tacky::xmpp::mtproto::receive $::t::S(a) [dict get $acc data] $::t::NOW] ::t::S(a) items
        lappend out [lmap i $items {dict get $i kind}] [llength [dict get [lindex $items 0] send]] [::t::d a exchange]
        if {[::t::d a state] eq "ready"} {
            ::t::pump a b [dict get [lindex $items 0] send]
        }
    }
    lappend out [::t::d a state] [::t::d a reason]
} -result {service 1 0 {service abort} 1 0 ended fingerprint}

test mtproto-protocol-a-refused-request-key-is-answered-with-abort-key \
    {a RequestKey whose g_a fails the range check is answered with AbortKey and nothing kept; a second refused exchange in a row aborts with dh} -body {
    ::t::ready
    set r1 [::t::pump a b [list [::t::service a {_ decryptedMessageActionRequestKey exchange_id 5 g_a \x02}]]]
    set mid [list [::t::d b state] [::t::d b exchange] [dict get $::t::S(b) future_fp]]
    set r2 [::t::pump a b [list [::t::service a {_ decryptedMessageActionRequestKey exchange_id 6 g_a \x03}]]]
    list [::t::actions $r1 a] $mid [::t::kinds $r2 b] [::t::d b reason]
} -result {AbortKey {ready 0 0} {service:RequestKey abort:dh} dh}

test mtproto-protocol-the-accepter-switches-on-commit \
    {the accepter keeps sealing under the old key until CommitKey, then switches and answers Noop under the new one} -body {
    ::t::ready
    set fp0 [::t::d b fp]
    lassign [::tacky::xmpp::mtproto::rekey $::t::S(a)] ::t::S(a) da
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) $da $::t::NOW] ::t::S(b) items
    set accept [lindex [dict get [lindex $items 0] send] 0]
    set midFp [::t::d b fp]
    set m [::t::text b "still old"]
    binary scan [dict get $m data] w sealedFp
    lassign [::tacky::xmpp::mtproto::receive $::t::S(a) [dict get $accept data] $::t::NOW] ::t::S(a) items
    set commit [lindex [dict get [lindex $items 0] send] 0]
    # a has switched; b's message under the old key still opens
    set late [::t::texts [::t::pump b a [list $m]] a]
    set aPrev [expr {[dict get $::t::S(a) prev_fp] == $fp0}]
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) [dict get $commit data] $::t::NOW] ::t::S(b) items
    set noop [lindex [dict get [lindex $items 0] send] 0]
    binary scan [dict get $noop data] w noopFp
    ::t::pump b a [list $noop]
    list [expr {$midFp == $fp0}] [expr {$sealedFp == $fp0}] $late $aPrev \
        [expr {[::t::d b fp] != $fp0}] [expr {$noopFp == [::t::d b fp]}] [dict get $::t::S(a) prev_fp]
} -result {1 1 {{still old}} 1 1 1 0}

test mtproto-protocol-the-accepter-switches-at-first-use \
    {CommitKey lost: the first message under the new key switches the accepter; the hole's Resend brings the CommitKey back, which then changes nothing} -body {
    ::t::ready
    lassign [::tacky::xmpp::mtproto::rekey $::t::S(a)] ::t::S(a) da
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) $da $::t::NOW] ::t::S(b) items
    set accept [lindex [dict get [lindex $items 0] send] 0]
    lassign [::tacky::xmpp::mtproto::receive $::t::S(a) [dict get $accept data] $::t::NOW] ::t::S(a) items
    # the CommitKey is lost
    set m [::t::text a "new key"]
    set r [::t::pump a b [list $m]]
    list [::t::kinds $r b] [expr {[::t::d a fp] == [::t::d b fp]}] [::t::d b exchange] [::t::d b state] \
        [dict get $::t::S(b) prev_fp] [::t::texts $r b]
} -result {{held service:CommitKey message} 1 0 ready 0 {{new key}}}

test mtproto-protocol-the-old-key-stays-while-a-hole-is-open \
    {after the switch the old key is kept while a hole is open, and dropped once it closes and the new key was used} -body {
    ::t::ready
    set fp0 [::t::d b fp]
    lassign [::tacky::xmpp::mtproto::rekey $::t::S(a)] ::t::S(a) da
    set r [::t::pump a b [list [dict create data $da]]]
    # both switched; b's Noop (new key) is through; a sends two, the first lost
    set lost [::t::text a lost]
    set m2 [::t::text a two]
    set aPrevAfter [dict get $::t::S(a) prev_fp]
    # b: a message under the new key arrives behind a hole
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) [dict get $m2 data] $::t::NOW] ::t::S(b) items
    set kept [expr {[dict get $::t::S(b) prev_fp] == $fp0}]
    set r [::t::pump b a [dict get [lindex $items 0] send]]
    set r2 [::t::pump a b [list [::t::text a three]]]
    list $aPrevAfter $kept [dict get $::t::S(b) gap_since] [dict get $::t::S(b) prev_fp] [::t::texts $r2 b]
} -result {0 1 0 0 three}

test mtproto-protocol-a-message-under-an-unasked-future-key-is-dropped \
    {a fingerprint that would be a future key while no exchange is in flight names no key we hold: dropped (key)} -body {
    ::t::ready
    set st $::t::S(b)
    dict set st future_fp 99
    dict set st future_key [dict get $st key]
    dict set st exchange_role ""
    set ::t::S(b) $st
    set m [::t::forge a 2 3 [dict create _ decryptedMessage random_id 84 ttl 0 message x]]
    set data [binary format w 99][string range [dict get $m data] 8 end]
    lassign [::tacky::xmpp::mtproto::receive $::t::S(b) $data $::t::NOW] ::t::S(b) items
    dict get [lindex $items 0] reason
} -result key

# ---------------------------------------------------------------------------
# TTL, deletes, layers
# ---------------------------------------------------------------------------

test mtproto-protocol-ttl-is-written-into-every-message \
    {set_ttl sends SetMessageTTL and sets the chat's ttl; every message then carries it, raised to a video's duration + 1; an explicit ttl wins; the peer's ttl follows the action} -body {
    ::t::ready
    lassign [::tacky::xmpp::mtproto::set_ttl $::t::S(a) 10] ::t::S(a) data rid seq
    set r [::t::pump a b [list [dict create data $data]]]
    set m1 [::t::text a short]
    set vid [dict create _ decryptedMessage message "" media [dict create _ decryptedMessageMediaDocument \
        thumb "" thumb_w 0 thumb_h 0 mime_type video/mp4 size 10 key [string repeat k 32] iv [string repeat i 32] \
        attributes [list [dict create _ documentAttributeVideo duration 30 w 1 h 1]] caption ""]]
    set m2 [::t::send a $vid]
    set m3 [::t::send a {_ decryptedMessage message own ttl 3}]
    set rr [::t::pump a b [list $m1 $m2 $m3]]
    list [::t::actions $r b] [::t::d a ttl] [::t::d b ttl] \
        [dict get [::t::env a $m1] message ttl] [dict get [::t::env a $m2] message ttl] [dict get [::t::env a $m3] message ttl] \
        [lmap pr $rr {dict get [lindex $pr 1] msg ttl}]
} -result {SetMessageTTL 10 10 10 31 3 {10 31 3}}

test mtproto-protocol-delete-and-flush-arrive-as-service-items \
    {delete carries the random_ids, flush clears the history: both arrive as service items the host acts on (not internal); screenshots and typing too} -body {
    ::t::ready
    lassign [::tacky::xmpp::mtproto::delete $::t::S(a) {5 -6 18446744073709551615}] ::t::S(a) d1
    lassign [::tacky::xmpp::mtproto::flush $::t::S(a)] ::t::S(a) d2
    set s3 [::t::service a {_ decryptedMessageActionScreenshotMessages random_ids {7}}]
    set s4 [::t::service a {_ decryptedMessageActionTyping action {_ sendMessageTypingAction}}]
    set r [::t::pump a b [list [dict create data $d1] [dict create data $d2] $s3 $s4]]
    list [::t::actions $r b] [dict get [lindex $r 0 1] msg action random_ids] [lmap pr $r {dict get [lindex $pr 1] internal}]
} -result {{DeleteMessages FlushHistory ScreenshotMessages Typing} {5 -6 -1} {0 0 0 0}}

test mtproto-protocol-a-peer-announcing-a-lower-layer-is-kept \
    {a NotifyLayer below the layer the peer already reached (46, then 8) is a service item and nothing more: the chat stays ready, the peer's layer only ever rises (TDLib, Telegram for Android), the layer written stays 144} -body {
    ::t::ready
    set r1 [::t::pump b a [list [::t::service b {_ decryptedMessageActionNotifyLayer layer 46}]]]
    set l1 [dict get [::t::env a [::t::text a one]] layer]
    set r0 [::t::pump b a [list [::t::service b {_ decryptedMessageActionNotifyLayer layer 8}]]]
    set l0 [dict get [::t::env a [::t::text a two]] layer]
    list [::t::kinds $r1 a] [::t::kinds $r0 a] [::t::d a state] [::t::d a reason] [::t::d a peer_layer] $l1 $l0
} -result {service:NotifyLayer service:NotifyLayer ready {} 144 144 144}

# The sequence Telegram for iOS and macOS (TelegramCore) run as the recipient,
# written with their formulas rather than a second engine: in_seq_no =
# (topReceived + 1) * 2 + 1, out_seq_no = index * 2, 15 random bytes, the
# envelope at layer 73 (their activeLayer after the handshake), the first
# message NotifyLayer 46 (ManagedSecretChatOutgoingOperations.swift's
# reportLayerSupport(layerSupport: 46) on the accept), NotifyLayer 144 once
# ours was read, then a text. On 2026-10-27 every secret chat started from
# our side died at that first message: the engine aborted it (`layer`). The
# layer written after their first message is 73, their envelope's (a packet
# of an upper layer raises the peer's, /api/end-to-end), then 144.
test mtproto-protocol-telegramcore-recipient-sequence-is-read \
    {a creator engine against a scripted TelegramCore recipient: the NotifyLayer 46, the NotifyLayer 144 and a text are three items, the chat ready throughout, the layer written 46 then 144, and our own NotifyLayer opens under the recipient's rules (x 0, in_seq_no 0, out_seq_no 1)} -body {
    set a [::tacky::xmpp::mtproto::create -role creator -p $::t::P -g $::t::G -random [::tacky::crypto::random 256]]
    lassign [::tacky::crypto::mtproto::dh_keypair $::t::P $::t::G [::tacky::crypto::random 256]] b gb
    set key [::tacky::crypto::mtproto::dh_agree $::t::P $b [dict get $a g_a]]
    set fp [::tacky::crypto::mtproto::key_fingerprint $key]
    lassign [::tacky::xmpp::mtproto::established $a $gb $fp $::t::NOW] a ours
    set peer [list $key $fp]
    set recipient {{peer topReceived index msg {layer 73}} {
        lassign $peer key fp
        set tl [::tacky::xmpp::mtproto::tl::encode [dict create _ decryptedMessageLayer \
            random_bytes [::tacky::crypto::random 15] layer $layer \
            in_seq_no [expr {($topReceived + 1) * 2 + 1}] out_seq_no [expr {$index * 2}] message $msg]]
        return [binary format w $fp][::tacky::crypto::mtproto::seal $key 8 $tl]
    }}
    set kinds {}
    set layers {}
    foreach {top index msg layer} [list \
            -1 0 {_ decryptedMessageService random_id 1001 action {_ decryptedMessageActionNotifyLayer layer 46}} 73 \
            0 1 {_ decryptedMessageService random_id 1002 action {_ decryptedMessageActionNotifyLayer layer 144}} 73 \
            0 2 {_ decryptedMessage flags 0 random_id 1003 ttl 0 message hi} 144] {
        lassign [::tacky::xmpp::mtproto::receive $a [apply $recipient $peer $top $index $msg $layer] $::t::NOW] a items
        foreach it $items {
            set k [dict get $it kind]
            if {$k in {dropped abort}} { append k :[dict get $it reason] }
            lappend kinds $k
        }
        lassign [::tacky::xmpp::mtproto::send $a {_ decryptedMessage message ours}] a data
        binary scan $data w fp2
        lappend layers [dict get [::tacky::xmpp::mtproto::tl::decodeLayer [::tacky::crypto::mtproto::open $key 0 \
            [string range $data 8 23] [string range $data 24 end]]] layer]
    }
    set first [dict get [lindex $ours 0] data]
    set first_env [::tacky::xmpp::mtproto::tl::decodeLayer [::tacky::crypto::mtproto::open $key 0 \
        [string range $first 8 23] [string range $first 24 end]]]
    list $kinds [dict get $a state] [dict get $a reason] $layers \
        [dict get $first_env in_seq_no] [dict get $first_env out_seq_no] [dict get $first_env message action layer] \
        [dict get [lindex $items 0] msg message]
} -result {{service service message} ready {} {73 144 144} 0 1 144 hi}

test mtproto-protocol-our-layer-rising-is-announced \
    {a state stored by an older engine (layer 120): tick announces 144, the peer records the rise} -body {
    ::t::ready
    dict set ::t::S(a) layer_mine 120
    dict set ::t::S(a) layer_told 120
    dict set ::t::S(b) layer_peer 120
    set before [::t::d b layer]
    lassign [::tacky::xmpp::mtproto::tick $::t::S(a) $::t::NOW] ::t::S(a) items
    set r [::t::pump a b [dict get [lindex $items 0] send]]
    list $before [dict get [lindex $items 0] reason] [::t::actions $r b] [::t::d b peer_layer] [::t::d b layer]
} -result {120 layer NotifyLayer 144 144}

test mtproto-protocol-a-peer-rise-is-answered-once \
    {a peer's NotifyLayer that rises is answered with ours only when ours was never told} -body {
    ::t::ready
    dict set ::t::S(b) layer_told 0
    dict set ::t::S(b) layer_peer 100
    set r [::t::pump a b [list [::t::service a {_ decryptedMessageActionNotifyLayer layer 144}]]]
    set r2 [::t::pump a b [list [::t::service a {_ decryptedMessageActionNotifyLayer layer 144}]]]
    list [::t::actions $r a] [::t::actions $r2 a]
} -result {NotifyLayer {}}

test mtproto-protocol-the-envelope-layer-raises-the-peers \
    {AUDIT 2026-10-25 #12: a peer that never sends NotifyLayer but writes its envelopes at a higher layer is known at that layer (never above ours), so we stop writing layer-46 shapes to it; a lower envelope layer lowers nothing} -body {
    ::t::ready
    dict set ::t::S(b) layer_peer 46
    set r [::t::pump a b [list [::t::forge a 0 [dict get $::t::S(a) seq_out_next] \
        [dict create _ decryptedMessage random_id 77 ttl 0 message hi] 101]]]
    set out [list [::t::texts $r b] [::t::d b peer_layer] [::t::d b layer]]
    ::t::pump a b [list [::t::forge a 0 [dict get $::t::S(a) seq_out_next] \
        [dict create _ decryptedMessage random_id 78 ttl 0 message hi2] 999]]
    lappend out [::t::d b peer_layer]
} -result {hi 101 101 144}

test mtproto-protocol-layer-46-shapes-before-the-peer-is-known \
    {before the peer's NotifyLayer the message goes as decryptedMessage46 in a layer-46 envelope, with the old document and video shapes; the peer reads the current ones} -body {
    ::t::fresh
    ::t::pump b a $::t::first(b)
    # b has not heard a's layer yet
    set doc [dict create _ decryptedMessage silent 1 message cap media [dict create _ decryptedMessageMediaDocument \
        thumb "" thumb_w 0 thumb_h 0 mime_type video/mp4 size 12 key [string repeat k 32] iv [string repeat i 32] \
        attributes [list [dict create _ documentAttributeVideo round_message 1 duration 4 w 2 h 3]] caption ""]]
    set m [::t::send b $doc]
    set e [::t::env b $m]
    set r [::t::pump b a [list $m]]
    set got [dict get [lindex $r 0 1] msg]
    list [dict get $e layer] [dict get $e message _] [dict get $e message media _] \
        [dict get [lindex [dict get $e message media attributes] 0] _] \
        [dict get $got _] [dict get $got media _] [dict get [lindex [dict get $got media attributes] 0] _] \
        [dict get $got media size]
} -result {46 decryptedMessage46 decryptedMessageMediaDocument46 documentAttributeVideo23 decryptedMessage decryptedMessageMediaDocument documentAttributeVideo 12}

test mtproto-protocol-stickers-and-gifs-travel \
    {a sticker (an external document with its sticker attribute and set) and a GIF (a document, animated, video attribute) round-trip through the engine} -body {
    ::t::ready
    set sticker [dict create _ decryptedMessage message "" media [dict create _ decryptedMessageMediaExternalDocument \
        id 5 access_hash -7 date 1700000000 mime_type image/webp size 1234 \
        thumb [dict create _ photoSizeEmpty type s] dc_id 2 \
        attributes [list [dict create _ documentAttributeSticker alt 😀 stickerset [dict create _ inputStickerSetShortName short_name pack]] \
                         [dict create _ documentAttributeImageSize w 512 h 512]]]]
    set gif [dict create _ decryptedMessage message "" media [dict create _ decryptedMessageMediaDocument \
        thumb "" thumb_w 0 thumb_h 0 mime_type video/mp4 size 99 key [string repeat k 32] iv [string repeat i 32] \
        attributes [list [dict create _ documentAttributeAnimated] [dict create _ documentAttributeVideo duration 2 w 3 h 4]] caption ""]]
    set r [::t::pump a b [list [::t::send a $sticker] [::t::send a $gif]]]
    set s [dict get [lindex $r 0 1] msg media]
    set g [dict get [lindex $r 1 1] msg media]
    list [dict get $s _] [dict get [lindex [dict get $s attributes] 0] alt] \
        [dict get [lindex [dict get $s attributes] 0] stickerset short_name] \
        [dict get $g _] [lmap a [dict get $g attributes] {dict get $a _}]
} -result {decryptedMessageMediaExternalDocument 😀 pack decryptedMessageMediaDocument {documentAttributeAnimated documentAttributeVideo}}

test mtproto-protocol-send-refuses-what-is-not-a-message \
    {send takes only decryptedMessage and decryptedMessageService dicts, and a malformed field is {MTPROTO ARG}} -body {
    ::t::ready
    list [::t::code {::t::send a {_ decryptedMessageActionNoop}}] \
        [::t::code {::t::send a {_ decryptedMessage message hi ttl many}}] \
        [::t::code {::t::send a {nothing here}}]
} -result {{MTPROTO ARG} {MTPROTO ARG} {MTPROTO ARG}}

# ---------------------------------------------------------------------------
# The key's pictures
# ---------------------------------------------------------------------------

test mtproto-protocol-key-hash-emoji-and-hex \
    {key_hash is SHA-1[0..16] || SHA-256[0..20]; emoji and hex of the key hash 00..23 are Telegram for Android's} -body {
    set key [string repeat \x5a 256]
    set kh [::tacky::xmpp::mtproto::key_hash $key]
    set h [binary format cu* [lmap i [lseq 36] {set i}]]
    set want [string range [::tacky::crypto::digest sha-1 $key] 0 15][string range [::tacky::crypto::digest sha-256 $key] 0 19]
    list [expr {$kh eq $want}] \
        [::tacky::xmpp::mtproto::emoji $h] [::tacky::xmpp::mtproto::hex $h] \
        [llength $::tacky::xmpp::mtproto::EMOJI]
} -result [list 1 {👴 🔎 🇩🇪 🐋 🍐} "00 01 02 03  04 05 06 07\n08 09 0A 0B  0C 0D 0E 0F\n10 11 12 13  14 15 16 17\n18 19 1A 1B  1C 1D 1E 1F" 333]

# ---------------------------------------------------------------------------
# The TL codec
# ---------------------------------------------------------------------------

# A sample value of a TL type, every optional field present.
proc ::t::sample {type {depth 0}} {
    switch -- $type {
        int { return -7 }
        long { return -9000000000 }
        double { return 1.5 }
        string { return "s€ 😀" }
        bytes { return [binary format cu* {0 1 254 255}] }
    }
    if {[regexp {^Vector<(.+)>$} $type -> inner]} {
        return [list [sample $inner $depth] [sample $inner $depth]]
    }
    foreach n [::tacky::xmpp::mtproto::tl::Names] {
        if {[dict get $::tacky::xmpp::mtproto::tl::C($n) type] eq $type} { return [sampleOf $n $depth] }
    }
    error "no constructor of $type"
}
proc ::t::sampleOf {name {depth 0} {only all}} {
    set d [dict create _ $name]
    foreach f [dict get $::tacky::xmpp::mtproto::tl::C($name) fields] {
        lassign $f fname ftype bit
        if {$ftype eq "#"} continue
        if {$bit ne "" && $only ne "all" && $only != $bit} continue
        if {$ftype eq "true"} { dict set d $fname 1; continue }
        dict set d $fname [sample $ftype [expr {$depth + 1}]]
    }
    return $d
}
# A decoded dict without the `flags` fields decode keeps, at every level.
proc ::t::strip {v} {
    if {[catch {dict exists $v _} ok] || !$ok} { return $v }
    set name [dict get $v _]
    if {![info exists ::tacky::xmpp::mtproto::tl::C($name)]} { return $v }
    set v [dict remove $v flags]
    foreach f [dict get $::tacky::xmpp::mtproto::tl::C($name) fields] {
        lassign $f fname ftype
        if {![dict exists $v $fname] || $ftype in {int long double string bytes true}} continue
        if {[string match Vector<* $ftype]} {
            dict set v $fname [lmap x [dict get $v $fname] {strip $x}]
        } else {
            dict set v $fname [strip [dict get $v $fname]]
        }
    }
    return $v
}
# Equal as TL: what the dicts encode to.
proc ::t::same {a b} {
    expr {[::tacky::xmpp::mtproto::tl::encode $a] eq [::tacky::xmpp::mtproto::tl::encode $b]}
}

test mtproto-protocol-every-constructor-round-trips \
    {every constructor with every field set encodes, decodes to the same fields, and encodes again to the same bytes} -body {
    set bad {}
    foreach n [::tacky::xmpp::mtproto::tl::Names] {
        set d [::t::sampleOf $n]
        set b [::tacky::xmpp::mtproto::tl::encode $d]
        set back [::tacky::xmpp::mtproto::tl::decode $b]
        if {[::tacky::xmpp::mtproto::tl::encode $back] ne $b || [::t::strip $back] ne $d} {
            lappend bad $n
        }
    }
    list $bad [llength [::tacky::xmpp::mtproto::tl::Names]]
} -result {{} 75}

test mtproto-protocol-every-flag-bit-alone-round-trips \
    {for each constructor with flags, each optional field alone sets exactly its bit and round-trips; an unknown bit in flags survives} -body {
    set bad {}
    set n 0
    foreach name [::tacky::xmpp::mtproto::tl::Names] {
        foreach f [dict get $::tacky::xmpp::mtproto::tl::C($name) fields] {
            lassign $f fname ftype bit
            if {$bit eq ""} continue
            incr n
            set d [::t::sampleOf $name 0 $bit]
            set back [::tacky::xmpp::mtproto::tl::decode [::tacky::xmpp::mtproto::tl::encode $d]]
            if {[dict get $back flags] != (1 << $bit) || [::t::strip $back] ne $d} { lappend bad $name.$fname }
        }
    }
    set d [dict create _ decryptedMessage flags [expr {1 << 30}] random_id 1 ttl 0 message x]
    set back [::tacky::xmpp::mtproto::tl::decode [::tacky::xmpp::mtproto::tl::encode $d]]
    list $bad $n [dict get $back flags]
} -result [list {} 16 [expr {1 << 30}]]

test mtproto-protocol-tl-wire-forms \
    {the TL forms by hand: a constructor id little-endian, a short and a long string with their padding, a vector of longs} -body {
    set short [::tacky::xmpp::mtproto::tl::encode {_ decryptedMessageMediaWebPage url abc}]
    set long [::tacky::xmpp::mtproto::tl::encode [dict create _ decryptedMessageMediaWebPage url [string repeat x 300]]]
    set vec [::tacky::xmpp::mtproto::tl::encode {_ decryptedMessageActionDeleteMessages random_ids {1 -1}}]
    list [binary encode hex $short] [binary encode hex [string range $long 0 7]] [string length $long] \
        [binary encode hex $vec]
} -result {d81105e503616263 d81105e5fe2c0100 308 0443616515c4b51c020000000100000000000000ffffffffffffffff}

test mtproto-protocol-unknown-constructors \
    {an unknown constructor at the top decodes as unknown; a new media type ending a message too (the message kept); one with fields after it, or in a vector, is {MTPROTO PARSE}} -body {
    set top [::tacky::xmpp::mtproto::tl::decode [binary format ii 0x12345678 9]]
    set msg [dict create _ decryptedMessage random_id 1 ttl 0 message hi media [dict create _ unknown id 0x7777 raw [binary format i 5]]]
    set got [::tacky::xmpp::mtproto::tl::decode [::tacky::xmpp::mtproto::tl::encode $msg]]
    dict set msg reply_to_random_id 3
    set mid [::tacky::xmpp::mtproto::tl::encode $msg]
    set vec [binary format iiii 0x65614304 0x1cb5c415 1 0]
    list [dict get $top _] [format %x [dict get $top id]] [binary encode hex [dict get $top raw]] \
        [dict get $got message] [dict get $got media _] [dict get $got media id] \
        [::t::code {::tacky::xmpp::mtproto::tl::decode $mid}] \
        [::t::code {::tacky::xmpp::mtproto::tl::decode [binary format iii 0xa1733aec 1 2]}]
} -result {unknown 12345678 09000000 hi unknown 30583 {MTPROTO PARSE} {MTPROTO PARSE}}

test mtproto-protocol-tl-bounds \
    {decode refuses a vector of 1025, a string over 1 MiB, nesting past the bound, a type where another belongs, trailing bytes, a short read and the 255 length byte} -body {
    set v [binary format iii 0x65614304 0x1cb5c415 1025][string repeat \x00 [expr {1025 * 8}]]
    set n [expr {1048577}]
    set s [binary format i 0xe50511d8][binary format i [expr {($n << 8) | 254}]][string repeat x $n][string repeat \x00 3]
    set deep [::tacky::xmpp::mtproto::tl::encode {_ decryptedMessageService random_id 1 action {_ decryptedMessageActionTyping action {_ sendMessageTypingAction}}}]
    set saved $::tacky::xmpp::mtproto::tl::MAX_DEPTH
    set ::tacky::xmpp::mtproto::tl::MAX_DEPTH 1
    set c3 [::t::code {::tacky::xmpp::mtproto::tl::decode $deep}]
    set ::tacky::xmpp::mtproto::tl::MAX_DEPTH $saved
    set wrongType [binary format iw 0x73164160 1][binary format i 0x16bf744e]
    list [::t::code {::tacky::xmpp::mtproto::tl::decode $v}] [::t::code {::tacky::xmpp::mtproto::tl::decode $s}] $c3 \
        [::t::code {::tacky::xmpp::mtproto::tl::decode $wrongType}] \
        [::t::code {::tacky::xmpp::mtproto::tl::decode [binary format ii 0x6719e45c 0]}] \
        [::t::code {::tacky::xmpp::mtproto::tl::decode [binary format i 0xa1733aec]}] \
        [::t::code {::tacky::xmpp::mtproto::tl::decode [binary format icu3 0xe50511d8 {255 0 0}]}] \
        [::t::code {::tacky::xmpp::mtproto::tl::decode $deep}]
} -result {{MTPROTO PARSE} {MTPROTO PARSE} {MTPROTO PARSE} {MTPROTO PARSE} {MTPROTO PARSE} {MTPROTO PARSE} {MTPROTO PARSE} {no error: _ decryptedMessageService random_id 1 action {_ decryptedMessageActionTyping action {_ sendMessageTypingAction}}}}

test mtproto-protocol-tl-encode-refuses-malformed-dicts \
    {encode refuses a missing field, an int out of range, a type in the wrong place, an unknown name: {MTPROTO ARG}} -body {
    list [::t::code {::tacky::xmpp::mtproto::tl::encode {_ decryptedMessageActionSetMessageTTL}}] \
        [::t::code {::tacky::xmpp::mtproto::tl::encode {_ decryptedMessageActionSetMessageTTL ttl_seconds 4294967296}}] \
        [::t::code {::tacky::xmpp::mtproto::tl::encode {_ decryptedMessageService random_id 1 action {_ sendMessageTypingAction}}}] \
        [::t::code {::tacky::xmpp::mtproto::tl::encode {_ noSuchThing}}] \
        [::t::code {::tacky::xmpp::mtproto::tl::encode {_ decryptedMessageMediaWebPage url}}]
} -result {{MTPROTO ARG} {MTPROTO ARG} {MTPROTO ARG} {MTPROTO ARG} {MTPROTO ARG}}

# ---------------------------------------------------------------------------
# tacky-crypto's vectors through the whole path
# ---------------------------------------------------------------------------

# fixtures/mtproto/vectors.txt (gen.py, beside it: hashlib, tgcrypto and
# Python's integers): one vector per line, `kind name field=value ...`.
set ::t::VECTORS [file join [file dirname [info script]] fixtures mtproto vectors.txt]
testConstraint mtprotoVectors [file exists $::t::VECTORS]
proc ::t::vectors {kind} {
    set f [open $::t::VECTORS]
    set out {}
    foreach line [split [read $f] \n] {
        set w [split [string trim $line] " "]
        if {[lindex $w 0] ne $kind} continue
        set v [dict create name [lindex $w 1]]
        foreach kv [lrange $w 2 end] {
            regexp {^([a-z_]+)=(.*)$} $kv -> k val
            dict set v $k $val
        }
        lappend out $v
    }
    close $f
    return $out
}
proc ::t::hx {v k} { binary decode hex [dict get $v $k] }

test mtproto-protocol-vectors-dh-through-accept-and-established \
    {the dh vector through the engine: a recipient holding b accepts g_a and a creator holding a takes g_b, both reaching the vector's key and fingerprint} -constraints mtprotoVectors -body {
    set out {}
    foreach v [::t::vectors dh] {
        set p [::t::hx $v p]
        set g [dict get $v g]
        set b [::tacky::xmpp::mtproto::create -role recipient -p $p -g $g]
        dict set b a [::t::hx $v b]
        lassign [::tacky::xmpp::mtproto::accept $b [::t::hx $v ga] 1] b
        set a [::tacky::xmpp::mtproto::create -role creator -p $p -g $g]
        dict set a a [::t::hx $v a]
        lassign [::tacky::xmpp::mtproto::established $a [::t::hx $v gb] [dict get $v fp] 1] a
        lappend out [expr {[dict get $a key] eq [::t::hx $v key] && [dict get $b key] eq [::t::hx $v key]
                           && [dict get $a fp] == [dict get $v fp] && [dict get $b fp] == [dict get $v fp]}]
    }
    set out
} -result 1

test mtproto-protocol-vectors-sealed-messages-open \
    {every seal vector opens to its TL (x as the vector says); one that is an envelope goes through receive to its message} -constraints mtprotoVectors -body {
    set out {}
    foreach v [::t::vectors seal] {
        set key [::t::hx $v key]
        set x [dict get $v x]
        set o [::t::hx $v out]
        set tl [::tacky::crypto::mtproto::open $key $x [string range $o 0 15] [string range $o 16 end]]
        set ok [expr {$tl eq [::t::hx $v tl]}]
        if {![catch {::tacky::xmpp::mtproto::tl::decode $tl} e] && [dict get $e _] eq "decryptedMessageLayer"} {
            # a chat whose peer sealed it: the peer's x is the vector's
            set st [::tacky::xmpp::mtproto::create -role [expr {$x == 0 ? "recipient" : "creator"}] -p $::t::P -g 3]
            dict set st key $key
            dict set st fp [::tacky::crypto::mtproto::key_fingerprint $key]
            dict set st state ready
            dict set st seq_in_expected [dict get $e out_seq_no]
            dict set st seq_out_next [expr {[dict get $e in_seq_no] + 2}]
            lassign [::tacky::xmpp::mtproto::receive $st [binary format w [dict get $st fp]]$o 1] st items
            set ok [expr {$ok && [dict get [lindex $items 0] kind] in {message service}}]
        }
        lappend out [dict get $v name]=$ok
    }
    set out
} -result {x0-empty-pad12=1 x0-layer-pad28=1 x0-text-pad79=1 x0-long-pad1024=1 x8-empty-pad12=1 x8-layer-pad28=1 x8-text-pad79=1 x8-long-pad1024=1}

test mtproto-protocol-vectors-forged-framing \
    {the forged vectors: padding under 12 or over 1024 and a length past the end are refused by open; exactly 12 and 1024 open} -constraints mtprotoVectors -body {
    set bad {}
    foreach v [::t::vectors forged] {
        set o [::t::hx $v out]
        set r [catch {::tacky::crypto::mtproto::open [::t::hx $v key] [dict get $v x] [string range $o 0 15] [string range $o 16 end]}]
        if {($r ? "invalid" : "ok") ne [dict get $v verdict]} { lappend bad [dict get $v name] }
    }
    list $bad [llength [::t::vectors forged]]
} -result {{} 7}

test mtproto-protocol-vectors-fingerprints-and-ige \
    {key_fingerprint, file_fingerprint and IGE (in one call and block by block) give the vectors' values} -constraints mtprotoVectors -body {
    set bad {}
    foreach v [::t::vectors keyfp] {
        if {[::tacky::crypto::mtproto::key_fingerprint [::t::hx $v key]] != [dict get $v fp]} { lappend bad keyfp/[dict get $v name] }
    }
    foreach v [::t::vectors filefp] {
        if {[::tacky::crypto::mtproto::file_fingerprint [::t::hx $v key] [::t::hx $v iv]] != [dict get $v fp]} { lappend bad filefp/[dict get $v name] }
    }
    foreach v [::t::vectors ige] {
        set h [::tacky::crypto::mtproto::ige_new [::t::hx $v key] [::t::hx $v iv] encrypt]
        set plain [::t::hx $v plain]
        set c {}
        for {set i 0} {$i < [string length $plain]} {incr i 16} {
            append c [::tacky::crypto::mtproto::ige_update $h [string range $plain $i $i+15]]
        }
        ::tacky::crypto::mtproto::ige_free $h
        set h [::tacky::crypto::mtproto::ige_new [::t::hx $v key] [::t::hx $v iv] decrypt]
        set p [::tacky::crypto::mtproto::ige_update $h [::t::hx $v cipher]]
        ::tacky::crypto::mtproto::ige_free $h
        if {$c ne [::t::hx $v cipher] || $p ne $plain} { lappend bad ige/[dict get $v name] }
    }
    set bad
} -result {}

# ---------------------------------------------------------------------------
# A thousand messages with holes and re-keys
# ---------------------------------------------------------------------------

# The soak's bookkeeping: what each side received, aborts, CommitKeys.
namespace eval ::t::soak {
    variable got
    variable aborts
    variable commits
    variable unseen
}
proc ::t::soak::deliver {from bodies} {
    variable got
    variable aborts
    variable commits
    variable unseen
    foreach pr [::t::pump $from [::t::other $from] $bodies] {
        lassign $pr s it
        switch -- [dict get $it kind] {
            message { dict lappend got $s [dict get $it msg message] }
            abort { lappend aborts $s:[dict get $it reason] }
            held { dict set unseen [::t::other $s] 0 }
            service {
                if {[dict get $it msg action _] eq "decryptedMessageActionCommitKey"} { incr commits }
            }
        }
    }
}

test mtproto-protocol-a-thousand-messages-with-holes-and-rekeys \
    {1,000 messages from both sides in random runs, about one in forty lost on the way (asked for again by Resend), re-keying by hand and by count on the way: every message arrives exactly once and in order on both sides, no abort, one key at the end} -body {
    ::t::ready
    expr {srand(20261025)}
    set ::t::soak::got [dict create a {} b {}]
    set ::t::soak::aborts {}
    set ::t::soak::commits 0
    set ::t::soak::unseen [dict create a 0 b 0]
    set sent [dict create a {} b {}]
    set pending [dict create a {} b {}]
    set lost 0
    for {set i 0} {$i < 1000} {incr i} {
        set from [expr {rand() < 0.5 ? "a" : "b"}]
        set to [::t::other $from]
        set text "$from$i"
        dict lappend sent $from $text
        set body [::t::text $from $text]
        # a loss only where the receiver has no hole open and has seen the last
        if {rand() < 0.025 && ![dict get $::t::soak::unseen $from] && [dict get $::t::S($to) gap_since] == 0
            && ![llength [dict get $::t::S($to) held]]} {
            incr lost
            dict set ::t::soak::unseen $from 1
        } else {
            dict lappend pending $from $body
        }
        if {$i % 250 == 0 && [dict get $::t::S($from) exchange_id] == 0 && [dict get $::t::S($from) future_fp] == 0} {
            lassign [::tacky::xmpp::mtproto::rekey $::t::S($from)] ::t::S($from) d
            dict lappend pending $from [dict create data $d]
        }
        if {rand() < 0.3} {
            foreach dir {a b} {
                set q [dict get $pending $dir]
                dict set pending $dir {}
                ::t::soak::deliver $dir $q
            }
        }
        if {$i % 50 == 0} {
            incr ::t::NOW 30
            foreach s {a b} {
                lassign [::tacky::xmpp::mtproto::tick $::t::S($s) $::t::NOW] ::t::S($s) items
                foreach it $items {
                    if {[dict get $it kind] eq "abort"} { lappend ::t::soak::aborts $s:tick:[dict get $it reason] }
                    if {[dict get $it kind] eq "send"} { dict lappend pending $s {*}[dict get $it send] }
                }
            }
        }
    }
    foreach dir {a b} { ::t::soak::deliver $dir [dict get $pending $dir] }
    # a last message each way brings any loss not yet seen to light
    foreach s {a b} {
        dict lappend sent $s "$s-last"
        ::t::soak::deliver $s [list [::t::text $s "$s-last"]]
    }
    set got $::t::soak::got
    list [expr {[dict get $got a] eq [dict get $sent b]}] [expr {[dict get $got b] eq [dict get $sent a]}] \
        $::t::soak::aborts [expr {$lost >= 10}] [expr {$::t::soak::commits >= 6}] \
        [expr {[dict get $::t::S(a) fp] == [dict get $::t::S(b) fp]}] [::t::d a state] [::t::d b state] \
        [llength [dict get $::t::S(a) held]] [llength [dict get $::t::S(b) held]] \
        [llength [dict get $got a]] [llength [dict get $got b]] [expr {[llength [dict get $got a]] + [llength [dict get $got b]]}]
} -match glob -result {1 1 {} 1 1 1 ready ready 0 0 * * 1002}

test mtproto-protocol-a-negative-ttl-from-the-peer-is-not-taken \
    {a SetMessageTTL of -5 from the peer is passed on as its service item but leaves the chat's ttl as it was; one of 60 sets it} -body {
    ::t::ready
    set before [::t::d b ttl]
    set m1 [::t::forge a 2 3 [dict create _ decryptedMessageService random_id 95 \
        action [dict create _ decryptedMessageActionSetMessageTTL ttl_seconds -5]]]
    set r1 [::t::pump a b [list $m1]]
    set mid [::t::d b ttl]
    set m2 [::t::forge a 2 5 [dict create _ decryptedMessageService random_id 96 \
        action [dict create _ decryptedMessageActionSetMessageTTL ttl_seconds 60]]]
    ::t::pump a b [list $m2]
    list [::t::actions $r1 b] [expr {$mid == $before}] [::t::d b ttl]
} -result {SetMessageTTL 1 60}
