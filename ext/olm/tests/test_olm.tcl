# Test of the tackyolm extension under tclsh 9: Olm and Megolm of tacky-olm
# through the Tcl commands alone. Plain asserts like the sibling suites.
# What vodozemac does with the bytes is the crate's own suites' business
# (tacky-olm/tests); this one holds the glue: every command, what each
# converts, every refusal from real input, a conversation between two
# devices, a room's session shared and exported, a SAS between two handles,
# the cross-signing keypairs, and libolm's vectors read back through it.
#
# Usage: tclsh9.0 test_olm.tcl /path/to/_build/ext/olm /path/to/tests/client/fixtures/matrix
set extdir [file normalize [lindex $argv 0]]
set fixtures [file normalize [lindex $argv 1]]
lappend auto_path $extdir
package require tacky::olm 0.1

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# The errorcode of a script, or OK.
proc ecode {script} {
    if {[catch [list uplevel 1 $script] msg opts]} { return [dict get $opts -errorcode] }
    return OK
}
proc errmsg {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $msg }
    return ""
}
proc utf8 {s} { encoding convertto utf-8 $s }
proc unb64 {t} { binary decode base64 $t[string repeat = [expr {(4 - [string length $t] % 4) % 4}]] }
proc b64 {bytes} { string trimright [binary encode base64 $bytes] = }
proc unhex {h} { binary decode hex $h }
proc is_b64 {text n} { expr {[string length $text] == $n && [regexp {^[A-Za-z0-9+/]+$} $text]} }

set OLM_CRYPTO   {TACKY tacky::olm -3 OLM CRYPTO}
set OLM_ENCODING {TACKY tacky::olm -2 OLM ENCODING}
set OLM_STATE    {TACKY tacky::olm -4 OLM STATE}
set ARG          {TACKY tacky::olm 1 ARG}

# =============================================================================
puts "-- package and command surface"
check "package version" {[package present tacky::olm] eq "0.1"}
check "tacky::olm is an ensemble of eight" {[namespace ensemble exists ::tacky::olm] && [lsort [namespace eval ::tacky::olm {namespace export}]] eq {account backup group inbound keypair sas session verify}}
proc cmds {ns} { lsort [lmap c [info commands ::tacky::olm::${ns}::*] {namespace tail $c}] }
check "account has thirteen" {[cmds account] eq {fallback_key forget_fallback_key free from_bytes generate_fallback_key generate_one_time_keys identity mark_published max_one_time_keys new one_time_keys sign to_bytes}}
check "session has nine" {[cmds session] eq {decrypt encrypt free from_bytes has_received id inbound outbound to_bytes}}
check "group has eight" {[cmds group] eq {encrypt free from_bytes id index new session_key to_bytes}}
check "inbound has nine" {[cmds inbound] eq {decrypt export first_index free from_bytes id import new to_bytes}}
check "sas has seven" {[cmds sas] eq {bytes establish free mac new public_key verify_mac}}
check "keypair has five" {[cmds keypair] eq {free from_seed new public sign}}
check "backup has six" {[cmds backup] eq {decrypt encrypt new public recovery_key recovery_secret}}

set arities {
    {account new x} {account from_bytes} {account to_bytes} {account free} {account identity}
    {account sign x} {account generate_one_time_keys x} {account one_time_keys}
    {account max_one_time_keys} {account generate_fallback_key} {account fallback_key}
    {account forget_fallback_key} {account mark_published}
    {session outbound a b} {session inbound a b} {session id} {session encrypt x}
    {session decrypt a b} {session has_received} {session to_bytes} {session from_bytes} {session free}
    {group new x} {group id} {group session_key} {group encrypt x} {group index} {group to_bytes}
    {group from_bytes} {group free}
    {inbound new} {inbound import} {inbound id} {inbound decrypt x} {inbound export x}
    {inbound first_index} {inbound to_bytes} {inbound from_bytes} {inbound free}
    {verify a b} {sas new x} {sas public_key} {sas establish x} {sas bytes x} {sas mac a b}
    {sas verify_mac a b c} {sas free} {keypair new x} {keypair from_seed} {keypair public}
    {keypair sign x} {keypair free}
    {backup new x} {backup public} {backup encrypt x} {backup decrypt a b c} {backup recovery_key}
    {backup recovery_secret}
}
set wrong {}
foreach a $arities {
    if {![string match "wrong # args*" [errmsg [list tacky::olm {*}$a]]]} { lappend wrong $a }
}
check "every command refuses a wrong count of arguments" {$wrong eq {}}

