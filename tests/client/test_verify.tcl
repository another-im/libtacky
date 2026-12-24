# Tests for the interactive verification of another device of the account
# (verify.tcl, https://ns.another.im/verify/0): the emoji both devices
# derive, the confirms on both sides, cancel and mismatch, the commitment,
# what is refused (a forged sender, an envelope not signed by the device's
# pinned key, a replayed sid, a stale stamp, a message out of order), the
# code scanned either way, glare, a device that cannot speak this, the
# session's end by time, and the reminder of undecided own devices online.
# The other device is played with an omemo_test_peer and a seal keypair
# (drafts_harness.tcl), as test_history.tcl plays it; which resources of
# ours are online is the module's Resources, set here (::v_res).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_V https://ns.another.im/verify/0
set NS_S1 https://ns.another.im/sealed/1
set v_peer $acc/laptop

tacky::type::method tacky_verify Resources {} { return $::v_res }

set v_env [tacky_env -mock conn -account $acc -extra-setup {
    # Devices seen online are told 10 ms later, not 2 s.
    set ::tacky_verify::GATHER_MS 10
    set ::v_res {}
    set ::v_sessions {}
    set ::v_undecided {}
    tacky listen verify <Session> [list apply {{ev} {
        lappend ::v_sessions [dict remove $ev -acc]
    }}]
    tacky listen verify <Undecided> [list apply {{ev} {
        lappend ::v_undecided [lmap row [dict get $ev -devices] { dict get $row device }]
    }}]
} -extra-cleanup {
    ::drafts_h::cleanup
    unset -nocomplain ::v_res ::v_sessions ::v_undecided
    catch {tacky::clock thaw -drop}
    set ::tacky_verify::GATHER_MS 2000
}]

proc v_until {script} {
    set end [expr {[clock milliseconds] + 3000}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { error "never: $script" }
        update
        after 2
    }
}

proc v_var {name} { $::_client verify info vars $name }

# A device id next to this client's: above it (1) or below it (-1).
proc v_beside {dir} {
    set me [$::_client omemo device_id]
    if {$dir > 0} { return [expr {$me < 0x7fffffff ? $me + 1 : $me - 1}] }
    return [expr {$me > 1 ? $me - 1 : $me + 1}]
}

# Our device $dev: its OMEMO identity and (unless $key is 0) its seal key
# on the server, this client up; online at $::v_peer speaking this.
proc v_pair {dev {key 1} {online 1}} {
    set o [::drafts_h::other $::acc $dev]
    if {$key} { ::drafts_h::publishKey $::acc $o }
    ::drafts_h::up $::_client $::acc phone
    if {$online} { set ::v_res [list [list $::v_peer 1 [list $::NS_V]]] }
    return $o
}

# Lowercase hex fingerprints: this client's, and the one it pinned for $dev.
proc v_myfp {} {
    string tolower [$::_client omemo Fingerprint $::acc [$::_client omemo device_id]]
}
proc v_fp {dev} { string tolower [$::_client omemo Fingerprint $::acc $dev] }

proc v_row {dev} {
    foreach row [$::_client omemo trust_list -jid $::acc] {
        if {[dict get $row device] == $dev} { return $row }
    }
    return ""
}
proc v_trust {dev} {
    set row [v_row $dev]
    list [dict get $row trust] [dict get $row verified]
}

# The verify iqs this client wrote, each {id to type text}: the text as
# the other device $o opens it ("" when it does not open for $o).
proc v_out {o} {
    set out {}
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set node [lindex [xsearch $w verify -ns $::NS_V] 0]
        if {$node eq ""} continue
        set sealed [lindex [xsearch $node sealed -ns $::NS_S1] 0]
        set text ""
        catch {
            set text [::xmpp::client::pte_seal::open [list $::NS_V [xsearch $node -get @sid]] \
                [::xmpp::client::pte_seal::stampOf $sealed] $sealed [dict get $o dev] [dict get $o priv]]
        }
        lappend out [list [xsearch $w -get @id] [xsearch $w -get @to] [xsearch $w -get @type] $text]
    }
    return $out
}

# The last message of kind $tag this client sent to $o: {id to doc}.
proc v_last {o tag} {
    set found ""
    foreach w [v_out $o] {
        lassign $w id to type text
        if {$text eq ""} continue
        set doc [::tacky::core::xml::parse $text]
        if {[dict get $doc tag] eq $tag} { set found [list $id $to $doc] }
    }
    return $found
}
proc v_count {o tag} {
    set n 0
    foreach w [v_out $o] {
        set text [lindex $w 3]
        if {$text ne "" && [dict get [::tacky::core::xml::parse $text] tag] eq $tag} { incr n }
    }
    return $n
}

proc v_answer {id} {
    set out ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @id] eq $id
                && [xsearch $w -get @type] in {result error}} { set out $w }
    }
    return $out
}

# The answer to iq $id as {type condition}.
proc v_verdict {id} {
    set a [v_answer $id]
    if {$a eq ""} { return none }
    if {[xsearch $a -get @type] eq "result"} { return result }
    list error [dict get [::tacky::xmpp::stanza_error $a] condition]
}

# The other device $o answers this client's iq $id (a result, or an error
# of $cond).
proc v_reply {id {cond ""} {from ""}} {
    if {$from eq ""} { set from $::v_peer }
    if {$cond eq ""} {
        $::_client conn feed [j iq -type result -from $from -to $::acc/phone -id $id]
    } else {
        $::_client conn feed [j iq -type error -from $from -to $::acc/phone -id $id {
            j error -type cancel "j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas"
        }]
    }
    update
}

# $text sealed by $o (or $signer, a peer standing in for it) to this
# client under session $sid, at $ts.
proc v_seal {o sid text {ts ""} {signer ""}} {
    if {$ts eq ""} { set ts [tacky::clock microseconds] }
    set me [::drafts_h::self $::_client]
    set h [expr {$signer eq "" ? [dict get $o h] : $signer}]
    ::xmpp::client::pte_seal::seal [list $::NS_V $sid] $ts $text \
        [list [list [dict get $me dev] [dict get $me pub]]] $h $::NS_S1
}

