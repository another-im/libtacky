# Test-only stand-ins for what the OMEMO 2 work's other halves provide, so
# omemo.tcl's OMEMO 2 path is tested before they are merged:
#
#   Contract A (omemo2-spec.md): the ratchet binding's `-profile v2` forms,
#       `identity_convert` and `session profile`. Installed only when the
#       loaded tacky::omemo does not take `-profile v2` (the binding of
#       feat/omemo2-ratchet does, and then this half does nothing).
#   Contract B: ::tacky::xmpp::sce (wrap, serialize, parse, unwrap), in the
#       final shape feat/omemo2-sce gives it. Installed only when no
#       tacky::xmpp::sce package can be had.
#
# The ratchet stand-in is not OMEMO 2's cryptography: it runs OMEMO 2's
# commands over the 0.3 ratchet, with distinct encodings so that a caller
# mixing them up fails. Its "Ed25519" identity is the X25519 key XORed with a
# fixed mask (so identity_convert is an involution and the two encodings
# never coincide); its signed pre-key signature is 0.3's (the real initiate
# checks that one) and verify -profile v2 accepts it over a raw 32-byte key,
# while sign/verify -profile v2 of anything else sign "V2|" ahead of the
# bytes; v2 sessions are the 0.3 ratchet's sessions marked v2 (to_bytes
# prefixes a tag that from_bytes reads back); payload seal -profile v2 hides
# the 0.3 IV inside 48 bytes of key material and returns no iv. What a test
# may rely on is only what Contract A says.
package provide tacky::omemov2standin 0.1
catch {package require tacky::omemo 0.2}

namespace eval ::tacky::omemo::v2standin {
    variable installed 0
    variable sceInstalled 0
    # session handle -> 1 for the sessions the stand-in made under v2.
    variable V2 {}
    variable TAG "\x00TACKYV2\x00"
    variable MASK [binary decode hex 5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a]
}

proc ::tacky::omemo::v2standin::xor {key} {
    variable MASK
    binary scan $key cu* a
    binary scan $MASK cu* m
    set out {}
    foreach x $a y $m { if {$x ne ""} { lappend out [expr {$x ^ $y}] } }
    binary format cu* $out
}

# Splits `args` into the -profile value (legacy when absent) and the rest.
proc ::tacky::omemo::v2standin::profile {argsVar} {
    upvar 1 $argsVar a
    set i [lsearch -exact $a -profile]
    if {$i < 0} { return legacy }
    set p [lindex $a $i+1]
    set a [lreplace $a $i $i+1]
    return $p
}

proc ::tacky::omemo::v2standin::needed {} {
    if {[package provide tacky::omemo] eq ""} { return 0 }
    set s [::tacky::omemo::ratchet::store::new]
    set ok [catch {::tacky::omemo::ratchet::store::identity $s -profile v2}]
    ::tacky::omemo::ratchet::store::free $s
    return $ok
}