# =============================================================================
puts "-- accounts"
set alice [tacky::olm account new]
set bob [tacky::olm account new]
check "a handle is olmaccountN" {[string match olmaccount* $alice] && $alice ne $bob}
set ida [tacky::olm account identity $alice]
check "identity is two unpadded base64 keys" {[lsort [dict keys $ida]] eq {curve25519 ed25519} && [is_b64 [dict get $ida curve25519] 43] && [is_b64 [dict get $ida ed25519] 43]}
check "two accounts, two identities" {[tacky::olm account identity $bob] ne $ida}

set json [utf8 {{"device_id":"ALICEDEVICE","user_id":"@alice:example.test"}}]
set sig [tacky::olm account sign $alice $json]
check "a signature is 86 base64 characters" {[is_b64 $sig 86]}
check "it verifies under the account's Ed25519 key" {[tacky::olm verify [dict get $ida ed25519] $json $sig] == 1}
check "over other bytes it raises CRYPTO" {[ecode {tacky::olm verify [dict get $ida ed25519] [string range $json 1 end] $sig}] eq $OLM_CRYPTO}
check "  saying bad signature" {[errmsg {tacky::olm verify [dict get $ida ed25519] [string range $json 1 end] $sig}] eq "::tacky::olm::verify: bad signature"}
check "under another key it raises CRYPTO" {[ecode {tacky::olm verify [dict get [tacky::olm account identity $bob] ed25519] $json $sig}] eq $OLM_CRYPTO}
check "a key that is not base64 is ENCODING" {[ecode {tacky::olm verify "not base64!" $json $sig}] eq $OLM_ENCODING}
check "44 characters of unpadded base64 are ENCODING (vodozemac's own parser panics)" {[ecode {tacky::olm verify "[dict get $ida ed25519]A" $json $sig}] eq $OLM_ENCODING}
check "a signature that is not base64 is ENCODING" {[ecode {tacky::olm verify [dict get $ida ed25519] $json "**"}] eq $OLM_ENCODING}
check "text with a character above U+00FF is no byte array" {[catch {tacky::olm account sign $alice "€"}] && [lindex $::errorCode 0] ne "TACKY"}

check "fifty one-time keys at most" {[tacky::olm account max_one_time_keys $alice] == 50}
check "no one-time keys at first" {[tacky::olm account one_time_keys $bob] eq {}}
tacky::olm account generate_one_time_keys $bob 3
set otks [tacky::olm account one_time_keys $bob]
check "three generated: {ID KEY ...}" {[llength $otks] == 6 && [dict keys $otks] eq {AAAAAAAAAAA AAAAAAAAAAE AAAAAAAAAAI} && [is_b64 [lindex $otks 1] 43]}
check "a negative count is ARG" {[ecode {tacky::olm account generate_one_time_keys $bob -1}] eq $ARG}
check "a count above 1000 is ARG" {[ecode {tacky::olm account generate_one_time_keys $bob 1001}] eq $ARG}
check "a count that is no integer is Tcl's own error" {[lindex [ecode {tacky::olm account generate_one_time_keys $bob x}] 0] ne "TACKY"}
check "no fallback key at first" {[tacky::olm account fallback_key $bob] eq {}}
tacky::olm account generate_fallback_key $bob
set fb [tacky::olm account fallback_key $bob]
check "a fallback key: {ID KEY}" {[llength $fb] == 2 && [is_b64 [lindex $fb 1] 43]}
set bobBytes [tacky::olm account to_bytes $bob]
tacky::olm account mark_published $bob
check "published, none is listed" {[tacky::olm account one_time_keys $bob] eq {} && [tacky::olm account fallback_key $bob] eq {}}
check "forget_fallback_key answers nothing" {[tacky::olm account forget_fallback_key $bob] eq ""}

