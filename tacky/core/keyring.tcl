# keyring.tcl - the package `tacky::core::keyring`, the typed Tcl layer over
# the keyring's native commands, which the core extension `tacky::core`
# carries (ext/core/keyring.c; tacky-keyring/README.md): the <store>.keys
# file, Argon2id, XChaCha20-Poly1305 and random bytes, as procedures with
# dicts in and out and byte arrays for bytes. The native side has one
# command per call of the typed C ABI (tacky_keyring_*,
# ::tacky::core::keyring::native::<method>); this layer checks the
# arguments in its own words and gives the results their shape. Until
# 2026-10-08 the native side was one call, `call METHOD JSON -> JSON`, and
# this file built and parsed the JSON.
#
#   ::tacky::core::keyring::exists PATH                     -> 0|1
#   ::tacky::core::keyring::new PATH SECRET                 -> dek (32 bytes); the file is written
#   ::tacky::core::keyring::info PATH                       -> {slots {..} hardware {..} autolock N pending_rekey 0|1}
#   ::tacky::core::keyring::unwrap PATH SECRET              -> {dek DEK autolock_verified 0|1}, or WRONG_SECRET
#   ::tacky::core::keyring::check PATH SECRET DEK           (whether SECRET opens it to DEK: "", or unwrap's errors; the file is only read)
#   ::tacky::core::keyring::set_slot PATH SECRET DEK
#   ::tacky::core::keyring::clear_slot PATH SLOT ?DEK?      (refuses the last slot)
#   ::tacky::core::keyring::set_autolock PATH SECONDS ?DEK?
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
# The autolock policy (tacky-keyring's module docs). `unwrap` answers
# `autolock_verified`: 1 when the delay in effect is the one last set with
# the key, 0 when it was edited in the file, set while locked, changed by a
# slot deleted from the file, or carried over from a format 1 keyring. A
# DEK given to `set_autolock` vouches for the delay it sets, and one given
# to `clear_slot` keeps a vouched delay vouched for when removing the pin
# slot changes it; without one, either reads as unvouched at the next
# unlock. Until 2026-10-08 `unwrap` answered the DEK alone, and neither took
# a DEK.
#
# Every argument named as bytes above is a Tcl byte array. Text -- a path,
# a secret's passphrase or pin, argon2id's TEXT -- is a Tcl string and
# crosses as UTF-8, the way the crate derives from it.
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

# A SECRET dict, checked as far as this layer can: the kind is one of four,
# the device key is 32 bytes when the kind has one. The crate refuses the
# rest (an absent text) with ARG. The native command takes the dict as it is.
proc ::tacky::core::keyring::Secret {secret} {
    variable Kinds
    if {[catch {dict size $secret}] || ![dict exists $secret kind]} {
        Arg "secret: expected a dict with a kind"
    }
    set kind [dict get $secret kind]
    if {$kind ni $Kinds} {
        Arg "secret: unknown kind \"$kind\": expected [join $Kinds {, }]"
    }
    if {[dict exists $secret device]} {
        set device [dict get $secret device]
        if {[string length $device] != 32} {
            Arg "secret: the device key is 32 bytes, got [string length $device]"
        }
    } elseif {$kind in {device pin_device}} {
        Arg "secret: a $kind secret needs its device key"
    }
    return $secret
}

proc ::tacky::core::keyring::Int {name v} {
    if {![string is integer -strict $v] || $v < 0} {
        Arg "$name: expected a non-negative integer, got \"$v\""
    }
    return [expr {int($v)}]
}

# An optional DEK: none, or 32 bytes.
proc ::tacky::core::keyring::Dek {method args} {
    if {[llength $args] > 1} {
        Arg "$method: expected at most one dek"
    }
    if {[llength $args] && [string length [lindex $args 0]] != 32} {
        Arg "$method: the dek is 32 bytes, got [string length [lindex $args 0]]"
    }
    return $args
}

# -- the keyring file ---------------------------------------------------------

proc ::tacky::core::keyring::exists {path} {
    return [native::exists $path]
}

proc ::tacky::core::keyring::new {path secret} {
    return [native::new $path [Secret $secret]]
}

proc ::tacky::core::keyring::info {path} {
    return [native::info $path]
}

proc ::tacky::core::keyring::unwrap {path secret} {
    return [native::unwrap $path [Secret $secret]]
}

proc ::tacky::core::keyring::check {path secret dek} {
    if {[string length $dek] != 32} {
        Arg "check: the dek is 32 bytes, got [string length $dek]"
    }
    native::check $path [Secret $secret] $dek
    return
}

proc ::tacky::core::keyring::set_slot {path secret dek} {
    if {[string length $dek] != 32} {
        Arg "set_slot: the dek is 32 bytes, got [string length $dek]"
    }
    native::set_slot $path [Secret $secret] $dek
    return
}

proc ::tacky::core::keyring::clear_slot {path slot args} {
    variable Slots
    if {$slot ni $Slots} {
        Arg "clear_slot: unknown slot \"$slot\": expected [join $Slots {, }]"
    }
    native::clear_slot $path $slot {*}[Dek clear_slot {*}$args]
    return
}

proc ::tacky::core::keyring::set_autolock {path seconds args} {
    native::set_autolock $path [Int seconds $seconds] {*}[Dek set_autolock {*}$args]
    return
}

proc ::tacky::core::keyring::set_pending_rekey {path pending} {
    if {![string is boolean -strict $pending]} {
        Arg "set_pending_rekey: expected a boolean, got \"$pending\""
    }
    native::set_pending_rekey $path [expr {$pending ? 1 : 0}]
    return
}

proc ::tacky::core::keyring::delete {path} {
    native::delete $path
    return
}

# -- the primitives the sealed backup is built from -------------------------------

proc ::tacky::core::keyring::argon2id {text salt m t p} {
    return [native::argon2id $text $salt [Int m $m] [Int t $t] [Int p $p]]
}

proc ::tacky::core::keyring::seal {key nonce aad plain} {
    return [native::seal $key $nonce $aad $plain]
}

proc ::tacky::core::keyring::open {key nonce aad sealed} {
    return [native::open $key $nonce $aad $sealed]
}

proc ::tacky::core::keyring::random {n} {
    return [native::random [Int n $n]]
}

package provide tacky::core::keyring 0.2
