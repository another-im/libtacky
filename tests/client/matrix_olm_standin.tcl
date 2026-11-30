# A test-only stand-in for the package tacky::olm (ext/olm over tacky-olm,
# vodozemac: matrix-e2ee-design.md section 3.1), so tacky/xmpp/matrix.tcl and
# modules/matrix.tcl run their suites before that binding is merged.
# Installed only when `package require tacky::olm` finds no binding (or
# TACKY_OLM_STANDIN=1 asks for it); with the real one it installs nothing,
# and the suites run on that.
#
# Not Olm, not Megolm, not Ed25519 and not X25519: canned constructions over
# tacky::crypto's digests, HMAC and AES-GCM, with the binding's commands,
# argument orders, result shapes and failures, so a session made by one
# account opens only what it should, a Megolm session decrypts only from the
# index it was exported at, a signature verifies only over its own bytes and
# a SAS between two handles agrees. Nothing is secret here: a signature is an
# HMAC keyed by the public key, a session's secret is a digest of public
# keys. The vectors of tests/client/fixtures/matrix (libolm's) therefore
# only pass on the real binding; the suites skip them on this one.
#
#   tacky::olm account new|from_bytes BYTES|to_bytes H|free H|identity H|sign H BYTES
#   tacky::olm account generate_one_time_keys H N|one_time_keys H|max_one_time_keys H
#   tacky::olm account generate_fallback_key H|fallback_key H|forget_fallback_key H|mark_published H
#   tacky::olm session outbound ACC THEIR_IDENTITY THEIR_OTK
#   tacky::olm session inbound ACC THEIR_IDENTITY BODY -> {session S plaintext P}
#   tacky::olm session id|encrypt|decrypt|has_received|to_bytes|from_bytes|free
#   tacky::olm group new|id|session_key|encrypt|index|to_bytes|from_bytes|free
#   tacky::olm inbound new|import|id|decrypt|export|first_index|to_bytes|from_bytes|free
#   tacky::olm verify ED25519 BYTES SIG
#   tacky::olm sas new|public_key|establish|bytes|mac|verify_mac|free
#   tacky::olm keypair new|from_seed|public|sign|free
#
# Errors as the binding raises them: {TACKY tacky::olm -3 OLM CRYPTO} for a
# refusal (a message that does not open, a signature that does not verify, a
# key not ours), {TACKY tacky::olm 1 ARG} for a malformed argument,
# {TACKY tacky::olm -4 OLM STATE} for a handle used out of turn (an
# established SAS established again).
package provide tacky::matrixolmstandin 0.1
package require tacky::crypto

namespace eval ::tacky::olm::standin {
    variable installed 0
    # 1 when the stand-in is what tacky::olm is (no binding was found).
    variable active 0
    variable Seq 0
    # handle -> its state dict
    variable H
    array set H {}
}

proc ::tacky::olm::standin::install {} {
    variable installed
    if {$installed} return
    set installed 1
    # A real binding on the path wins, unless TACKY_OLM_STANDIN=1 asks for
    # the stand-in all the same (the suites run on both).
    set forced [expr {[info exists ::env(TACKY_OLM_STANDIN)] && $::env(TACKY_OLM_STANDIN) eq "1"}]
    if {!$forced && ![catch {package require tacky::olm}]} return
    namespace eval ::tacky::olm {
        namespace ensemble create -command ::tacky::olm -map {
            account ::tacky::olm::standin::Account
            session ::tacky::olm::standin::Session
            group   ::tacky::olm::standin::Group
            inbound ::tacky::olm::standin::Inbound
            verify  ::tacky::olm::standin::Verify
            sas     ::tacky::olm::standin::Sas
            keypair ::tacky::olm::standin::Keypair
        }
    }
    package forget tacky::olm
    package provide tacky::olm 0.1
    set ::tacky::olm::standin::active 1
}

