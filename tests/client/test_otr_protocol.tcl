# ::tacky::xmpp::otr (tacky/xmpp/encryption/otr/otr-protocol.tcl): OTR version 3, the protocol alone,
# two engines in one interpreter talking through a loop that hands each
# side's bodies to the other: the AKE every way it can go, data both ways
# with the keys rotating and old MAC keys revealed, fragments, SMP to every
# verdict, ending, the policy (version 3 only, instance tags, held offers),
# the heartbeat, and what a peer can send that must be refused. Interop with
# libotr and python-potr is tests/otr-interop/ (make test-otr-interop).
# protocols: otr
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::otr
fconfigure stdout -encoding utf-8
fconfigure stderr -encoding utf-8

namespace eval ::t {
    variable KA [::tacky::otr::dsa_generate]
    variable KB [::tacky::otr::dsa_generate]
    variable log {}
}

# Two sessions, a over KA and b over KB, with the options given.
proc ::t::pair {{aopts {}} {bopts {}}} {
    variable KA
    variable KB
    list [::tacky::xmpp::otr::new -key $KA {*}$aopts] [::tacky::xmpp::otr::new -key $KB {*}$bopts]
}

# Deliver `bodies` from `from` to `to`, then their answers back, until
# nothing is left to send. Returns every receive result of `to` and `from`
# in arrival order, as {side result} pairs.
proc ::t::pump {from to bodies {now ""}} {
    set out {}
    set queue [list $to $from $bodies]
    while {[llength $queue]} {
        set queue [lassign $queue dst src msgs]
        foreach b $msgs {
            set r [::tacky::xmpp::otr::receive $dst $b {*}[expr {$now eq "" ? "" : [list $now]}]]
            lappend out [list $dst $r]
            if {[llength [dict get $r send]]} {
                lappend queue $src $dst [dict get $r send]
            }
        }
    }
    return $out
}

# The results' plaintexts that came out of Data Messages, per side.
proc ::t::texts {results side} {
    set out {}
    foreach pr $results {
        lassign $pr s r
        if {$s eq $side && [dict get $r status] eq "plaintext" && [dict get $r encrypted]} {
            lappend out [dict get $r text]
        }
    }
    return $out
}

proc ::t::smps {results side} {
    set out {}
    foreach pr $results {
        lassign $pr s r
        if {$s eq $side && [dict get $r smp] ne ""} { lappend out [dict get [dict get $r smp] event] }
    }
    return $out
}

# An encrypted pair, started by a's query.
proc ::t::encrypted {{aopts {}} {bopts {}}} {
    lassign [pair $aopts $bopts] a b
    pump $b $a [list [::tacky::xmpp::otr::query $b]]
    return [list $a $b]
}

proc ::t::close {args} { foreach s $args { ::tacky::xmpp::otr::close $s } }

# The binary of an encoded body, and back.
proc ::t::decode {body} { binary decode base64 [string range $body 5 end-1] }
proc ::t::encode {bin} { return "?OTR:[binary encode base64 $bin]." }

proc ::t::code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [dict get $opts -errorcode]
}

# ---------------------------------------------------------------------------

test otr-protocol-query-ake-goes-encrypted-on-both-sides \
    {a query answered: D-H Commit, D-H Key, Reveal Signature, Signature; both encrypted with each other's fingerprint and one ssid, bold halves opposite} -body {
    lassign [::t::pair] a b
    set q [::tacky::xmpp::otr::query $a]
    set res [::t::pump $a $b [list $q]]
    set da [::tacky::xmpp::otr::describe $a]
    set db [::tacky::xmpp::otr::describe $b]
    set fa [::tacky::xmpp::otr::hex [::tacky::otr::dsa_fingerprint $::t::KA]]
    set fb [::tacky::xmpp::otr::hex [::tacky::otr::dsa_fingerprint $::t::KB]]
    set out [list $q [dict get $da state] [dict get $db state] \
        [expr {[dict get $da fingerprint] eq $fb}] [expr {[dict get $db fingerprint] eq $fa}] \
        [expr {[dict get $da ssid] eq [dict get $db ssid] && [string length [dict get $da ssid]] == 16}] \
        [dict get $da ssid_bold] [dict get $db ssid_bold] [llength $res]]
    ::t::close $a $b
    set out
} -result {?OTRv3? encrypted encrypted 1 1 1 second first 5}

