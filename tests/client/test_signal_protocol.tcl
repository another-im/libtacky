# ::tacky::xmpp::signal (tacky/xmpp/signal.tcl): the end-to-end layer of
# urn:tacky:signal-e2e:0 alone, with this file playing the gateway and
# Signal's service behind it -- a key-less courier that keeps what each
# device uploads (<keys/>), answers <bundle/> with <bundles/> (one-time
# pre-keys handed out once, as Signal's server does), takes <send/>, checks
# its device list (Signal's 409 mismatched devices) and queues one
# <envelope/> per device. Every stanza crosses as the XML node it would be;
# every key, seal and ratchet step is tacky::omemo's real one. Signal's
# padding and Content protobuf are pinned by bytes, the safety number by
# libsignal's own vector. The interop with a real Signal client is not
# tested: no gateway exists.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::signal

namespace eval ::sg {
    variable NS urn:tacky:signal-e2e:0
}
namespace eval ::sg::courier {}

# ---- the fake courier ----------------------------------------------------------

proc ::sg::courier::reset {} {
    variable Keys
    variable Queue
    variable Guid 0
    array unset Keys
    array unset Queue
    array set Keys {}
    array set Queue {}
}

# A device's <keys/> upload (identity aci): kept by account and device.
proc ::sg::courier::upload {account node} {
    variable Keys
    set k [::tacky::xmpp::signal::parse_keys $node]
    set Keys($account,[dict get $k device_id]) $k
}

# <bundle device='*'/> for ACCOUNT: <bundles/> of every device, each with
# one one-time pre-key, which is gone afterwards.
proc ::sg::courier::bundle {account} {
    variable Keys
    set devices {}
    set identity ""
    foreach key [lsort [array names Keys $account,*]] {
        set k $Keys($key)
        set identity [dict get $k identity]
        set pk {}
        set pks [dict get $k prekeys]
        if {[llength $pks]} {
            set pk [lindex $pks 0]
            dict set Keys($key) prekeys [lrange $pks 1 end]
        }
        lappend devices [dict create device_id [dict get $k device_id] \
            registration_id [dict get $k registration_id] \
            signed_prekey [dict get $k signed_prekey] prekey $pk kyber_prekey {}]
    }
    ::tacky::xmpp::signal::bundles_node $identity $devices
}

# A <send/> from FROM's device FDEV to ACCOUNT: refused as Signal's 409
# when its devices are not the account's ({conflict missing extra}), else
# one envelope queued per device and {ok}.
proc ::sg::courier::send {from fdev account node} {
    variable Keys
    variable Queue
    variable Guid
    set s [::tacky::xmpp::signal::parse_send $node]
    set have [lsort -integer [lmap k [array names Keys $account,*] { lindex [split $k ,] 1 }]]
    if {$account eq $from} {
        set have [lsearch -all -inline -not -exact $have $fdev]
    }
    set sent [lsort -integer [lmap m [dict get $s messages] { dict get $m device }]]
    if {$sent ne $have} {
        set missing [lmap d $have { if {$d in $sent} continue; set d }]
        set extra [lmap d $sent { if {$d in $have} continue; set d }]
        return [list conflict $missing $extra]
    }
    foreach m [dict get $s messages] {
        lappend Queue($account,[dict get $m device]) [::tacky::xmpp::signal::envelope_node \
            [dict create type [dict get $m type] source $from source_device $fdev \
                timestamp [dict get $s timestamp] server_timestamp [expr {[dict get $s timestamp] + 5}] \
                guid g[incr Guid] urgent [dict get $s urgent] body [dict get $m body]]]
    }
    return ok
}

# The envelopes waiting for one device, taken.
proc ::sg::courier::take {account device} {
    variable Queue
    set q [expr {[info exists Queue($account,$device)] ? $Queue($account,$device) : {}}]
    set Queue($account,$device) {}
    return $q
}

# ---- devices -------------------------------------------------------------------

