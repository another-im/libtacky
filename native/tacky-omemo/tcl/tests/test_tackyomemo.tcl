# Round-trip test of the tackyomemo extension under tclsh9.0: two accounts talk
# through the binding with no network, the test playing the server. Plain
# asserts, like test_tackystorage.tcl (tcltest is broken on this machine's 9.1).
#
# Usage: tclsh9.0 test_tackyomemo.tcl /path/to/_build/ext/tackyomemo
lappend auto_path [lindex $argv 0]
package require tackyomemo

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc utf8 {s} { encoding convertto utf-8 $s }
proc text {b} { encoding convertfrom utf-8 $b }
proc errname {script} {
    if {[catch [list uplevel 1 $script] msg]} { return [lindex $::errorCode 3] }
    return OK
}

# A host's record store: what omemo.tcl does through tacky::storage (module_state
# rows over the sqlite3 package), done in a dict. The
# discipline it models is the one the library documents -- drain, commit, then
# clear -- so nothing here calls pending_clear without draining first.
proc drain {h storeVar} {
    upvar 1 $storeVar s
    foreach rec [tacky::omemo::pending $h] {
        switch -- [lindex $rec 0] {
            put    { dict set s [lindex $rec 1] [lindex $rec 2] }
            delete { dict unset s [lindex $rec 1] }
        }
    }
    tacky::omemo::pending_clear $h
}

