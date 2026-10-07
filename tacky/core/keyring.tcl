# keyring.tcl - the package `tacky::core::keyring`, the typed Tcl layer over
# the keyring's native commands, which the core extension `tacky::core`
# carries (ext/core/keyring.c; docs/LOCALSTORE.md §3): the <store>.keys
# file, Argon2id, XChaCha20-Poly1305 and random bytes, as procedures with
# dicts in and out and byte arrays for bytes. The native side has one call,
# ::tacky::core::keyring::native::call METHOD JSON -> JSON; everything typed
# is here, so the C never changes when the keyring grows a method.
#
#   ::tacky::core::keyring::exists PATH                     -> 0|1
#   ::tacky::core::keyring::new PATH SECRET                 -> dek (32 bytes); the file is written
#   ::tacky::core::keyring::info PATH                       -> {slots {..} hardware {..} autolock N pending_rekey 0|1}
#   ::tacky::core::keyring::unwrap PATH SECRET              -> dek, or WRONG_SECRET
#   ::tacky::core::keyring::set_slot PATH SECRET DEK
#   ::tacky::core::keyring::clear_slot PATH SLOT            (refuses the last slot)
#   ::tacky::core::keyring::set_autolock PATH SECONDS
#   ::tacky::core::keyring::set_pending_rekey PATH BOOL
#   ::tacky::core::keyring::delete PATH
#   ::tacky::core::keyring::argon2id TEXT SALT M T P        -> 32 bytes (M in KiB; SALT >= 8 bytes)
#   ::tacky::core::keyring::seal KEY NONCE AAD PLAIN        -> bytes (key 32, nonce 24)
#   ::tacky::core::keyring::open KEY NONCE AAD SEALED       -> bytes, or TAMPERED
#   ::tacky::core::keyring::random N                        -> N bytes
#
# A SECRET is a dict {kind passphrase|pin|device|pin_device secret TEXT
# device BYTES}: `secret` is the text of the passphrase or pin kinds,
# `device` the 32 bytes a device kind mixes in (a `device` secret has no
# text). SLOT is passphrase, pin or device (`pin_device` is the pin slot
# with a device key, as the crate spells it).
#
# Bytes cross the JSON as base64 (standard alphabet, padded); every
# argument named as bytes above is a Tcl byte array. Text -- a secret's
# passphrase or pin, argon2id's TEXT -- is a Tcl string and crosses as
# UTF-8, the way the crate derives from it.
#
# Errors are the extension's:
# -errorcode {TACKY tacky::core::keyring::native <code> <NAME>}, NAME one of
# ARG IO WRONG_SECRET TAMPERED PANIC OTHER, so a caller does
#     if {[lindex $::errorCode 3] eq "WRONG_SECRET"} ...
# The argument checks done here raise ARG the same way.
#
# Package `tacky::core::keyring`: this file, its commands
# ::tacky::core::keyring::*, indexed by tacky/core/pkgIndex.tcl. It requires
# `tacky::core`, the extension that registers the native commands (in a
# checkout _build/ext/core/, inside the archive its static Init).
# Until 2026-10-07 this was the package `tacky::keyring` (tacky/keyring/)
# over its own extension `tacky::keyring::native` (ext/keyring,
# tackykeyring.so), and before that the layer's commands were
# ::tackykeyring::* beside the extension's own, which was the package
# `tackykeyring` with the errorcode {ATCL tackykeyring ...}.

package require tacky::core

namespace eval ::tacky::core::keyring {
    variable Kinds {passphrase pin device pin_device}
    variable Slots {passphrase pin device}
}

# -- helpers ---------------------------------------------------------------

proc ::tacky::core::keyring::Arg {msg} {
    return -code error -errorcode {TACKY tacky::core::keyring::native 1 ARG} $msg
}

# A base64 JSON string of a byte array.
proc ::tacky::core::keyring::B64 {bytes} {
    return [::tacky::core::json::string [binary encode base64 $bytes]]
}

# The bytes a base64 field decodes to.
proc ::tacky::core::keyring::Bytes {b64} {
    return [binary decode base64 $b64]
}

# tacky::core::json::parse spells JSON true/false as the strings true/false.
proc ::tacky::core::keyring::Bool {v} {
    return [expr {[string is true -strict $v] ? 1 : 0}]
}