# The other device $o sends <$tag/> (attributes $attrs) of session $sid in
# the iq $id; options -from, -ts, -signer, -sealed (an envelope as it is).
set v_n 0
proc v_send {o sid tag attrs args} {
    array set opt {-from "" -ts "" -signer "" -sealed ""}
    array set opt $args
    set from [expr {$opt(-from) eq "" ? $::v_peer : $opt(-from)}]
    set a ""
    foreach {k v} $attrs { append a " $k='$v'" }
    set text "<$tag xmlns='$::NS_V' sid='$sid'$a/>"
    set sealed [expr {$opt(-sealed) ne "" ? $opt(-sealed) : [v_seal $o $sid $text $opt(-ts) $opt(-signer)]}]
    set id v[incr ::v_n]
    $::_client conn feed [j iq -type set -from $from -to $::acc/phone -id $id {
        j verify -ns $::NS_V -sid $sid { j #as-is $sealed }
    }]
    update
    return $id
}

proc v_sid {} { binary encode hex [tacky::crypto::random 16] }
proc v_nonce {} { binary encode hex [tacky::crypto::random 32] }
proc v_commit {sid dev nonce} {
    ::sha2::sha256 -hex "https://ns.another.im/verify/0 commit\n$sid\n$dev\n$nonce"
}

proc v_session {sid} {
    foreach s [$::_client verify sessions] { if {[dict get $s sid] eq $sid} { return $s } }
    return ""
}
proc v_state {sid} {
    set s [v_session $sid]
    list [dict get $s state] [dict get $s reason] [dict get $s by]
}

# This client starts with $o and it answers: the session ready, its sid.
# The other device's nonce in ::v_nR.
proc v_started {o} {
    set s [$::_client verify start -device [dict get $o dev]]
    set sid [dict get $s sid]
    lassign [v_last $o request] id
    v_reply $id
    set ::v_nR [v_nonce]
    v_send $o $sid accept [list nonce $::v_nR]
    return $sid
}

# $o starts with this client and reveals: the session ready, its sid.
proc v_asked {o} {
    set sid [v_sid]
    set ::v_nI [v_nonce]
    set dev [dict get $o dev]
    v_send $o $sid request [list device $dev to [$::_client omemo device_id] commit [v_commit $sid $dev $::v_nI]]
    v_send $o $sid reveal [list nonce $::v_nI]
    return $sid
}

# -- the emoji and the confirms ------------------------------------------------

test verify-initiator-emoji-agree-and-both-confirms-verify {started here, the request is sealed to the other device with a commitment to this device's nonce, the reveal follows its accept, both sides derive the same eight emoji from both keys and both nonces, and the device is verified only once both users confirmed} \
    {*}$v_env -body {
        set o [v_pair 777]
        set s [$::_client verify start -device 777]
        set sid [dict get $s sid]
        lassign [v_last $o request] id to req
        set reqOk [list $to [expr {[xsearch $req -get @device] == [$::_client omemo device_id]}] [xsearch $req -get @to] [dict get $s state]]
        v_reply $id
        set nR [v_nonce]
        set aid [v_send $o $sid accept [list nonce $nR]]
        lassign [v_last $o reveal] - - rev
        set nI [xsearch $rev -get @nonce]
        set commitOk [expr {[xsearch $req -get @commit] eq [v_commit $sid [$::_client omemo device_id] $nI]}]
        # The other device's own reading: initiator first, its own key for itself.
        set theirs [calls_sas_emoji [verify_sas $acc $sid [$::_client omemo device_id] [v_myfp] \
            777 [string tolower [[dict get $o h] fingerprint]] $nI $nR]]
        set mine [dict get [v_session $sid] emoji]
        set before [v_trust 777]
        $::_client verify confirm -sid $sid
        set one [list [lindex [v_state $sid] 0] [v_trust 777] [v_count $o confirm]]
        set cid [v_send $o $sid confirm {}]
        list $reqOk [v_verdict $aid] $commitOk [expr {$mine eq $theirs}] [llength $mine] \
            $before $one [v_verdict $cid] [v_state $sid] [v_trust 777] [dict get [v_session $sid] mutual]
    } -result [list {user@example.com/laptop 1 777 waiting} result 1 1 8 \
        {undecided 0} {ready {undecided 0} 1} result {done {} {}} {trusted 1} 1]

test verify-responder-opens-at-once-and-checks-the-commitment {asked by a device of ours, this one answers with its own nonce at once and says <Session> as responder; the reveal that matches the commitment makes it ready with the emoji the other device derives} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_sid]
        set nI [v_nonce]
        set rid [v_send $o $sid request [list device 777 to [$::_client omemo device_id] commit [v_commit $sid 777 $nI]]]
        set first [lindex $::v_sessions 0]
        lassign [v_last $o accept] - to acc_
        set nR [xsearch $acc_ -get @nonce]
        v_send $o $sid reveal [list nonce $nI]
        set want [calls_sas_emoji [verify_sas $acc $sid 777 [v_fp 777] [$::_client omemo device_id] [v_myfp] $nI $nR]]
        list [v_verdict $rid] [dict get $first -role] [dict get $first -state] [dict get $first -device] \
            $to [string length $nR] [lindex [v_state $sid] 0] [expr {[dict get [v_session $sid] emoji] eq $want}]
    } -result {result responder waiting 777 user@example.com/laptop 64 ready 1}

test verify-one-confirm-alone-verifies-nothing {this user's confirm with no word from the other device, or the other's confirm with none here, leaves the device undecided} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_started $o]
        $::_client verify confirm -sid $sid
        set here [v_trust 777]
        set o2 [::drafts_h::other $::acc 778]
        ::drafts_h::publishKey $::acc $o2
        ::drafts_h::up $::_client $::acc phone
        set sid2 [v_asked $o2]
        set id [v_send $o2 $sid2 confirm {}]
        list $here [v_trust 778] [v_verdict $id] [v_state $sid] [v_state $sid2] \
            [dict get [v_session $sid2] peer_confirmed]
    } -result {{undecided 0} {undecided 0} result {ready {} {}} {ready {} {}} 1}