# The binding's errorcodes: {TACKY tacky::olm 1 ARG} for an argument it
# refuses, {TACKY tacky::olm STATUS OLM NAME} for the ABI's statuses (-3
# CRYPTO for what does not open or verify, -4 STATE for a handle used out of
# turn). Called with the stand-in's own words 1 ARG, 2 OLM, 3 STATE.
proc ::tacky::olm::standin::Err {code word msg} {
    switch -- $word {
        ARG   { set ec {TACKY tacky::olm 1 ARG} }
        STATE { set ec {TACKY tacky::olm -4 OLM STATE} }
        default { set ec {TACKY tacky::olm -3 OLM CRYPTO} }
    }
    return -code error -level 2 -errorcode $ec $msg
}

proc ::tacky::olm::standin::b64 {bytes} { string trimright [binary encode base64 $bytes] = }
proc ::tacky::olm::standin::unb64 {text} {
    set t [string trimright $text =]
    if {![regexp {^[A-Za-z0-9+/]*$} $t] || [string length $t] % 4 == 1} {
        Err 1 ARG "not base64"
    }
    binary decode base64 $t[string repeat = [expr {(4 - [string length $t] % 4) % 4}]]
}
proc ::tacky::olm::standin::sha {bytes} { ::tacky::crypto::digest sha-256 $bytes }
proc ::tacky::olm::standin::hmac {key bytes} { ::tacky::crypto::hmac sha-256 $key $bytes }

proc ::tacky::olm::standin::New {kind state} {
    variable H
    variable Seq
    set h olm$kind[incr Seq]
    set H($h) $state
    return $h
}
proc ::tacky::olm::standin::Get {kind h} {
    variable H
    if {![string match olm$kind* $h] || ![info exists H($h)]} { Err 1 ARG "no $kind handle $h" }
    return $H($h)
}
proc ::tacky::olm::standin::Put {h state} { set ::tacky::olm::standin::H($h) $state }
proc ::tacky::olm::standin::Free {h} { unset -nocomplain ::tacky::olm::standin::H($h) }

# A pickle: the state dict as UTF-8, with a tag so one kind's bytes are not
# read as another's.
proc ::tacky::olm::standin::ToBytes {kind state} {
    encoding convertto utf-8 [list standin $kind $state]
}
proc ::tacky::olm::standin::FromBytes {kind bytes} {
    if {[catch {encoding convertfrom utf-8 $bytes} text] || [catch {llength $text} n] || $n != 3
            || [lindex $text 0] ne "standin" || [lindex $text 1] ne $kind
            || [catch {dict size [lindex $text 2]}]} {
        Err 2 OLM "not a $kind pickle"
    }
    New $kind [lindex $text 2]
}

# The "Ed25519" of the stand-in: the public key is a digest of the seed, a
# signature HMAC-SHA-512 keyed by the public key.
proc ::tacky::olm::standin::EdPublic {seed} { sha ed25519|$seed }
proc ::tacky::olm::standin::EdSign {pub bytes} { ::tacky::crypto::hmac sha-512 $pub $bytes }

# HKDF-SHA-256, no salt (RFC 5869).
proc ::tacky::olm::standin::hkdf {ikm info len} {
    set prk [hmac [string repeat \0 32] $ikm]
    set out ""
    set t ""
    for {set i 1} {[string length $out] < $len} {incr i} {
        set t [hmac $prk $t$info[binary format c $i]]
        append out $t
    }
    string range $out 0 [expr {$len - 1}]
}

# ---- account ----------------------------------------------------------------