proc ::tacky::omemo::v2standin::install {} {
    variable installed
    if {$installed || ![needed]} return
    set installed 1
    set R ::tacky::omemo::ratchet
    foreach cmd {
        store::identity store::bundle store::sign fingerprint verify
        session::initiate session::accept session::remote_identity
        session::prekey_identity session::to_bytes session::from_bytes
        session::free payload::seal payload::open
    } {
        rename ${R}::$cmd ${R}::${cmd}_legacy
    }

    proc ${R}::store::identity {store args} {
        set p [::tacky::omemo::v2standin::profile args]
        set k [identity_legacy $store {*}$args]
        expr {$p eq "v2" ? [::tacky::omemo::v2standin::xor $k] : $k}
    }
    proc ${R}::store::bundle {store args} {
        set p [::tacky::omemo::v2standin::profile args]
        set b [bundle_legacy $store {*}$args]
        if {$p eq "v2"} {
            dict set b identity [::tacky::omemo::v2standin::xor [dict get $b identity]]
        }
        return $b
    }
    proc ${R}::store::sign {store bytes args} {
        set p [::tacky::omemo::v2standin::profile args]
        # As the binding: no key as either profile encodes one.
        if {[string length $bytes] == 32} {
            return -code error -errorcode {TACKY tacky::omemo -2 ENCODING} "32 bytes are a key"
        }
        if {$p eq "v2"} { return [sign_legacy $store V2|$bytes] }
        sign_legacy $store $bytes
    }
    proc ${R}::fingerprint {key args} {
        set p [::tacky::omemo::v2standin::profile args]
        if {$p eq "v2"} { return [binary encode hex $key] }
        fingerprint_legacy $key
    }
    proc ${R}::verify {key bytes sig args} {
        set p [::tacky::omemo::v2standin::profile args]
        if {$p ne "v2"} { return [verify_legacy $key $bytes $sig] }
        set k [::tacky::omemo::v2standin::xor $key]
        if {[verify_legacy $k V2|$bytes $sig]} { return 1 }
        # A signed pre-key: the 0.3 signature (over its 0x05 form), which
        # is the one the real initiate below checks.
        expr {[string length $bytes] == 32 && [verify_legacy $k \x05$bytes $sig]}
    }
    proc ${R}::identity_convert {key args} {
        set from [dict get $args -from]
        set to [dict get $args -to]
        if {[string length $key] != 32} {
            return -code error -errorcode {TACKY tacky::omemo -2 ENCODING} "not a key"
        }
        expr {$from eq $to ? $key : [::tacky::omemo::v2standin::xor $key]}
    }
    namespace eval $R { namespace export identity_convert }

    proc ${R}::session::initiate {store args} {
        set p [::tacky::omemo::v2standin::profile args]
        if {$p eq "v2"} {
            set i [lsearch -exact $args -identity]
            lset args $i+1 [::tacky::omemo::v2standin::xor [lindex $args $i+1]]
        }
        set s [initiate_legacy $store {*}$args]
        if {$p eq "v2"} { dict set ::tacky::omemo::v2standin::V2 $s 1 }
        return $s
    }
    proc ${R}::session::accept {store bytes args} {
        set p [::tacky::omemo::v2standin::profile args]
        set r [accept_legacy $store $bytes {*}$args]
        if {$p eq "v2"} { dict set ::tacky::omemo::v2standin::V2 [dict get $r session] 1 }
        return $r
    }
    proc ${R}::session::profile {sess} {
        expr {[dict exists $::tacky::omemo::v2standin::V2 $sess] ? "v2" : "legacy"}
    }
    proc ${R}::session::remote_identity {sess} {
        set k [remote_identity_legacy $sess]
        expr {[profile $sess] eq "v2" ? [::tacky::omemo::v2standin::xor $k] : $k}
    }
    proc ${R}::session::prekey_identity {bytes args} {
        set p [::tacky::omemo::v2standin::profile args]
        set k [prekey_identity_legacy $bytes {*}$args]
        expr {$p eq "v2" ? [::tacky::omemo::v2standin::xor $k] : $k}
    }
    proc ${R}::session::to_bytes {sess} {
        set b [to_bytes_legacy $sess]
        expr {[profile $sess] eq "v2" ? "$::tacky::omemo::v2standin::TAG$b" : $b}
    }
    proc ${R}::session::from_bytes {bytes} {
        set tag $::tacky::omemo::v2standin::TAG
        set n [string length $tag]
        if {[string range $bytes 0 $n-1] eq $tag} {
            set s [from_bytes_legacy [string range $bytes $n end]]
            dict set ::tacky::omemo::v2standin::V2 $s 1
            return $s
        }
        from_bytes_legacy $bytes
    }
    proc ${R}::session::free {sess} {
        dict unset ::tacky::omemo::v2standin::V2 $sess
        free_legacy $sess
    }
    proc ${R}::payload::seal {plaintext args} {
        set p [::tacky::omemo::v2standin::profile args]
        set r [seal_legacy $plaintext {*}$args]
        if {$p ne "v2"} { return $r }
        dict create ciphertext [dict get $r ciphertext] \
            key_material [dict get $r key_material][dict get $r iv][binary format x4]
    }
    proc ${R}::payload::open {material iv ciphertext args} {
        set p [::tacky::omemo::v2standin::profile args]
        if {$p ne "v2"} { return [open_legacy $material $iv $ciphertext {*}$args] }
        if {[string length $material] != 48} {
            return -code error -errorcode {TACKY tacky::omemo -2 ENCODING} "key material is not 48 bytes"
        }
        open_legacy [string range $material 0 31] [string range $material 32 43] $ciphertext
    }
}

# ---- Contract B: ::tacky::xmpp::sce ----