set again [tacky::olm account from_bytes [tacky::olm account to_bytes $alice]]
check "an account put away and read back has its identity" {[tacky::olm account identity $again] eq $ida}
check "and signs as it did" {[tacky::olm account sign $again $json] eq $sig}
check "a pickle is JSON" {[string index [tacky::olm account to_bytes $alice] 0] eq "\{"}
check "bytes that are no pickle are ENCODING" {[ecode {tacky::olm account from_bytes "garbage"}] eq $OLM_ENCODING}
check "  saying so with the command's name" {[string match "::tacky::olm::account::from_bytes: *" [errmsg {tacky::olm account from_bytes "garbage"}]]}
tacky::olm account free $again

# =============================================================================
puts "-- an Olm conversation"
set bobKeys [tacky::olm account identity $bob]
set bobPublished [tacky::olm account from_bytes $bobBytes]
set toBob [tacky::olm session outbound $alice [dict get $bobKeys curve25519] [lindex $otks 3]]
check "a handle is olmsessionN" {[string match olmsession* $toBob]}
check "nothing received yet" {[tacky::olm session has_received $toBob] == 0}
set m1 [tacky::olm session encrypt $toBob [utf8 "first, été"]]
set m2 [tacky::olm session encrypt $toBob [utf8 second]]
check "until an answer, pre-key messages: {type 0 body B64}" {[dict get $m1 type] == 0 && [dict get $m2 type] == 0 && [regexp {^[A-Za-z0-9+/]+$} [dict get $m1 body]]}
set in [tacky::olm session inbound $bobPublished [dict get $ida curve25519] [dict get $m1 body]]
check "inbound: {session S plaintext BYTES}" {[lsort [dict keys $in]] eq {plaintext session} && [dict get $in plaintext] eq [utf8 "first, été"]}
set fromAlice [dict get $in session]
check "both sides have one session id" {[tacky::olm session id $fromAlice] eq [tacky::olm session id $toBob] && [is_b64 [tacky::olm session id $toBob] 43]}
check "the one-time key is spent" {[ecode {tacky::olm session inbound $bobPublished [dict get $ida curve25519] [dict get $m1 body]}] eq $OLM_STATE}
check "the second pre-key message on the session" {[tacky::olm session decrypt $fromAlice 0 [dict get $m2 body]] eq [utf8 second]}
check "a message twice is STATE" {[ecode {tacky::olm session decrypt $fromAlice 0 [dict get $m2 body]}] eq $OLM_STATE}
check "a type other than 0 and 1 is ARG" {[ecode {tacky::olm session decrypt $fromAlice 2 [dict get $m2 body]}] eq $ARG}
check "a type that is no integer is Tcl's own error" {[lindex [ecode {tacky::olm session decrypt $fromAlice x [dict get $m2 body]}] 0] ne "TACKY"}
check "a body that is not base64 is ENCODING" {[ecode {tacky::olm session decrypt $fromAlice 1 "!!"}] eq $OLM_ENCODING}
check "a pre-key message under another identity than named is CRYPTO" {[ecode {tacky::olm session inbound [tacky::olm account from_bytes $bobBytes] [dict get $bobKeys curve25519] [dict get $m1 body]}] eq $OLM_CRYPTO}
check "a body that is no message is ENCODING" {[ecode {tacky::olm session inbound $bobPublished [dict get $ida curve25519] AAAA}] eq $OLM_ENCODING}
check "an outbound session to a key that is not one is ENCODING" {[ecode {tacky::olm session outbound $alice abc [lindex $otks 1]}] eq $OLM_ENCODING}

set r1 [tacky::olm session encrypt $fromAlice [utf8 reply]]
check "Bob's answer is a normal message" {[dict get $r1 type] == 1}
check "Alice reads it" {[tacky::olm session decrypt $toBob 1 [dict get $r1 body]] eq [utf8 reply]}
check "and has received" {[tacky::olm session has_received $toBob] == 1}
check "her next message is a normal one" {[dict get [tacky::olm session encrypt $toBob x] type] == 1}

set big [string repeat [utf8 "Ünïcödé "] 20000]
set mb [tacky::olm session encrypt $toBob $big]
check "a large message both ways (the binding's room grows)" {[tacky::olm session decrypt $fromAlice 1 [dict get $mb body]] eq $big}
set empty [tacky::olm session encrypt $toBob ""]
check "an empty plaintext" {[tacky::olm session decrypt $fromAlice 1 [dict get $empty body]] eq ""}