test verify-mismatch-ends-both-with-its-reason {"they don't match" here tells the other device mismatch; a mismatch said there ends the session here with that reason, by the peer; nothing is trusted} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_started $o]
        $::_client verify cancel -sid $sid -reason mismatch
        lassign [v_last $o cancel] - - c
        set mine [list [v_state $sid] [xsearch $c -get @reason]]
        set o2 [::drafts_h::other $::acc 778]
        ::drafts_h::publishKey $::acc $o2
        ::drafts_h::up $::_client $::acc phone
        set sid2 [v_asked $o2]
        set id [v_send $o2 $sid2 cancel {reason mismatch}]
        list $mine [v_verdict $id] [v_state $sid2] [v_trust 777] [v_trust 778]
    } -result {{{cancelled mismatch self} mismatch} result {cancelled mismatch peer} {undecided 0} {undecided 0}}

test verify-cancel-by-the-user-is-peer-on-the-other-side {a cancel by the user there ends the session here as `peer`; a cancel here goes out as `user`; a message after the end is refused} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_started $o]
        set id [v_send $o $sid cancel {reason user}]
        set late [v_send $o $sid confirm {}]
        set o2 [::drafts_h::other $::acc 778]
        ::drafts_h::publishKey $::acc $o2
        ::drafts_h::up $::_client $::acc phone
        set sid2 [v_asked $o2]
        $::_client verify cancel -sid $sid2
        lassign [v_last $o2 cancel] - - c
        list [v_verdict $id] [v_state $sid] [v_verdict $late] [xsearch $c -get @reason] [v_state $sid2]
    } -result {result {cancelled peer peer} {error not-acceptable} user {cancelled user self}}

test verify-a-reveal-off-the-commitment-is-cancelled-error {a nonce other than the one the request committed to ends the session as error on both sides, with no emoji shown} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_sid]
        v_send $o $sid request [list device 777 to [$::_client omemo device_id] commit [v_commit $sid 777 [v_nonce]]]
        v_send $o $sid reveal [list nonce [v_nonce]]
        lassign [v_last $o cancel] - - c
        list [v_state $sid] [xsearch $c -get @reason] [dict get [v_session $sid] emoji]
    } -result {{cancelled error self} error {}}

test verify-a-swapped-pinned-key-gives-other-emoji {a server that served either device another key for the other changes the code: the emoji over a different fingerprint differ, as do those over other nonces} \
    -body {
        set a [verify_sas a@x 0123456789abcdef0123456789abcdef 1 [string repeat ab 32] 2 [string repeat cd 32] \
            [string repeat 11 32] [string repeat 22 32]]
        set b [verify_sas a@x 0123456789abcdef0123456789abcdef 1 [string repeat ab 32] 2 [string repeat ce 32] \
            [string repeat 11 32] [string repeat 22 32]]
        set c [verify_sas a@x 0123456789abcdef0123456789abcdef 1 [string repeat ab 32] 2 [string repeat cd 32] \
            [string repeat 11 32] [string repeat 23 32]]
        list [llength $a] [expr {$a ne $b}] [expr {$a ne $c}] [expr {[lsort -integer $a] eq [lsort -integer $a]}]
    } -result {8 1 1 1}

test verify-the-trust-waits-for-the-pin-the-session-began-with {a confirm after the device's key changed under the session cancels it as error and trusts nothing} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_started $o]
        set s [dict get [set [v_var Sessions]] $sid]
        dict set s fp [string repeat 00 32]
        dict set [v_var Sessions] $sid $s
        $::_client verify confirm -sid $sid
        v_send $o $sid confirm {}
        list [v_state $sid] [v_trust 777]
    } -result {{cancelled error self} {undecided 0}}

# -- what is refused ---------------------------------------------------------

test verify-refuses-a-forged-sender {an iq from another account, or from our own full JID that is not the one the session is bound to, is refused forbidden and changes nothing} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_started $o]
        set a [v_send $o $sid confirm {} -from mallory@example.com/x]
        set b [v_send $o $sid confirm {} -from $acc/tablet]
        set c [v_send $o $sid confirm {} -from $acc]
        list [v_verdict $a] [v_verdict $b] [v_verdict $c] [dict get [v_session $sid] peer_confirmed]
    } -result {{error forbidden} {error forbidden} {error forbidden} 0}

test verify-refuses-an-envelope-not-signed-by-the-pinned-key {a request without a signature, or signed by another identity under the device's id, is item-not-found and opens no session} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_sid]
        set text "<request xmlns='$NS_V' sid='$sid' device='777' to='[$::_client omemo device_id]' commit='[v_commit $sid 777 [v_nonce]]'/>"
        set sealed [v_seal $o $sid $text]
        set kept {}
        foreach c [dict get $sealed children] { if {[dict get $c tag] ne "sig"} { lappend kept $c } }
        dict set sealed children $kept
        set a [v_send $o $sid request {} -sealed $sealed]
        set impostor [omemo_peer $acc 777]
        set b [v_send $o $sid request [list device 777 to [$::_client omemo device_id] commit [v_commit $sid 777 [v_nonce]]] -signer $impostor]
        $impostor destroy
        list [v_verdict $a] [v_verdict $b] [llength [$::_client verify sessions]] [llength $::v_sessions]
    } -result {{error item-not-found} {error item-not-found} 0 0}

test verify-refuses-a-replayed-sid-and-a-stale-stamp {a request under a sid seen before is not-acceptable once its session ended, and one stamped six minutes off is not-acceptable too} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_asked $o]
        v_send $o $sid cancel {reason user}
        set again [v_send $o $sid request [list device 777 to [$::_client omemo device_id] commit [v_commit $sid 777 [v_nonce]]]]
        set sid2 [v_sid]
        set stale [v_send $o $sid2 request [list device 777 to [$::_client omemo device_id] commit [v_commit $sid2 777 [v_nonce]]] \
            -ts [expr {[tacky::clock microseconds] - 360000000}]]
        list [v_verdict $again] [v_verdict $stale] [v_session $sid2]
    } -result {{error not-acceptable} {error not-acceptable} {}}