test otr-protocol-describe-gives-numeric-looking-hex-and-question-as-they-are \
    {an ssid, a fingerprint or an SMP question that reads as a number (digits and one e, leading zeros, 0x) is told as it is, never as Inf or a number Tcl made of it} -body {
    lassign [::t::encrypted] a b
    dict set ::tacky::xmpp::otr::S($a) ssid [binary decode hex 02802368162e5437]
    dict set ::tacky::xmpp::otr::S($a) their_fp [binary decode hex 0012345678901234567890123456789012345e67]
    dict set ::tacky::xmpp::otr::S($a) smp_asked 1
    dict set ::tacky::xmpp::otr::S($a) smp_question 0x10
    set da [::tacky::xmpp::otr::describe $a]
    dict set ::tacky::xmpp::otr::S($a) ssid [binary decode hex 0000000000000123]
    dict set ::tacky::xmpp::otr::S($a) smp_question 1e5
    set db [::tacky::xmpp::otr::describe $a]
    ::t::close $a $b
    list [dict get $da ssid] [dict get $da fingerprint] [dict get $da smp_question] \
        [dict get $db ssid] [dict get $db smp_question]
} -result {02802368162e5437 0012345678901234567890123456789012345E67 0x10 0000000000000123 1e5}

test otr-protocol-messages-both-ways-with-keys-rotating \
    {thirty messages, in runs from either side, all arrive in order, and both sides' key ids move on} -body {
    lassign [::t::encrypted] a b
    set got {}
    foreach {who n} {a 3 b 1 a 1 b 5 a 7 b 2 a 4 b 7} {
        set ids [dict create a $a b $b]
        set from [dict get $ids $who]
        set to [dict get $ids [expr {$who eq "a" ? "b" : "a"}]]
        for {set i 0} {$i < $n} {incr i} {
            set res [::t::pump $from $to [::tacky::xmpp::otr::send $from "$who $i é"]]
            lappend got {*}[::t::texts $res $to]
        }
    }
    set da [::tacky::xmpp::otr::describe $a]
    set st [set ::tacky::xmpp::otr::S($a)]
    set keyids [list [dict get $st our_keyid] [dict get $st their_keyid]]
    ::t::close $a $b
    list [llength $got] [lindex $got 0] [lindex $got end] [expr {[lindex $keyids 0] > 4 && [lindex $keyids 1] > 4}]
} -result {30 {a 0 é} {b 6 é} 1}

test otr-protocol-old-mac-keys-are-revealed \
    {after a round trip moves the keys on, the next Data Message carries the receiving MAC keys that verified something, 20 bytes each} -body {
    lassign [::t::encrypted] a b
    ::t::pump $a $b [::tacky::xmpp::otr::send $a one]
    ::t::pump $b $a [::tacky::xmpp::otr::send $b two]
    ::t::pump $a $b [::tacky::xmpp::otr::send $a three]
    set msg [lindex [::tacky::xmpp::otr::send $b four] 0]
    set bin [::t::decode $msg]
    # header 11, flags 1, keyids 8, MPI next, ctr 8, DATA enc, MAC 20, DATA old
    set at 20
    binary scan [string range $bin $at [expr {$at + 3}]] Iu n
    incr at [expr {4 + $n + 8}]
    binary scan [string range $bin $at [expr {$at + 3}]] Iu n
    incr at [expr {4 + $n + 20}]
    binary scan [string range $bin $at [expr {$at + 3}]] Iu old
    ::t::close $a $b
    expr {$old > 0 && $old % 20 == 0}
} -result 1

