# Test-only stand-in for the PQ-OMEMO2 ratchet (profile `pq`, ext/omemo
# README's "PQ-OMEMO2" section), so omemo.tcl's PQ-OMEMO2 path is tested
# before the binding of feat/omemo-pq is merged. Installed only when the
# loaded tacky::omemo has no `tacky::omemo::ratchet pq` ensemble; with the
# real one it does nothing.
#
# It is not PQ-OMEMO2's cryptography. Sessions are the 0.3 ratchet's, marked
# pq, each <key/>'s bytes a 6-byte prefix (0x04, the KEM pre-key id, whether
# that one was a one-time key) before the 0.3 bytes. The ML-DSA-87 identity is
# a 32-byte secret spread over the 2592 bytes of its "public key", its
# "signature" an HMAC-SHA3-512 under that secret over the context and the
# message, padded to 4627 bytes: anyone holding the public key can sign, and
# only the wrong key fails. The KEM keys are random bytes after the 0x0A tag,
# signed for real by the identity (0.3's XEdDSA, as the real thing). The
# payload is AES-256-GCM under a key and IV drawn from HMAC-SHA3-512 rather
# than KMAC256, the commitment the same under another label. The transcripts
# and the hybrid fingerprint are the specification's, byte for byte (the
# suites check them against its vectors). What a test may rely on is only
# what the README says.
package provide tacky::omemopqstandin 0.1
catch {package require tacky::omemo 0.2}
package require tacky::crypto

namespace eval ::tacky::omemo::pqstandin {
    variable installed 0
    # store handle -> its PQ keys (PqNew's dict); session handle -> {kem K
    # onetime 0|1} for the sessions the stand-in made under pq.
    variable Stores {}
    variable Sessions {}
    variable STAG "\x00TACKYPQSTORE\x00"
    variable TAG "\x00TACKYPQSESS\x00"
    variable CTX monocles:omemo2:pqid:v1
    variable BATCH 32
    variable REFILL_BELOW 24
}

proc ::tacky::omemo::pqstandin::fail {name code msg} {
    return -code error -level 2 -errorcode [list TACKY tacky::omemo $code $name] $msg
}

proc ::tacky::omemo::pqstandin::u32 {n} { binary format Iu $n }
proc ::tacky::omemo::pqstandin::lv {bytes} {
    string cat [binary format Iu [string length $bytes]] $bytes
}
proc ::tacky::omemo::pqstandin::sha3 {bytes} { tacky::crypto::digest sha3-512 $bytes }
proc ::tacky::omemo::pqstandin::utf8 {s} { encoding convertto utf-8 $s }

# Splits `args` into the -profile value (legacy when absent) and the rest.
proc ::tacky::omemo::pqstandin::profile {argsVar} {
    upvar 1 $argsVar a
    set i [lsearch -exact $a -profile]
    if {$i < 0} { return legacy }
    set p [lindex $a $i+1]
    set a [lreplace $a $i $i+1]
    return $p
}
proc ::tacky::omemo::pqstandin::opt {argsVar name {default ""}} {
    upvar 1 $argsVar a
    set i [lsearch -exact $a $name]
    if {$i < 0} { return $default }
    set v [lindex $a $i+1]
    set a [lreplace $a $i $i+1]
    return $v
}

proc ::tacky::omemo::pqstandin::needed {} {
    if {[package provide tacky::omemo] eq ""} { return 0 }
    return [expr {![llength [info commands ::tacky::omemo::ratchet::pq::*]]}]
}

# ---- the specification's digests (§4.9.1, §4.9.3, §4.9.7) ----

proc ::tacky::omemo::pqstandin::kem_binding {spk pks} {
    if {![llength $pks]} {
        set manifest [binary format x64]
    } else {
        set m ""
        foreach k $pks {
            append m [u32 [dict get $k id]] [lv [dict get $k key]]
        }
        set manifest [sha3 $m]
    }
    sha3 [string cat [utf8 monocles:omemo2:kem-binding:v2] [lv [utf8 ML-KEM-1024]] \
        [u32 [dict get $spk id]] [lv [dict get $spk key]] [lv $manifest]]
}