proc ::tacky::omemo::v2standin::install_sce {} {
    variable sceInstalled
    if {$sceInstalled || ![catch {package require tacky::xmpp::sce}]} return
    set sceInstalled 1
    namespace eval ::tacky::xmpp::sce {}

    proc ::tacky::xmpp::sce::Fail {reason msg} {
        return -code error -level 2 -errorcode [list TACKY_SCE $reason] "sce: $msg"
    }
    proc ::tacky::xmpp::sce::wrap {nodes args} {
        set o [dict merge {-time 1 -rpad 1} $args]
        foreach n $nodes {
            if {[dict get $n ns] eq ""} { Fail NO_NAMESPACE "<[dict get $n tag]/> has no namespace" }
        }
        j envelope -ns urn:xmpp:sce:1 {
            j content { foreach n $nodes { j #as-is $n } }
            if {[dict get $o -rpad]} {
                j rpad -body [string range [binary encode base64 [tacky::crypto::random 30]] 0 \
                    [expr {[clock microseconds] % 40}]]
            }
            if {[dict get $o -time]} {
                j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            }
            j to -jid [jid bare [dict get $o -to]]
            j from -jid [jid bare [dict get $o -from]]
        }
    }
    proc ::tacky::xmpp::sce::serialize {node} {
        encoding convertto utf-8 [tacky::core::xml::write $node]
    }
    proc ::tacky::xmpp::sce::parse {bytes} {
        if {[catch {encoding convertfrom -profile strict utf-8 $bytes} text]} {
            Fail NOT_UTF8 "not UTF-8"
        }
        if {[catch {tacky::core::xml::parse $text} node]} { Fail MALFORMED $node }
        return $node
    }
    proc ::tacky::xmpp::sce::unwrap {env args} {
        set o [dict merge {-groupchat 0} $args]
        if {![catch {dict get $env tag}]} {
            set node $env
        } else {
            set node [parse $env]
        }
        if {[dict get $node tag] ne "envelope" || [dict get $node ns] ne "urn:xmpp:sce:1"} {
            Fail NOT_ENVELOPE "not an envelope"
        }
        set aff [dict create]
        set content ""
        foreach c [dict get $node children] {
            if {[dict get $c ns] ni {urn:xmpp:sce:1 ""}} continue
            set t [dict get $c tag]
            if {[dict exists $aff $t] || ($t eq "content" && $content ne "")} {
                Fail DUPLICATE "<$t/> twice"
            }
            if {$t eq "content"} { set content $c; continue }
            dict set aff $t $c
        }
        if {$content eq ""} { Fail NO_CONTENT "no <content/>" }
        if {![dict exists $aff rpad]} { Fail NO_RPAD "no <rpad/>" }
        if {![dict exists $aff from]} { Fail NO_FROM "no <from/>" }
        set from [jid norm [jid bare [xsearch [dict get $aff from] -get @jid]]]
        if {$from ne [jid norm [jid bare [dict get $o -from]]]} {
            Fail FROM_MISMATCH "<from/> $from"
        }
        set to ""
        if {[dict exists $aff to]} {
            set to [jid norm [jid bare [xsearch [dict get $aff to] -get @jid]]]
            if {$to ne [jid norm [jid bare [dict get $o -to]]]} { Fail TO_MISMATCH "<to/> $to" }
        } elseif {[dict get $o -groupchat]} {
            Fail NO_TO "no <to/> in a group chat"
        }
        set time ""
        if {[dict exists $aff time]} {
            if {[catch {clock scan [xsearch [dict get $aff time] -get @stamp] \
                    -format %Y-%m-%dT%H:%M:%SZ -gmt 1} time]} {
                Fail BAD_TIME "bad <time/>"
            }
        }
        set kept {}
        set dropped {}
        foreach c [dict get $content children] {
            set ns [dict get $c ns]
            if {$ns in {"" urn:xmpp:sce:1 urn:xmpp:hints urn:xmpp:eme:0 http://jabber.org/protocol/address}
                    || ($ns eq "urn:xmpp:sid:0" && [dict get $c tag] eq "stanza-id")} {
                lappend dropped "{$ns}[dict get $c tag]"
                continue
            }
            lappend kept $c
        }
        dict create content $kept time $time from $from to $to rpad_ok 1 dropped $dropped
    }
}

::tacky::omemo::v2standin::install
::tacky::omemo::v2standin::install_sce