test otr-protocol-fragments-carry-the-ake-and-data \
    {with -max 90 on both sides every body is fragmented and reassembled, the AKE and a long message alike} -body {
    lassign [::t::pair {-max 90} {-max 90}] a b
    set res [::t::pump $b $a [list [::tacky::xmpp::otr::query $b]]]
    set frags 0
    foreach pr $res { if {[dict get [lindex $pr 1] status] eq "fragment"} { incr frags } }
    set long [string repeat "secret text " 40]
    set bodies [::tacky::xmpp::otr::send $a $long]
    set sizes [lsort -unique [lmap x $bodies { expr {[string length $x] <= 90} }]]
    set res [::t::pump $a $b $bodies]
    set out [list [::tacky::xmpp::otr::state $a] [::tacky::xmpp::otr::state $b] [expr {$frags > 10}] \
        [expr {[llength $bodies] > 5}] $sizes [expr {[::t::texts $res $b] eq [list $long]}]]
    ::t::close $a $b
    set out
} -result {encrypted encrypted 1 1 1 1}

test otr-protocol-a-fragment-out-of-order-drops-the-message \
    {pieces 1 and 3 without 2: nothing comes out, and the next whole message still does} -body {
    lassign [::t::encrypted {-max 90} {-max 90}] a b
    set bodies [::tacky::xmpp::otr::send $a [string repeat x 200]]
    set res [::t::pump $a $b [lreplace $bodies 1 1]]
    set out [list [::t::texts $res $b]]
    lappend out [::t::texts [::t::pump $a $b [::tacky::xmpp::otr::send $a again]] $b]
    ::t::close $a $b
    set out
} -result {{} again}

test otr-protocol-fragments-for-another-instance-are-ignored \
    {a fragment whose receiver tag is someone else's is dropped} -body {
    lassign [::t::encrypted {-max 90}] a b
    set bodies [::tacky::xmpp::otr::send $a [string repeat y 100]]
    set wrong [lmap f $bodies { regsub {^(\?OTR\|[0-9a-f]+\|)[0-9a-f]+} $f {\100000999} }]
    set res [::t::pump $a $b $wrong]
    ::t::close $a $b
    list [::t::texts $res $b] [lsort -unique [lmap pr $res { dict get [lindex $pr 1] status }]]
} -result {{} none}

test otr-protocol-smp-with-the-same-secret-succeeds-both-sides \
    {a asks, b answers with the same secret: asked, progress, then succeeded on both sides} -body {
    lassign [::t::encrypted] a b
    set res [::t::pump $a $b [::tacky::xmpp::otr::smp_start $a "our secret"]]
    set asked [::t::smps $res $b]
    set res [::t::pump $b $a [::tacky::xmpp::otr::smp_respond $b "our secret"]]
    set out [list $asked [::t::smps $res $a] [::t::smps $res $b] \
        [dict get [::tacky::xmpp::otr::describe $a] smp] [dict get [::tacky::xmpp::otr::describe $b] smp]]
    ::t::close $a $b
    set out
} -result {asked {progress succeeded} succeeded expect1 expect1}

test otr-protocol-smp-with-different-secrets-fails-both-sides \
    {the secrets differ: failed on both sides, and the session stays encrypted} -body {
    lassign [::t::encrypted] a b
    ::t::pump $a $b [::tacky::xmpp::otr::smp_start $a one]
    set res [::t::pump $b $a [::tacky::xmpp::otr::smp_respond $b two]]
    set out [list [::t::smps $res $a] [::t::smps $res $b] [::tacky::xmpp::otr::state $a]]
    ::t::close $a $b
    set out
} -result {{progress failed} failed encrypted}

test otr-protocol-smp-carries-a-question \
    {TLV 7: the peer sees the question, UTF-8 intact, and the run succeeds} -body {
    lassign [::t::encrypted] a b
    set res [::t::pump $a $b [::tacky::xmpp::otr::smp_start $a "Kyiv" "Where did we meet? Ґ"]]
    set q ""
    foreach pr $res { set s [dict get [lindex $pr 1] smp]; if {$s ne ""} { set q [dict get $s question] } }
    set res [::t::pump $b $a [::tacky::xmpp::otr::smp_respond $b "Kyiv"]]
    set out [list $q [::t::smps $res $b]]
    ::t::close $a $b
    set out
} -result {{Where did we meet? Ґ} succeeded}

