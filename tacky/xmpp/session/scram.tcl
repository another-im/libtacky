# SCRAM (RFC 5802) for SCRAM-SHA-1 and SCRAM-SHA-256 (RFC 7677), with and
# without -PLUS: the client's messages and the check of the server's, as pure
# procedures over tackycrypto. sasl.tcl drives the exchange and decides the
# channel binding; nothing here knows of a session, a stream or a socket.
#
#   Hash NAME                          -> sha-1 | sha-256 (tackycrypto's names)
#                                         for a SCRAM mechanism, an XEP-0480
#                                         task or XEP-0474's hash
#   Nonce                              -> a fresh client nonce
#   Name USER                          -> USER as `n=` writes it (= and , escaped)
#   ClientFirst HASH USER NONCE GS2    -> the client-first message; GS2 is the
#                                         flag: n, y or p=<binding type>
#   Iterations SERVERFIRST             -> the i= it asks for, "" when none parses
#   ClientFinal HASH PASSWORD CLIENTFIRST SERVERFIRST CBDATA ?KEYS?
#                                      -> {client-final, server signature, keys}
#                                         KEYS: {ClientKey ServerKey} derived
#                                         before under this salt and count
#   Salt SERVERFIRST                   -> the salt's bytes, "" when none
#   Verify SERVERFINAL SERVERSIG       -> 1 when v= is SERVERSIG, else 0
#   Salted HASH PASSWORD SALT ITER     -> Hi(password, salt, i), for XEP-0480
#
# Messages in and out are Tcl strings, their UTF-8 bytes being what goes on
# the wire; CBDATA, the keys and the signature are byte strings. The password
# and the username come in prepared: sasl.tcl SASLpreps them (RFC 5802 §2.2,
# since 2026-11-20; ScramText) and keeps the raw bytes as the one retry for
# an account that signed in before; here they are encoded to UTF-8 and
# nothing more.
#
# The iteration count is the server's to choose, and PBKDF2 runs on the
# event loop's thread: a count outside 1..1,000,000 is refused before any
# derivation (MAX_ITERATIONS, the Rust session's MAX_SCRAM_ITERATIONS, and
# XEP-0480's bound too). ClientFinal hands back {ClientKey ServerKey} and
# takes them in again, so that its caller can keep them per hash, salt and
# count (RFC 5802 §5.1 allows it) and pay the derivation once per password,
# not on every reconnect: sasl.tcl keeps them in the session's state, never
# here, and never in a log.
#
# Errors raise with -errorcode {TACKY SCRAM <WHAT>} and a message that names
# the fault and never a secret.

namespace eval ::tacky::xmpp::session::scram {
    variable MAX_ITERATIONS 1000000
}

proc ::tacky::xmpp::session::scram::Fail {what message} {
    return -code error -level 2 -errorcode [list TACKY SCRAM $what] $message
}

proc ::tacky::xmpp::session::scram::Hash {name} {
    switch -- $name {
        SCRAM-SHA-1 - SCRAM-SHA-1-PLUS - UPGR-SCRAM-SHA-1 { return sha-1 }
        SCRAM-SHA-256 - SCRAM-SHA-256-PLUS - UPGR-SCRAM-SHA-256 { return sha-256 }
    }
    Fail MECHANISM "not a SCRAM mechanism this client speaks: $name"
}

# 18 random bytes in base64: 24 printable characters, none of them a comma.
proc ::tacky::xmpp::session::scram::Nonce {} {
    return [binary encode base64 [tacky::crypto::random 18]]
}

# RFC 5802 §5.1's saslname: `=` as =3D and `,` as =2C, the `=` first so the
# escapes stay as written. Both are legal in an XMPP localpart (RFC 7622).
proc ::tacky::xmpp::session::scram::Name {user} {
    return [string map {= =3D , =2C} $user]
}

proc ::tacky::xmpp::session::scram::ClientFirst {hash user nonce gs2} {
    if {$gs2 ni {n y} && ![string match p=?* $gs2]} {
        Fail GS2 "not a gs2 channel-binding flag: $gs2"
    }
    return "$gs2,,n=[Name $user],r=$nonce"
}

# The attributes of a SCRAM message, key -> value, the first of each kept.
proc ::tacky::xmpp::session::scram::Attrs {message} {
    set attrs [dict create]
    foreach part [split $message ,] {
        if {[regexp {^([A-Za-z])=(.*)$} $part -> k v] && ![dict exists $attrs $k]} {
            dict set attrs $k $v
        }
    }
    return $attrs
}