proc ::tacky::omemo::pqstandin::bundle_transcript {ik pqik spkid spk binding} {
    string cat [utf8 monocles:omemo2:pq-bundle:v4] [lv [utf8 ML-DSA-87]] \
        [lv \x05$ik] [lv $pqik] [u32 $spkid] [lv \x05$spk] [lv $binding]
}

proc ::tacky::omemo::pqstandin::kex_transcript {sender sid ik pqik keys} {
    set entries [lmap k $keys {
        lassign $k jid rid bytes
        list [utf8 [string tolower $jid]] $rid [sha3 $bytes]
    }]
    # Sorted by (JID bytes, rid, digest).
    set entries [lsort -command [list apply {{a b} {
        set c [string compare [lindex $a 0] [lindex $b 0]]
        if {$c} { return $c }
        if {[lindex $a 1] != [lindex $b 1]} { return [expr {[lindex $a 1] < [lindex $b 1] ? -1 : 1}] }
        string compare [lindex $a 2] [lindex $b 2]
    }}] $entries]
    set t [string cat [utf8 monocles:omemo2:kex-auth:v1] [lv [utf8 ML-DSA-87]] \
        [lv [utf8 [string tolower $sender]]] [u32 $sid] [lv \x05$ik] [lv $pqik] \
        [u32 [llength $entries]]]
    foreach e $entries {
        lassign $e jid rid d
        append t [lv $jid] [u32 $rid] [lv $d]
    }
    return $t
}

proc ::tacky::omemo::pqstandin::hybrid_fp {ik pqik} {
    binary encode hex [sha3 [string cat [utf8 monocles:omemo2:ik:v2] [lv \x05$ik] [lv $pqik]]]
}

# ---- the fake ML-DSA-87 ----

proc ::tacky::omemo::pqstandin::pq_public {sk} {
    set out $sk
    set block [sha3 $sk]
    while {[string length $out] < 2592} {
        append out $block
        set block [sha3 $block]
    }
    string range $out 0 2591
}
proc ::tacky::omemo::pqstandin::pq_sign {pk bytes} {
    variable CTX
    set tag [tacky::crypto::hmac sha3-512 [string range $pk 0 31] [string cat [utf8 $CTX] $bytes]]
    string cat $tag [binary format x[expr {4627 - 64}]]
}
proc ::tacky::omemo::pqstandin::pq_verify {pk bytes sig} {
    tacky::crypto::equal [pq_sign $pk $bytes] $sig
}

# ---- the store's PQ keys ----

proc ::tacky::omemo::pqstandin::kemkey {} { string cat \x0a [tacky::crypto::random 1568] }

proc ::tacky::omemo::pqstandin::PqNew {store} {
    set st [dict create sk [tacky::crypto::random 32] next 1 spk {} retired {} pks {} tuples {}]
    dict set st spk [NewKem $store st]
    dict set st spk retired 0
    set pks {}
    for {set i 0} {$i < $::tacky::omemo::pqstandin::BATCH} {incr i} { lappend pks [NewKem $store st] }
    dict set st pks $pks
    return $st
}
proc ::tacky::omemo::pqstandin::NewKem {store stVar} {
    upvar 1 $stVar st
    set id [dict get $st next]
    dict incr st next
    set key [kemkey]
    dict create id $id key $key signature [::tacky::omemo::ratchet::store::sign_legacy $store $key] \
        made [clock seconds]
}

proc ::tacky::omemo::pqstandin::state {store} {
    variable Stores
    if {![dict exists $Stores $store] || [dict get $Stores $store] eq ""} {
        fail STATE -4 "the store has no PQ keys"
    }
    dict get $Stores $store
}

# ---- installation ----