set saved [tacky::olm session to_bytes $fromAlice]
tacky::olm session free $fromAlice
set fromAlice [tacky::olm session from_bytes $saved]
set m3 [tacky::olm session encrypt $toBob [utf8 "after the restart"]]
check "a session put away and read back goes on" {[tacky::olm session decrypt $fromAlice 1 [dict get $m3 body]] eq [utf8 "after the restart"]}
check "bytes that are no session pickle are ENCODING" {[ecode {tacky::olm session from_bytes "\{\}"}] eq $OLM_ENCODING}

# The fallback key holds a session too, and stays.
set carol [tacky::olm account new]
set idc [tacky::olm account identity $carol]
set bobFb [tacky::olm account from_bytes $bobBytes]
set toBobFb [tacky::olm session outbound $carol [dict get $bobKeys curve25519] [lindex $fb 1]]
set mf [tacky::olm session encrypt $toBobFb [utf8 "via the fallback"]]
set fin [tacky::olm session inbound $bobFb [dict get $idc curve25519] [dict get $mf body]]
check "a session on the fallback key" {[dict get $fin plaintext] eq [utf8 "via the fallback"]}
check "the fallback key is not spent" {[dict get [tacky::olm session inbound $bobFb [dict get $idc curve25519] [dict get $mf body]] plaintext] eq [utf8 "via the fallback"]}

# =============================================================================
puts "-- Megolm"
set g [tacky::olm group new]
check "a handle is olmgroupN" {[string match olmgroup* $g]}
check "its id is base64" {[is_b64 [tacky::olm group id $g] 43]}
check "index 0 at first" {[tacky::olm group index $g] == 0}
set key0 [tacky::olm group session_key $g]
check "the session key is base64 text" {[regexp {^[A-Za-z0-9+/]+$} $key0]}
set in0 [tacky::olm inbound new $key0]
check "a handle is olminboundN with the group's id" {[string match olminbound* $in0] && [tacky::olm inbound id $in0] eq [tacky::olm group id $g]}
check "known from 0" {[tacky::olm inbound first_index $in0] == 0}
set cts {}
for {set i 0} {$i < 5} {incr i} { lappend cts [tacky::olm group encrypt $g [utf8 "room message $i"]] }
check "the index moved to 5" {[tacky::olm group index $g] == 5}
set ok 1
for {set i 0} {$i < 5} {incr i} {
    set d [tacky::olm inbound decrypt $in0 [lindex $cts $i]]
    if {[dict get $d plaintext] ne [utf8 "room message $i"] || [dict get $d index] != $i} { set ok 0 }
}
check "each decrypts: {plaintext BYTES index N}" {$ok}
check "a message twice decrypts again (replays are the caller's to catch by index)" {[dict get [tacky::olm inbound decrypt $in0 [lindex $cts 2]] index] == 2}
set exp3 [tacky::olm inbound export $in0 3]
set from3 [tacky::olm inbound import $exp3]
check "exported at 3 and imported: known from 3" {[tacky::olm inbound first_index $from3] == 3}
check "it decrypts 3 and 4" {[dict get [tacky::olm inbound decrypt $from3 [lindex $cts 4]] plaintext] eq [utf8 "room message 4"]}
check "not 2: STATE" {[ecode {tacky::olm inbound decrypt $from3 [lindex $cts 2]}] eq $OLM_STATE}
check "nor exported below 3: STATE" {[ecode {tacky::olm inbound export $from3 2}] eq $OLM_STATE}
check "a negative index is ARG" {[ecode {tacky::olm inbound export $in0 -1}] eq $ARG}
check "an index past 2^32-1 is ARG" {[ecode {tacky::olm inbound export $in0 4294967296}] eq $ARG}
check "an index that is no integer is Tcl's own error" {[lindex [ecode {tacky::olm inbound export $in0 x}] 0] ne "TACKY"}
check "a session key that is none is ENCODING" {[ecode {tacky::olm inbound new AAAA}] eq $OLM_ENCODING}
check "an exported key that is none is ENCODING" {[ecode {tacky::olm inbound import AAAA}] eq $OLM_ENCODING}
check "a ciphertext that is none is ENCODING" {[ecode {tacky::olm inbound decrypt $in0 AAAA}] eq $OLM_ENCODING}
set other [tacky::olm inbound new [tacky::olm group session_key [tacky::olm group new]]]
check "another session's message is ENCODING or CRYPTO, never decrypted" {[lindex [ecode {tacky::olm inbound decrypt $other [lindex $cts 0]}] 4] in {ENCODING CRYPTO}}