test verify-refuses-messages-out-of-order {a confirm before the session is ready, a second accept, and a reveal sent to the initiator are not-acceptable} \
    {*}$v_env -body {
        set o [v_pair 777]
        set s [$::_client verify start -device 777]
        set sid [dict get $s sid]
        lassign [v_last $o request] id
        v_reply $id
        set early [v_send $o $sid confirm {}]
        v_send $o $sid accept [list nonce [v_nonce]]
        set twice [v_send $o $sid accept [list nonce [v_nonce]]]
        set wrong [v_send $o $sid reveal [list nonce [v_nonce]]]
        list [v_verdict $early] [v_verdict $twice] [v_verdict $wrong] [lindex [v_state $sid] 0]
    } -result {{error not-acceptable} {error not-acceptable} {error not-acceptable} ready}

test verify-an-unknown-sid-is-item-not-found {a message for a session this device does not hold is item-not-found} \
    {*}$v_env -body {
        set o [v_pair 777]
        v_verdict [v_send $o [v_sid] confirm {}]
    } -result {error item-not-found}

test verify-takes-six-requests-an-hour-from-a-device {the seventh request of one device within the hour is resource-constraint} \
    {*}$v_env -body {
        set o [v_pair 777]
        set out {}
        for {set i 0} {$i < 7} {incr i} {
            set sid [v_sid]
            set id [v_send $o $sid request [list device 777 to [$::_client omemo device_id] commit [v_commit $sid 777 [v_nonce]]]]
            lappend out [lindex [v_verdict $id] end]
            v_send $o $sid cancel {reason user}
        }
        set out
    } -result {result result result result result result resource-constraint}

# -- the code ------------------------------------------------------------------

test verify-a-scanned-code-with-the-right-mac-is-mutual {the other device scans this one's code: its MAC under the code's secret over both keys makes this device trust it and end done, mutual} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_asked $o]
        set uri [dict get [v_session $sid] uri]
        regexp {vsec=([A-Za-z0-9_-]+)} $uri -> v
        set vsec [binary decode base64 [string map {- + _ /} $v]=]
        set me [$::_client omemo device_id]
        set mac [tacky::crypto::hmac sha-256 $vsec [join [list $NS_V $acc $sid $me [v_myfp] 777 [v_fp 777]] "\0"]]
        set id [v_send $o $sid scanned [list mac [binary encode base64 $mac]]]
        list [string match "xmpp:$acc?omemo-sid-$me=[v_myfp];verify=$sid;vsec=*" $uri] \
            [v_verdict $id] [v_state $sid] [dict get [v_session $sid] mutual] [v_trust 777]
    } -result {1 result {done {} {}} 1 {trusted 1}}

test verify-a-scanned-code-with-a-wrong-mac-verifies-nothing {a MAC that the code's secret does not give is refused, the session cancelled error and the device left undecided} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_asked $o]
        set id [v_send $o $sid scanned [list mac [binary encode base64 [tacky::crypto::random 32]]]]
        lassign [v_last $o cancel] - - c
        list [v_verdict $id] [v_state $sid] [xsearch $c -get @reason] [v_trust 777]
    } -result {{error not-acceptable} {cancelled error self} error {undecided 0}}

test verify-scanning-the-other-code-sends-the-mac {scanning the other device's code here trusts it and, with a ready session, sends the MAC under its secret; its result makes the session done and mutual} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_started $o]
        set vsec [tacky::crypto::random 32]
        set v [string map {+ - / _ = ""} [binary encode base64 $vsec]]
        set s [$::_client verify scan -sid $sid -uri "xmpp:$acc?omemo-sid-777=[v_fp 777];verify=$sid;vsec=$v"]
        lassign [v_last $o scanned] id - sc
        set want [tacky::crypto::hmac sha-256 $vsec [join [list $NS_V $acc $sid 777 [v_fp 777] \
            [$::_client omemo device_id] [v_myfp]] "\0"]]
        set macOk [expr {[binary decode base64 [xsearch $sc -get @mac]] eq $want}]
        set mid [v_trust 777]
        v_reply $id
        list $macOk $mid [v_state $sid] [dict get [v_session $sid] mutual]
    } -result {1 {trusted 1} {done {} {}} 1}

test verify-a-scan-refuses-other-codes {a code of another account or another verification is BAD_URI, one whose key is not the device's pinned one KEY_MISMATCH, and nothing is trusted} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_started $o]
        set out {}
        foreach uri [list "xmpp:other@example.com?omemo-sid-777=[v_fp 777]" \
                "xmpp:$acc?omemo-sid-777=[v_fp 777];verify=[v_sid];vsec=AAAA" \
                "xmpp:$acc?omemo-sid-777=[string repeat 00 32]" \
                "xmpp:$acc?omemo-sid-778=[v_fp 777]" "https://example.com"] {
            catch {$::_client verify scan -sid $sid -uri $uri} err
            lappend out [lindex [split $err :] 0]
        }
        list $out [v_trust 777] [lindex [v_state $sid] 0]
    } -result {{BAD_URI BAD_URI KEY_MISMATCH KEY_MISMATCH BAD_URI} {undecided 0} ready}

test verify-a-plain-code-verifies-one-way {a code with the device's key and none of our parameters trusts the device here and ends done, not mutual; nothing goes to the other device} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_started $o]
        $::_client verify scan -sid $sid -uri "xmpp:$acc?omemo-sid-777=[v_fp 777]"
        list [v_state $sid] [dict get [v_session $sid] mutual] [v_trust 777] [v_count $o scanned]
    } -result {{done {} {}} 0 {trusted 1} 0}

# -- a XEP-0434 trust message scanned in the window (issue #90) -----------------