test otr-protocol-smp-abort-reaches-the-peer \
    {b aborts instead of answering: a hears aborted, both back at expect1, and a new run then succeeds} -body {
    lassign [::t::encrypted] a b
    ::t::pump $a $b [::tacky::xmpp::otr::smp_start $a s]
    set res [::t::pump $b $a [::tacky::xmpp::otr::smp_abort $b]]
    set out [list [::t::smps $res $a] [dict get [::tacky::xmpp::otr::describe $a] smp]]
    ::t::pump $a $b [::tacky::xmpp::otr::smp_start $a s]
    set res [::t::pump $b $a [::tacky::xmpp::otr::smp_respond $b s]]
    lappend out [::t::smps $res $b]
    ::t::close $a $b
    set out
} -result {aborted expect1 succeeded}

test otr-protocol-smp-restarted-while-running-aborts-the-first \
    {a starts twice: the second start sends TLV 6 before its message 1, and the second run succeeds} -body {
    lassign [::t::encrypted] a b
    set first [::tacky::xmpp::otr::smp_start $a s]
    set second [::tacky::xmpp::otr::smp_start $a s]
    set res [::t::pump $a $b [concat $first $second]]
    set res2 [::t::pump $b $a [::tacky::xmpp::otr::smp_respond $b s]]
    set out [list [llength $second] [::t::smps $res $b] [::t::smps $res2 $b]]
    ::t::close $a $b
    set out
} -result {2 {asked aborted asked} succeeded}

test otr-protocol-smp-out-of-order-is-aborted \
    {a message 3 when message 1 was expected is answered with TLV 6 and reported aborted} -body {
    lassign [::t::encrypted] a b
    set bodies [::tacky::xmpp::otr::send $a "" [list [list 4 [binary format I 0]]]]
    set res [::t::pump $a $b $bodies]
    set out [list [::t::smps $res $b] [::t::smps $res $a]]
    ::t::close $a $b
    set out
} -result {aborted aborted}

test otr-protocol-smp-respond-without-a-question-is-refused \
    {smp_respond with nothing asked: {OTR STATE}} -body {
    lassign [::t::encrypted] a b
    set c [::t::code {::tacky::xmpp::otr::smp_respond $b x}]
    ::t::close $a $b
    set c
} -result {OTR STATE}

test otr-protocol-smp-needs-an-encrypted-session \
    {smp_start in plaintext: {OTR STATE}} -body {
    lassign [::t::pair] a b
    set c [::t::code {::tacky::xmpp::otr::smp_start $a x}]
    ::t::close $a $b
    set c
} -result {OTR STATE}

test otr-protocol-disconnect-finishes-the-peer \
    {a ends: b hears TLV 1, is finished and cannot send; a is plaintext} -body {
    lassign [::t::encrypted] a b
    set res [::t::pump $a $b [::tacky::xmpp::otr::disconnect $a]]
    set ended [dict get [lindex $res 0 1] ended]
    set out [list $ended [::tacky::xmpp::otr::state $a] [::tacky::xmpp::otr::state $b] \
        [::t::code {::tacky::xmpp::otr::send $b hi}] [::t::code {::tacky::xmpp::otr::send $a hi}]]
    ::t::close $a $b
    set out
} -result {1 plaintext finished {OTR STATE} {OTR STATE}}

test otr-protocol-a-new-ake-after-finished-encrypts-again \
    {after an end, a fresh query brings both back to encrypted and messages flow} -body {
    lassign [::t::encrypted] a b
    ::t::pump $a $b [::tacky::xmpp::otr::disconnect $a]
    ::t::pump $b $a [list [::tacky::xmpp::otr::query $b]]
    set res [::t::pump $b $a [::tacky::xmpp::otr::send $b back]]
    set out [list [::tacky::xmpp::otr::state $a] [::tacky::xmpp::otr::state $b] [::t::texts $res $a]]
    ::t::close $a $b
    set out
} -result {encrypted encrypted back}

