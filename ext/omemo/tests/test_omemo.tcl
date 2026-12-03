# Test of the tackyomemo extension under tclsh 9: the ratchet of
# tacky-omemo through the Tcl commands alone. Plain asserts like
# the sibling suites. What the ratchet does with the bytes is the crate's
# own suites' business (tacky-omemo/tests); this one holds the
# glue: every command, what each converts, every refusal the ratchet makes
# from real input, and a whole conversation between two devices.
#
# Usage: tclsh9.0 test_omemo.tcl /path/to/_build/ext/omemo
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::omemo 0.2

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc errname {script} {
    if {[catch [list uplevel 1 $script] msg]} {
        if {[lindex $::errorCode 0] eq "TACKY"} { return [lindex $::errorCode 3] }
        return TCL
    }
    return OK
}
proc errmsg {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $msg }
    return ""
}
proc utf8 {s} { encoding convertto utf-8 $s }
proc flip {bytes} {
    # The last byte changed: a MAC, a tag or a signature that no longer holds.
    set last [expr {[string length $bytes] - 1}]
    binary scan [string index $bytes $last] cu b
    return [string range $bytes 0 end-1][binary format c [expr {$b ^ 1}]]
}

namespace import ::tacky::omemo::ratchet::*

# =============================================================================
puts "-- package and command surface"
check "package version" {[package present tacky::omemo] eq "0.2"}
# PQ-OMEMO2 (profile pq, test_omemo_pq.tcl) adds the ensemble pq and four
# store commands, in a build that has it.
set pq [expr {[llength [info commands ::tacky::omemo::ratchet::pq::*]] > 0}]
check "tacky::omemo::ratchet is an ensemble of six (seven with pq)" {[namespace ensemble exists ::tacky::omemo::ratchet] && [lsort [namespace eval ::tacky::omemo::ratchet {namespace export}]] eq [lsort [concat {fingerprint identity_convert payload session store verify} [expr {$pq ? "pq" : ""}]]]}
check "store has thirteen subcommands (seventeen with pq)" {[lsort [info commands ::tacky::omemo::ratchet::store::*]] eq [lsort [lmap c [concat {bundle forget_previous_signed_prekey free from_bytes hold_spent_prekeys identity new refill_prekeys rotate_signed_prekey sign spent_prekeys to_bytes wipe_spent_prekey} [expr {$pq ? {pq_identity refill_kem_prekeys rotate_kem_signed_prekey prune_kem_prekeys} : {}}]] {string cat ::tacky::omemo::ratchet::store:: $c}]]}
check "session has fifteen" {[lsort [info commands ::tacky::omemo::ratchet::session::*]] eq [lsort [lmap c {accept decrypt_key encrypt_key free from_bytes initiate lookahead prekey_identity prekey_lookahead profile remote_identity restart restart_pending to_bytes wants_heartbeat} {string cat ::tacky::omemo::ratchet::session:: $c}]]}
check "payload has two" {[lsort [info commands ::tacky::omemo::ratchet::payload::*]] eq {::tacky::omemo::ratchet::payload::open ::tacky::omemo::ratchet::payload::seal}}
check "the long names work" {[string length [::tacky::omemo::ratchet::fingerprint [string repeat \x09 32]]] == 64}