# A trust message code of $acc: trust= each key of $trust, distrust= each
# of $distrust (omemo_test_peer handles), under $enc.
proc v_tm {trust {distrust {}} {acc ""} {enc urn:xmpp:omemo:2}} {
    if {$acc eq ""} { set acc $::acc }
    set uri "xmpp:$acc?trust-message;encryption=$enc"
    foreach h $trust { append uri ";trust=[binary encode hex [$h identity v2]]" }
    foreach h $distrust { append uri ";distrust=[binary encode hex [$h identity v2]]" }
    return $uri
}

# Our device $dev's trust and verified flag, `none` while it is not known.
proc v_held {dev} {
    if {[v_row $dev] eq ""} { return none }
    v_trust $dev
}

# The scan of $uri in session $sid: the refusal's code, or ok.
proc v_scan {sid uri} {
    if {[catch {$::_client verify scan -sid $sid -uri $uri} err]} { return [lindex [split $err :] 0] }
    return ok
}

# An OMEMO identity for our device $dev, not on the device list yet; v_comes
# lists it with its bundle and tells this client.
proc v_unseen {dev} {
    set h [omemo_peer $::acc $dev]
    dict set ::drafts_h::Others $dev [dict create h $h dev $dev priv "" pub ""]
    return $h
}
proc v_comes {h dev} {
    set node [::xmpp::client::omemo::devicesNode legacy]
    set list [::xmpp::client::omemo::deviceListToNode legacy \
        [concat [::xmpp::client::omemo::deviceListFromNode [::drafts_srv item $::acc $node current]] $dev]]
    ::drafts_srv put $::acc $node current $list
    ::drafts_srv put $::acc [::xmpp::client::omemo::bundlesNode legacy $dev] current \
        [::xmpp::client::omemo::bundleToNode [$h bundle legacy]]
    ::drafts_h::event $::_client $::acc $node current $list
    ::drafts_h::settle $::acc
}

test verify-a-trust-message-code-verifies-one-way {a trust message code that trusts the device's pinned key verifies it and ends done, not mutual, nothing sent to the other device; another own device it trusts is verified with it, as the scan's word} \
    {*}$v_env -body {
        set o2 [::drafts_h::other $acc 778]
        set o [v_pair 777]
        set sid [v_started $o]
        set scan [v_scan $sid [v_tm [list [dict get $o h] [dict get $o2 h]]]]
        list $scan [v_state $sid] [dict get [v_session $sid] mutual] [v_trust 777] [v_trust 778] [v_count $o scanned]
    } -result {ok {done {} {}} 0 {trusted 1} {trusted 1} 0}

test verify-a-trust-message-code-without-the-device-key-changes-nothing {a trust message code that does not trust the device's pinned key (another device's key alone, or the device's key distrusted too) is KEY_MISMATCH, one of another account or of OMEMO 0.3 BAD_URI; the session stays ready and no device is trusted or refused} \
    {*}$v_env -body {
        set o2 [::drafts_h::other $acc 778]
        set o3 [::drafts_h::other $acc 779]
        set o [v_pair 777]
        set sid [v_started $o]
        set h [dict get $o h]
        set h2 [dict get $o2 h]
        set out {}
        foreach uri [list [v_tm [list $h2]] [v_tm [list $h2] [list $h]] \
                [v_tm [list $h $h2] [list $h]] [v_tm [list $h] {} other@example.com] \
                [v_tm [list $h] {} "" eu.siacs.conversations.axolotl] [v_tm [list $h2] [list [dict get $o3 h]]]] {
            lappend out [v_scan $sid $uri]
        }
        list $out [v_trust 777] [v_trust 778] [v_trust 779] [lindex [v_state $sid] 0]
    } -result {{KEY_MISMATCH KEY_MISMATCH KEY_MISMATCH BAD_URI BAD_URI KEY_MISMATCH} {undecided 0} {undecided 0} {undecided 0} ready}

test verify-a-refused-trust-message-code-keeps-no-key-for-later {a trust message code refused for want of the device's key keeps none of its keys: a device of ours that comes later with a key it named is not trusted} \
    {*}$v_env -body {
        set o [v_pair 777]
        set sid [v_started $o]
        set h [v_unseen 778]
        set scan [v_scan $sid [v_tm [list $h]]]
        set before [v_held 778]
        v_comes $h 778
        list $scan $before [v_held 778]
    } -result {KEY_MISMATCH none {undecided 0}}

test verify-a-trust-message-code-leaves-a-declined-device-declined {a trust message code that verifies the device and also trusts another own device the user declined verifies the device and leaves the declined one untrusted; an undecided one it names is trusted} \
    {*}$v_env -body {
        set o2 [::drafts_h::other $acc 778]
        set o3 [::drafts_h::other $acc 779]
        set o [v_pair 777]
        $::_client omemo trust -jid $acc -device 778 -state untrusted
        set sid [v_started $o]
        set scan [v_scan $sid [v_tm [list [dict get $o h] [dict get $o2 h] [dict get $o3 h]]]]
        list $scan [lindex [v_state $sid] 0] [v_trust 777] [v_trust 778] [v_trust 779]
    } -result {ok done {trusted 1} {untrusted 0} {trusted 1}}

test verify-a-trust-message-code-verifies-a-declined-session-device {the device the window verifies is verified by its trust message code even when the user declined it before: the comparison is the user's new word for it} \
    {*}$v_env -body {
        set o [v_pair 777]
        $::_client omemo trust -jid $acc -device 777 -state untrusted
        set sid [v_started $o]
        list [v_scan $sid [v_tm [list [dict get $o h]]]] [lindex [v_state $sid] 0] [v_trust 777]
    } -result {ok done {trusted 1}}

# -- glare, manual, the end by time ---------------------------------------------