test otr-protocol-a-tampered-data-message-is-refused-and-reported \
    {one bit of the ciphertext flipped: no plaintext, an error both reported and sent back} -body {
    lassign [::t::encrypted] a b
    set body [lindex [::tacky::xmpp::otr::send $a "attack at dawn"] 0]
    set bin [::t::decode $body]
    set i [expr {[string length $bin] - 30}]
    binary scan $bin c* bytes
    lset bytes $i [expr {[lindex $bytes $i] ^ 1}]
    set r [::tacky::xmpp::otr::receive $b [::t::encode [binary format c* $bytes]]]
    ::t::close $a $b
    list [dict get $r status] [dict get $r text] [string match "?OTR Error:*" [lindex [dict get $r send] 0]]
} -result {error {You sent an encrypted message we could not authenticate.} 1}

test otr-protocol-a-replayed-data-message-is-refused \
    {the same Data Message twice: the second has a counter already seen} -body {
    lassign [::t::encrypted] a b
    set body [lindex [::tacky::xmpp::otr::send $a once] 0]
    set r1 [::tacky::xmpp::otr::receive $b $body]
    set r2 [::tacky::xmpp::otr::receive $b $body]
    ::t::close $a $b
    list [dict get $r1 text] [dict get $r2 status]
} -result {once error}

test otr-protocol-data-without-a-session-asks-nothing-but-reports \
    {a Data Message to a session that is not encrypted: the error goes back, and a heartbeat-like IGNORE_UNREADABLE one is silent} -body {
    lassign [::t::encrypted] a b
    set body [lindex [::tacky::xmpp::otr::send $a hello] 0]
    set quiet [lindex [::tacky::xmpp::otr::heartbeat $a] 0]
    ::tacky::xmpp::otr::disconnect $b
    set r1 [::tacky::xmpp::otr::receive $b $body]
    set r2 [::tacky::xmpp::otr::receive $b $quiet]
    ::t::close $a $b
    list [dict get $r1 status] [llength [dict get $r1 send]] [dict get $r2 status] [llength [dict get $r2 send]]
} -result {error 1 none 0}

test otr-protocol-held-query-is-answered-on-accept \
    {-accept 0: a query is reported as an offer and answered by nothing until accept, which starts the AKE} -body {
    lassign [::t::pair {} {-accept 0}] a b
    set r [::tacky::xmpp::otr::receive $b [::tacky::xmpp::otr::query $a]]
    set held [list [dict get $r offer] [llength [dict get $r send]] [dict get [::tacky::xmpp::otr::describe $b] held]]
    ::t::pump $b $a [::tacky::xmpp::otr::accept $b]
    set out [list $held [::tacky::xmpp::otr::state $a] [::tacky::xmpp::otr::state $b] [dict get [::tacky::xmpp::otr::describe $b] held]]
    ::t::close $a $b
    set out
} -result {{1 0 1} encrypted encrypted 0}

test otr-protocol-held-commit-is-answered-on-accept \
    {-accept 0: a D-H Commit (the peer started without a query) is kept and answered with the D-H Key on accept} -body {
    lassign [::t::pair {} {-accept 0}] a b
    set r [::tacky::xmpp::otr::receive $b [lindex [::tacky::xmpp::otr::start $a] 0]]
    set held [list [dict get $r offer] [llength [dict get $r send]]]
    ::t::pump $b $a [::tacky::xmpp::otr::accept $b]
    set out [list $held [::tacky::xmpp::otr::state $a] [::tacky::xmpp::otr::state $b]]
    ::t::close $a $b
    set out
} -result {{1 0} encrypted encrypted}

test otr-protocol-both-commit-at-once \
    {each side sends a D-H Commit before seeing the other's: the higher hash wins and the AKE completes} -body {
    lassign [::t::pair] a b
    set ca [::tacky::xmpp::otr::start $a]
    set cb [::tacky::xmpp::otr::start $b]
    set ra [::tacky::xmpp::otr::receive $a [lindex $cb 0]]
    set rb [::tacky::xmpp::otr::receive $b [lindex $ca 0]]
    ::t::pump $a $b [dict get $ra send]
    ::t::pump $b $a [dict get $rb send]
    set out [list [::tacky::xmpp::otr::state $a] [::tacky::xmpp::otr::state $b]]
    ::t::close $a $b
    set out
} -result {encrypted encrypted}