proc ::tacky::omemo::pqstandin::install {} {
    variable installed
    if {$installed || ![needed]} return
    set installed 1
    set R ::tacky::omemo::ratchet
    foreach cmd {
        store::new store::from_bytes store::to_bytes store::free store::identity
        store::bundle store::sign fingerprint verify
        session::initiate session::restart session::accept session::encrypt_key
        session::decrypt_key session::lookahead session::prekey_lookahead
        session::prekey_identity session::profile session::to_bytes
        session::from_bytes session::free payload::seal payload::open
    } {
        rename ${R}::$cmd ${R}::${cmd}_legacy
    }
    namespace eval ${R}::pq {
        namespace export *
        namespace ensemble create
    }
    namespace eval ${R} { namespace export pq }

    proc ${R}::store::new {} {
        set s [new_legacy]
        dict set ::tacky::omemo::pqstandin::Stores $s [::tacky::omemo::pqstandin::PqNew $s]
        return $s
    }
    proc ${R}::store::to_bytes {store} {
        set b [to_bytes_legacy $store]
        set pq [dict getdef $::tacky::omemo::pqstandin::Stores $store ""]
        if {$pq eq ""} { return $b }
        string cat $::tacky::omemo::pqstandin::STAG [binary format Iu [string length $b]] $b \
            [encoding convertto utf-8 $pq]
    }
    proc ${R}::store::from_bytes {bytes} {
        set tag $::tacky::omemo::pqstandin::STAG
        if {[string range $bytes 0 [string length $tag]-1] ne $tag} {
            set s [from_bytes_legacy $bytes]
            dict set ::tacky::omemo::pqstandin::Stores $s ""
            return $s
        }
        set at [string length $tag]
        binary scan [string range $bytes $at $at+3] Iu n
        set s [from_bytes_legacy [string range $bytes $at+4 [expr {$at + 3 + $n}]]]
        dict set ::tacky::omemo::pqstandin::Stores $s \
            [encoding convertfrom utf-8 [string range $bytes [expr {$at + 4 + $n}] end]]
        return $s
    }
    proc ${R}::store::free {store} {
        dict unset ::tacky::omemo::pqstandin::Stores $store
        free_legacy $store
    }
    proc ${R}::store::identity {store args} {
        set p [::tacky::omemo::pqstandin::profile args]
        identity_legacy $store {*}[expr {$p eq "pq" ? {} : [list -profile $p]}] {*}$args
    }
    proc ${R}::store::sign {store bytes args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p eq "pq"} { set p legacy }
        sign_legacy $store $bytes -profile $p {*}$args
    }
    proc ${R}::store::pq_identity {store} {
        ::tacky::omemo::pqstandin::pq_public [dict get [::tacky::omemo::pqstandin::state $store] sk]
    }
    proc ${R}::store::bundle {store args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p ne "pq"} { return [bundle_legacy $store -profile $p {*}$args] }
        set st [::tacky::omemo::pqstandin::state $store]
        set b [bundle_legacy $store]
        set ik [identity_legacy $store]
        set spk [dict get $st spk]
        set kspk [dict create id [dict get $spk id] key [dict get $spk key] signature [dict get $spk signature]]
        set kpks [lmap k [dict get $st pks] {
            dict create id [dict get $k id] key [dict get $k key] signature [dict get $k signature]
        }]
        set pk [::tacky::omemo::pqstandin::pq_public [dict get $st sk]]
        set t [::tacky::omemo::pqstandin::bundle_transcript $ik $pk \
            [dict get $b signed_prekey id] [dict get $b signed_prekey key] \
            [::tacky::omemo::pqstandin::kem_binding $kspk $kpks]]
        dict create identity $ik signed_prekey [dict get $b signed_prekey] prekeys [dict get $b prekeys] \
            kem_signed_prekey $kspk kem_prekeys $kpks pq_identity $pk \
            pq_signature [::tacky::omemo::pqstandin::pq_sign $pk $t] \
            identity_signature [sign_legacy $store $t]
    }
    proc ${R}::store::refill_kem_prekeys {store} {
        set st [dict getdef $::tacky::omemo::pqstandin::Stores $store ""]
        if {$st eq ""} {
            dict set ::tacky::omemo::pqstandin::Stores $store [::tacky::omemo::pqstandin::PqNew $store]
            return [expr {$::tacky::omemo::pqstandin::BATCH + 1}]
        }
        set n [llength [dict get $st pks]]
        if {$n >= $::tacky::omemo::pqstandin::REFILL_BELOW} { return 0 }
        set pks [dict get $st pks]
        set made 0
        while {[llength $pks] < $::tacky::omemo::pqstandin::BATCH} {
            lappend pks [::tacky::omemo::pqstandin::NewKem $store st]
            incr made
        }
        dict set st pks $pks
        dict set ::tacky::omemo::pqstandin::Stores $store $st
        return $made
    }
    proc ${R}::store::rotate_kem_signed_prekey {store args} {
        set now [::tacky::omemo::pqstandin::opt args -now [clock seconds]]
        set st [::tacky::omemo::pqstandin::state $store]
        set old [dict get $st spk]
        dict set old retired $now
        dict lappend st retired $old
        set new [::tacky::omemo::pqstandin::NewKem $store st]
        dict set new retired 0
        dict set st spk $new
        dict set ::tacky::omemo::pqstandin::Stores $store $st
        return
    }
    proc ${R}::store::prune_kem_prekeys {store args} {
        set before [::tacky::omemo::pqstandin::opt args -before]
        set st [::tacky::omemo::pqstandin::state $store]
        set kept {}
        set gone {}
        foreach k [dict get $st retired] {
            if {[dict get $k retired] < $before} { lappend gone [dict get $k id] } else { lappend kept $k }
        }
        dict set st retired $kept
        dict set st tuples [lmap t [dict get $st tuples] {
            if {[lindex $t 0] in $gone} continue
            set t
        }]
        dict set ::tacky::omemo::pqstandin::Stores $store $st
        return [llength $gone]
    }
    proc ${R}::fingerprint {key args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p eq "pq"} {
            if {[string length $key] != 32} { ::tacky::omemo::pqstandin::fail ENCODING -2 "not a key" }
            return [binary encode hex $key]
        }
        fingerprint_legacy $key -profile $p {*}$args
    }
    proc ${R}::verify {key bytes sig args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p eq "pq"} { set p legacy }
        verify_legacy $key $bytes $sig -profile $p {*}$args
    }

    proc ${R}::pq::fingerprint {key pqkey} {
        if {[string length $key] != 32 || [string length $pqkey] != 2592} {
            ::tacky::omemo::pqstandin::fail ENCODING -2 "wrong length"
        }
        ::tacky::omemo::pqstandin::hybrid_fp $key $pqkey
    }
    proc ${R}::pq::kem_binding {args} {
        set spk [::tacky::omemo::pqstandin::opt args -kem_signed_prekey]
        set pks [::tacky::omemo::pqstandin::opt args -kem_prekeys {}]
        ::tacky::omemo::pqstandin::kem_binding $spk $pks
    }
    proc ${R}::pq::bundle_verify {bundle} {
        set S ::tacky::omemo::pqstandin
        foreach f {identity signed_prekey kem_signed_prekey pq_identity pq_signature identity_signature} {
            if {![dict exists $bundle $f]} { ${S}::fail ENCODING -2 "no $f" }
        }
        set ik [dict get $bundle identity]
        set pqik [dict get $bundle pq_identity]
        if {[string length $ik] != 32 || [string length $pqik] != 2592
                || [string length [dict get $bundle pq_signature]] != 4627
                || [string length [dict get $bundle identity_signature]] != 64} {
            ${S}::fail ENCODING -2 "wrong length"
        }
        set kems [concat [list [dict get $bundle kem_signed_prekey]] [dict getdef $bundle kem_prekeys {}]]
        foreach k $kems {
            if {[string length [dict get $k key]] != 1569 || [string index [dict get $k key] 0] ne "\x0a"
                    || [string length [dict get $k signature]] != 64} {
                ${S}::fail ENCODING -2 "not an ML-KEM-1024 key"
            }
        }
        set spk [dict get $bundle signed_prekey]
        if {![::tacky::omemo::ratchet::verify_legacy $ik \x05[dict get $spk key] [dict get $spk signature]]} { return 0 }
        foreach k $kems {
            if {![::tacky::omemo::ratchet::verify_legacy $ik [dict get $k key] [dict get $k signature]]} { return 0 }
        }
        set t [${S}::bundle_transcript $ik $pqik [dict get $spk id] [dict get $spk key] \
            [${S}::kem_binding [dict get $bundle kem_signed_prekey] [dict getdef $bundle kem_prekeys {}]]]
        if {![${S}::pq_verify $pqik $t [dict get $bundle pq_signature]]} { return 0 }
        if {![::tacky::omemo::ratchet::verify_legacy $ik $t [dict get $bundle identity_signature]]} { return 0 }
        return 1
    }
    proc ${R}::pq::kex_auth_sign {store args} {
        set S ::tacky::omemo::pqstandin
        set sender [${S}::opt args -sender]
        set sid [${S}::opt args -sid]
        set keys [${S}::opt args -keys]
        set pk [${S}::pq_public [dict get [${S}::state $store] sk]]
        set t [${S}::kex_transcript $sender $sid [::tacky::omemo::ratchet::store::identity_legacy $store] $pk $keys]
        dict create pq_identity $pk pq_signature [${S}::pq_sign $pk $t] \
            identity_signature [::tacky::omemo::ratchet::store::sign_legacy $store $t]
    }
    proc ${R}::pq::kex_auth_verify {args} {
        set S ::tacky::omemo::pqstandin
        set sender [${S}::opt args -sender]
        set sid [${S}::opt args -sid]
        set ik [${S}::opt args -identity]
        set pqik [${S}::opt args -pq_identity]
        set pqsig [${S}::opt args -pq_signature]
        set iksig [${S}::opt args -identity_signature]
        set keys [${S}::opt args -keys]
        if {[string length $ik] != 32 || [string length $pqik] != 2592
                || [string length $pqsig] != 4627 || [string length $iksig] != 64} {
            ${S}::fail ENCODING -2 "wrong length"
        }
        set t [${S}::kex_transcript $sender $sid $ik $pqik $keys]
        expr {[${S}::pq_verify $pqik $t $pqsig] && [::tacky::omemo::ratchet::verify_legacy $ik $t $iksig]}
    }

    # -- sessions --
    proc ${R}::session::initiate {store args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p ne "pq"} { return [initiate_legacy $store -profile $p {*}$args] }
        set S ::tacky::omemo::pqstandin
        set bundle [${S}::opt args -bundle]
        set prekey [${S}::opt args -prekey]
        set kem [${S}::opt args -kem_prekey]
        ${S}::opt args -registration
        set opts [${S}::BundleOpts $bundle $prekey $kem kemId onetime]
        set s [initiate_legacy $store {*}$opts]
        dict set ${S}::Sessions $s [dict create kem $kemId onetime $onetime]
        return $s
    }
    proc ${R}::session::restart {sess store args} {
        set S ::tacky::omemo::pqstandin
        if {![dict exists [set ${S}::Sessions] $sess]} { return [restart_legacy $sess $store {*}$args] }
        set bundle [${S}::opt args -bundle]
        set prekey [${S}::opt args -prekey]
        set kem [${S}::opt args -kem_prekey]
        set opts [${S}::BundleOpts $bundle $prekey $kem kemId onetime]
        restart_legacy $sess $store {*}$opts
        dict set ${S}::Sessions $sess [dict create kem $kemId onetime $onetime]
        return
    }
    proc ${R}::session::accept {store bytes args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p ne "pq"} { return [accept_legacy $store $bytes -profile $p {*}$args] }
        set S ::tacky::omemo::pqstandin
        lassign [${S}::Strip $bytes] kem onetime inner
        set used [${S}::UseKem $store $kem $onetime $inner]
        set r [accept_legacy $store $inner]
        dict set ${S}::Sessions [dict get $r session] [dict create kem 0 onetime 0]
        dict set r used_kem_prekey $used
        return $r
    }
    proc ${R}::session::encrypt_key {sess store material} {
        set S ::tacky::omemo::pqstandin
        if {![dict exists [set ${S}::Sessions] $sess]} { return [encrypt_key_legacy $sess $store $material] }
        if {[string length $material] != 32} { ${S}::fail ENCODING -2 "not a message key" }
        set w [encrypt_key_legacy $sess $store $material]
        set info [dict get [set ${S}::Sessions] $sess]
        set kem [expr {[dict get $w prekey] ? [dict get $info kem] : 0}]
        dict set w bytes [string cat \x04 [binary format Iu $kem] \
            [binary format cu [dict get $info onetime]] [dict get $w bytes]]
        return $w
    }
    proc ${R}::session::decrypt_key {sess store bytes prekey} {
        set S ::tacky::omemo::pqstandin
        if {![dict exists [set ${S}::Sessions] $sess]} { return [decrypt_key_legacy $sess $store $bytes $prekey] }
        lassign [${S}::Strip $bytes] kem onetime inner
        set used 0
        set kex [expr {![catch {prekey_identity_legacy $inner}]}]
        if {$kex} {
            # A new base key consumes a KEM pre-key; a repeat of the exchange
            # the session was made from does not.
            set used [${S}::UseKem $store $kem $onetime $inner 1]
        }
        set r [decrypt_key_legacy $sess $store $inner $kex]
        dict set r used_kem_prekey $used
        return $r
    }
    proc ${R}::session::lookahead {sess bytes prekey} {
        set S ::tacky::omemo::pqstandin
        if {[dict exists [set ${S}::Sessions] $sess]} { set bytes [lindex [${S}::Strip $bytes] 2] }
        lookahead_legacy $sess $bytes $prekey
    }
    proc ${R}::session::prekey_lookahead {bytes args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p eq "pq"} { return [prekey_lookahead_legacy [lindex [::tacky::omemo::pqstandin::Strip $bytes] 2]] }
        prekey_lookahead_legacy $bytes -profile $p {*}$args
    }
    proc ${R}::session::prekey_identity {bytes args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p eq "pq"} { return [prekey_identity_legacy [lindex [::tacky::omemo::pqstandin::Strip $bytes] 2]] }
        prekey_identity_legacy $bytes -profile $p {*}$args
    }
    proc ${R}::session::profile {sess} {
        if {[dict exists $::tacky::omemo::pqstandin::Sessions $sess]} { return pq }
        profile_legacy $sess
    }
    proc ${R}::session::to_bytes {sess} {
        set S ::tacky::omemo::pqstandin
        set b [to_bytes_legacy $sess]
        if {![dict exists [set ${S}::Sessions] $sess]} { return $b }
        set info [dict get [set ${S}::Sessions] $sess]
        string cat [set ${S}::TAG] [binary format Iu [dict get $info kem]] \
            [binary format cu [dict get $info onetime]] $b
    }
    proc ${R}::session::from_bytes {bytes} {
        set S ::tacky::omemo::pqstandin
        set tag [set ${S}::TAG]
        set n [string length $tag]
        if {[string range $bytes 0 $n-1] ne $tag} { return [from_bytes_legacy $bytes] }
        binary scan [string range $bytes $n $n+4] Iucu kem onetime
        set s [from_bytes_legacy [string range $bytes $n+5 end]]
        dict set ${S}::Sessions $s [dict create kem $kem onetime $onetime]
        return $s
    }
    proc ${R}::session::free {sess} {
        dict unset ::tacky::omemo::pqstandin::Sessions $sess
        free_legacy $sess
    }

    # -- payloads --
    proc ${R}::payload::seal {plaintext args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p ne "pq"} { return [seal_legacy $plaintext -profile $p {*}$args] }
        set S ::tacky::omemo::pqstandin
        set b [${S}::Binding args]
        set mk [tacky::crypto::random 32]
        lassign [${S}::Derive $mk $b] key iv commit
        dict create ciphertext [tacky::crypto::aead_seal $key $iv $b $plaintext] key_material $mk \
            commit $commit
    }
    proc ${R}::payload::open {material iv ciphertext args} {
        set p [::tacky::omemo::pqstandin::profile args]
        if {$p ne "pq"} { return [open_legacy $material $iv $ciphertext -profile $p {*}$args] }
        set S ::tacky::omemo::pqstandin
        set commit [${S}::opt args -commit]
        set b [${S}::Binding args]
        if {[string length $material] != 32 || [string length $commit] != 64 || $iv ne ""} {
            ${S}::fail ENCODING -2 "malformed"
        }
        lassign [${S}::Derive $material $b] key iv2 c2
        if {![tacky::crypto::equal $c2 $commit]} { ${S}::fail CRYPTO -3 "commitment" }
        if {[catch {tacky::crypto::aead_open $key $iv2 $b $ciphertext} pt]} { ${S}::fail CRYPTO -3 "tag" }
        return $pt
    }
}