test verify-glare-the-lower-device-keeps-its-request {both pressed Verify: the device with the lower id answers the other's request conflict and keeps its own; the higher one drops its own and runs the incoming one} \
    {*}$v_env -body {
        ::drafts_h::up $::_client $::acc phone
        set hi [v_beside 1]
        set lo [v_beside -1]
        set o [::drafts_h::other $::acc $hi]
        ::drafts_h::publishKey $::acc $o
        set o2 [v_pair $lo]
        set mine [dict get [$::_client verify start -device $hi] sid]
        set sid [v_sid]
        set id [v_send $o $sid request [list device $hi to [$::_client omemo device_id] commit [v_commit $sid $hi [v_nonce]]]]
        set lowerKeeps [list [v_verdict $id] [lindex [v_state $mine] 0] [v_session $sid]]
        set mine2 [dict get [$::_client verify start -device $lo] sid]
        lassign [v_last $o2 request] rid
        set sid2 [v_sid]
        set id2 [v_send $o2 $sid2 request [list device $lo to [$::_client omemo device_id] commit [v_commit $sid2 $lo [v_nonce]]]]
        v_reply $rid conflict
        list $lowerKeeps [v_verdict $id2] [v_state $mine2] [dict get [v_session $sid2] role] [lindex [v_state $sid2] 0]
    } -result {{{error conflict} waiting {}} result {cancelled conflict self} responder waiting}

test verify-a-device-without-a-seal-key-is-manual {a device with no seal key cannot speak verify/0: the session is manual, nothing is sent, and a confirm trusts it at once, one way} \
    {*}$v_env -body {
        set o [v_pair 777 0]
        set s [$::_client verify start -device 777]
        set sid [dict get $s sid]
        set sent [llength [v_out $o]]
        $::_client verify confirm -sid $sid
        list [dict get $s state] $sent [v_state $sid] [dict get [v_session $sid] mutual] [v_trust 777]
    } -result {manual 0 {done {} {}} 0 {trusted 1}}

test verify-a-resource-online-without-the-feature-is-manual {the resource OMEMO last saw the device send from, online with capabilities that lack verify/0, makes the session manual and nothing is sent} \
    {*}$v_env -body {
        set o [v_pair 777]
        $::_client omemo NoteResource $::v_peer 777 0
        set ::v_res [list [list $::v_peer 1 {urn:xmpp:jingle:1}] [list $acc/tablet 1 [list $::NS_V]]]
        set s [$::_client verify start -device 777]
        list [dict get $s state] [llength [v_out $o]]
    } -result {manual 0}

test verify-a-request-replaces-a-manual-session {a session of ours gone manual for want of the device's capabilities gives way to that device's own request: cancelled conflict, nothing sent, and the request runs as a responder's session, so one window shows the emoji} \
    {*}$v_env -body {
        set o [v_pair 777]
        $::_client omemo NoteResource $::v_peer 777 0
        set ::v_res [list [list $::v_peer 1 {urn:xmpp:jingle:1}]]
        set mine [dict get [$::_client verify start -device 777] sid]
        set before [lindex [v_state $mine] 0]
        set sid [v_sid]
        set id [v_send $o $sid request [list device 777 to [$::_client omemo device_id] commit [v_commit $sid 777 [v_nonce]]]]
        list $before [v_verdict $id] [v_state $mine] [dict get [v_session $sid] role] [lindex [v_state $sid] 0] [v_count $o request]
    } -result {manual result {cancelled conflict self} responder waiting 0}

test verify-the-request-goes-to-the-device-own-resource-alone {with the resource OMEMO last saw the device send from online and speaking verify/0, the request goes there only; without one known, to every resource of ours that speaks it} \
    {*}$v_env -body {
        set o [v_pair 777]
        set ::v_res [list [list $::v_peer 1 [list $::NS_V]] [list $acc/tablet 1 [list $::NS_V]] \
            [list $acc/old 1 {urn:xmpp:jingle:1}]]
        $::_client verify start -device 777
        set all [lsort [lmap w [v_out $o] { lindex $w 1 }]]
        set sid [lindex [lmap s [$::_client verify sessions] { dict get $s sid }] 0]
        $::_client verify cancel -sid $sid
        $::_client conn clear
        $::_client omemo NoteResource $::v_peer 777 0
        $::_client verify start -device 777
        set one [lmap w [v_out $o] { lindex $w 1 }]
        list $all $one
    } -result {{user@example.com/laptop user@example.com/tablet} user@example.com/laptop}

test verify-a-resource-that-reads-as-a-number {a device of ours at the resource 007 is asked there alone, and its session names the resource as it is} \
    {*}$v_env -body {
        set o [v_pair 777]
        set ::v_res [list [list $acc/007 1 [list $::NS_V]] [list $acc/tablet 1 [list $::NS_V]]]
        $::_client omemo NoteResource $acc/007 777 0
        $::_client verify start -device 777
        set to [lmap w [v_out $o] { lindex $w 1 }]
        dict set o full $acc/007
        list $to [$::_client verify Public [dict merge [$::_client verify start -device 777] \
            [dict create device 777 jid $acc/007 emoji "" fp "" own_fp "" own_device 1 uri "" peer_confirmed 0 by "" \
                label "" role initiator state waiting confirmed 0 mutual 0 reason "" started 0]]]
    } -match glob -result {user@example.com/007 {*resource 007 role*}}

test verify-start-refuses-what-cannot-be-verified {no such device, this device, a key changed and a fifth session are refused by their codes; a second start with the same device answers the running session} \
    {*}$v_env -body {
        set o [v_pair 777]
        set out {}
        catch {$::_client verify start -device 999} err; lappend out [lindex [split $err :] 0]
        catch {$::_client verify start -device [$::_client omemo device_id]} err; lappend out [lindex [split $err :] 0]
        set a [dict get [$::_client verify start -device 777] sid]
        set b [dict get [$::_client verify start -device 777] sid]
        lappend out [expr {$a eq $b}]
        foreach d {801 802 803 804} {
            set od [::drafts_h::other $::acc $d]
            ::drafts_h::publishKey $::acc $od
        }
        ::drafts_h::up $::_client $::acc phone
        foreach d {801 802 803} { $::_client verify start -device $d }
        catch {$::_client verify start -device 804} err; lappend out [lindex [split $err :] 0]
        set out
    } -result {NO_DEVICE NO_DEVICE 1 BUSY}