set gs [tacky::olm group to_bytes $g]
tacky::olm group free $g
set g [tacky::olm group from_bytes $gs]
check "a group session put away goes on at its index" {[tacky::olm group index $g] == 5 && [dict get [tacky::olm inbound decrypt $in0 [tacky::olm group encrypt $g [utf8 five]]] index] == 5}
set is [tacky::olm inbound to_bytes $from3]
tacky::olm inbound free $from3
set from3 [tacky::olm inbound from_bytes $is]
check "an inbound session put away keeps its first index" {[tacky::olm inbound first_index $from3] == 3}
check "bytes that are no group pickle are ENCODING" {[ecode {tacky::olm group from_bytes x}] eq $OLM_ENCODING}
check "bytes that are no inbound pickle are ENCODING" {[ecode {tacky::olm inbound from_bytes x}] eq $OLM_ENCODING}
set long [string repeat x 100000]
check "a large room message" {[dict get [tacky::olm inbound decrypt $in0 [tacky::olm group encrypt $g $long]] plaintext] eq $long}

# =============================================================================
puts "-- SAS"
set sa [tacky::olm sas new]
set sb [tacky::olm sas new]
check "a handle is olmsasN" {[string match olmsas* $sa]}
set ka [tacky::olm sas public_key $sa]
set kb [tacky::olm sas public_key $sb]
check "the public keys are base64" {[is_b64 $ka 43] && $ka ne $kb}
set info [utf8 "MATRIX_KEY_VERIFICATION_SAS|@a:x|A|$ka|@b:x|B|$kb|txn"]
check "bytes before establish are STATE" {[ecode {tacky::olm sas bytes $sa $info}] eq $OLM_STATE}
check "a mac before establish is STATE" {[ecode {tacky::olm sas mac $sa a b}] eq $OLM_STATE}
check "a key that is not base64 is ENCODING and leaves the SAS" {[ecode {tacky::olm sas establish $sa "!!"}] eq $OLM_ENCODING}
check "establish answers nothing" {[tacky::olm sas establish $sa $kb] eq "" && [tacky::olm sas establish $sb $ka] eq ""}
check "twice is STATE" {[ecode {tacky::olm sas establish $sa $kb}] eq $OLM_STATE}
set bytesA [tacky::olm sas bytes $sa $info]
check "six bytes, the same on both sides" {[string length $bytesA] == 6 && $bytesA eq [tacky::olm sas bytes $sb $info]}
check "another info, other bytes" {[tacky::olm sas bytes $sa [utf8 other]] ne $bytesA}
set macInfo [utf8 "MATRIX_KEY_VERIFICATION_MAC@a:xA@b:xBtxned25519:A"]
set mac [tacky::olm sas mac $sa [utf8 [dict get $ida ed25519]] $macInfo]
check "a MAC is 43 base64 characters" {[is_b64 $mac 43]}
check "the other side verifies it" {[tacky::olm sas verify_mac $sb [utf8 [dict get $ida ed25519]] $macInfo $mac] == 1}
check "over another input it raises CRYPTO" {[ecode {tacky::olm sas verify_mac $sb [utf8 x] $macInfo $mac}] eq $OLM_CRYPTO}
check "  saying bad MAC" {[errmsg {tacky::olm sas verify_mac $sb [utf8 x] $macInfo $mac}] eq "::tacky::olm::sas::verify_mac: bad MAC"}
check "a MAC that is not base64 is ENCODING" {[ecode {tacky::olm sas verify_mac $sb a b "!!"}] eq $OLM_ENCODING}
set sz [tacky::olm sas new]
check "a key of small order is CRYPTO" {[ecode {tacky::olm sas establish $sz [b64 [string repeat \x00 32]]}] eq $OLM_CRYPTO}
check "and spends the SAS, its public key with it" {[ecode {tacky::olm sas bytes $sz $info}] eq $OLM_STATE && [ecode {tacky::olm sas public_key $sz}] eq $OLM_STATE}
check "info that is not UTF-8 is ENCODING" {[ecode {tacky::olm sas bytes $sa \xff}] eq $OLM_ENCODING}
check "an input above U+00FF is no byte array (Tcl's own error)" {[lindex [ecode {tacky::olm sas mac $sa "\u20ac" info}] 0] ne "TACKY" && [lindex [ecode {tacky::olm sas verify_mac $sa "\u20ac" info $mac}] 0] ne "TACKY"}
foreach h [list $sa $sb $sz] { tacky::olm sas free $h }