proc ::tacky::olm::standin::Account {sub args} {
    switch -- $sub {
        new {
            lassign [::tacky::crypto::generate_keypair] priv pub
            set seed [::tacky::crypto::random 32]
            return [New account [dict create curve [b64 $pub] ed [b64 [EdPublic $seed]] \
                seed [b64 $seed] otks {} next 1 fallback {} prev_fallback {}]]
        }
        from_bytes { return [FromBytes account [lindex $args 0]] }
        to_bytes { return [ToBytes account [Get account [lindex $args 0]]] }
        free { Free [lindex $args 0]; return }
        identity {
            set a [Get account [lindex $args 0]]
            return [dict create curve25519 [dict get $a curve] ed25519 [dict get $a ed]]
        }
        sign {
            lassign $args h bytes
            set a [Get account $h]
            return [b64 [EdSign [unb64 [dict get $a ed]] $bytes]]
        }
        generate_one_time_keys {
            lassign $args h n
            if {![string is integer -strict $n] || $n < 0} { Err 1 ARG "a count" }
            set a [Get account $h]
            for {set i 0} {$i < $n} {incr i} {
                set id [b64 [binary format W [dict get $a next]]]
                dict incr a next
                dict set a otks $id [dict create pub [b64 [::tacky::crypto::random 32]] published 0]
            }
            # vodozemac keeps at most 100: the oldest go.
            set ids [dict keys [dict get $a otks]]
            while {[llength $ids] > 100} {
                dict unset a otks [lindex $ids 0]
                set ids [lrange $ids 1 end]
            }
            Put $h $a
            return
        }
        one_time_keys {
            set a [Get account [lindex $args 0]]
            set out {}
            dict for {id k} [dict get $a otks] {
                if {![dict get $k published]} { lappend out $id [dict get $k pub] }
            }
            return $out
        }
        max_one_time_keys { Get account [lindex $args 0]; return 50 }
        generate_fallback_key {
            set h [lindex $args 0]
            set a [Get account $h]
            if {[dict get $a fallback] ne ""} { dict set a prev_fallback [dict get $a fallback] }
            set id [b64 [binary format W [dict get $a next]]]
            dict incr a next
            dict set a fallback [dict create id $id pub [b64 [::tacky::crypto::random 32]] published 0]
            Put $h $a
            return
        }
        fallback_key {
            set a [Get account [lindex $args 0]]
            set f [dict get $a fallback]
            if {$f eq "" || [dict get $f published]} { return {} }
            return [list [dict get $f id] [dict get $f pub]]
        }
        forget_fallback_key {
            set h [lindex $args 0]
            set a [Get account $h]
            set had [expr {[dict get $a prev_fallback] ne ""}]
            dict set a prev_fallback {}
            Put $h $a
            return $had
        }
        mark_published {
            set h [lindex $args 0]
            set a [Get account $h]
            dict for {id k} [dict get $a otks] { dict set a otks $id published 1 }
            if {[dict get $a fallback] ne ""} { dict set a fallback published 1 }
            Put $h $a
            return
        }
    }
    Err 1 ARG "unknown account subcommand $sub"
}

# ---- Olm sessions -------------------------------------------------------------

proc ::tacky::olm::standin::SessionSecret {initiator responder otk} {
    sha olm|[unb64 $initiator]|[unb64 $responder]|[unb64 $otk]
}

proc ::tacky::olm::standin::SessionNew {secret initiator theirIdentity otk ourIdentity} {
    New session [dict create secret [b64 $secret] initiator $initiator their $theirIdentity \
        ours $ourIdentity otk $otk sent 0 got {} received 0]
}

proc ::tacky::olm::standin::Seal {secret dir ctr plain} {
    set key [hmac [unb64 $secret] key|$dir|$ctr]
    set iv [string range [hmac [unb64 $secret] iv|$dir|$ctr] 0 11]
    ::tacky::crypto::aead_seal $key $iv $dir $plain
}

proc ::tacky::olm::standin::Open {secret dir ctr ct} {
    set key [hmac [unb64 $secret] key|$dir|$ctr]
    set iv [string range [hmac [unb64 $secret] iv|$dir|$ctr] 0 11]
    if {[catch {::tacky::crypto::aead_open $key $iv $dir $ct} p]} { Err 2 OLM "the message does not open" }
    return $p
}