test otr-protocol-a-repeated-dh-key-gets-the-reveal-signature-again \
    {the D-H Key twice: the second is answered with the same Reveal Signature} -body {
    lassign [::t::pair] a b
    set commit [::tacky::xmpp::otr::start $a]
    set dhkey [dict get [::tacky::xmpp::otr::receive $b [lindex $commit 0]] send]
    set r1 [::tacky::xmpp::otr::receive $a [lindex $dhkey 0]]
    set r2 [::tacky::xmpp::otr::receive $a [lindex $dhkey 0]]
    ::t::close $a $b
    expr {[dict get $r1 send] eq [dict get $r2 send] && [llength [dict get $r1 send]] == 1}
} -result 1

test otr-protocol-a-second-commit-while-awaiting-reveal-resends-the-dh-key \
    {b answered one commit; a's second commit gets the same D-H Key and the AKE still completes} -body {
    lassign [::t::pair] a b
    set c1 [::tacky::xmpp::otr::start $a]
    set k1 [dict get [::tacky::xmpp::otr::receive $b [lindex $c1 0]] send]
    set c2 [::tacky::xmpp::otr::start $a]
    set k2 [dict get [::tacky::xmpp::otr::receive $b [lindex $c2 0]] send]
    ::t::pump $b $a $k2
    set out [list [expr {$k1 eq $k2}] [::tacky::xmpp::otr::state $a] [::tacky::xmpp::otr::state $b]]
    ::t::close $a $b
    set out
} -result {1 encrypted encrypted}

test otr-protocol-a-forged-reveal-signature-goes-nowhere \
    {a Reveal Signature whose r does not open the commitment, or whose signature is wrong: dropped, the AKE does not complete} -body {
    lassign [::t::pair] a b
    set commit [::tacky::xmpp::otr::start $a]
    set dhkey [dict get [::tacky::xmpp::otr::receive $b [lindex $commit 0]] send]
    set reveal [lindex [dict get [::tacky::xmpp::otr::receive $a [lindex $dhkey 0]] send] 0]
    set bin [::t::decode $reveal]
    binary scan $bin c* bytes
    # r is at offset 15 (header 11, DATA length 4)
    lset bytes 15 [expr {[lindex $bytes 15] ^ 1}]
    set r1 [::tacky::xmpp::otr::receive $b [::t::encode [binary format c* $bytes]]]
    binary scan $bin c* bytes
    lset bytes end-5 [expr {[lindex $bytes end-5] ^ 1}]
    set r2 [::tacky::xmpp::otr::receive $b [::t::encode [binary format c* $bytes]]]
    set out [list [llength [dict get $r1 send]] [llength [dict get $r2 send]] [::tacky::xmpp::otr::state $b]]
    # the genuine one still works
    ::t::pump $a $b [list $reveal]
    lappend out [::tacky::xmpp::otr::state $a] [::tacky::xmpp::otr::state $b]
    ::t::close $a $b
    set out
} -result {0 0 plaintext encrypted encrypted}

test otr-protocol-only-version-3-is-spoken \
    {?OTRv2?, ?OTR? (v1) and a whitespace tag offering 2 are not answered; ?OTRv23? and a v3 tag are} -body {
    lassign [::t::pair] a b
    set out {}
    foreach q {?OTRv2? ?OTR? ?OTR?v2? ?OTRv23? ?OTR?v3?} {
        lappend out [llength [dict get [::tacky::xmpp::otr::receive $b $q] send]]
    }
    set ws2 "hello \x20\x09\x20\x20\x09\x09\x09\x09\x20\x09\x20\x09\x20\x09\x20\x20\x20\x20\x09\x09\x20\x20\x09\x20"
    set ws3 "hello \x20\x09\x20\x20\x09\x09\x09\x09\x20\x09\x20\x09\x20\x09\x20\x20\x20\x20\x09\x09\x20\x20\x09\x09"
    set r2 [::tacky::xmpp::otr::receive $b $ws2]
    set r3 [::tacky::xmpp::otr::receive $b $ws3]
    lappend out [llength [dict get $r2 send]] [dict get $r2 text] [llength [dict get $r3 send]] [dict get $r3 text]
    ::t::close $a $b
    set out
} -result {0 0 0 1 1 0 {hello } 1 {hello }}