proc ::tacky::xmpp::session::scram::Iterations {serverFirst} {
    set attrs [Attrs $serverFirst]
    if {![dict exists $attrs i]} { return "" }
    set i [dict get $attrs i]
    if {![regexp {^[0-9]+$} $i]} { return "" }
    return [scan $i %lld]
}

proc ::tacky::xmpp::session::scram::IterationsOk {i} {
    variable MAX_ITERATIONS
    return [expr {[string is entier -strict $i] && $i >= 1 && $i <= $MAX_ITERATIONS}]
}

proc ::tacky::xmpp::session::scram::Salted {hash password salt iterations} {
    if {![IterationsOk $iterations]} {
        variable MAX_ITERATIONS
        Fail ITERATIONS "the server asks for $iterations SCRAM iterations; this client spends between 1 and $MAX_ITERATIONS"
    }
    set len [dict get {sha-1 20 sha-256 32} $hash]
    return [tacky::crypto::pbkdf2 $hash [encoding convertto utf-8 $password] $salt $iterations $len]
}

proc ::tacky::xmpp::session::scram::ClientFinal {hash password clientFirst serverFirst cbdata {keys {}}} {
    if {![regexp {^((?:[ny]|p=[^,]+),[^,]*,)(.*)$} $clientFirst -> gs2header bare]} {
        Fail CLIENTFIRST "not a client-first message"
    }
    set attrs [Attrs $serverFirst]
    # RFC 5802 §5.1: a mandatory extension this client does not know ends
    # the exchange.
    if {[dict exists $attrs m]} {
        Fail EXTENSION "the server requires a SCRAM extension this client does not know"
    }
    foreach a {r s i} {
        if {![dict exists $attrs $a]} {
            Fail SERVERFIRST "the server-first message has no $a="
        }
    }
    # The server's nonce is ours with its own appended; one that is not is
    # some other exchange's, or nobody's.
    set nonce [dict get $attrs r]
    set ours [dict get [Attrs $bare] r]
    if {[string first $ours $nonce] != 0 || [string length $nonce] == [string length $ours]} {
        Fail NONCE "the server's nonce does not extend the client's"
    }
    set i [Iterations $serverFirst]
    if {![IterationsOk $i]} {
        variable MAX_ITERATIONS
        set shown [dict get $attrs i]
        Fail ITERATIONS "the server asks for $shown SCRAM iterations; this client spends between 1 and $MAX_ITERATIONS"
    }
    set salt [Salt $serverFirst]
    if {$salt eq ""} {
        Fail SALT "the server-first message's salt is not base64"
    }
    if {[llength $keys] == 2} {
        lassign $keys clientKey serverKey
    } else {
        set salted [Salted $hash $password $salt $i]
        set clientKey [tacky::crypto::hmac $hash $salted "Client Key"]
        set serverKey [tacky::crypto::hmac $hash $salted "Server Key"]
    }

    # c= is base64(gs2-header || cb-data): the binding, signed in.
    set withoutProof "c=[binary encode base64 [encoding convertto utf-8 $gs2header]$cbdata],r=$nonce"
    set authMessage [encoding convertto utf-8 "$bare,$serverFirst,$withoutProof"]
    set storedKey [tacky::crypto::digest $hash $clientKey]
    set clientSignature [tacky::crypto::hmac $hash $storedKey $authMessage]
    set proof [Xor $clientKey $clientSignature]
    return [list "$withoutProof,p=[binary encode base64 $proof]" \
                 [tacky::crypto::hmac $hash $serverKey $authMessage] [list $clientKey $serverKey]]
}

proc ::tacky::xmpp::session::scram::Salt {serverFirst} {
    set attrs [Attrs $serverFirst]
    if {![dict exists $attrs s] || [catch {binary decode base64 -strict [dict get $attrs s]} salt]} {
        return ""
    }
    return $salt
}

# The server-final message proves the server knew the password too. Not
# optional: skipping it leaves the client authenticated to anyone.
proc ::tacky::xmpp::session::scram::Verify {serverFinal serverSig} {
    set attrs [Attrs $serverFinal]
    if {![dict exists $attrs v] || [dict exists $attrs e]} { return 0 }
    if {[catch {binary decode base64 -strict [dict get $attrs v]} v]} { return 0 }
    return [tacky::crypto::equal $v $serverSig]
}

proc ::tacky::xmpp::session::scram::Xor {a b} {
    binary scan $a cu* x
    binary scan $b cu* y
    return [binary format cu* [lmap p $x q $y {expr {$p ^ $q}}]]
}