# A body: "P" + sender identity (32) + one-time key (32) + inner for a
# pre-key message, "N" + inner otherwise; inner = direction (I or R) +
# counter (4) + ciphertext.
proc ::tacky::olm::standin::Inner {body} {
    if {[catch {unb64 $body} b]} { Err 2 OLM "not a message" }
    set kind [string index $b 0]
    if {$kind eq "P"} {
        if {[string length $b] < 70} { Err 2 OLM "a short pre-key message" }
        return [list P [b64 [string range $b 1 32]] [b64 [string range $b 33 64]] \
            [string index $b 65] [string range $b 66 69] [string range $b 70 end]]
    }
    if {$kind eq "N"} {
        if {[string length $b] < 6} { Err 2 OLM "a short message" }
        return [list N "" "" [string index $b 1] [string range $b 2 5] [string range $b 6 end]]
    }
    Err 2 OLM "not a message"
}

proc ::tacky::olm::standin::Session {sub args} {
    switch -- $sub {
        outbound {
            lassign $args acc theirIdentity theirOtk
            set a [Get account $acc]
            foreach k [list $theirIdentity $theirOtk] {
                if {[catch {unb64 $k} raw] || [string length $raw] != 32} { Err 1 ARG "a Curve25519 key" }
            }
            return [SessionNew [SessionSecret [dict get $a curve] $theirIdentity $theirOtk] \
                1 $theirIdentity $theirOtk [dict get $a curve]]
        }
        inbound {
            lassign $args acc theirIdentity body
            set a [Get account $acc]
            lassign [Inner $body] kind ident otk dir ctr ct
            if {$kind ne "P"} { Err 2 OLM "not a pre-key message" }
            if {$ident ne $theirIdentity} { Err 2 OLM "the pre-key message is from another identity" }
            # The one-time key consumed, or a fallback key used.
            set found 0
            dict for {id k} [dict get $a otks] {
                if {[dict get $k pub] eq $otk} { dict unset a otks $id; set found 1; break }
            }
            if {!$found} {
                foreach f {fallback prev_fallback} {
                    if {[dict get $a $f] ne "" && [dict get $a $f pub] eq $otk} { set found 1 }
                }
            }
            if {!$found} { Err 2 OLM "no such one-time key" }
            set secret [SessionSecret $theirIdentity [dict get $a curve] $otk]
            binary scan $ctr I n
            set plain [Open [b64 $secret] $dir $n $ct]
            Put $acc $a
            set s [SessionNew $secret 0 $theirIdentity $otk [dict get $a curve]]
            set st [Get session $s]
            dict set st got [list $n]
            dict set st received 1
            Put $s $st
            return [dict create session $s plaintext $plain]
        }
        id {
            set s [Get session [lindex $args 0]]
            return [b64 [sha id|[unb64 [dict get $s secret]]]]
        }
        encrypt {
            lassign $args h plain
            set s [Get session $h]
            set dir [expr {[dict get $s initiator] ? "I" : "R"}]
            set n [dict get $s sent]
            dict incr s sent
            Put $h $s
            set inner $dir[binary format I $n][Seal [dict get $s secret] $dir $n $plain]
            if {[dict get $s initiator] && ![dict get $s received]} {
                return [dict create type 0 body [b64 P[unb64 [dict get $s ours]][unb64 [dict get $s otk]]$inner]]
            }
            return [dict create type 1 body [b64 N$inner]]
        }
        decrypt {
            lassign $args h type body
            set s [Get session $h]
            lassign [Inner $body] kind ident otk dir ctr ct
            if {($type == 0) != ($kind eq "P")} { Err 2 OLM "the message type does not match" }
            if {$kind eq "P" && ($ident ne [dict get $s their] || $otk ne [dict get $s otk])} {
                Err 2 OLM "a pre-key message of another session"
            }
            set ours [expr {[dict get $s initiator] ? "I" : "R"}]
            if {$dir eq $ours} { Err 2 OLM "our own direction" }
            binary scan $ctr I n
            if {$n in [dict get $s got]} { Err 2 OLM "a message decrypted already" }
            set plain [Open [dict get $s secret] $dir $n $ct]
            dict lappend s got $n
            dict set s received 1
            Put $h $s
            return $plain
        }
        has_received { return [dict get [Get session [lindex $args 0]] received] }
        to_bytes { return [ToBytes session [Get session [lindex $args 0]]] }
        from_bytes { return [FromBytes session [lindex $args 0]] }
        free { Free [lindex $args 0]; return }
    }
    Err 1 ARG "unknown session subcommand $sub"
}