# A device: its ratchet store, registration id, and sessions by
# "account/device". Answers its name, a command namespace. A Signal
# account's devices share one identity key (a linked device is given it):
# with LIKE the store is a copy of that device's with its signed pre-key
# rotated, the one-time pre-keys the same ids under the same keys (the
# ratchet's store makes its own identity and has no constructor that takes
# one; signal-e2e-0.md, "What is missing").
proc ::sg::device {name account device_id {like ""}} {
    namespace eval ::sg::dev::$name {}
    set ::sg::dev::${name}::account $account
    set ::sg::dev::${name}::device $device_id
    if {$like eq ""} {
        set ::sg::dev::${name}::store [::tacky::omemo::ratchet store new]
    } else {
        set st [::tacky::omemo::ratchet store from_bytes [::tacky::omemo::ratchet store to_bytes [v $like store]]]
        ::tacky::omemo::ratchet store rotate_signed_prekey $st
        set ::sg::dev::${name}::store $st
    }
    set ::sg::dev::${name}::reg [expr {1 + int(rand() * 16000)}]
    array set ::sg::dev::${name}::sessions {}
    ::sg::courier::upload $account [::tacky::xmpp::signal::keys_node [set ::sg::dev::${name}::store] \
        -registration_id [set ::sg::dev::${name}::reg] -device_id $device_id]
    return $name
}

proc ::sg::v {name var} { set ::sg::dev::${name}::$var }