proc ::tacky::omemo::pqstandin::Binding {argsVar} {
    upvar 1 $argsVar a
    set sender [opt a -sender]
    set recipient [opt a -recipient]
    set sid [opt a -sid]
    string cat OMEMO2 \x00 [utf8 $sender] \x00 [utf8 $recipient] \x00 [u32 $sid]
}
proc ::tacky::omemo::pqstandin::Derive {mk binding} {
    set d [tacky::crypto::hmac sha3-512 $mk [string cat payload $binding]]
    list [string range $d 0 31] [string range $d 32 43] \
        [tacky::crypto::hmac sha3-512 $mk [string cat commit $binding]]
}

# The 0.3 initiate options of a pq BUNDLE, the KEM key named (or the signed
# one) into $kemVar and whether it was a one-time key into $oneVar; checks
# what bundle_verify does (CRYPTO when it fails).
proc ::tacky::omemo::pqstandin::BundleOpts {bundle prekey kem kemVar oneVar} {
    upvar 1 $kemVar kemId $oneVar onetime
    if {![::tacky::omemo::ratchet::pq::bundle_verify $bundle]} { fail CRYPTO -3 "the bundle does not verify" }
    set opts [list -identity [dict get $bundle identity] -signed_prekey [dict get $bundle signed_prekey]]
    if {$prekey ne ""} {
        set pk [lsearch -inline -index 1 -exact [dict get $bundle prekeys] $prekey]
        if {$pk eq ""} {
            foreach k [dict get $bundle prekeys] { if {[dict get $k id] == $prekey} { set pk $k } }
        }
        if {$pk eq ""} { fail ENCODING -2 "no pre-key $prekey" }
        lappend opts -prekey [dict create id [dict get $pk id] key [dict get $pk key]]
    }
    if {$kem ne ""} {
        set found 0
        foreach k [dict get $bundle kem_prekeys] { if {[dict get $k id] == $kem} { set found 1 } }
        if {!$found} { fail ENCODING -2 "no KEM pre-key $kem" }
        set kemId $kem
        set onetime 1
    } else {
        set kemId [dict get $bundle kem_signed_prekey id]
        set onetime 0
    }
    return $opts
}