# ---- Megolm -----------------------------------------------------------------
#
# A session: a ratchet R_i (R_{i+1} = SHA-256(R_i)), its id 32 random bytes.
# The session key is 0x02 + index (4) + R + id; an export 0x01 + the same; a
# ciphertext 0x03 + index (4) + AES-GCM under HMAC(R_i) with the id as data.

proc ::tacky::olm::standin::Advance {r from to} {
    for {set i $from} {$i < $to} {incr i} { set r [sha $r] }
    return $r
}

proc ::tacky::olm::standin::Group {sub args} {
    switch -- $sub {
        new {
            return [New group [dict create r [b64 [::tacky::crypto::random 32]] \
                id [b64 [::tacky::crypto::random 32]] index 0]]
        }
        id { return [dict get [Get group [lindex $args 0]] id] }
        index { return [dict get [Get group [lindex $args 0]] index] }
        session_key {
            set g [Get group [lindex $args 0]]
            return [b64 \x02[binary format I [dict get $g index]][unb64 [dict get $g r]][unb64 [dict get $g id]]]
        }
        encrypt {
            lassign $args h plain
            set g [Get group $h]
            set i [dict get $g index]
            set r [unb64 [dict get $g r]]
            set key [hmac $r megolm]
            set iv [string range [hmac $r iv] 0 11]
            set ct \x03[binary format I $i][::tacky::crypto::aead_seal $key $iv [unb64 [dict get $g id]] $plain]
            dict set g r [b64 [sha $r]]
            dict set g index [expr {$i + 1}]
            Put $h $g
            return [b64 $ct]
        }
        to_bytes { return [ToBytes group [Get group [lindex $args 0]]] }
        from_bytes { return [FromBytes group [lindex $args 0]] }
        free { Free [lindex $args 0]; return }
    }
    Err 1 ARG "unknown group subcommand $sub"
}

proc ::tacky::olm::standin::KeyParts {text version} {
    if {[catch {unb64 $text} b] || [string length $b] != 69 || [string index $b 0] ne [format %c $version]} {
        Err 2 OLM "not a session key"
    }
    binary scan [string range $b 1 4] Iu i
    list $i [b64 [string range $b 5 36]] [b64 [string range $b 37 68]]
}

proc ::tacky::olm::standin::Inbound {sub args} {
    switch -- $sub {
        new - import {
            lassign [KeyParts [lindex $args 0] [expr {$sub eq "new" ? 2 : 1}]] i r id
            return [New inbound [dict create first $i r $r id $id]]
        }
        id { return [dict get [Get inbound [lindex $args 0]] id] }
        first_index { return [dict get [Get inbound [lindex $args 0]] first] }
        decrypt {
            lassign $args h ct
            set s [Get inbound $h]
            if {[catch {unb64 $ct} b] || [string length $b] < 21 || [string index $b 0] ne "\x03"} {
                Err 2 OLM "not a Megolm message"
            }
            binary scan [string range $b 1 4] Iu i
            if {$i < [dict get $s first]} { Err 3 STATE "unknown message index $i" }
            set r [Advance [unb64 [dict get $s r]] [dict get $s first] $i]
            set key [hmac $r megolm]
            set iv [string range [hmac $r iv] 0 11]
            if {[catch {::tacky::crypto::aead_open $key $iv [unb64 [dict get $s id]] [string range $b 5 end]} p]} {
                Err 2 OLM "the message does not open"
            }
            return [dict create plaintext $p index $i]
        }
        export {
            lassign $args h index
            set s [Get inbound $h]
            if {![string is integer -strict $index] || $index < [dict get $s first]} {
                Err 2 OLM "the session is not known at $index"
            }
            set r [Advance [unb64 [dict get $s r]] [dict get $s first] $index]
            return [b64 \x01[binary format I $index]$r[unb64 [dict get $s id]]]
        }
        to_bytes { return [ToBytes inbound [Get inbound [lindex $args 0]]] }
        from_bytes { return [FromBytes inbound [lindex $args 0]] }
        free { Free [lindex $args 0]; return }
    }
    Err 1 ARG "unknown inbound subcommand $sub"
}