# =============================================================================
puts "-- keypairs"
# RFC 8032, section 7.1, TEST 1.
set seed [unhex 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60]
set kp [tacky::olm keypair from_seed $seed]
check "a handle is olmkeypairN" {[string match olmkeypair* $kp]}
check "RFC 8032's public key" {[tacky::olm keypair public $kp] eq [b64 [unhex d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a]]}
check "and its signature of the empty message" {[tacky::olm keypair sign $kp ""] eq [b64 [unhex e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b]]}
check "the same seed, the same keypair" {[tacky::olm keypair public [tacky::olm keypair from_seed $seed]] eq [tacky::olm keypair public $kp]}
check "a seed of 31 bytes is ARG" {[ecode {tacky::olm keypair from_seed [string range $seed 1 end]}] eq $ARG}
set fresh [tacky::olm keypair new]
set master [utf8 {{"keys":{},"usage":["master"],"user_id":"@a:b"}}]
check "a fresh keypair signs what verify takes" {[tacky::olm verify [tacky::olm keypair public $fresh] $master [tacky::olm keypair sign $fresh $master]] == 1}
tacky::olm keypair free $fresh
tacky::olm keypair free $kp

# =============================================================================
puts "-- handles"
check "an unknown handle is ARG" {[ecode {tacky::olm account identity olmaccount999}] eq $ARG}
check "  naming it" {[errmsg {tacky::olm account identity olmaccount999}] eq "no such tacky::olm account handle: olmaccount999"}
check "a handle of another kind is ARG" {[ecode {tacky::olm session id $alice}] eq $ARG}
set gone [tacky::olm account new]
tacky::olm account free $gone
check "a freed handle is ARG" {[ecode {tacky::olm account identity $gone}] eq $ARG}
check "freeing it twice is ARG" {[ecode {tacky::olm account free $gone}] eq $ARG}
set child [interp create]
$child eval [list lappend auto_path $extdir]
$child eval {package require tacky::olm}
check "a handle is the interpreter's own" {[$child eval [list catch [list tacky::olm account identity $alice]]] == 1}
$child eval {
    set a [tacky::olm account new]
    tacky::olm account generate_one_time_keys $a 2
    set s [tacky::olm session outbound $a [dict get [tacky::olm account identity $a] curve25519] [lindex [tacky::olm account one_time_keys $a] 1]]
    set g [tacky::olm group new]
    set i [tacky::olm inbound new [tacky::olm group session_key $g]]
    set x [tacky::olm sas new]
    set k [tacky::olm keypair new]
}
interp delete $child
check "an interpreter deleted with live handles frees them and leaves ours" {[tacky::olm account identity $alice] eq $ida}