# The JSON members of a SECRET dict, checked as far as this layer can:
# the kind is one of four, the device key is 32 bytes when the kind has
# one. The crate refuses the rest (an absent text, a wrong length) with ARG.
proc ::tacky::core::keyring::SecretJson {secret} {
    variable Kinds
    if {[catch {dict size $secret}] || ![dict exists $secret kind]} {
        Arg "secret: expected a dict with a kind"
    }
    set kind [dict get $secret kind]
    if {$kind ni $Kinds} {
        Arg "secret: unknown kind \"$kind\": expected [join $Kinds {, }]"
    }
    set fields [list kind [::tacky::core::json::string $kind]]
    if {[dict exists $secret secret]} {
        lappend fields secret [::tacky::core::json::string [dict get $secret secret]]
    }
    if {[dict exists $secret device]} {
        set device [dict get $secret device]
        if {[string length $device] != 32} {
            Arg "secret: the device key is 32 bytes, got [string length $device]"
        }
        lappend fields device [B64 $device]
    } elseif {$kind in {device pin_device}} {
        Arg "secret: a $kind secret needs its device key"
    }
    return [::tacky::core::json::object {*}$fields]
}

# One call, the reply as a dict.
proc ::tacky::core::keyring::Call {method json} {
    return [::tacky::core::json::parse [::tacky::core::keyring::native::call $method $json]]
}

proc ::tacky::core::keyring::PathJson {path args} {
    return [::tacky::core::json::object path [::tacky::core::json::string $path] {*}$args]
}

proc ::tacky::core::keyring::Int {name v} {
    if {![string is integer -strict $v] || $v < 0} {
        Arg "$name: expected a non-negative integer, got \"$v\""
    }
    return [expr {int($v)}]
}

# -- the keyring file ---------------------------------------------------------

proc ::tacky::core::keyring::exists {path} {
    return [Bool [dict get [Call exists [PathJson $path]] exists]]
}

proc ::tacky::core::keyring::new {path secret} {
    return [Bytes [dict get [Call new [PathJson $path secret [SecretJson $secret]]] dek]]
}

proc ::tacky::core::keyring::info {path} {
    set r [Call info [PathJson $path]]
    return [dict create \
        slots [dict get $r slots] \
        hardware [dict get $r hardware] \
        autolock [dict get $r autolock] \
        pending_rekey [Bool [dict get $r pending_rekey]]]
}

proc ::tacky::core::keyring::unwrap {path secret} {
    return [Bytes [dict get [Call unwrap [PathJson $path secret [SecretJson $secret]]] dek]]
}

proc ::tacky::core::keyring::set_slot {path secret dek} {
    if {[string length $dek] != 32} {
        Arg "set_slot: the dek is 32 bytes, got [string length $dek]"
    }
    Call set_slot [PathJson $path secret [SecretJson $secret] dek [B64 $dek]]
    return
}

proc ::tacky::core::keyring::clear_slot {path slot} {
    variable Slots
    if {$slot ni $Slots} {
        Arg "clear_slot: unknown slot \"$slot\": expected [join $Slots {, }]"
    }
    Call clear_slot [PathJson $path slot [::tacky::core::json::string $slot]]
    return
}

proc ::tacky::core::keyring::set_autolock {path seconds} {
    Call set_autolock [PathJson $path seconds [Int seconds $seconds]]
    return
}

proc ::tacky::core::keyring::set_pending_rekey {path pending} {
    if {![string is boolean -strict $pending]} {
        Arg "set_pending_rekey: expected a boolean, got \"$pending\""
    }
    Call set_pending_rekey [PathJson $path pending [expr {$pending ? "true" : "false"}]]
    return
}

proc ::tacky::core::keyring::delete {path} {
    Call delete [PathJson $path]
    return
}

# -- the primitives the sealed backup is built from -------------------------------

proc ::tacky::core::keyring::argon2id {text salt m t p} {
    set r [Call argon2id [::tacky::core::json::object \
        secret [::tacky::core::json::string $text] salt [B64 $salt] \
        m [Int m $m] t [Int t $t] p [Int p $p]]]
    return [Bytes [dict get $r key]]
}

proc ::tacky::core::keyring::seal {key nonce aad plain} {
    set r [Call seal [::tacky::core::json::object \
        key [B64 $key] nonce [B64 $nonce] aad [B64 $aad] plain [B64 $plain]]]
    return [Bytes [dict get $r sealed]]
}

proc ::tacky::core::keyring::open {key nonce aad sealed} {
    set r [Call open [::tacky::core::json::object \
        key [B64 $key] nonce [B64 $nonce] aad [B64 $aad] sealed [B64 $sealed]]]
    return [Bytes [dict get $r plain]]
}

proc ::tacky::core::keyring::random {n} {
    return [Bytes [dict get [Call random [::tacky::core::json::object n [Int n $n]]] bytes]]
}

package provide tacky::core::keyring 0.1