# {kem onetime inner} of a pq <key/>'s bytes.
proc ::tacky::omemo::pqstandin::Strip {bytes} {
    if {[string length $bytes] < 7 || [string index $bytes 0] ne "\x04"} {
        fail ENCODING -2 "not a PQ-OMEMO2 message"
    }
    binary scan [string range $bytes 1 5] Iucu kem onetime
    list $kem $onetime [string range $bytes 6 end]
}

# The KEM pre-key a key exchange names, consumed (a one-time key) or its
# tuple recorded (the signed one): its id, 0 for the signed one. $repeatOk: a
# repeat of the exchange that made the session (decrypt_key) is no reuse.
proc ::tacky::omemo::pqstandin::UseKem {store kem onetime inner {repeatOk 0}} {
    variable Stores
    set st [state $store]
    if {$onetime} {
        set pks [dict get $st pks]
        set i [lsearch -index 1 -exact $pks $kem]
        if {$i < 0} {
            foreach k $pks { if {[dict get $k id] == $kem} { set i [lsearch -exact $pks $k] } }
        }
        if {$i < 0} {
            if {$repeatOk} { return 0 }
            fail PREKEY -9 "no KEM pre-key $kem"
        }
        dict set st pks [lreplace $pks $i $i]
        dict set Stores $store $st
        return $kem
    }
    set ids [list [dict get $st spk id]]
    foreach k [dict get $st retired] { lappend ids [dict get $k id] }
    if {$kem ni $ids} { fail PREKEY -9 "no KEM signed pre-key $kem" }
    set t [list $kem [binary encode hex [tacky::crypto::digest sha-256 $inner]]]
    if {$t in [dict get $st tuples]} {
        if {$repeatOk} { return 0 }
        fail STATE -4 "a last-resort tuple used before"
    }
    dict lappend st tuples $t
    dict set Stores $store $st
    return 0
}

::tacky::omemo::pqstandin::install