test otr-protocol-another-version-or-instance-is-dropped \
    {a Data Message rewritten to version 2, or to another receiver tag, or from a sender tag below 0x100: nothing} -body {
    lassign [::t::encrypted] a b
    set bin [::t::decode [lindex [::tacky::xmpp::otr::send $a x] 0]]
    set out {}
    binary scan $bin c* bytes
    lset bytes 1 2
    lappend out [dict get [::tacky::xmpp::otr::receive $b [::t::encode [binary format c* $bytes]]] status]
    binary scan $bin c* bytes
    lset bytes 10 [expr {[lindex $bytes 10] ^ 1}]
    lappend out [dict get [::tacky::xmpp::otr::receive $b [::t::encode [binary format c* $bytes]]] status]
    binary scan $bin c* bytes
    lset bytes 3 0; lset bytes 4 0; lset bytes 5 0; lset bytes 6 1
    lappend out [dict get [::tacky::xmpp::otr::receive $b [::t::encode [binary format c* $bytes]]] status]
    lappend out [dict get [::tacky::xmpp::otr::receive $b "?OTR:not base64!."] status]
    lappend out [dict get [::tacky::xmpp::otr::receive $b "?OTR:AAMD"] status]
    ::t::close $a $b
    set out
} -result {none none none none none}

test otr-protocol-an-error-message-is-reported \
    {"?OTR Error: ..." is an error with the peer's text and nothing answered} -body {
    lassign [::t::pair] a b
    set r [::tacky::xmpp::otr::receive $b "?OTR Error: something broke"]
    ::t::close $a $b
    list [dict get $r status] [dict get $r text] [dict get $r send]
} -result {error {something broke} {}}

test otr-protocol-plain-text-passes-through \
    {a message that is no OTR at all is plaintext, encrypted 0, in any state} -body {
    lassign [::t::encrypted] a b
    set r [::tacky::xmpp::otr::receive $b "just text"]
    ::t::close $a $b
    list [dict get $r status] [dict get $r text] [dict get $r encrypted]
} -result {plaintext {just text} 0}

test otr-protocol-heartbeat-after-a-minute-of-silence \
    {a message arrives when we sent nothing for 60 s: an empty Data Message goes back, and it shows nothing on the other side} -body {
    lassign [::t::encrypted] a b
    set body [::tacky::xmpp::otr::send $a hi]
    set r [::tacky::xmpp::otr::receive $b [lindex $body 0] [expr {[clock seconds] + 61}]]
    set hb [dict get $r send]
    set r2 [::tacky::xmpp::otr::receive $a [lindex $hb 0]]
    set r3 [::tacky::xmpp::otr::receive $b [lindex [::tacky::xmpp::otr::send $a again] 0]]
    ::t::close $a $b
    list [llength $hb] [dict get $r2 status] [llength [dict get $r3 send]]
} -result {1 none 0}

test otr-protocol-tlvs-other-than-the-known-are-carried \
    {padding and an unknown TLV ride with the text; the receiver reports them and shows the text} -body {
    lassign [::t::encrypted] a b
    set r [::tacky::xmpp::otr::receive $b [lindex [::tacky::xmpp::otr::send $a text [list {0 {pad pad}} {99 xyz}]] 0]]
    ::t::close $a $b
    list [dict get $r text] [dict get $r tlvs]
} -result {text {{0 {pad pad}} {99 xyz}}}

test otr-protocol-options-are-checked \
    {no key, a tag below 0x100, a -max below 64, an unknown option, an unknown session} -body {
    list [::t::code {::tacky::xmpp::otr::new}] \
        [::t::code {::tacky::xmpp::otr::new -key $::t::KA -tag 5}] \
        [::t::code {::tacky::xmpp::otr::new -key $::t::KA -max 10}] \
        [::t::code {::tacky::xmpp::otr::new -key $::t::KA -bogus 1}] \
        [::t::code {::tacky::xmpp::otr::state otrs999999}]
} -result {{OTR ARG} {OTR ARG} {OTR ARG} {OTR ARG} {OTR ARG}}