set arities {
    {store new x} {store from_bytes} {store to_bytes} {store free} {store identity}
    {store bundle} {store refill_prekeys} {store rotate_signed_prekey} {store sign x}
    {store forget_previous_signed_prekey} {session prekey_identity}
    {store hold_spent_prekeys x} {store hold_spent_prekeys x 1 2}
    {store spent_prekeys} {store spent_prekeys x y} {store wipe_spent_prekey x} {store wipe_spent_prekey x 1 2}
    {fingerprint} {verify a b}
    {session initiate x} {session accept x} {session encrypt_key a b} {session decrypt_key a b c}
    {session wants_heartbeat} {session remote_identity} {session to_bytes}
    {session from_bytes} {session free} {payload seal} {payload open a b}
    {session profile} {identity_convert x} {identity_convert x -from v2 -to}
    {store identity x -profile} {store bundle x -profile v2 y} {store sign x y -profile}
    {fingerprint x -profile} {verify a b c -profile} {session accept x y -profile}
    {session prekey_identity x -profile} {payload seal x -profile} {payload open a b c -profile}
}
set wrong {}
foreach call $arities {
    if {![string match {wrong # args*} [errmsg [list tacky::omemo::ratchet {*}$call]]]} { lappend wrong $call }
}
check "every command refuses a wrong number of arguments" {$wrong eq {}}

foreach call {
    {store to_bytes nope} {store free nope} {store identity nope} {store bundle nope}
    {store refill_prekeys nope} {store rotate_signed_prekey nope} {store sign nope x}
    {store forget_previous_signed_prekey nope} {store hold_spent_prekeys nope 1}
    {store spent_prekeys nope} {store wipe_spent_prekey nope 1}
    {session accept nope x} {session wants_heartbeat nope} {session remote_identity nope}
    {session to_bytes nope} {session free nope}
} { lappend names [errname [list tacky::omemo::ratchet {*}$call]] }
check "every handle argument refuses a name it does not have: BAD_HANDLE" {[lsort -unique $names] eq {BAD_HANDLE}}
catch {store identity nope}
check "errorcode is {TACKY tacky::omemo -1 BAD_HANDLE}" {$::errorCode eq {TACKY tacky::omemo -1 BAD_HANDLE}}

# =============================================================================
puts "-- the store"
set alice [store new]
set bob [store new]
check "a store handle is a plain word" {[string match ratchetstore* $alice] && [llength $alice] == 1}
set ika [store identity $alice]
check "identity: 32 raw bytes" {[string length $ika] == 32}
check "two stores, two identities" {$ika ne [store identity $bob]}
check "fingerprint: the key in lowercase hex" {[fingerprint $ika] eq [binary encode hex $ika]}
check "a fingerprint of a key that is not 32 bytes is ENCODING" {[errname {fingerprint [string repeat x 31]}] eq "ENCODING"}
check "and says why" {[errmsg {fingerprint x}] eq "an identity key must be 32 bytes, not 1"}
check "a value that is not bytes is Tcl's error" {[errname {fingerprint [string repeat \u0100 32]}] eq "TCL"}

set b [store bundle $alice]
check "bundle: identity, signed_prekey, prekeys" {[lsort [dict keys $b]] eq {identity prekeys signed_prekey}}
check "bundle's identity is the store's" {[dict get $b identity] eq $ika}
set spk [dict get $b signed_prekey]
check "signed_prekey: id, a 32-byte key, a 64-byte signature" {[string is integer -strict [dict get $spk id]] && [string length [dict get $spk key]] == 32 && [string length [dict get $spk signature]] == 64}
set ids [lmap p [dict get $b prekeys] {dict get $p id}]
check "a hundred pre-keys, distinct ids, none 0" {[llength $ids] == 100 && [llength [lsort -unique $ids]] == 100 && 0 ni $ids}
check "each pre-key {id N key KEY}" {[lsort [dict keys [lindex [dict get $b prekeys] 0]]] eq {id key} && [string length [dict get [lindex [dict get $b prekeys] 0] key]] == 32}
check "refill at a hundred makes none" {[store refill_prekeys $alice] == 0}

set bytes [store to_bytes $alice]
set again [store from_bytes $bytes]
check "to_bytes and from_bytes: the same store" {[store bundle $again] eq $b && [store to_bytes $again] eq $bytes}
store free $again
check "free, then the handle is gone" {[errname {store identity $again}] eq "BAD_HANDLE"}
check "and free twice is BAD_HANDLE" {[errname {store free $again}] eq "BAD_HANDLE"}
check "a record that is not a store is ENCODING" {[errname {store from_bytes \xff\x01}] eq "ENCODING"}
check "nor is the empty one" {[errname {store from_bytes {}}] eq "ENCODING"}
catch {store from_bytes {}}
check "errorcode {TACKY tacky::omemo -2 ENCODING}, the command named" {$::errorCode eq {TACKY tacky::omemo -2 ENCODING} && [string match "::tacky::omemo::ratchet::store::from_bytes: *" [errmsg {store from_bytes {}}]]}

set rotating [store new]
set before [dict get [store bundle $rotating] signed_prekey]
store rotate_signed_prekey $rotating
check "rotate: a new signed pre-key" {[dict get [store bundle $rotating] signed_prekey id] != [dict get $before id]}
check "a session from the bundle before still starts" {[errname {session initiate $bob -identity [store identity $rotating] -signed_prekey $before}] eq "OK"}
check "forget_previous_signed_prekey: 1, and the store has it no longer" {[store forget_previous_signed_prekey $rotating] == 1 && [store forget_previous_signed_prekey $rotating] == 0}
check "a key as the wire encodes it is not signed: ENCODING" {[errname {store sign $rotating \x05[store identity $rotating]}] eq "ENCODING"}
check "a pre-key named 0 is ENCODING" {[errname {session initiate $bob -identity [store identity $rotating] -signed_prekey [dict get [store bundle $rotating] signed_prekey] -prekey [dict replace [lindex [dict get [store bundle $rotating] prekeys] 0] id 0]}] eq "ENCODING"}

set sig [store sign $alice [utf8 "Sig(IK, data)"]]
check "sign: 64 bytes" {[string length $sig] == 64}
check "verify: 1 under the signer's identity" {[verify $ika [utf8 "Sig(IK, data)"] $sig] == 1}
check "0 for other bytes" {[verify $ika [utf8 "Sig(IK, data!"] $sig] == 0}
check "0 for another identity" {[verify [store identity $bob] [utf8 "Sig(IK, data)"] $sig] == 0}
check "0 for a signature changed" {[verify $ika [utf8 "Sig(IK, data)"] [flip $sig]] == 0}
check "a key that is not a point is ENCODING" {[errname {verify [string repeat \xff 32] x $sig}] eq "ENCODING"}
check "a signature that is not 64 bytes is ENCODING" {[errname {verify $ika x [string range $sig 1 end]}] eq "ENCODING"}
check "the empty message signs and verifies" {[verify $ika {} [store sign $alice {}]] == 1}
check "a bundle's signed pre-key verifies with its 0x05" {[verify $ika \x05[dict get $spk key] [dict get $spk signature]] == 1}

# =============================================================================
puts "-- initiate"
set bb [store bundle $bob]
set ikb [dict get $bb identity]
set usage "wrong # args: should be \"session initiate store -identity key -signed_prekey {id n key key signature sig} ?-prekey {id n key key}? ?-profile profile?\""
check "without -signed_prekey: wrong # args" {[errmsg {session initiate $alice -identity $ikb -prekey {}}] eq $usage}
check "an unknown option is Tcl's error" {[string match {bad option "-nope"*} [errmsg {session initiate $alice -identity $ikb -nope 1}]]}
check "a store that is not there is BAD_HANDLE" {[errname {session initiate nope -identity $ikb -signed_prekey [dict get $bb signed_prekey]}] eq "BAD_HANDLE"}
check "a -signed_prekey without its signature is ENCODING" {[errmsg {session initiate $alice -identity $ikb -signed_prekey [dict remove [dict get $bb signed_prekey] signature]}] eq "-signed_prekey has no signature"}
check "a -prekey without its key is ENCODING" {[errname {session initiate $alice -identity $ikb -signed_prekey [dict get $bb signed_prekey] -prekey {id 1}}] eq "ENCODING"}
check "what is not a dict is Tcl's error" {[errname {session initiate $alice -identity $ikb -signed_prekey {a b c}}] eq "TCL"}
check "an id that is not an integer is Tcl's error" {[errname {session initiate $alice -identity $ikb -signed_prekey [dict replace [dict get $bb signed_prekey] id x]}] eq "TCL"}
check "an id past 2^32-1 is ENCODING" {[errname {session initiate $alice -identity $ikb -signed_prekey [dict replace [dict get $bb signed_prekey] id 4294967296]}] eq "ENCODING"}
check "and below 0" {[errname {session initiate $alice -identity $ikb -signed_prekey [dict replace [dict get $bb signed_prekey] id -1]}] eq "ENCODING"}
check "an identity of 33 bytes is ENCODING" {[errname {session initiate $alice -identity \x05$ikb -signed_prekey [dict get $bb signed_prekey]}] eq "ENCODING"}
check "a signature that does not verify is CRYPTO" {[errname {session initiate $alice -identity $ikb -signed_prekey [dict replace [dict get $bb signed_prekey] signature [flip [dict get $bb signed_prekey signature]]]}] eq "CRYPTO"}
check "nor under another identity" {[errname {session initiate $alice -identity $ika -signed_prekey [dict get $bb signed_prekey]}] eq "CRYPTO"}
set lone [session initiate $alice -identity $ikb -signed_prekey [dict get $bb signed_prekey]]
check "a bundle without pre-keys still starts a session" {[string match ratchetsession* $lone]}
session free $lone

# =============================================================================
puts "-- Alice and Bob"
set prekey [lindex [dict get $bb prekeys] 7]
set a [session initiate $alice -identity $ikb -signed_prekey [dict get $bb signed_prekey] -prekey $prekey]
check "the session knows whom it is with" {[session remote_identity $a] eq $ikb}
check "a store is not a session" {[errname {session remote_identity $alice}] eq "BAD_HANDLE"}
check "nor a session a store" {[errname {store identity $a}] eq "BAD_HANDLE"}

set text [utf8 "Goldberg-Variationen, BWV 988 — Aria"]
set sealed [payload seal $text]
check "seal: iv 12, ciphertext as long as the text, material 32" {[lsort [dict keys $sealed]] eq {ciphertext iv key_material} && [string length [dict get $sealed iv]] == 12 && [string length [dict get $sealed ciphertext]] == [string length $text] && [string length [dict get $sealed key_material]] == 32}
set wrapped [session encrypt_key $a $alice [dict get $sealed key_material]]
check "the first <key> is a pre-key message" {[lsort [dict keys $wrapped]] eq {bytes prekey} && [dict get $wrapped prekey] == 1}

check "accept refuses what is not a message: ENCODING" {[errname {session accept $bob \x33}] eq "ENCODING"}
check "and a pre-key message changed: CRYPTO" {[errname {session accept $bob [flip [dict get $wrapped bytes]]}] eq "CRYPTO"}
set bob_before [store to_bytes $bob]
set accepted [session accept $bob [dict get $wrapped bytes]]
check "accept: session, key_material, used_prekey" {[lsort [dict keys $accepted]] eq {key_material session used_prekey}}
set b_ [dict get $accepted session]
check "the material comes out" {[dict get $accepted key_material] eq [dict get $sealed key_material]}
check "and names the pre-key it took" {[dict get $accepted used_prekey] == [dict get $prekey id]}
check "which the store no longer has" {[store to_bytes $bob] ne $bob_before && [dict get $prekey id] ni [lmap p [dict get [store bundle $bob] prekeys] {dict get $p id}]}
check "a second accept of it is PREKEY: the pre-key is gone" {[errname {session accept $bob [dict get $wrapped bytes]}] eq "PREKEY"}
check "errorcode {TACKY tacky::omemo -9 PREKEY}" {$::errorCode eq {TACKY tacky::omemo -9 PREKEY}}
check "refill makes the one" {[store refill_prekeys $bob] == 1}
check "Bob's session knows Alice" {[session remote_identity $b_] eq $ika}
check "open: the text" {[payload open [dict get $accepted key_material] [dict get $sealed iv] [dict get $sealed ciphertext]] eq $text}

# Two senders who picked the same one-time pre-key of one bundle while the
# receiver reads its catch-up (XEP-0384 §6): held, the second opens too;
# not held, the second is PREKEY.
proc same_prekey_pair {receiver} {
    set bundle [store bundle $receiver]
    set pk [lindex [dict get $bundle prekeys] 3]
    set out {}
    foreach who {one two} {
        set st [store new]
        set s [session initiate $st -identity [dict get $bundle identity] \
            -signed_prekey [dict get $bundle signed_prekey] -prekey $pk]
        lappend out [dict get [session encrypt_key $s $st [string repeat x 32]] bytes]
        session free $s
        store free $st
    }
    return $out
}
set carol [store new]
lassign [same_prekey_pair $carol] first other
check "hold_spent_prekeys 1: {held 0 changed 0}" {[store hold_spent_prekeys $carol 1] eq {held 0 changed 0}}
set one [session accept $carol $first]
check "held: a second sender's key exchange on the same pre-key opens" {[errname {set two [session accept $carol $other]}] eq "OK" && [dict get $two used_prekey] == [dict get $one used_prekey]}
check "the pre-key has left the bundle all the same" {[dict get $one used_prekey] ni [lmap p [dict get [store bundle $carol] prekeys] {dict get $p id}]}
check "the same key exchange again is STATE" {[errname {session accept $carol $first}] eq "STATE"}
set kept [store to_bytes $carol]
set back [store from_bytes $kept]
check "the held pre-key is in the store's bytes" {[store to_bytes $back] eq $kept}
check "spent_prekeys: the id held" {[store spent_prekeys $carol] eq [list [dict get $one used_prekey]]}
check "wipe_spent_prekey of an id not held: 0, nothing changed" {[store wipe_spent_prekey $back 4242] == 0 && [store to_bytes $back] eq $kept}
check "wipe_spent_prekey refuses an id out of range" {[errname {store wipe_spent_prekey $back -1}] eq "TCL"}
check "wipe_spent_prekey of the one held: 1, none held, a second sender PREKEY" {[store wipe_spent_prekey $back [dict get $one used_prekey]] == 1 && [store spent_prekeys $back] eq {} && [errname {session accept $back $other}] eq "PREKEY"}
check "hold_spent_prekeys 0: {held 0 changed 1}, the held one wiped" {[store hold_spent_prekeys $carol 0] eq {held 0 changed 1} && [store to_bytes $carol] ne $kept}
check "and the second sender's is PREKEY from then on" {[errname {session accept $carol $other}] eq "PREKEY"}
foreach h [list [dict get $one session] [dict get $two session]] { session free $h }
store free $back
set dave [store new]
lassign [same_prekey_pair $dave] first other
set one [session accept $dave $first]
check "not held: the second sender's is PREKEY, as before" {[errname {session accept $dave $other}] eq "PREKEY"}
session free [dict get $one session]
store free $dave
store free $carol

# Alice again before Bob answers: still pre-key messages, the same base key.
set second [session encrypt_key $a $alice [utf8 second]]
check "unanswered, Alice still sends pre-key messages" {[dict get $second prekey] == 1}
set kept [session to_bytes $b_]
check "a pre-key message read as a plain one is ENCODING" {[errname {session decrypt_key $b_ $bob [dict get $second bytes] 0}] eq "ENCODING"}
check "a changed one is CRYPTO" {[errname {session decrypt_key $b_ $bob [flip [dict get $second bytes]] true}] eq "CRYPTO"}
check "errorcode {TACKY tacky::omemo -3 CRYPTO}" {$::errorCode eq {TACKY tacky::omemo -3 CRYPTO}}
check "and a refused message changes nothing" {[session to_bytes $b_] eq $kept}
check "PREKEY must be a boolean" {[errname {session decrypt_key $b_ $bob [dict get $second bytes] maybe}] eq "TCL"}
set got [session decrypt_key $b_ $bob [dict get $second bytes] yes]
check "decrypt_key: key_material, used_prekey 0 for a repeat of the base key" {[dict get $got key_material] eq [utf8 second] && [dict get $got used_prekey] == 0}
check "unwrapped twice is STATE" {[errname {session decrypt_key $b_ $bob [dict get $second bytes] 1}] eq "STATE"}
check "errorcode {TACKY tacky::omemo -4 STATE}" {$::errorCode eq {TACKY tacky::omemo -4 STATE}}

# Mallory's key exchange under Alice's device: verified, refused, nothing moved.
set mallory [store new]
set m [session initiate $mallory -identity $ikb -signed_prekey [dict get $bb signed_prekey]]
set claim [dict get [session encrypt_key $m $mallory [utf8 "it is me"]] bytes]
set kept [list [session to_bytes $b_] [store to_bytes $bob]]
check "a restart under another identity is IDENTITY" {[errname {session decrypt_key $b_ $bob $claim 1}] eq "IDENTITY"}
check "errorcode {TACKY tacky::omemo -7 IDENTITY}" {$::errorCode eq {TACKY tacky::omemo -7 IDENTITY}}
check "and changes nothing" {[list [session to_bytes $b_] [store to_bytes $bob]] eq $kept && [session remote_identity $b_] eq $ika}
check "prekey_identity names the key it claims" {[session prekey_identity $claim] eq [store identity $mallory]}
check "of a pre-key message only: ENCODING" {[errname {session prekey_identity \x33}] eq "ENCODING"}
session free $m
store free $mallory

# Results past the stack room the binding asks into first come whole from
# its fallback: material of 600 bytes wrapped and unwrapped.
set big [string repeat \xa5 600]
set wrapped_big [session encrypt_key $b_ $bob $big]
check "a wrapped key past the stack room comes whole" {[string length [dict get $wrapped_big bytes]] > 600}
check "and unwraps whole" {[dict get [session decrypt_key $a $alice [dict get $wrapped_big bytes] [dict get $wrapped_big prekey]] key_material] eq $big}

set reply [session encrypt_key $b_ $bob [utf8 reply]]
check "Bob's reply is a plain message" {[dict get $reply prekey] == 0}
check "Alice reads it" {[dict get [session decrypt_key $a $alice [dict get $reply bytes] 0] key_material] eq [utf8 reply]}
set next [session encrypt_key $a $alice [utf8 "no longer a pre-key message"]]
check "answered, Alice sends plain messages" {[dict get $next prekey] == 0}

# Everything put away, freed, and taken out again.
set saved [list [store to_bytes $alice] [store to_bytes $bob] [session to_bytes $a] [session to_bytes $b_]]
foreach h [list $a $b_] { session free $h }
foreach h [list $alice $bob] { store free $h }
check "freed sessions are gone" {[errname {session to_bytes $a}] eq "BAD_HANDLE"}
lassign $saved sa sb sessa sessb
set alice [store from_bytes $sa]
set bob [store from_bytes $sb]
set a [session from_bytes $sessa]
set b_ [session from_bytes $sessb]
check "restored: the same bytes" {[list [store to_bytes $alice] [store to_bytes $bob] [session to_bytes $a] [session to_bytes $b_]] eq $saved}
check "a record that is not a session is ENCODING" {[errname {session from_bytes \xff}] eq "ENCODING"}
check "the restored Bob reads what Alice sent before" {[dict get [session decrypt_key $b_ $bob [dict get $next bytes] 0] key_material] eq [utf8 "no longer a pre-key message"]}

# 53 unanswered messages make a heartbeat due, counted from Bob's last
# wrap: one now, as Bob has unwrapped `next` since his reply.
session decrypt_key $a $alice [dict get [session encrypt_key $b_ $bob [utf8 noted]] bytes] 0
set due {}
for {set i 0} {$i < 53} {incr i} {
    lappend due [session wants_heartbeat $b_]
    session decrypt_key $b_ $bob [dict get [session encrypt_key $a $alice [utf8 ping]] bytes] 0
}
check "no heartbeat for 52 and before" {[lsort -unique $due] eq {0}}
check "a heartbeat due after 53" {[session wants_heartbeat $b_] == 1}
set heartbeat [session encrypt_key $b_ $bob {}]
check "a heartbeat wraps nothing" {[dict get [session decrypt_key $a $alice [dict get $heartbeat bytes] 0] key_material] eq {}}
check "and is no longer due" {[session wants_heartbeat $b_] == 0}

# Alice starts over from Bob's bundle: a new base key on the session Bob has.
set fresh [lindex [dict get [store bundle $bob] prekeys] 0]
set a2 [session initiate $alice -identity $ikb -signed_prekey [dict get [store bundle $bob] signed_prekey] -prekey $fresh]
set restart [session encrypt_key $a2 $alice [utf8 again]]
set got [session decrypt_key $b_ $bob [dict get $restart bytes] 1]
check "a restart is unwrapped on the old session and takes its pre-key" {[dict get $got key_material] eq [utf8 again] && [dict get $got used_prekey] == [dict get $fresh id]}
check "and the session talks on" {[dict get [session decrypt_key $a2 $alice [dict get [session encrypt_key $b_ $bob [utf8 ok]] bytes] 0] key_material] eq [utf8 ok]}

# A key exchange naming a one-time pre-key Bob never had, as anyone can make
# from his bundle: PREKEY, refused before any check, nothing moved.
set forged [session initiate $alice -identity $ikb -signed_prekey [dict get [store bundle $bob] signed_prekey] \
    -prekey [dict create id 123456789 key [dict get $fresh key]]]
set exchange [session encrypt_key $forged $alice [utf8 "never read"]]
set kept [list [session to_bytes $b_] [store to_bytes $bob]]
check "a pre-key message naming a pre-key the store lacks is PREKEY" {[errname {session decrypt_key $b_ $bob [dict get $exchange bytes] 1}] eq "PREKEY"}
check "and changes nothing" {[list [session to_bytes $b_] [store to_bytes $bob]] eq $kept}
session free $forged

# Bob starts the session over in place from Alice's bundle (without a
# one-time pre-key, so hers stays as the OMEMO 2 checks below read it):
# Alice's message under the old state still opens, her next one after
# taking his key exchange too.
set ba [store bundle $alice]
check "restart wants -identity and -signed_prekey" {[errname {session restart $b_ $bob -identity $ika}] eq "TCL"}
check "and takes no -profile: the session's own" {[errname {session restart $b_ $bob -identity $ika -signed_prekey [dict get $ba signed_prekey] -profile v2}] eq "TCL"}
check "a bundle of another identity than the session's is IDENTITY" {[errname {session restart $b_ $bob -identity $ikb -signed_prekey [dict get [store bundle $bob] signed_prekey]}] eq "IDENTITY"}
check "and changes nothing" {[session to_bytes $b_] eq [lindex $kept 0]}
check "no restart pending on a session never restarted" {![session restart_pending $b_]}
check "restart returns nothing" {[session restart $b_ $bob -identity $ika -signed_prekey [dict get $ba signed_prekey]] eq ""}
set heal [session encrypt_key $b_ $bob {}]
check "the session's next message carries the new key exchange" {[dict get $heal prekey] == 1}
check "and the restart is pending" {[session restart_pending $b_]}
check "Alice's message under the old state still opens" {[dict get [session decrypt_key $b_ $bob [dict get [session encrypt_key $a2 $alice [utf8 old]] bytes] 0] key_material] eq [utf8 old]}
check "Alice takes the key exchange" {[dict get [session decrypt_key $a2 $alice [dict get $heal bytes] 1] used_prekey] == 0}
check "and her next message opens under the new state" {[dict get [session decrypt_key $b_ $bob [dict get [session encrypt_key $a2 $alice [utf8 new]] bytes] 0] key_material] eq [utf8 new]}
check "answered, the restart is no longer pending" {![session restart_pending $b_]}

# A message more than 2000 ahead of Bob's chain: GAP, nothing moved.
for {set i 0} {$i < 2002} {incr i} { set ahead [session encrypt_key $a2 $alice [utf8 k]] }
set kept [session to_bytes $b_]
check "a message 2001 ahead of the chain is GAP" {[errname {session decrypt_key $b_ $bob [dict get $ahead bytes] 0}] eq "GAP"}
check "errorcode {TACKY tacky::omemo -8 GAP}" {$::errorCode eq {TACKY tacky::omemo -8 GAP}}
check "and changes nothing" {[session to_bytes $b_] eq $kept}

# =============================================================================
puts "-- payloads"
set empty [payload seal {}]
check "an empty text seals to an empty ciphertext" {[dict get $empty ciphertext] eq {} && [payload open [dict get $empty key_material] [dict get $empty iv] {}] eq {}}
set big [string repeat [utf8 "Kunst der Fuge "] 10000]
set s [payload seal $big]
check "150 kB round trip" {[payload open [dict get $s key_material] [dict get $s iv] [dict get $s ciphertext]] eq $big}
check "two seals, two keys and ivs" {[dict get $s key_material] ne [dict get [payload seal $big] key_material]}
check "material of 31 bytes is ENCODING" {[errname {payload open [string range [dict get $s key_material] 1 end] [dict get $s iv] [dict get $s ciphertext]}] eq "ENCODING"}
check "an iv of 11 is ENCODING" {[errname {payload open [dict get $s key_material] [string range [dict get $s iv] 1 end] [dict get $s ciphertext]}] eq "ENCODING"}
check "a tag changed is CRYPTO" {[errname {payload open [flip [dict get $s key_material]] [dict get $s iv] [dict get $s ciphertext]}] eq "CRYPTO"}
check "a ciphertext changed is CRYPTO" {[errname {payload open [dict get $s key_material] [dict get $s iv] [flip [dict get $s ciphertext]]}] eq "CRYPTO"}
# Clients before 2018: the 16-byte key alone, the tag at the ciphertext's end.
check "the pre-2018 form opens" {[payload open [string range [dict get $s key_material] 0 15] [dict get $s iv] [dict get $s ciphertext][string range [dict get $s key_material] 16 end]] eq $big}

# =============================================================================
puts "-- OMEMO 2: the identity's two forms"
check "-profile legacy is the default" {[store identity $alice -profile legacy] eq $ika}
set ika2 [store identity $alice -profile v2]
check "the OMEMO 2 identity: 32 bytes, another encoding, sign bit 0" {[string length $ika2] == 32 && $ika2 ne $ika && ([scan [string index $ika2 31] %c] & 0x80) == 0}
check "identity_convert legacy to v2 is it" {[identity_convert $ika -from legacy -to v2] eq $ika2}
check "and back, the options in either order" {[identity_convert $ika2 -to legacy -from v2] eq $ika}
check "into its own encoding, unchanged" {[identity_convert $ika -from legacy -to legacy] eq $ika && [identity_convert $ika2 -from v2 -to v2] eq $ika2}
check "what is no key is ENCODING" {[errname {identity_convert [string repeat \x00 32] -from v2 -to legacy}] eq "ENCODING" && [errname {identity_convert [string repeat \x00 32] -from legacy -to v2}] eq "ENCODING"}
check "a key that is not 32 bytes is ENCODING" {[errname {identity_convert x -from v2 -to legacy}] eq "ENCODING"}
check "an unknown profile is Tcl's error" {[string match [expr {$pq ? {bad profile "v3": must be legacy, v2, or pq} : {bad profile "v3": must be legacy or v2}}] [errmsg {identity_convert $ika -from v3 -to v2}]]}
check "an unknown option is Tcl's error" {[string match {bad option "-into"*} [errmsg {identity_convert $ika -from v2 -into legacy}]]}
check "both options are needed" {[string match {wrong # args*} [errmsg {identity_convert $ika -from v2 -from legacy}]]}
check "fingerprint -profile v2: the Ed25519 key's hex" {[fingerprint $ika2 -profile v2] eq [binary encode hex $ika2]}
check "a -profile that is not one is Tcl's error" {[errname {store identity $alice -profile omemo2}] eq "TCL" && [errname {fingerprint $ika -profile 2}] eq "TCL"}
check "an option that is not -profile is Tcl's error" {[string match {bad option "-profiles"*} [errmsg {store identity $alice -profiles v2}]]}

puts "-- OMEMO 2: bundle and signatures"
set b2 [store bundle $alice -profile v2]
check "the same shape" {[lsort [dict keys $b2]] eq {identity prekeys signed_prekey}}
check "its identity is the Ed25519 form" {[dict get $b2 identity] eq $ika2}
check "the same signed pre-key and pre-keys" {[dict get $b2 signed_prekey id] == [dict get $b signed_prekey id] && [dict get $b2 signed_prekey key] eq [dict get $b signed_prekey key] && [dict get $b2 prekeys] eq [dict get $b prekeys]}
set spk2 [dict get $b2 signed_prekey]
check "signed over the raw key, Ed25519" {[verify $ika2 [dict get $spk2 key] [dict get $spk2 signature] -profile v2] == 1}
check "not over the key with its 0x05" {[verify $ika2 \x05[dict get $spk2 key] [dict get $spk2 signature] -profile v2] == 0}
check "OMEMO 0.3's signature is not OMEMO 2's" {[verify $ika2 [dict get $spk2 key] [dict get $spk signature] -profile v2] == 0}
set sig2 [store sign $alice [utf8 "Sig(IK, data)"] -profile v2]
check "sign -profile v2 verifies under the Ed25519 form" {[verify $ika2 [utf8 "Sig(IK, data)"] $sig2 -profile v2] == 1 && [verify $ika2 [utf8 "other"] $sig2 -profile v2] == 0}
check "a key that is not an Ed25519 point is ENCODING" {[errname {verify [string repeat \x00 32] x $sig2 -profile v2}] eq "ENCODING"}
check "32 bytes, a key as OMEMO 2 encodes it, are not signed under either profile" {[errname {store sign $alice [dict get $spk2 key] -profile v2}] eq "ENCODING" && [errname {store sign $alice [dict get $spk2 key]}] eq "ENCODING"}
check "nor 33 beginning 0x05" {[errname {store sign $alice \x05[dict get $spk2 key] -profile v2}] eq "ENCODING"}

puts "-- OMEMO 2: a whole exchange"
set bb2 [store bundle $bob -profile v2]
set ikb2 [dict get $bb2 identity]
set pre2 [lindex [dict get $bb2 prekeys] 0]
set a2v [session initiate $alice -identity $ikb2 -signed_prekey [dict get $bb2 signed_prekey] -prekey $pre2 -profile v2]
check "initiate -profile v2: an OMEMO 2 session" {[session profile $a2v] eq "v2"}
check "its remote identity is the Ed25519 one" {[session remote_identity $a2v] eq $ikb2}
check "the legacy bundle's signature under -profile v2 is CRYPTO" {[errname {session initiate $alice -identity $ikb2 -signed_prekey [dict get $bb signed_prekey] -profile v2}] eq "CRYPTO"}
check "a legacy session says so" {[session profile $a] eq "legacy"}
check "a bad -profile on initiate is Tcl's error" {[errname {session initiate $alice -identity $ikb2 -signed_prekey [dict get $bb2 signed_prekey] -profile v9}] eq "TCL"}
set text2 [utf8 "<envelope xmlns='urn:xmpp:sce:1'><content><body xmlns='jabber:client'>Musikalisches Opfer</body></content></envelope>"]
set p2 [payload seal $text2 -profile v2]
check "payload seal -profile v2: ciphertext and 48 bytes of key material, no iv" {[lsort [dict keys $p2]] eq {ciphertext key_material} && [string length [dict get $p2 key_material]] == 48 && [string length [dict get $p2 ciphertext]] % 16 == 0}
set kex [session encrypt_key $a2v $alice [dict get $p2 key_material]]
check "the first message is a key exchange" {[dict get $kex prekey] == 1}
check "prekey_identity -profile v2 names the Ed25519 identity" {[session prekey_identity [dict get $kex bytes] -profile v2] eq $ika2}
check "read as OMEMO 0.3's it is ENCODING" {[errname {session prekey_identity [dict get $kex bytes]}] eq "ENCODING" && [errname {session accept $bob [dict get $kex bytes]}] eq "ENCODING"}
set acc2 [session accept $bob [dict get $kex bytes] -profile v2]
set b2v [dict get $acc2 session]
check "accept -profile v2: the material, the pre-key" {[dict get $acc2 key_material] eq [dict get $p2 key_material] && [dict get $acc2 used_prekey] == [dict get $pre2 id] && [session profile $b2v] eq "v2"}
check "the payload opens with an empty iv" {[payload open [dict get $acc2 key_material] {} [dict get $p2 ciphertext] -profile v2] eq $text2}
check "an iv is ENCODING for OMEMO 2" {[errname {payload open [dict get $acc2 key_material] [string repeat x 12] [dict get $p2 ciphertext] -profile v2}] eq "ENCODING"}
check "material of 32 bytes is ENCODING" {[errname {payload open [string range [dict get $acc2 key_material] 0 31] {} [dict get $p2 ciphertext] -profile v2}] eq "ENCODING"}
check "a MAC changed is CRYPTO" {[errname {payload open [flip [dict get $acc2 key_material]] {} [dict get $p2 ciphertext] -profile v2}] eq "CRYPTO"}
check "the remote identity is Alice's Ed25519 one" {[session remote_identity $b2v] eq $ika2}
set r2 [session encrypt_key $b2v $bob [utf8 reply]]
check "Bob answers with a plain message" {[dict get $r2 prekey] == 0 && [dict get [session decrypt_key $a2v $alice [dict get $r2 bytes] 0] key_material] eq [utf8 reply]}
set held {}
foreach i {0 1 2} { lappend held [dict get [session encrypt_key $a2v $alice [utf8 m$i]] bytes] }
check "out of order" {[dict get [session decrypt_key $b2v $bob [lindex $held 2] 0] key_material] eq [utf8 m2] && [dict get [session decrypt_key $b2v $bob [lindex $held 0] 0] key_material] eq [utf8 m0]}
set restored [session from_bytes [session to_bytes $b2v]]
check "to_bytes and from_bytes keep the profile" {[session profile $restored] eq "v2" && [session to_bytes $restored] eq [session to_bytes $b2v]}
check "and the restored session reads the held message" {[dict get [session decrypt_key $restored $bob [lindex $held 1] 0] key_material] eq [utf8 m1]}
session free $b2v
set b2v $restored
set due {}
for {set i 0} {$i < 53} {incr i} {
    session decrypt_key $b2v $bob [dict get [session encrypt_key $a2v $alice [utf8 ping]] bytes] 0
}
check "a heartbeat is due after 53" {[session wants_heartbeat $b2v] == 1}
set hb [session encrypt_key $b2v $bob [string repeat \x00 32]]
check "an OMEMO 2 empty message wraps 32 zero bytes" {[dict get [session decrypt_key $a2v $alice [dict get $hb bytes] 0] key_material] eq [string repeat \x00 32] && [session wants_heartbeat $b2v] == 0}
set again2 [session initiate $alice -identity $ikb2 -signed_prekey [dict get [store bundle $bob -profile v2] signed_prekey] -profile v2]
set restart [session encrypt_key $again2 $alice [utf8 "from the top"]]
check "a restart is taken by the old session" {[dict get [session decrypt_key $b2v $bob [dict get $restart bytes] 1] key_material] eq [utf8 "from the top"]}
check "and the session talks on" {[dict get [session decrypt_key $again2 $alice [dict get [session encrypt_key $b2v $bob [utf8 on]] bytes] 0] key_material] eq [utf8 on]}
set mallory [store new]
set m2 [session initiate $mallory -identity $ikb2 -signed_prekey [dict get [store bundle $bob -profile v2] signed_prekey] -profile v2]
set claim2 [dict get [session encrypt_key $m2 $mallory [utf8 "it is me"]] bytes]
check "a restart under another identity is IDENTITY" {[errname {session decrypt_key $b2v $bob $claim2 1}] eq "IDENTITY"}
check "and prekey_identity names Mallory's Ed25519 key" {[session prekey_identity $claim2 -profile v2] eq [store identity $mallory -profile v2]}
foreach h [list $a2v $b2v $again2 $m2] { session free $h }
store free $mallory

puts "-- a store from before OMEMO 2"
set fixture [file join [file dirname [file normalize [info script]]] .. .. .. tacky-omemo tests fixtures v1-bob.store]
set f [open $fixture rb]; set old [read $f]; close $f
set olds [store from_bytes $old]
check "reads, and has an OMEMO 2 bundle that verifies" {[verify [store identity $olds -profile v2] [dict get [store bundle $olds -profile v2] signed_prekey key] [dict get [store bundle $olds -profile v2] signed_prekey signature] -profile v2] == 1}
check "its OMEMO 0.3 bundle as it was" {[store bundle [store from_bytes [store to_bytes $olds]]] eq [store bundle $olds]}
store free $olds

# =============================================================================
puts "-- interpreters"
set child [interp create]
$child eval [list lappend auto_path $extdir]
$child eval {package require tacky::omemo}
check "a handle is the interpreter's own" {[$child eval [list catch [list tacky::omemo::ratchet store identity $alice]]] == 1 && [lindex [$child eval {set ::errorCode}] 3] eq "BAD_HANDLE"}
$child eval {
    set s [tacky::omemo::ratchet store new]
    set p [tacky::omemo::ratchet store bundle $s]
    set x [tacky::omemo::ratchet session initiate $s -identity [dict get $p identity] -signed_prekey [dict get $p signed_prekey]]
}
interp delete $child
check "an interpreter deleted with live handles frees them and leaves ours" {[store identity $alice] eq $ika}

foreach h [list $a $b_ $a2] { session free $h }
foreach h [list $alice $bob $rotating] { store free $h }

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