proc ::tacky::olm::standin::Verify {ed bytes sig} {
    if {[catch {unb64 $ed} pub] || [string length $pub] != 32} { Err 1 ARG "an Ed25519 key" }
    if {[catch {unb64 $sig} s] || [string length $s] != 64} { Err 2 OLM "bad signature" }
    if {![::tacky::crypto::equal [EdSign $pub $bytes] $s]} { Err 2 OLM "bad signature" }
    return 1
}

# ---- SAS ------------------------------------------------------------------------

proc ::tacky::olm::standin::Sas {sub args} {
    switch -- $sub {
        new {
            return [New sas [dict create pub [b64 [::tacky::crypto::random 32]] shared ""]]
        }
        public_key { return [dict get [Get sas [lindex $args 0]] pub] }
        establish {
            lassign $args h theirs
            set s [Get sas $h]
            if {[dict get $s shared] ne ""} { Err 3 STATE "established already" }
            if {[catch {unb64 $theirs} t] || [string length $t] != 32} { Err 2 OLM "not a Curve25519 key" }
            set pair [lsort [list [dict get $s pub] $theirs]]
            dict set s shared [b64 [sha sas|[join $pair |]]]
            Put $h $s
            return
        }
        bytes {
            lassign $args h info
            set s [Get sas $h]
            if {[dict get $s shared] eq ""} { Err 3 STATE "not established" }
            return [hkdf [unb64 [dict get $s shared]] $info 6]
        }
        mac {
            lassign $args h input info
            set s [Get sas $h]
            if {[dict get $s shared] eq ""} { Err 3 STATE "not established" }
            return [b64 [hmac [hkdf [unb64 [dict get $s shared]] $info 32] $input]]
        }
        verify_mac {
            lassign $args h input info mac
            set s [Get sas $h]
            if {[dict get $s shared] eq ""} { Err 3 STATE "not established" }
            set want [b64 [hmac [hkdf [unb64 [dict get $s shared]] $info 32] $input]]
            if {$want ne $mac} { Err 2 OLM "bad MAC" }
            return 1
        }
        free { Free [lindex $args 0]; return }
    }
    Err 1 ARG "unknown sas subcommand $sub"
}

proc ::tacky::olm::standin::Keypair {sub args} {
    switch -- $sub {
        new { return [New keypair [dict create seed [b64 [::tacky::crypto::random 32]]]] }
        from_seed {
            set seed [lindex $args 0]
            if {[string length $seed] != 32} { Err 1 ARG "a seed is 32 bytes" }
            return [New keypair [dict create seed [b64 $seed]]]
        }
        public { return [b64 [EdPublic [unb64 [dict get [Get keypair [lindex $args 0]] seed]]]] }
        sign {
            lassign $args h bytes
            set k [Get keypair $h]
            return [b64 [EdSign [EdPublic [unb64 [dict get $k seed]]] $bytes]]
        }
        free { Free [lindex $args 0]; return }
    }
    Err 1 ARG "unknown keypair subcommand $sub"
}

::tacky::olm::standin::install