# NAME sends CONTENT (a content dict) to ACCOUNT's every device (sessions
# started from the courier's bundles where there are none). Answers the
# courier's verdict.
proc ::sg::send {name account content} {
    upvar #0 ::sg::dev::${name}::sessions sessions
    set store [v $name store]
    set plain [::tacky::xmpp::signal::content_encode $content]
    if {![llength [array names sessions $account/*]]} {
        foreach b [::tacky::xmpp::signal::parse_bundles [::sg::courier::bundle $account]] {
            if {$account eq [v $name account] && [dict get $b device_id] == [v $name device]} continue
            set sessions($account/[dict get $b device_id]) \
                [list [::tacky::xmpp::signal::session_start $store $b] [dict get $b registration_id]]
        }
    }
    set msgs {}
    foreach k [lsort [array names sessions $account/*]] {
        lassign $sessions($k) session reg
        set e [::tacky::xmpp::signal::encrypt $session $store $plain]
        lappend msgs [::tacky::xmpp::signal::message_node [lindex [split $k /] 1] $reg \
            [dict get $e type] [dict get $e body]]
    }
    ::sg::courier::send [v $name account] [v $name device] $account \
        [::tacky::xmpp::signal::send_node [dict getdef $content timestamp [clock milliseconds]] $msgs]
}

# NAME takes its envelopes: a list of {source device type content-dict}
# or {source device type ERRORNAME} for a refused one.
proc ::sg::receive {name} {
    upvar #0 ::sg::dev::${name}::sessions sessions
    set out {}
    foreach node [::sg::courier::take [v $name account] [v $name device]] {
        set env [::tacky::xmpp::signal::parse_envelope $node]
        set k [dict get $env source]/[dict get $env source_device]
        set session [expr {[info exists sessions($k)] ? [lindex $sessions($k) 0] : ""}]
        if {[catch {::tacky::xmpp::signal::decrypt [v $name store] $session \
                [dict get $env type] [dict get $env body]} r opts]} {
            lappend out [list $k [dict get $env type] [lindex [dict get $opts -errorcode] end]]
            continue
        }
        if {$session eq ""} { set sessions($k) [list [dict get $r session] 0] }
        lappend out [list $k [dict get $env type] [::tacky::xmpp::signal::content_decode [dict get $r content]]]
    }
    return $out
}

proc ::sg::cleanup {} {
    foreach ns [namespace children ::sg::dev] {
        foreach {k v} [array get ${ns}::sessions] { ::tacky::omemo::ratchet session free [lindex $v 0] }
        ::tacky::omemo::ratchet store free [set ${ns}::store]
        namespace delete $ns
    }
    ::sg::courier::reset
}

namespace eval ::sg::dev {}
::sg::courier::reset

set ::sg::common {
    -setup {
        ::sg::courier::reset
        ::sg::device alice a 1
        ::sg::device bob b 1
        ::sg::device bob2 b 2 bob
    }
    -cleanup { ::sg::cleanup }
}

proc ::sg::bodies {received} {
    lmap r $received {
        lassign $r k type c
        list $k $type [expr {[llength $c] > 1 ? [dict getdef $c body $c] : $c}]
    }
}

# ---- padding and Content ---------------------------------------------------------

test signal-pad-to-one-under-160s \
    {Signal's transport padding: 0x80 and zeros to a multiple of 160 minus one; unpad gives the bytes back, and bytes with no padding as they are} \
    -body {
        set out {}
        foreach n {0 1 157 158 159 300} {
            set b [string repeat a $n]
            set p [::tacky::xmpp::signal::pad $b]
            lappend out [string length $p] [expr {[::tacky::xmpp::signal::unpad $p] eq $b}]
        }
        lappend out [::tacky::xmpp::signal::unpad abc] [::tacky::xmpp::signal::unpad ab\x80\x00\x01]
    } -result [list 159 1 159 1 159 1 159 1 319 1 319 1 abc ab\x80\x00\x01]

test signal-content-bytes-are-signals \
    {a DataMessage Content is the protobuf SignalService.proto has: Content.dataMessage (1) holding body (1), expireTimer (5), profileKey (6), timestamp (7); a receipt is Content.receiptMessage (5), typing Content.typingMessage (6), null Content.nullMessage (4)} \
    -body {
        list [binary encode hex [::tacky::xmpp::signal::content_encode \
                {kind data body hi timestamp 1700000000000 expire_timer 60 profile_key PK}]] \
            [binary encode hex [::tacky::xmpp::signal::content_encode \
                {kind receipt type read timestamps {1 300}}]] \
            [binary encode hex [::tacky::xmpp::signal::content_encode \
                {kind typing action stopped timestamp 5}]] \
            [binary encode hex [::tacky::xmpp::signal::content_encode {kind null padding Z}]]
    } -result {0a110a026869283c3202504b3880d095ffbc31 2a070801100110ac02 320408051001 22030a015a}

test signal-content-round-trips-and-skips-what-it-does-not-know \
    {content_decode reads each kind back; unknown fields of a DataMessage are skipped; a Content of another kind is `other` with its field numbers; a body that is not UTF-8 or a protobuf that runs short is {SIGNAL ENCODING}} \
    -body {
        set out {}
        foreach c {
            {kind data body "héllo 👋" timestamp 1700000000001 expire_timer 0 profile_key {}}
            {kind receipt type viewed timestamps {7 8 9}}
            {kind typing action started timestamp 42}
            {kind null padding xyz}
        } {
            lappend out [expr {[::tacky::xmpp::signal::content_decode \
                [::tacky::xmpp::signal::content_encode $c]] eq [dict create {*}$c]}]
        }
        # A DataMessage with an attachment pointer (2), a group (3) and a
        # quote (8), which are skipped.
        lappend out [::tacky::xmpp::signal::content_decode [binary decode hex 0a0f0a0168120208011a00420208003802]] \
            [::tacky::xmpp::signal::content_decode [binary decode hex 12021000]] \
            [catch {::tacky::xmpp::signal::content_decode [binary decode hex 0a050a03ffff80]} m o] [dict get $o -errorcode] \
            [catch {::tacky::xmpp::signal::content_decode [binary decode hex 0a09]} m o] [dict get $o -errorcode]
    } -result {1 1 1 1 {kind data body h timestamp 2 expire_timer 0 profile_key {}} {kind other fields 2} 1 {SIGNAL ENCODING} 1 {SIGNAL ENCODING}}

# ---- safety numbers ----------------------------------------------------------------

test signal-safety-number-is-libsignals \
    {libsignal's displayable fingerprint vector (NumericFingerprintGeneratorTest, version 1 with E.164 ids): the same 60 digits from either side} \
    -body {
        set a [binary decode hex 0506863bc66d02b40d27b8d49ca7c09e9239236f9d7d25d6fcca5ce13c7064d868]
        set b [binary decode hex 05f781b6fb32fed9ba1cf2de978d4d5da28dc34046ae814402b5c0dbd96fda907b]
        list [::tacky::xmpp::signal::safety_number +14152222222 $a +14153333333 $b] \
            [::tacky::xmpp::signal::safety_number +14153333333 $b +14152222222 $a]
    } -result {300354477692869396892869876765458257569162576843440918079131 300354477692869396892869876765458257569162576843440918079131}

# ---- XML shapes -----------------------------------------------------------------------

test signal-keys-and-bundles-in-xml \
    {keys_node carries the store's identity, signed pre-key (id, 64-byte signature) and pre-keys as 33-byte Signal keys; parse_keys reads it back; the courier's <bundles/> parse to one dict per device with one pre-key each; a 32-byte key in place of a 33-byte one is {SIGNAL ENCODING}} \
    {*}$::sg::common -body {
        set n [::tacky::xmpp::signal::keys_node [::sg::v alice store] -registration_id 77 -device_id 1 -prekeys 3]
        set k [::tacky::xmpp::signal::parse_keys $n]
        set bs [::tacky::xmpp::signal::parse_bundles [::sg::courier::bundle b]]
        set bad [dict replace $n children [lmap c [dict get $n children] {
            if {[dict get $c tag] eq "identity"} {
                dict set c body [binary encode base64 [string repeat x 32]]
            }
            set c
        }]]
        list [dict get $n tag] [dict get $n ns] [dict get $k identity_kind] [dict get $k registration_id] \
            [string length [dict get $k identity]] [string index [dict get $k identity] 0] \
            [string length [dict get $k signed_prekey signature]] [llength [dict get $k prekeys]] \
            [lmap b $bs { dict get $b device_id }] [lmap b $bs { llength [dict get $b prekey] }] \
            [expr {[dict get [lindex $bs 0] identity] eq [dict get [lindex $bs 1] identity]}] \
            [catch {::tacky::xmpp::signal::parse_keys $bad} m o] [dict get $o -errorcode]
    } -result [list keys urn:tacky:signal-e2e:0 aci 77 33 \x05 64 3 {1 2} {4 4} 1 1 {SIGNAL ENCODING}]

test signal-an-envelope-in-xml \
    {envelope_node and parse_envelope: the type by name, the source and its device (none for a sealed `unidentified` one), the stamps, the guid, the body as base64} \
    -body {
        set e [dict create type prekey source b source_device 2 timestamp 10 server_timestamp 11 \
            guid g1 urgent 1 body \x00\x01\xff]
        set u [dict create type unidentified timestamp 10 guid g2 urgent 0 body xyz]
        set un [::tacky::xmpp::signal::envelope_node $u]
        list [expr {[::tacky::xmpp::signal::parse_envelope [::tacky::xmpp::signal::envelope_node $e]] eq $e}] \
            [xsearch $un -get @source] [dict get [::tacky::xmpp::signal::parse_envelope $un] urgent] \
            [dict get [::tacky::xmpp::signal::parse_envelope $un] server_timestamp] \
            [catch {::tacky::xmpp::signal::parse_envelope [dict replace $un attrs [dict replace [dict get $un attrs] type ciphertext]]} m o] \
            [dict get $o -errorcode]
    } -result {1 {} 0 10 1 {SIGNAL ENCODING}}

# ---- sessions through the courier ---------------------------------------------------

test signal-a-session-through-the-courier \
    {alice's first message reaches both of bob's devices as PreKeySignalMessages (type prekey, a one-time pre-key used); bob's answer from his first device is a SignalMessage (ciphertext); alice's next are SignalMessages; the courier handed out each one-time pre-key once; both ends compute one safety number} \
    {*}$::sg::common -body {
        set out [list [::sg::send alice b {kind data body "hello bob" timestamp 1000}]]
        lappend out [::sg::bodies [::sg::receive bob]] [::sg::bodies [::sg::receive bob2]]
        # bob answers alice from his first device (sessions from the envelope).
        lappend out [::sg::send bob a {kind data body "hi alice" timestamp 1001}]
        lappend out [::sg::bodies [::sg::receive alice]]
        lappend out [::sg::send alice b {kind data body again timestamp 1002}]
        lappend out [::sg::bodies [::sg::receive bob]] [::sg::bodies [::sg::receive bob2]]
        lappend out [llength [dict get $::sg::courier::Keys(b,1) prekeys]]
        set as [lindex [set ::sg::dev::alice::sessions(b/1)] 0]
        set bs [lindex [set ::sg::dev::bob::sessions(a/1)] 0]
        set aid [::tacky::xmpp::signal::key33 [::tacky::omemo::ratchet store identity [::sg::v alice store]]]
        set bid [::tacky::xmpp::signal::key33 [::tacky::omemo::ratchet store identity [::sg::v bob store]]]
        set sa [::tacky::xmpp::signal::safety_number a $aid b [::tacky::omemo::ratchet session remote_identity $as]]
        set sb [::tacky::xmpp::signal::safety_number b $bid a [::tacky::omemo::ratchet session remote_identity $bs]]
        lappend out [string length $sa] [expr {$sa eq $sb}]
    } -result {ok {{a/1 prekey {hello bob}}} {{a/1 prekey {hello bob}}} ok {{b/1 ciphertext {hi alice}}} ok {{a/1 ciphertext again}} {{a/1 prekey again}} 99 60 1}

test signal-out-of-order-duplicates-and-forgeries \
    {SignalMessages taken out of order all open; the same envelope again is the ratchet's STATE (a duplicate); a body with one byte changed is CRYPTO and changes nothing (the next real one opens)} \
    {*}$::sg::common -body {
        ::sg::send alice b {kind data body m0 timestamp 1}
        ::sg::receive bob
        ::sg::send bob a {kind data body ack timestamp 2}
        ::sg::receive alice
        foreach i {1 2 3} { ::sg::send alice b [list kind data body m$i timestamp [expr {10 + $i}]] }
        set q [::sg::courier::take b 1]
        # reversed, the second twice, and a forged copy of the third first.
        set third [lindex $q 2]
        # Byte 10 flipped, not set: one envelope in 256 already had 0xAA there.
        set raw [binary decode base64 [dict get $third body]]
        binary scan [string index $raw 10] cu byte
        set forged [dict replace $third body [binary encode base64 \
            [string replace $raw 10 10 [binary format c [expr {$byte ^ 0xFF}]]]]]
        set ::sg::courier::Queue(b,1) [list $forged [lindex $q 2] [lindex $q 1] [lindex $q 0] [lindex $q 1]]
        ::sg::bodies [::sg::receive bob]
    } -result {{a/1 ciphertext CRYPTO} {a/1 ciphertext m3} {a/1 ciphertext m2} {a/1 ciphertext m1} {a/1 ciphertext STATE}}

test signal-a-bundle-without-one-time-prekeys-still-starts \
    {once the courier has no one-time pre-key left, a bundle with the signed pre-key alone starts a session (used_prekey 0 at the receiver)} \
    {*}$::sg::common -body {
        dict set ::sg::courier::Keys(b,1) prekeys {}
        array unset ::sg::courier::Keys b,2
        set b [lindex [::tacky::xmpp::signal::parse_bundles [::sg::courier::bundle b]] 0]
        set s [::tacky::xmpp::signal::session_start [::sg::v alice store] $b]
        set e [::tacky::xmpp::signal::encrypt $s [::sg::v alice store] \
            [::tacky::xmpp::signal::content_encode {kind data body x timestamp 1}]]
        set r [::tacky::xmpp::signal::decrypt [::sg::v bob store] "" [dict get $e type] [dict get $e body]]
        set c [::tacky::xmpp::signal::content_decode [dict get $r content]]
        ::tacky::omemo::ratchet session free $s
        ::tacky::omemo::ratchet session free [dict get $r session]
        list [dict get $b prekey] [dict get $e type] [dict get $r used_prekey] [dict get $c body]
    } -result {{} prekey 0 x}

test signal-a-bundle-whose-signature-fails-is-refused \
    {a signed pre-key whose signature is not the identity's is {SIGNAL CRYPTO}: no session} \
    {*}$::sg::common -body {
        set b [lindex [::tacky::xmpp::signal::parse_bundles [::sg::courier::bundle b]] 0]
        set sig [dict get $b signed_prekey signature]
        dict set b signed_prekey signature [string replace $sig 0 0 [expr {[string index $sig 0] eq "A" ? "B" : "A"}]]
        list [catch {::tacky::xmpp::signal::session_start [::sg::v alice store] $b} m o] [dict get $o -errorcode]
    } -result {1 {SIGNAL CRYPTO}}

test signal-the-courier-refuses-a-stale-device-list \
    {a send that misses one of the account's devices is the courier's conflict naming it (Signal's 409), and nothing is queued; a ciphertext from a device with no session is {SIGNAL NO_SESSION}} \
    {*}$::sg::common -body {
        ::sg::send alice b {kind data body one timestamp 1}
        ::sg::receive bob
        ::sg::receive bob2
        ::sg::device bob3 b 3 bob
        set v [::sg::send alice b {kind data body two timestamp 2}]
        set e [::tacky::xmpp::signal::encrypt [lindex [set ::sg::dev::alice::sessions(b/1)] 0] [::sg::v alice store] \
            [::tacky::xmpp::signal::content_encode {kind data body x timestamp 3}]]
        list $v [llength [::sg::courier::take b 1]] \
            [catch {::tacky::xmpp::signal::decrypt [::sg::v bob3 store] "" ciphertext [dict get $e body]} m o] \
            [dict get $o -errorcode]
    } -result {{conflict 3 {}} 0 1 {SIGNAL NO_SESSION}}

test signal-receipts-and-typing-ride-the-session \
    {a read receipt and a typing stop are Content messages like any other, through the same session} \
    {*}$::sg::common -body {
        ::sg::send alice b {kind data body hi timestamp 100}
        ::sg::receive bob
        ::sg::receive bob2
        ::sg::send bob a {kind receipt type read timestamps {100}}
        ::sg::send bob a {kind typing action stopped timestamp 101}
        lmap r [::sg::receive alice] { lindex $r 2 }
    } -result {{kind receipt type read timestamps 100} {kind typing action stopped timestamp 101}}

cleanupTests