# =============================================================================
puts "-- key backup"
set bk [tacky::olm backup new]
check "a backup key is 32 bytes, fresh each time" {[string length $bk] == 32 && $bk ne [tacky::olm backup new]}
set bpub [tacky::olm backup public $bk]
check "its public key is 43 characters of base64" {[is_b64 $bpub 43]}
set sd [tacky::olm backup encrypt $bpub [utf8 {{"session_key":"é"}}]]
check "a session_data is the JSON of three base64 fields in canonical order" {[regexp {^\{"ciphertext":"[A-Za-z0-9+/]+","ephemeral":"[A-Za-z0-9+/]{43}","mac":"[A-Za-z0-9+/]{11}"\}$} $sd]}
regexp {"ciphertext":"([^"]+)","ephemeral":"([^"]+)","mac":"([^"]+)"} $sd -> sct seph smac
check "  opens with the key" {[tacky::olm backup decrypt $bk $seph $smac $sct] eq [utf8 {{"session_key":"é"}}]}
check "  and with no other" {[ecode {tacky::olm backup decrypt [tacky::olm backup new] $seph $smac $sct}] eq $OLM_CRYPTO}
check "  a field that is no base64 is ENCODING" {[ecode {tacky::olm backup decrypt $bk $seph $smac !!}] eq $OLM_ENCODING}
check "a public key that does not decode is ENCODING" {[ecode {tacky::olm backup encrypt nope x}] eq $OLM_ENCODING}
check "a backup key of 31 bytes is refused before the ABI" {[ecode {tacky::olm backup public [string range $bk 1 end]}] eq $ARG && [ecode {tacky::olm backup recovery_key x}] eq $ARG}
set rk [tacky::olm backup recovery_key $bk]
check "the recovery key: twelve groups of four, Es first" {[regexp {^Es[1-9A-HJ-NP-Za-km-z]{2}( [1-9A-HJ-NP-Za-km-z]{4}){11}$} $rk]}
check "  reads back to the key, spaces or none" {[tacky::olm backup recovery_secret $rk] eq $bk && [tacky::olm backup recovery_secret [string map {" " ""} $rk]] eq $bk}
# A typo that is no base58 digit (0 is not in the alphabet): a flipped digit
# can land on another key whose parity byte happens to hold, once in 256 runs.
set typo [string replace $rk 5 5 0]
check "  a typo is ENCODING, in words" {[ecode {tacky::olm backup recovery_secret $typo}] eq $OLM_ENCODING && [string match "*not a recovery key" [errmsg {tacky::olm backup recovery_secret $typo}]]}