# Our device 777's key changes (a new identity under its id, its seal key
# signed by that one): this client sees it claimed. $trusted: verified here
# first. The new device.
proc v_renew {trusted} {
    # Blind trust off: under it the changed key of an undecided device would
    # simply be taken (AutoAcceptKey), not left compromised.
    $::_client omemo set_blind_trust -value 0
    if {$trusted} { $::_client omemo SetTrust -jid $::acc -device 777 -state trusted }
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    $::_client omemo FetchBundle $::acc 777 legacy [list apply {args {}}]
    ::drafts_h::settle $::acc
    ::drafts_h::up $::_client $::acc phone
    return $o
}

# verify start on our device 777 after its key changed ($trusted: verified
# here before), run to both confirms: {row before, the row and session at
# start, the request opened by the new identity, the old one's, the end,
# the trust after, the pin the new key}.
proc v_rekeyed {trusted} {
    set o [v_pair 777]
    set old [v_fp 777]
    set o2 [v_renew $trusted]
    set new [string tolower [[dict get $o2 h] fingerprint]]
    set row [v_row 777]
    set before [list [dict get $row trust] [expr {[dict get $row new_fingerprint] eq $new}]]
    set s [$::_client verify start -device 777]
    set sid [dict get $s sid]
    set pinned [list [lindex [v_trust 777] 0] [expr {[v_fp 777] eq $new}] [dict get [v_row 777] new_fingerprint] \
        [expr {[dict get $s fingerprint] eq $new}] [dict get $s state]]
    lassign [v_last $o2 request] id
    set forOld [v_last $o request]
    v_reply $id
    v_send $o2 $sid accept [list nonce [v_nonce]]
    $::_client verify confirm -sid $sid
    v_send $o2 $sid confirm {}
    list $before $pinned [expr {$id ne ""}] $forOld [v_state $sid] [v_trust 777] \
        [expr {[v_fp 777] eq $new && $new ne $old}]
}

test verify-start-on-a-compromised-device-pins-its-new-key-and-runs {verify start on our device made compromised by a key change pins the claimed key, leaving it undecided, and runs over it: the request opens for the new identity only, and both confirms leave the device trusted under the new key} \
    {*}$v_env -body { v_rekeyed 0 } \
    -result {{compromised 1} {undecided 1 {} 1 waiting} 1 {} {done {} {}} {trusted 1} 1}

test verify-start-on-a-trusted-device-with-a-new-key-pins-it-and-runs {verify start on our device trusted before whose key changed (trusted, a new key claimed) pins the new key undecided, then verifies it as any other} \
    {*}$v_env -body { v_rekeyed 1 } \
    -result {{trusted 1} {undecided 1 {} 1 waiting} 1 {} {done {} {}} {trusted 1} 1}

test verify-undecided-names-an-own-device-whose-key-changed {verify undecided lists our device whose key changed (here compromised), since it needs the window again} \
    {*}$v_env -body {
        v_pair 777
        v_renew 0
        lmap row [$::_client verify undecided] {
            list [dict get $row device] [dict get $row trust] [expr {[dict get $row new_fingerprint] ne ""}]
        }
    } -result {{777 compromised 1}}

test verify-undecided-names-a-trusted-own-device-whose-key-changed {a device of ours trusted here whose key changed (still trusted, a new key claimed) is listed too} \
    {*}$v_env -body {
        v_pair 777
        v_renew 1
        lmap row [$::_client verify undecided] {
            list [dict get $row device] [dict get $row trust] [expr {[dict get $row new_fingerprint] ne ""}]
        }
    } -result {{777 trusted 1}}

test verify-a-session-ends-after-ten-minutes {a session nobody finished is cancelled timeout after ten minutes, the other device told} \
    {*}$v_env -body {
        set o [v_pair 777]
        tacky::clock freeze
        set sid [v_started $o]
        v_reply [lindex [v_last $o reveal] 0]
        tacky::clock advance 599000
        set before [lindex [v_state $sid] 0]
        tacky::clock advance 2000
        lassign [v_last $o cancel] - - c
        list $before [v_state $sid] [xsearch $c -get @reason]
    } -result {ready {cancelled timeout self} timeout}

test verify-the-request-goes-out-when-the-device-comes-online {started with no resource of ours online, nothing is sent; when one that speaks verify/0 comes online the request goes to it, and again every 20 s while nobody answered} \
    {*}$v_env -body {
        set o [v_pair 777 1 0]
        tacky::clock freeze
        set sid [dict get [$::_client verify start -device 777] sid]
        set none [v_count $o request]
        set ::v_res [list [list $::v_peer 1 [list $::NS_V]]]
        $::_client bus publish presence:<Changed> -jid $acc
        update
        set one [v_count $o request]
        tacky::clock advance 20000
        set two [v_count $o request]
        lassign [v_last $o request] id
        v_reply $id
        tacky::clock advance 40000
        list $none $one $two [v_count $o request]
    } -result {0 1 2 2}

# -- the reminder ----------------------------------------------------------------

test verify-undecided-lists-only-undecided-own-devices {verify undecided lists our other devices with their key in that the user never decided about, each with online; trusted (verified, or blind before 1.4.0) and untrusted ones are decided} \
    {*}$v_env -body {
        foreach d {801 802 803 804} {
            ::drafts_h::publishKey $::acc [::drafts_h::other $::acc $d]
        }
        ::drafts_h::up $::_client $::acc phone
        $::_client omemo SetTrust -jid $acc -device 802 -state trusted
        $::_client omemo SetTrust -jid $acc -device 803 -state trusted -blind 1
        $::_client omemo trust -jid $acc -device 804 -state untrusted
        lmap row [$::_client verify undecided] { list [dict get $row device] [dict get $row online] }
    } -result {{801 0}}