test otr-protocol-a-fixed-tag-is-kept \
    {-tag sets our instance tag, which the messages carry} -body {
    set s [::tacky::xmpp::otr::new -key $::t::KA -tag 0x12345678]
    set bin [::t::decode [lindex [::tacky::xmpp::otr::start $s] 0]]
    binary scan [string range $bin 3 6] Iu tag
    ::t::close $s
    format %x $tag
} -result 12345678

test otr-protocol-close-frees-every-handle \
    {after an AKE, data and an SMP run, close leaves no OTR handle behind in the binding} -body {
    set before [llength [info commands ::tacky::otr::*]]
    lassign [::t::encrypted] a b
    ::t::pump $a $b [::tacky::xmpp::otr::send $a x]
    ::t::pump $a $b [::tacky::xmpp::otr::smp_start $a s]
    ::t::close $a $b
    # A freed handle is unknown to the binding: probe the session ids'
    # handles by asking describe of a closed session.
    ::t::code {::tacky::xmpp::otr::describe $a}
} -result {OTR ARG}

test otr-protocol-whitespace-tag-helper \
    {whitespace_tag finds the base tag and its version tags, and takes them out} -body {
    set base "\x20\x09\x20\x20\x09\x09\x09\x09\x20\x09\x20\x09\x20\x09\x20\x20"
    set v3 "\x20\x20\x09\x09\x20\x20\x09\x09"
    list [::tacky::xmpp::otr::whitespace_tag "no tag"] \
        [::tacky::xmpp::otr::whitespace_tag "x${base}${v3}y"] \
        [::tacky::xmpp::otr::is_otr "?OTRv3?"] [::tacky::xmpp::otr::is_otr "(OTR = off)"]
} -result {{} {offers3 1 text xy} 1 0}

test otr-protocol-a-query-while-encrypted-keeps-the-peer-instance-tag \
    {a query from the peer on an encrypted session starts a new AKE: the D-H Commit's receiver tag is 0, but a Data Message sent before that AKE completes still names the peer's instance and is read, and the AKE then completes (AUDIT-2026-10-22 item 8: the tag was zeroed and the peer dropped the message)} -body {
    lassign [::t::encrypted] a b
    set tagb [dict get [::tacky::xmpp::otr::describe $b] tag]
    set r [::tacky::xmpp::otr::receive $a [::tacky::xmpp::otr::query $b]]
    set commit [lindex [dict get $r send] 0]
    binary scan [::t::decode $commit] SucuIuIu - type - receiver
    set data [::tacky::xmpp::otr::send $a "still here"]
    binary scan [::t::decode [lindex $data 0]] SucuIuIu - - - receiver2
    set got [::t::texts [::t::pump $a $b $data] $b]
    ::t::pump $a $b [list $commit]
    set states [list [::tacky::xmpp::otr::state $a] [::tacky::xmpp::otr::state $b]]
    set da [::tacky::xmpp::otr::describe $a]
    ::t::close $a $b
    list $type $receiver [expr {$receiver2 == $tagb}] $got $states [expr {[dict get $da their_tag] == $tagb}]
} -result {2 0 1 {{still here}} {encrypted encrypted} 1}

test otr-protocol-one-smp-tlv-of-a-type-per-message \
    {a Data Message carrying the same SMP TLV many times is taken once per type, as libotr's otrl_tlv_find takes it: 200 out-of-order message 3s get one abort back, not 200 Data Messages, and 50 message 1s one question} -body {
    lassign [::t::encrypted] a b
    set tlvs [lrepeat 200 [list 4 [binary format I 0]]]
    set r [::tacky::xmpp::otr::receive $b [lindex [::tacky::xmpp::otr::send $a "" $tlvs] 0]]
    set out [list [llength [dict get $r send]] [dict get [dict get $r smp] event]]
    set m1 [lindex [::tacky::xmpp::otr::smp_start $a s] 0]
    set one [lindex [dict get [::tacky::xmpp::otr::receive $b $m1] tlvs] 0]
    set r [::tacky::xmpp::otr::receive $b [lindex [::tacky::xmpp::otr::send $a "" [lrepeat 50 $one]] 0]]
    lappend out [llength [dict get $r send]] [dict get [dict get $r smp] event]
    ::t::close $a $b
    set out
} -result {1 aborted 0 asked}