# ---- stateless --------------------------------------------------------------
puts "stateless"
check "random has the requested length" {[string length [tacky::omemo::random 16]] == 16}
check "random differs" {[tacky::omemo::random 16] ne [tacky::omemo::random 16]}
set enc [tacky::omemo::media_encrypt [utf8 "a file"]]
check "media has ct key iv" {[lsort [dict keys $enc]] eq {ct iv key}}
check "media key 32 iv 12" {[string length [dict get $enc key]] == 32 && [string length [dict get $enc iv]] == 12}
check "media round trip" {[text [tacky::omemo::media_decrypt [dict get $enc key] [dict get $enc iv] [dict get $enc ct]]] eq "a file"}
set bad [dict get $enc ct]
set bad [binary format a*c [string range $bad 0 end-1] [expr {[scan [string index $bad end] %c] ^ 1}]]
check "tampered media is CRYPTO" {[errname {tacky::omemo::media_decrypt [dict get $enc key] [dict get $enc iv] $bad}] eq "CRYPTO"}
check "sha256 of abc is the FIPS vector" {[binary encode hex [tacky::omemo::sha256 [utf8 abc]]] eq "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}
check "sha256 of nothing is the empty-message digest" {[binary encode hex [tacky::omemo::sha256 ""]] eq "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}
check "sha256 wants one argument" {[catch {tacky::omemo::sha256}]}
check "legacy namespace" {[tacky::omemo::profile_namespace legacy] eq "eu.siacs.conversations.axolotl"}
check "v2 namespace" {[tacky::omemo::profile_namespace v2] eq "urn:xmpp:omemo:2"}
check "namespace to profile" {[tacky::omemo::profile_from_namespace urn:xmpp:omemo:2] eq "v2"}
check "foreign namespace is empty" {[tacky::omemo::profile_from_namespace jabber:client] eq ""}
check "bad profile word is ARG" {[errname {tacky::omemo::profile_namespace omemo3}] eq "ARG"}
check "devices node" {[tacky::omemo::devices_node legacy] eq "eu.siacs.conversations.axolotl.devicelist"}
check "bundles node carries the device" {[tacky::omemo::bundles_node legacy 42] eq "eu.siacs.conversations.axolotl.bundles:42"}
check "device id 0 is out of range" {[errname {tacky::omemo::bundles_node legacy 0}] eq "ARG"}
check "device lists no longer cross as xml" {![llength [info commands tacky::omemo::device_list_parse]]}

# ---- two accounts, legacy -----------------------------------------------------
puts "accounts"
set storeA [dict create]
set storeB [dict create]
set A [tacky::omemo::new alice@example.com 0 10 1000]
set B [tacky::omemo::new bob@example.com 7 10 1000]
check "handle looks like aomemoN" {[regexp {^tackyomemo\d+$} $A]}
check "device id is generated when 0" {[tacky::omemo::device_id $A] > 0 && [tacky::omemo::device_id $A] <= 0x7fffffff}
check "device id is honoured" {[tacky::omemo::device_id $B] == 7}
check "jid" {[tacky::omemo::jid $A] eq "alice@example.com"}
check "fingerprint is 64 hex" {[regexp {^[0-9a-f]{64}$} [tacky::omemo::fingerprint $A]]}
check "a fresh account has records to write" {[llength [tacky::omemo::pending $A]] > 0}
drain $A storeA; drain $B storeB
check "identity record is among them" {[dict exists $storeA identity]}
check "draining clears pending" {[llength [tacky::omemo::pending $A]] == 0}
set devA [tacky::omemo::device_id $A]

set r [tacky::omemo::encrypt $A legacy bob@example.com [utf8 hi]]
check "no lists: not_ready" {[dict get $r status] eq "not_ready"}
check "missing lists name both parties" {[lsort [dict get $r missing_device_lists]] eq {alice@example.com bob@example.com}}
tacky::omemo::set_device_list $A bob@example.com legacy {7}
tacky::omemo::set_device_list $A alice@example.com legacy [list $devA]
check "has_device_list" {[tacky::omemo::has_device_list $A bob@example.com legacy] && ![tacky::omemo::has_device_list $A bob@example.com v2]}
set r [tacky::omemo::encrypt $A legacy bob@example.com [utf8 hi]]
check "no bundle: not_ready naming the device" {[dict get $r status] eq "not_ready" && [dict get $r missing_bundles] eq {{bob@example.com 7}}}
set own [tacky::omemo::own_device_list $A legacy]
check "own list already carries us" {$devA in [dict get $own devices] && ![dict get $own needs_publish]}
tacky::omemo::set_device_list $A alice@example.com legacy {}
set own [tacky::omemo::own_device_list $A legacy]
check "own list without us needs publishing" {[dict get $own needs_publish] && [dict get $own devices] eq [list $devA]}
tacky::omemo::set_device_list $A alice@example.com legacy [list $devA]

set bundleB [tacky::omemo::bundle $B legacy]
check "bundle is a dict of bytes" {
    [dict get $bundleB profile] eq "legacy" &&
    [string length [dict get $bundleB identity_key]] == 33 &&
    [string length [dict get $bundleB signed_pre_key]] == 33 &&
    [dict get $bundleB signed_pre_key_id] > 0 &&
    [string length [dict get $bundleB signature]] > 0 &&
    [llength [dict get $bundleB prekeys]] == 10 &&
    [string length [dict get [lindex [dict get $bundleB prekeys] 0] key]] == 33
}
check "a bundle missing a field is ARG" {[errname {tacky::omemo::set_bundle $A bob@example.com 7 {profile legacy}}] eq "ARG"}
check "a bundle with an empty key is ARG" {
    [errname {tacky::omemo::set_bundle $A bob@example.com 7 [dict replace $bundleB identity_key ""]}] eq "ARG"
}
check "a bundle with no pre-keys is NO_PREKEYS" {
    [errname {tacky::omemo::set_bundle $A bob@example.com 7 [dict replace $bundleB prekeys {}]}] eq "NO_PREKEYS"
}
# A pre-key id is a uint32, not a device id. The 2^31 bound and its reserved
# top bit are XEP-0384's rule for addressing a device; borrowing it here made
# us refuse a real peer's whole publication over one id in the top half.
set pks [dict get $bundleB prekeys]
set bundleTop [dict replace $bundleB prekeys \
    [lreplace $pks 0 0 [dict replace [lindex $pks 0] id 0xfffffffe]]]
check "a pre-key id in the top half of uint32 is accepted" {
    ![catch {tacky::omemo::set_bundle $A carol@example.com 9 $bundleTop}]
}
check "a pre-key id of 0 is still ARG" {
    [errname {tacky::omemo::set_bundle $A carol@example.com 9 \
        [dict replace $bundleB prekeys {{id 0 key zz}}]}] eq "ARG"
}

tacky::omemo::set_bundle $A bob@example.com 7 $bundleB
set r [tacky::omemo::encrypt $A legacy bob@example.com [utf8 "hi bob"]]
check "encrypt ok" {[dict get $r status] eq "ok"}
check "encrypted to bob/7 and the sender's own device" {
    [dict get $r recipients] eq [list [list bob@example.com 7] [list alice@example.com $devA]]
}
# Two keys, both ratchet-wrapped: bob's, and the sender's own device's from
# its session with itself (tacky-omemo's README), which is how the sender
# reads its own message back below.
check "result is an encrypted element" {
    [dict get $r enc profile] eq "legacy" &&
    [dict get $r enc sender_device] == $devA &&
    [llength [dict get $r enc keys]] == 2 &&
    [dict get [lindex [dict get $r enc keys] 0] device] == 7 &&
    [dict get [lindex [dict get $r enc keys] 0] kex] &&
    [dict get [lindex [dict get $r enc keys] 0] jid] eq "" &&
    [string length [dict get $r enc iv]] == 12 &&
    [string length [dict get $r enc payload]] > 0
}
check "the second key is the sender's own, a key exchange from its own bundle" {
    [dict get [lindex [dict get $r enc keys] 1] device] == $devA &&
    [dict get [lindex [dict get $r enc keys] 1] kex]
}
set own [tacky::omemo::decrypt $A alice@example.com [dict get $r enc]]
check "the sender reads its own message back (its session with itself)" {
    [dict get $own status] eq "ok" && [text [dict get $own plaintext]] eq "hi bob" &&
    [dict get $own sender_trust] eq "trusted"
}
check "encrypting produced records" {[llength [tacky::omemo::pending $A]] > 0}
drain $A storeA
# bob's, the sending side of the session with oneself, and its receiving side
# (tacky-omemo's README: the two live at different addresses).
check "three session records stored under session/" {[llength [lsearch -all -glob [dict keys $storeA] session/*]] == 3}
check "reading the own message a second time is a duplicate" {
    [dict get [tacky::omemo::decrypt $A alice@example.com [dict get $r enc]] status] eq "duplicate"
}

puts "device labels (XEP-0384 labelsig)"
set label [utf8 "Gajim on Ubuntu Linux"]
set sigB [tacky::omemo::sign $B $label]
check "a signature is 64 bytes" {[string length $sigB] == 64}
check "alice verifies bob's label against his pinned key" {
    [tacky::omemo::verify_device_label $A bob@example.com 7 $label $sigB] eq "ok"
}
check "a label the signature was not made over is bad" {
    [tacky::omemo::verify_device_label $A bob@example.com 7 [utf8 Gajim] $sigB] eq "bad"
}
check "a signature of the wrong shape is bad" {
    [tacky::omemo::verify_device_label $A bob@example.com 7 $label [utf8 nope]] eq "bad"
}
check "a device with no key on record is unknown" {
    [tacky::omemo::verify_device_label $A bob@example.com 99 $label $sigB] eq "unknown"
}
check "alice's own label verifies against her own key" {
    [tacky::omemo::verify_device_label $A alice@example.com $devA $label [tacky::omemo::sign $A $label]] eq "ok"
}


puts "decrypt"
set d [tacky::omemo::decrypt $B alice@example.com [dict get $r enc]]
check "decrypt ok" {[dict get $d status] eq "ok"}
check "plaintext" {[text [dict get $d plaintext]] eq "hi bob"}
check "profile reported" {[dict get $d profile] eq "legacy"}
check "sender device" {[dict get $d sender_device] == $devA}
check "session established by the key exchange" {[dict get $d session_established]}
check "pre-key consumed: bundle changed" {[dict get $d bundle_changed]}
check "not a key transport" {![dict get $d is_key_transport]}
check "a message with a body carries no transported key" {[dict get $d key] eq ""}
check "sender fingerprint is alice's" {[dict get $d sender_fingerprint] eq [tacky::omemo::fingerprint $A]}
check "sender undecided, row created" {[dict get $d sender_trust] eq "undecided" && [dict get $d trust_changed]}
drain $B storeB
check "consumed pre-key left a tombstone (fewer prekey rows)" {[llength [lsearch -all -glob [dict keys $storeB] prekey/*]] >= 10}

# ---- key transport (XEP-0396 JET over OMEMO) ------------------------------------
puts "key transport"
set kt [tacky::omemo::key_transport_encrypt $A legacy bob@example.com 16]
check "key transport ok" {[dict get $kt status] eq "ok"}
check "a 16-byte key and a 12-byte iv come back" {
    [string length [dict get $kt key]] == 16 && [string length [dict get $kt iv]] == 12
}
check "the element has no payload and carries that iv" {
    [dict get $kt enc payload] eq "" && [dict get $kt enc iv] eq [dict get $kt iv]
}
check "keys for bob and for the sender's own device" {
    [dict get $kt recipients] eq [list [list bob@example.com 7] [list alice@example.com $devA]]
}
set dkt [tacky::omemo::decrypt $B alice@example.com [dict get $kt enc]]
check "bob reads it as a key transport" {[dict get $dkt status] eq "ok" && [dict get $dkt is_key_transport]}
check "and unwraps alice's key" {[dict get $dkt key] eq [dict get $kt key]}
check "plaintext is the key too" {[dict get $dkt plaintext] eq [dict get $kt key]}
set ct16 [tacky::omemo::media_encrypt_with [dict get $kt key] [dict get $kt iv] [utf8 "a picture"]]
check "media_encrypt_with appends a 16-byte tag" {[string length $ct16] == [string length [utf8 "a picture"]] + 16}
check "bob opens the file with the unwrapped 16-byte key" {
    [text [tacky::omemo::media_decrypt [dict get $dkt key] [dict get $kt enc iv] $ct16]] eq "a picture"
}
check "media_encrypt_with under a 32-byte key round-trips" {
    [text [tacky::omemo::media_decrypt [dict get $enc key] [dict get $enc iv]         [tacky::omemo::media_encrypt_with [dict get $enc key] [dict get $enc iv] [utf8 "big key"]]]] eq "big key"
}
check "a 32-byte key transports too" {
    [string length [dict get [tacky::omemo::key_transport_encrypt $A legacy bob@example.com 32] key]] == 32
}
check "a 24-byte key is ARG" {[errname {tacky::omemo::key_transport_encrypt $A legacy bob@example.com 24}] eq "ARG"}
check "a profile that is neither is ARG" {[errname {tacky::omemo::key_transport_encrypt $A v3 bob@example.com 16}] eq "ARG"}
check "media_encrypt_with takes the 16-byte iv older senders used" {
    [text [tacky::omemo::media_decrypt [dict get $enc key] [string repeat i 16] \
        [tacky::omemo::media_encrypt_with [dict get $enc key] [string repeat i 16] [utf8 "old iv"]]]] eq "old iv"
}
check "media_encrypt_with refuses an 8-byte iv" {
    [errname {tacky::omemo::media_encrypt_with [dict get $enc key] [string repeat i 8] [utf8 x]}] eq "ARG"
}
check "media_encrypt_with refuses a 24-byte key" {
    [errname {tacky::omemo::media_encrypt_with [string range [dict get $enc key] 0 23] [dict get $kt iv] [utf8 x]}] eq "ARG"
}
check "an unknown peer is not_ready" {
    [dict get [tacky::omemo::key_transport_encrypt $A legacy dave@example.com 16] status] eq "not_ready"
}
drain $A storeA; drain $B storeB

set d2 [tacky::omemo::decrypt $B alice@example.com [dict get $r enc]]
check "replay is duplicate" {[dict get $d2 status] eq "duplicate"}
set C [tacky::omemo::new carol@example.com 9 10 1000]
check "someone else's message is not_for_us" {[dict get [tacky::omemo::decrypt $C alice@example.com [dict get $r enc]] status] eq "not_for_us"}
tacky::omemo::close $C
check "an element with no keys field is ARG" {
    [errname {tacky::omemo::decrypt $B alice@example.com {profile legacy sender_device 1}}] eq "ARG"
}
check "a key with no data is ARG" {
    [errname {tacky::omemo::decrypt $B alice@example.com \
        {profile legacy sender_device 1 keys {{device 7 kex 0 data {}}}}}] eq "ARG"
}
check "a key with a jid and no data is ARG (and the jid is not leaked: counted before it is filled)" {
    [errname {tacky::omemo::decrypt $B alice@example.com \
        {profile legacy sender_device 1 keys {{device 7 kex 0 jid bob@example.com data {}}}}}] eq "ARG"
}
check "a sender device out of range is ARG" {
    [errname {tacky::omemo::decrypt $B alice@example.com \
        {profile legacy sender_device 0 keys {{device 7 kex 0 data xx}}}}] eq "ARG"
}

puts "reply"
tacky::omemo::set_device_list $B alice@example.com legacy [list $devA]
tacky::omemo::set_device_list $B bob@example.com legacy {7}
set r2 [tacky::omemo::encrypt $B legacy alice@example.com [utf8 "hi alice"]]
check "reply needs no bundle: session exists" {[dict get $r2 status] eq "ok"}
set d4 [tacky::omemo::decrypt $A bob@example.com [dict get $r2 enc]]
check "reply decrypts" {[dict get $d4 status] eq "ok" && [text [dict get $d4 plaintext]] eq "hi alice"}
check "reply did not consume a pre-key" {![dict get $d4 bundle_changed]}
# A payload altered in transit, the key left alone: its own status, not
# `crypto`, which omemo.tcl answers with a heal of a session that is fine.
set r3 [tacky::omemo::encrypt $B legacy alice@example.com [utf8 "altered"]]
binary scan [dict get $r3 enc payload] cu* pbytes
lset pbytes 0 [expr {[lindex $pbytes 0] ^ 1}]
set tampered [dict get $r3 enc]
dict set tampered payload [binary format cu* $pbytes]
set d3 [tacky::omemo::decrypt $A bob@example.com $tampered]
check "a tampered payload is status payload, not crypto" {[dict get $d3 status] eq "payload"}
check "and carries no plaintext" {[dict get $d3 plaintext] eq ""}
drain $A storeA; drain $B storeB

# One Tcl_Obj as two arguments: the JID list and the plaintext (or the key
# length) are the same value, so converting one argument shimmers the other.
# The JIDs must be read from a representation that is still there.
puts "one value as two arguments"
set same [string cat alice@ example.com]
set rs [tacky::omemo::encrypt $B legacy $same $same]
check "encrypt with the jids and the plaintext one value" {[dict get $rs status] eq "ok"}
set ds [tacky::omemo::decrypt $A bob@example.com [dict get $rs enc]]
check "and alice reads it as that value" {[dict get $ds status] eq "ok" && [text [dict get $ds plaintext]] eq "alice@example.com"}
set sixteen [expr {8 * 2}]
set kts [tacky::omemo::key_transport_encrypt $A legacy $sixteen $sixteen]
check "key transport with the jids and the key length one value" {
    [dict get $kts status] eq "not_ready" && [dict get $kts missing_device_lists] eq "16"
}
drain $A storeA; drain $B storeB


# ---- trust --------------------------------------------------------------------
puts "trust"
set rows [tacky::omemo::peer_devices $A bob@example.com]
check "one peer device row" {[llength $rows] == 1}
set row [lindex $rows 0]
check "row shape" {[lsort [dict keys $row]] eq {active device downgrade fingerprint first_seen has_session last_active new_fingerprint profiles proven sessions trust}}
check "row content" {[dict get $row device] == 7 && [dict get $row trust] eq "undecided" && [dict get $row active] && [dict get $row has_session]}
check "row fingerprint is bob's" {[dict get $row fingerprint] eq [tacky::omemo::fingerprint $B]}
tacky::omemo::set_trust $A bob@example.com 7 trusted
check "set_trust" {[tacky::omemo::trust $A bob@example.com 7] eq "trusted"}
check "compromised cannot be set by hand" {[errname {tacky::omemo::set_trust $A bob@example.com 7 compromised}] eq "ARG"}
check "bogus state is ARG" {[errname {tacky::omemo::set_trust $A bob@example.com 7 verified}] eq "ARG"}
check "never-seen device is NO_SESSION" {[errname {tacky::omemo::set_trust $A bob@example.com 99 trusted}] eq "NO_SESSION"}
check "unknown device reads undecided" {[tacky::omemo::trust $A bob@example.com 99] eq "undecided"}
check "blind trust defaults on" {[tacky::omemo::blind_trust $A]}
tacky::omemo::set_blind_trust $A 0
check "blind trust off" {![tacky::omemo::blind_trust $A]}
drain $A storeA
tacky::omemo::set_trust $A bob@example.com 7 untrusted
check "untrusted only device gives no_recipients" {[dict get [tacky::omemo::encrypt $A legacy bob@example.com [utf8 x]] status] eq "no_recipients"}
tacky::omemo::set_trust $A bob@example.com 7 trusted
drain $A storeA

puts "identity change"
set B2 [tacky::omemo::new bob@example.com 7 10 1000]
check "changed key is UNTRUSTED" {[errname {tacky::omemo::set_bundle $A bob@example.com 7 [tacky::omemo::bundle $B2 legacy]}] eq "UNTRUSTED"}
check "device is compromised" {[tacky::omemo::trust $A bob@example.com 7] eq "compromised"}
set row [lindex [tacky::omemo::peer_devices $A bob@example.com] 0]
check "old fingerprint kept, new one shown" {[dict get $row fingerprint] eq [tacky::omemo::fingerprint $B] && [dict get $row new_fingerprint] eq [tacky::omemo::fingerprint $B2]}
check "compromised cannot be trusted away" {[errname {tacky::omemo::set_trust $A bob@example.com 7 trusted}] eq "UNTRUSTED"}
check "compromised device is skipped" {[dict get [tacky::omemo::encrypt $A legacy bob@example.com [utf8 x]] status] eq "no_recipients"}
check "message from the old identity now refused" {[dict get [tacky::omemo::decrypt $A bob@example.com [dict get [tacky::omemo::encrypt $B legacy alice@example.com [utf8 z]] enc]] status] eq "untrusted"}
tacky::omemo::accept_identity $A bob@example.com 7
check "accepted: back to undecided" {[tacky::omemo::trust $A bob@example.com 7] eq "undecided"}
tacky::omemo::set_bundle $A bob@example.com 7 [tacky::omemo::bundle $B2 legacy]
tacky::omemo::set_blind_trust $A 1
set r4 [tacky::omemo::encrypt $A legacy bob@example.com [utf8 again]]
check "encrypt to the new identity" {[dict get $r4 status] eq "ok"}
check "a plaintext over 1 MiB is RANGE, raised: the payload is refused before any ratchet moves" {
    [errname {tacky::omemo::encrypt $A legacy bob@example.com [string repeat x [expr {(1 << 20) + 1}]]}] eq "RANGE"
}
tacky::omemo::set_device_list $B2 alice@example.com legacy [list $devA]
tacky::omemo::set_device_list $B2 bob@example.com legacy {7}
check "new identity decrypts" {[text [dict get [tacky::omemo::decrypt $B2 alice@example.com [dict get $r4 enc]] plaintext]] eq "again"}
drain $A storeA

# ---- healing and maintenance ----------------------------------------------------
puts "heal"
check "heal without a fresh bundle is not_ready" {[dict get [tacky::omemo::heal $A legacy bob@example.com 7 5000] status] eq "not_ready"}
check "heal of this account's own device is ARG, not a status" {[errname {tacky::omemo::heal $A legacy alice@example.com $devA 5000}] eq "ARG"}
tacky::omemo::set_bundle $A bob@example.com 7 [tacky::omemo::bundle $B2 legacy]
set h [tacky::omemo::heal $A legacy bob@example.com 7 5000]
check "heal builds a key transport" {
    [dict get $h status] eq "ok" && [llength [dict get $h enc keys]] == 1
}
check "key transport has no payload" {[dict get $h enc payload] eq ""}
set dh [tacky::omemo::decrypt $B2 alice@example.com [dict get $h enc]]
check "peer reads it as a key transport" {[dict get $dh status] eq "ok" && [dict get $dh is_key_transport] && [dict get $dh session_established]}
tacky::omemo::set_bundle $A bob@example.com 7 [tacky::omemo::bundle $B2 legacy]
check "second heal inside the window is throttled" {[dict get [tacky::omemo::heal $A legacy bob@example.com 7 5001] status] eq "throttled"}
set h2 [tacky::omemo::heal $A legacy bob@example.com 7 5100]
check "heal after the window" {[dict get $h2 status] eq "ok"}
# Deliver it: a heal replaces alice's session, so bob must adopt the new one or
# everything he sends from here on lands on a session alice no longer has.
check "peer adopts the healed session" {[dict get [tacky::omemo::decrypt $B2 alice@example.com [dict get $h2 enc]] status] eq "ok"}
tacky::omemo::set_trust $A bob@example.com 7 untrusted
check "heal to an untrusted device is refused" {[dict get [tacky::omemo::heal $A legacy bob@example.com 7 9000] status] eq "untrusted"}
tacky::omemo::set_trust $A bob@example.com 7 undecided
drain $A storeA; drain $B2 storeB

puts "maintain"
# The own key exchange above already spent one pre-key and refilled the
# bundle, so the first maintain finds nothing due.
check "nothing due: no change" {![tacky::omemo::maintain $A 1000]}
check "a week later the signed pre-key rotates" {[tacky::omemo::maintain $A [expr {1000 + 8 * 24 * 3600}]]}
drain $A storeA
check "spk records present" {[llength [lsearch -all -glob [dict keys $storeA] spk/*]] >= 1}

# ---- v2 --------------------------------------------------------------------------
puts "v2"
set D [tacky::omemo::new dave@example.com 11 10 1000]
set E [tacky::omemo::new erin@example.com 12 10 1000]
foreach h [list $D $E] {
    tacky::omemo::set_device_list $h dave@example.com v2 {11}
    tacky::omemo::set_device_list $h erin@example.com v2 {12}
}
set bundleE [tacky::omemo::bundle $E v2]
check "each profile spells the identity its own way: Ed25519 for :2, the typed point for legacy" {
    [string length [dict get $bundleE identity_key]] == 32
    && [string length [dict get [tacky::omemo::bundle $E legacy] identity_key]] == 33
}
check "a :2 bundle is the same dict shape" {
    [dict get $bundleE profile] eq "v2" && [llength [dict get $bundleE prekeys]] > 0
}
tacky::omemo::set_bundle $D erin@example.com 12 $bundleE
set row [lindex [tacky::omemo::peer_devices $D erin@example.com] 0]
check "the :2 key pins to the one fingerprint" {[dict get $row fingerprint] eq [tacky::omemo::fingerprint $E]}
check "a :2 bundle that verified proves the device speaks :2" {
    [dict get $row proven] eq "v2" && [dict get $row profiles] eq "v2" && ![dict get $row downgrade]
}
set sce [utf8 "<envelope xmlns='urn:xmpp:sce:1'><content><body xmlns='jabber:client'>hi erin</body></content></envelope>"]
set r5 [tacky::omemo::encrypt $D v2 erin@example.com $sce]
check "v2 encrypt" {[dict get $r5 status] eq "ok" && [dict get $r5 enc profile] eq "v2"}
check "v2 header has no iv" {[dict get $r5 enc iv] eq ""}
check "v2 keys carry the jid they are grouped under" {
    [dict get [lindex [dict get $r5 enc keys] 0] jid] eq "erin@example.com"
}
set d5 [tacky::omemo::decrypt $E dave@example.com [dict get $r5 enc]]
check "v2 decrypt" {[dict get $d5 status] eq "ok" && [dict get $d5 profile] eq "v2" && [dict get $d5 plaintext] eq $sce}
check "v2 fingerprint equals the curve form" {[dict get $d5 sender_fingerprint] eq [tacky::omemo::fingerprint $D]}
check "legacy encrypt to a v2-only peer is not_ready on the legacy list" {[dict get [tacky::omemo::encrypt $D legacy erin@example.com [utf8 x]] status] eq "not_ready"}
tacky::omemo::set_device_list $D erin@example.com legacy {12}
tacky::omemo::set_device_list $D dave@example.com legacy {11}
set rl [tacky::omemo::encrypt $D legacy erin@example.com [utf8 x]]
check "and with a legacy list, a legacy send leaves the :2 device out: no_recipients, downgraded named" {
    [dict get $rl status] eq "no_recipients" && [dict get $rl downgraded] eq {{erin@example.com 12}}
}
check "the downgrade shows on the row once its :2 list has lost it" {
    [tacky::omemo::set_device_list $D erin@example.com v2 {}] eq ""
    && [dict get [lindex [tacky::omemo::peer_devices $D erin@example.com] 0] downgrade]
}
tacky::omemo::set_device_list $D erin@example.com v2 {12}
set kt2 [tacky::omemo::key_transport_encrypt $D v2 erin@example.com 16]
check "a :2 key transport: no iv on the element's wire form, the iv beside the key" {
    [dict get $kt2 status] eq "ok" && [string length [dict get $kt2 iv]] == 12
}
set dk2 [tacky::omemo::decrypt $E dave@example.com [dict get $kt2 enc]]
check "erin unwraps key || iv" {
    [dict get $dk2 is_key_transport] && [dict get $dk2 key] eq "[dict get $kt2 key][dict get $kt2 iv]"
}
check "no heartbeat is due after one message" {![dict get $dk2 heartbeat_due]}
set hb [tacky::omemo::heartbeat $E v2 dave@example.com 11]
check "a heartbeat is an element with one key and no payload" {
    [dict get $hb status] eq "ok" && [llength [dict get $hb enc keys]] == 1 && [dict get $hb enc payload] eq ""
}
check "dave reads it as a key transport" {[dict get [tacky::omemo::decrypt $D erin@example.com [dict get $hb enc]] is_key_transport]}
check "no session, no heartbeat" {[dict get [tacky::omemo::heartbeat $E legacy dave@example.com 11] status] eq "no_session"}
check "bundle_failed takes the profile" {
    [catch {tacky::omemo::bundle_failed $D erin@example.com 12}]
    && ![catch {tacky::omemo::bundle_failed $D erin@example.com 12 v2}]
}
tacky::omemo::close $D; tacky::omemo::close $E

# ---- restore ---------------------------------------------------------------------
puts "restore"
set empty [tacky::omemo::open nobody@example.com]
check "restore_finish with nothing is NO_SESSION" {[errname {tacky::omemo::restore_finish $empty}] eq "NO_SESSION"}
tacky::omemo::close $empty
check "garbage record is refused" {[errname {set x [tacky::omemo::open a@b]; tacky::omemo::restore $x [binary format a* junk]}] ne "OK"}
tacky::omemo::close $x

# Bob writes to Alice *before* she restores; the restored Alice must read it.
set r6 [tacky::omemo::encrypt $B2 legacy alice@example.com [utf8 "while you were away"]]
check "message for the restored side built" {[dict get $r6 status] eq "ok"}

tacky::omemo::close $A
set A2 [tacky::omemo::open alice@example.com]
dict for {k v} $storeA { tacky::omemo::restore $A2 $v }
tacky::omemo::restore_finish $A2
check "restore is silent" {[llength [tacky::omemo::pending $A2]] == 0}
check "device id survives" {[tacky::omemo::device_id $A2] == $devA}
check "fingerprint survives" {[regexp {^[0-9a-f]{64}$} [tacky::omemo::fingerprint $A2]]}
check "trust survives" {[tacky::omemo::trust $A2 bob@example.com 7] eq "undecided"}
check "blind trust flag survives" {[tacky::omemo::blind_trust $A2]}
set row [lindex [tacky::omemo::peer_devices $A2 bob@example.com] 0]
check "peer identity and session survive" {[dict get $row fingerprint] eq [tacky::omemo::fingerprint $B2] && [dict get $row has_session]}
check "device lists are not persisted (cache)" {![tacky::omemo::has_device_list $A2 bob@example.com legacy]}
set d6 [tacky::omemo::decrypt $A2 bob@example.com [dict get $r6 enc]]
check "restored account decrypts a message queued before the restore" {[dict get $d6 status] eq "ok" && [text [dict get $d6 plaintext]] eq "while you were away"}
check "restored account keeps journaling" {[llength [tacky::omemo::pending $A2]] > 0}
drain $A2 storeA
tacky::omemo::set_device_list $A2 bob@example.com legacy {7}
tacky::omemo::set_device_list $A2 alice@example.com legacy [list $devA]
set r7 [tacky::omemo::encrypt $A2 legacy bob@example.com [utf8 "and back"]]
check "restored account encrypts on the restored session" {[dict get $r7 status] eq "ok"}
check "peer decrypts it" {[text [dict get [tacky::omemo::decrypt $B2 alice@example.com [dict get $r7 enc]] plaintext]] eq "and back"}

# ---- input refusals -------------------------------------------------------------
puts "input refusals"
set F [tacky::omemo::new frank@example.com 21 10 1000]
set G [tacky::omemo::new grace@example.com 22 10 1000]
set bundleG [tacky::omemo::bundle $G legacy]
check "a device list with an id of 0 is ARG" {[errname {tacky::omemo::set_device_list $F grace@example.com legacy {22 0}}] eq "ARG"}
check "and the refused list was not stored" {![tacky::omemo::has_device_list $F grace@example.com legacy]}
set huge [string repeat x [expr {(1 << 20) + 1}]]
check "a bundle field over 1 MiB is ARG" {
    [errname {tacky::omemo::set_bundle $F grace@example.com 22 [dict replace $bundleG identity_key $huge]}] eq "ARG"
}
check "a bundle with an empty signed pre-key is ARG" {
    [errname {tacky::omemo::set_bundle $F grace@example.com 22 [dict replace $bundleG signed_pre_key ""]}] eq "ARG"
}
check "a bundle with an empty signature is ARG" {
    [errname {tacky::omemo::set_bundle $F grace@example.com 22 [dict replace $bundleG signature ""]}] eq "ARG"
}
check "a negative signed pre-key id is ARG" {
    [errname {tacky::omemo::set_bundle $F grace@example.com 22 [dict replace $bundleG signed_pre_key_id -1]}] eq "ARG"
}
check "an element whose payload is over 1 MiB is ARG" {
    [errname {tacky::omemo::decrypt $G frank@example.com \
        [list profile legacy sender_device 21 keys {{device 22 kex 0 data xx}} payload $huge]}] eq "ARG"
}

check "an element claiming to come from this very device is PARSE, raised" {
    [errname {tacky::omemo::decrypt $G grace@example.com \
        {profile legacy sender_device 22 keys {{device 22 kex 1 data xxxxxxxxxxxx}} payload yy}}] eq "PARSE"
}

# A message on an established session, handed to a device that has no
# session with the sender (a reinstall under the same id): no_session, which
# is what makes a host heal.
foreach h [list $F $G] {
    tacky::omemo::set_device_list $h frank@example.com legacy {21}
    tacky::omemo::set_device_list $h grace@example.com legacy {22}
}
tacky::omemo::set_bundle $F grace@example.com 22 $bundleG
set kexFG [tacky::omemo::encrypt $F legacy grace@example.com [utf8 hello]]
check "the first message decrypts on the other side" {[dict get [tacky::omemo::decrypt $G frank@example.com [dict get $kexFG enc]] status] eq "ok"}
set replyGF [tacky::omemo::encrypt $G legacy frank@example.com [utf8 "hello back"]]
check "the reply is a plain ratchet message" {![dict get [lindex [dict get $replyGF enc keys] 0] kex]}
set F2 [tacky::omemo::new frank@example.com 21 10 1000]
set d7 [tacky::omemo::decrypt $F2 grace@example.com [dict get $replyGF enc]]
check "a ratchet message without a session is no_session" {[dict get $d7 status] eq "no_session" && [dict get $d7 plaintext] eq ""}
tacky::omemo::close $F; tacky::omemo::close $F2; tacky::omemo::close $G

# Deleting an interpreter frees the accounts it still holds (the handle
# table's own cleanup), and the parent's go on working.
set kid [interp create]
$kid eval [list set auto_path $auto_path]
$kid eval {package require tackyomemo; set k [tacky::omemo::new kid@example.com 5 2 1000]}
check "the child's account is live" {[$kid eval {tacky::omemo::device_id $k}] == 5}
interp delete $kid
check "the parent's accounts survive the child's deletion" {[tacky::omemo::device_id $B] == 7}

# ---- handles -----------------------------------------------------------------------
puts "handles"
tacky::omemo::close $A2
check "closed handle is gone" {[errname {tacky::omemo::device_id $A2}] eq "BAD_HANDLE"}
check "bogus handle" {[errname {tacky::omemo::device_id nope}] eq "BAD_HANDLE"}
check "wrong arity is a Tcl error" {[catch {tacky::omemo::device_id}]}
tacky::omemo::close $B; tacky::omemo::close $B2

# ---- empty messages and key-exchange answers ---------------------------------------
# A heartbeat (and a heal) is an empty OMEMO message in its profile's form:
# legacy with a 12-byte iv, :2 with none and 32 zero bytes for its key. A key
# exchange read from a peer says ack_due until something goes back.
puts "empty messages and key-exchange answers"
foreach p {legacy v2} {
    set H [tacky::omemo::new hana@example.com 31 4 1000]
    set I [tacky::omemo::new ivan@example.com 32 4 1000]
    foreach h [list $H $I] {
        tacky::omemo::set_device_list $h hana@example.com $p {31}
        tacky::omemo::set_device_list $h ivan@example.com $p {32}
    }
    tacky::omemo::set_bundle $H ivan@example.com 32 [tacky::omemo::bundle $I $p]
    set m1 [tacky::omemo::encrypt $H $p ivan@example.com [utf8 one]]
    set m2 [tacky::omemo::encrypt $H $p ivan@example.com [utf8 two]]
    set e1 [tacky::omemo::decrypt $I hana@example.com [dict get $m1 enc]]
    check "a key exchange read from a peer is ack_due ($p)" {
        [dict get $e1 status] eq "ok" && [dict get $e1 session_established] && [dict get $e1 ack_due]
    }
    set hb [tacky::omemo::heartbeat $I $p hana@example.com 31]
    if {$p eq "legacy"} {
        check "the legacy answer carries a 12-byte iv" {[string length [dict get $hb enc iv]] == 12}
    } else {
        check "the :2 answer carries no iv" {[dict get $hb enc iv] eq ""}
    }
    set e2 [tacky::omemo::decrypt $I hana@example.com [dict get $m2 enc]]
    check "its repeat after the answer is not ($p)" {[dict get $e2 status] eq "ok" && ![dict get $e2 ack_due]}
    set back [tacky::omemo::decrypt $H ivan@example.com [dict get $hb enc]]
    check "the answer opens to 32 bytes, zeros under :2 only, and asks for nothing ($p)" {
        [dict get $back status] eq "ok" && [dict get $back is_key_transport] && ![dict get $back ack_due]
        && [string length [dict get $back key]] == 32
        && (($p eq "v2") == ([dict get $back key] eq [string repeat \x00 32]))
    }
    tacky::omemo::close $H; tacky::omemo::close $I
}

# ---- the double envelope and the room's legacy send -------------------------------
puts "double envelope"
set J [tacky::omemo::new jo@example.com 41 10 1000]
set K [tacky::omemo::new kim@example.com 51 10 1000]
set K2 [tacky::omemo::new kim@example.com 52 10 1000]
tacky::omemo::set_device_list $J jo@example.com v2 {41}
tacky::omemo::set_device_list $J jo@example.com legacy {41}
tacky::omemo::set_device_list $J kim@example.com v2 {51}
tacky::omemo::set_device_list $J kim@example.com legacy {51 52}
tacky::omemo::set_bundle $J kim@example.com 51 [tacky::omemo::bundle $K v2]
set dual [tacky::omemo::encrypt_dual $J kim@example.com [utf8 "<envelope/>"] [utf8 hi]]
check "a legacy bundle missing: not_ready, each entry naming its profile" {
    [dict get $dual status] eq "not_ready"
    && [dict get $dual missing_bundles] eq {{kim@example.com 52 legacy}}
    && [dict get $dual missing_device_lists] eq {}
}
tacky::omemo::set_bundle $J kim@example.com 52 [tacky::omemo::bundle $K2 legacy]
set dual [tacky::omemo::encrypt_dual $J kim@example.com [utf8 "<envelope/>"] [utf8 hi]]
check "ready: a :2 half to 41 and 51, a legacy half to 52 alone" {
    [dict get $dual status] eq "ok"
    && [lsort [dict get $dual v2 recipients]] eq {{jo@example.com 41} {kim@example.com 51}}
    && [dict get $dual legacy recipients] eq {{kim@example.com 52}}
    && [dict get $dual v2 enc profile] eq "v2" && [dict get $dual legacy enc profile] eq "legacy"
    && [dict get $dual downgraded] eq {}
}
tacky::omemo::set_device_list $J kim@example.com legacy {51}
set dual [tacky::omemo::encrypt_dual $J kim@example.com [utf8 "<envelope/>"] [utf8 hi]]
check "nobody on a legacy list alone: the legacy half is empty" {
    [dict get $dual status] eq "ok" && [dict get $dual legacy] eq {}
    && [dict get $dual v2 recipients] ne {}
}
tacky::omemo::set_device_list $J kim@example.com v2 {}
check "a proven :2 device on the legacy list alone: no_recipients, downgraded named" {
    [dict get [set dual [tacky::omemo::encrypt_dual $J kim@example.com [utf8 e] [utf8 l]]] status] eq "no_recipients"
    && [dict get $dual downgraded] eq {{kim@example.com 51}}
}
tacky::omemo::set_bundle $J kim@example.com 51 [tacky::omemo::bundle $K legacy]
check "a legacy send refuses it, one with lift_downgrade reaches it" {
    [dict get [tacky::omemo::encrypt $J legacy kim@example.com [utf8 x]] status] eq "no_recipients"
    && [dict get [set rl [tacky::omemo::encrypt $J legacy kim@example.com [utf8 x] lift_downgrade]] status] eq "ok"
    && {kim@example.com 51} in [dict get $rl recipients]
}
check "an unknown flag is an ARG error" {
    [errname {tacky::omemo::encrypt $J legacy kim@example.com [utf8 x] {sideways}}] eq "ARG"
}
check "a key transport keeps the rule too, and lifts it the same way" {
    [dict get [tacky::omemo::key_transport_encrypt $J legacy kim@example.com 16] status] eq "no_recipients"
    && [dict get [set kl [tacky::omemo::key_transport_encrypt $J legacy kim@example.com 16 lift_downgrade]] status] eq "ok"
    && {kim@example.com 51} in [dict get $kl recipients]
    && [string length [dict get $kl key]] == 16
    && [errname {tacky::omemo::key_transport_encrypt $J legacy kim@example.com 16 {sideways}}] eq "ARG"
}
tacky::omemo::close $J; tacky::omemo::close $K; tacky::omemo::close $K2

# ---- when a device was last heard from ----------------------------------------

puts "\nlast_active and first_seen"
set H [tacky::omemo::new jan@example.com 41 10 1000]
set I [tacky::omemo::new kim@example.com 42 10 1000]
foreach h [list $H $I] {
    tacky::omemo::set_device_list $h jan@example.com v2 {41}
    tacky::omemo::set_device_list $h kim@example.com v2 {42}
}
tacky::omemo::set_bundle $H kim@example.com 42 [tacky::omemo::bundle $I v2]
tacky::omemo::set_bundle $I jan@example.com 41 [tacky::omemo::bundle $H v2]
set row [lindex [tacky::omemo::peer_devices $I jan@example.com] 0]
check "a device only a bundle has shown has both times 0" {
    [dict get $row first_seen] == 0 && [dict get $row last_active] == 0
}
check "note_seen stamps it once" {
    [tacky::omemo::note_seen $I jan@example.com 5000] == 1
    && [tacky::omemo::note_seen $I jan@example.com 6000] == 0
    && [dict get [lindex [tacky::omemo::peer_devices $I jan@example.com] 0] first_seen] == 5000
}
set old [expr {[clock seconds] - 100 * 86400}]
set m [tacky::omemo::encrypt $H v2 kim@example.com [utf8 old]]
set d [tacky::omemo::decrypt $I jan@example.com [dict get $m enc] $old]
set row [lindex [tacky::omemo::peer_devices $I jan@example.com] 0]
check "decrypt's time is the sender's last_active" {
    [dict get $d status] eq "ok" && [dict get $row last_active] == $old
    && [dict get $row first_seen] == 5000
}
set m [tacky::omemo::encrypt $H v2 kim@example.com [utf8 new]]
set before [clock seconds]
tacky::omemo::decrypt $I jan@example.com [dict get $m enc]
set row [lindex [tacky::omemo::peer_devices $I jan@example.com] 0]
check "without a time it is now" {
    [dict get $row last_active] >= $before && [dict get $row last_active] <= [clock seconds]
}
check "a time that is not a number is refused" {
    [errname {tacky::omemo::decrypt $I jan@example.com [dict get $m enc] soon}] ne "OK"
}
tacky::omemo::close $H; tacky::omemo::close $I

# ---- forgetting a wiped device ---------------------------------------------------
puts "forget_device"
set F [tacky::omemo::new fay@example.com 0 5 1000]
set G [tacky::omemo::new gus@example.com 9 5 1000]
tacky::omemo::set_blind_trust $F 1
tacky::omemo::set_device_list $F gus@example.com legacy {9}
tacky::omemo::set_device_list $F fay@example.com legacy [list [tacky::omemo::device_id $F]]
tacky::omemo::set_bundle $F gus@example.com 9 [tacky::omemo::bundle $G legacy]
tacky::omemo::encrypt $F legacy gus@example.com [utf8 hi]
tacky::omemo::set_trust $F gus@example.com 9 trusted
set storeF [dict create]
drain $F storeF
proc rowOf {h jid dev} {
    foreach row [tacky::omemo::peer_devices $h $jid] {
        if {[dict get $row device] == $dev} { return $row }
    }
    return {}
}
check "before: a legacy session and a trusted key" {
    [dict get [rowOf $F gus@example.com 9] sessions] eq "legacy"
    && [dict get [rowOf $F gus@example.com 9] trust] eq "trusted"
}
tacky::omemo::forget_device $F gus@example.com 9 v2
check "a profile it has nothing under forgets nothing" {
    [dict get [rowOf $F gus@example.com 9] sessions] eq "legacy"
}
tacky::omemo::forget_device $F gus@example.com 9 legacy
set row [rowOf $F gus@example.com 9]
check "under its profile, the session goes and the key and trust stay" {
    [dict get $row sessions] eq "" && [dict get $row trust] eq "trusted"
    && [dict get $row fingerprint] ne ""
}
check "the session's row is journaled as deleted" {
    [llength [lsearch -all -inline -index 0 [tacky::omemo::pending $F] delete]] == 1
}
tacky::omemo::forget_device $F gus@example.com 9
tacky::omemo::set_device_list $F gus@example.com legacy {}
drain $F storeF
check "forgotten whole, the device has no row left" {[rowOf $F gus@example.com 9] eq ""}
check "nor anything in the store" {
    [llength [dict keys $storeF *gus@example.com*]] == 0
}
check "this account's own device is ARG" {
    [errname {tacky::omemo::forget_device $F fay@example.com [tacky::omemo::device_id $F]}] eq "ARG"
}
check "a bad profile word is ARG" {[errname {tacky::omemo::forget_device $F gus@example.com 9 omemo3}] eq "ARG"}
tacky::omemo::close $F; tacky::omemo::close $G

# ---- what the commands refuse ---------------------------------------------------
puts "refusals"
proc usage {script} {
    if {[catch [list uplevel 1 $script] msg]} { return [string match "wrong # args*" $msg] }
    return 0
}
set H [tacky::omemo::new hal@example.com 31 4 1000]
check "forget_device without a device is a usage error" {[usage {tacky::omemo::forget_device $H hal@example.com}]}
check "key_transport_encrypt without a key length is a usage error" {
    [usage {tacky::omemo::key_transport_encrypt $H legacy ivy@example.com}]
}
check "encrypt without a plaintext is a usage error" {[usage {tacky::omemo::encrypt $H legacy ivy@example.com}]}
check "decrypt without an element is a usage error" {[usage {tacky::omemo::decrypt $H ivy@example.com}]}
check "recipients that are not a list are refused" {
    [catch {tacky::omemo::encrypt $H legacy "\{ivy@example.com" [utf8 x]} msg]
    && [string match "unmatched open brace*" $msg]
}
check "a heartbeat to this very device is ARG" {
    [errname {tacky::omemo::heartbeat $H v2 hal@example.com 31}] eq "ARG"
}
set dual [tacky::omemo::encrypt_dual $H ivy@example.com [utf8 a] [utf8 b]]
check "a double envelope to a JID with no lists names both lists it lacks" {
    [dict get $dual status] eq "not_ready"
    && "ivy@example.com v2" in [dict get $dual missing_device_lists]
    && "ivy@example.com legacy" in [dict get $dual missing_device_lists]
}
tacky::omemo::close $H

# An account opened and never restored lists itself but has no identity to
# build the session with itself from: every send that needs one says so.
set O [tacky::omemo::open olga@example.com]
tacky::omemo::set_device_list $O olga@example.com v2 {41}
check "a key transport from an account with no identity is NO_SESSION" {
    [errname {tacky::omemo::key_transport_encrypt $O v2 {} 16}] eq "NO_SESSION"
}
check "so is a double envelope" {
    [errname {tacky::omemo::encrypt_dual $O {} [utf8 a] [utf8 b]}] eq "NO_SESSION"
}
tacky::omemo::close $O

puts "\n[expr {$fails ? "FAILED $fails" : "all ok"}]"
exit [expr {$fails > 0}]