test verify-undecided-is-told-when-a-device-comes-online {an undecided device of ours whose resource comes online is named in <Undecided> (which device it is asked with <info/>), once while it stays online, again after it left and came back, and again after a new session} \
    {*}$v_env -body {
        set o [v_pair 777 1 0]
        set ::v_res [list [list $::v_peer 1 [list $::NS_V]]]
        $::_client bus publish presence:<Changed> -jid $acc
        v_until {[llength [lmap w [$::_client conn get_written] {
            if {[xsearch $w info -ns $::NS_V] eq "" || [xsearch $w -get @type] ne "get"} continue; set w }]]}
        set info [lindex [lmap w [$::_client conn get_written] {
            if {[xsearch $w info -ns $::NS_V] eq ""} continue; set w }] end]
        $::_client conn feed [j iq -type result -from $::v_peer -to $acc/phone -id [xsearch $info -get @id] {
            j info -ns $::NS_V -device 777
        }]
        v_until {[llength $::v_undecided] == 1}
        $::_client bus publish presence:<Changed> -jid $acc
        after 50; update
        set stays [llength $::v_undecided]
        set ::v_res {}
        $::_client bus publish presence:<Changed> -jid $acc
        after 20; update
        set ::v_res [list [list $::v_peer 1 [list $::NS_V]]]
        $::_client bus publish presence:<Changed> -jid $acc
        set info [lindex [lmap w [$::_client conn get_written] {
            if {[xsearch $w info -ns $::NS_V] eq ""} continue; set w }] end]
        v_until {[llength [lmap w [$::_client conn get_written] {
            if {[xsearch $w info -ns $::NS_V] eq ""} continue; set w }]] == 2}
        set info [lindex [lmap w [$::_client conn get_written] {
            if {[xsearch $w info -ns $::NS_V] eq ""} continue; set w }] end]
        $::_client conn feed [j iq -type result -from $::v_peer -to $acc/phone -id [xsearch $info -get @id] {
            j info -ns $::NS_V -device 777
        }]
        v_until {[llength $::v_undecided] == 2}
        ::drafts_h::up $::_client $::acc phone
        $::_client bus publish presence:<Changed> -jid $acc
        v_until {[llength [lmap w [$::_client conn get_written] {
            if {[xsearch $w info -ns $::NS_V] eq ""} continue; set w }]] == 3}
        set info [lindex [lmap w [$::_client conn get_written] {
            if {[xsearch $w info -ns $::NS_V] eq ""} continue; set w }] end]
        $::_client conn feed [j iq -type result -from $::v_peer -to $acc/phone -id [xsearch $info -get @id] {
            j info -ns $::NS_V -device 777
        }]
        v_until {[llength $::v_undecided] == 3}
        list $stays $::v_undecided
    } -result {1 {777 777 777}}

# A resource that signed in moments ago answers <info/> service-unavailable
# while its OMEMO is not up (Openfire and MongooseIM deliver its caps that
# early): asked again 5 s later, and named once it says which device it is;
# one that never says is asked four times in all.
test verify-undecided-info-asked-again-when-not-answered {an <info/> answered with an error is asked again later, the device then named in <Undecided>; asking stops after four tries} \
    {*}$v_env -body {
        set o [v_pair 777 1 0]
        tacky::clock freeze
        proc v_infos {} {
            lmap w [$::_client conn get_written] {
                if {[xsearch $w info -ns $::NS_V] eq "" || [xsearch $w -get @type] ne "get"} continue; set w }
        }
        set ::v_res [list [list $::v_peer 1 [list $::NS_V]]]
        $::_client bus publish presence:<Changed> -jid $acc
        update
        set first [llength [v_infos]]
        set info [lindex [v_infos] end]
        $::_client conn feed [j iq -type error -from $::v_peer -to $acc/phone -id [xsearch $info -get @id] {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        tacky::clock advance 4000
        update
        set early [llength [v_infos]]
        tacky::clock advance 1000
        update
        set again [llength [v_infos]]
        set info [lindex [v_infos] end]
        $::_client conn feed [j iq -type result -from $::v_peer -to $acc/phone -id [xsearch $info -get @id] {
            j info -ns $::NS_V -device 777
        }]
        update
        tacky::clock advance 20
        update
        set told $::v_undecided
        # A new session: one that never answers is asked four times.
        ::drafts_h::up $::_client $::acc phone
        $::_client bus publish presence:<Changed> -jid $acc
        update
        set base [llength [v_infos]]
        for {set i 0} {$i < 6} {incr i} {
            set info [lindex [v_infos] end]
            $::_client conn feed [j iq -type error -from $::v_peer -to $acc/phone -id [xsearch $info -get @id] {
                j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update
            tacky::clock advance 5000
            update
        }
        list $first $early $again $told [expr {[llength [v_infos]] - $base + 1}]
    } -result {1 1 2 777 4}

test verify-undecided-skips-decided-devices {a device of ours online that the user trusted, blind-trusted before 1.4.0 or refused is not named} \
    {*}$v_env -body {
        set res {}
        foreach {d r} {801 a 802 b 803 c} {
            ::drafts_h::publishKey $::acc [::drafts_h::other $::acc $d]
            lappend res [list $acc/$r 1 [list $::NS_V]]
        }
        ::drafts_h::up $::_client $::acc phone
        $::_client omemo SetTrust -jid $acc -device 801 -state trusted
        $::_client omemo SetTrust -jid $acc -device 802 -state trusted -blind 1
        $::_client omemo trust -jid $acc -device 803 -state untrusted
        set [v_var InfoDev] [dict create $acc/a 801 $acc/b 802 $acc/c 803]
        set [v_var InfoAsked] [dict create $acc/a 1 $acc/b 1 $acc/c 1]
        set ::v_res $res
        $::_client bus publish presence:<Changed> -jid $acc
        after 60; update
        set ::v_undecided
    } -result {}

test verify-info-is-answered-to-our-own-full-jids-only {<info/> says this device's id to another resource of the account and is forbidden to anyone else} \
    {*}$v_env -body {
        v_pair 777
        $::_client conn feed [j iq -type get -from $::v_peer -to $acc/phone -id i1 { j info -ns $::NS_V }]
        $::_client conn feed [j iq -type get -from bob@example.com/x -to $acc/phone -id i2 { j info -ns $::NS_V }]
        update
        list [expr {[xsearch [v_answer i1] info -ns $::NS_V -get @device] == [$::_client omemo device_id]}] [v_verdict i2]
    } -result {1 {error forbidden}}

cleanupTests