# =============================================================================
puts "-- libolm's vectors (tests/client/fixtures/matrix)"
if {![file readable [file join $fixtures vectors.txt]]} {
    puts "FAIL no vectors at $fixtures"
    incr fails
} else {
    set V [dict create]
    set f [open [file join $fixtures vectors.txt]]
    foreach line [split [read $f] \n] {
        if {$line eq ""} continue
        set words [split $line " "]
        set fields [dict create]
        foreach w [lrange $words 2 end] {
            set eq [string first = $w]
            dict set fields [string range $w 0 $eq-1] [string range $w $eq+1 end]
        }
        dict set V [lindex $words 0] [lindex $words 1] $fields
    }
    close $f
    set P [dict create]
    set f [open [file join $fixtures pickles.txt]]
    foreach line [split [read $f] \n] {
        if {$line eq ""} continue
        lassign [split $line " "] name hex
        dict set P $name [unhex $hex]
    }
    close $f
    proc v {kind name field} { dict get $::V $kind $name $field }

    set ok 1
    foreach name {alice bob carol} {
        set acc [tacky::olm account from_bytes [dict get $P account_$name]]
        set id [tacky::olm account identity $acc]
        if {[dict get $id curve25519] ne [v account $name curve25519] || [dict get $id ed25519] ne [v account $name ed25519]} { set ok 0 }
        set A($name) $acc
    }
    check "libolm's accounts carry their identity keys" {$ok}
    set listed [lmap {id key} [tacky::olm account one_time_keys $A(bob)] {set key}]
    # The otk lines share their kind and name (the dict keeps the last); read
    # them in order from the file.
    set want {}
    set f [open [file join $fixtures vectors.txt]]
    foreach line [split [read $f] \n] {
        if {[string match "otk bob *" $line]} { lappend want [lindex [split [lindex [split $line] 3] =] 1] }
    }
    close $f
    # vodozemac's importer numbers the keys anew, so not in libolm's order.
    check "Bob's one-time keys are libolm's" {[lsort $listed] eq [lsort $want] && [llength $want] == 5}
    check "and his fallback key" {[lindex [tacky::olm account fallback_key $A(bob)] 1] eq [v fallback bob key]}
    foreach which {device_keys key_object} {
        check "libolm's signature over its $which verifies" {[tacky::olm verify [v signed $which key] [unhex [v signed $which json]] [v signed $which signature]] == 1}
    }
    check "and Alice signs the DeviceKeys as libolm did" {[tacky::olm account sign $A(alice) [unhex [v signed device_keys json]]] eq [v signed device_keys signature]}

    set bin [tacky::olm session inbound $A(bob) [v account alice curve25519] [v olm a1 body]]
    check "Bob accepts libolm's a1" {[dict get $bin plaintext] eq [unhex [v olm a1 plain]]}
    set bs [dict get $bin session]
    check "  a2 and a3 on the session" {[tacky::olm session decrypt $bs 0 [v olm a2 body]] eq [unhex [v olm a2 plain]] && [tacky::olm session decrypt $bs 0 [v olm a3 body]] eq [unhex [v olm a3 plain]]}
    check "  the session id is libolm's" {[tacky::olm session id $bs] eq [v session alice_after_a3 id]}
    set as [tacky::olm session from_bytes [dict get $P session_alice_after_a3]]
    check "Alice's libolm session reads b2 then b1" {[tacky::olm session decrypt $as 1 [v olm b2 body]] eq [unhex [v olm b2 plain]] && [tacky::olm session decrypt $as 1 [v olm b1 body]] eq [unhex [v olm b1 plain]]}
    set bs2 [tacky::olm session from_bytes [dict get $P session_bob_after_b2]]
    check "Bob's libolm session reads a4 and a5" {[tacky::olm session decrypt $bs2 1 [v olm a4 body]] eq [unhex [v olm a4 plain]] && [tacky::olm session decrypt $bs2 1 [v olm a5 body]] eq [unhex [v olm a5 plain]]}
    set as5 [tacky::olm session from_bytes [dict get $P session_alice_after_a5]]
    check "Alice's later session reads b4 and b3" {[tacky::olm session decrypt $as5 1 [v olm b4 body]] eq [unhex [v olm b4 plain]] && [tacky::olm session decrypt $as5 1 [v olm b3 body]] eq [unhex [v olm b3 plain]]}
    set cin [tacky::olm session inbound [tacky::olm account from_bytes [dict get $P account_bob]] [v account carol curve25519] [v olm c1 body]]
    check "Carol's c1 on Bob's fallback key" {[dict get $cin plaintext] eq [unhex [v olm c1 plain]]}

    set mi [tacky::olm inbound new [v megolm key0 key]]
    check "the Megolm session's id is libolm's" {[tacky::olm inbound id $mi] eq [v megolm key0 id]}
    set ok 1
    for {set i 0} {$i < 10} {incr i} {
        set d [tacky::olm inbound decrypt $mi [v megolm m$i ciphertext]]
        if {[dict get $d plaintext] ne [unhex [v megolm m$i plain]] || [dict get $d index] != $i} { set ok 0 }
    }
    check "its ten messages decrypt at their indices" {$ok}
    check "the export at 3 is libolm's byte for byte" {[tacky::olm inbound export $mi 3] eq [v megolm export3 key]}
    set mg [tacky::olm group from_bytes [dict get $P megolm_pickle]]
    check "the outbound session restored gives libolm's key at 10" {[tacky::olm group index $mg] == 10 && [tacky::olm group session_key $mg] eq [v megolm key10 key]}
    check "and encrypts on, read with the key from 0" {[dict get [tacky::olm inbound decrypt $mi [tacky::olm group encrypt $mg [utf8 ten]]] index] == 10}

    set lk [unhex [v backup key secret]]
    check "libolm's backup key has libolm's public key and the spec's recovery key" {[tacky::olm backup public $lk] eq [v backup key public] && [string map {" " ""} [tacky::olm backup recovery_key $lk]] eq [v backup key recovery]}
    set lplain [tacky::olm backup decrypt $lk [v backup session ephemeral] [v backup session mac] [v backup session ciphertext]]
    check "libolm's session_data opens to its BackupSessionData" {$lplain eq [unhex [v backup session plain]]}
    regexp {"session_key":"([^"]+)"} $lplain -> lexp
    set limp [tacky::olm inbound import $lexp]
    check "  whose key imports to the Megolm session at index 0" {[tacky::olm inbound id $limp] eq [v backup session id] && [tacky::olm inbound first_index $limp] == 0}
}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
