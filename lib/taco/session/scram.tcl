# SCRAM (RFC 5802) for SCRAM-SHA-1 and SCRAM-SHA-256 (RFC 7677), with and
# without -PLUS: the client's messages and the check of the server's, as pure
# procedures over tclcrypto. sasl.tcl drives the exchange and decides the
# channel binding; nothing here knows of a session, a stream or a socket.
#
#   Hash MECHANISM                     -> sha-1 | sha-256 (tclcrypto's names)
#   Nonce                              -> a fresh client nonce
#   Name USER                          -> USER as `n=` writes it (= and , escaped)
#   ClientFirst HASH USER NONCE GS2    -> the client-first message; GS2 is the
#                                         flag: n, y or p=<binding type>
#   Iterations SERVERFIRST             -> the i= it asks for, "" when none parses
#   ClientFinal HASH PASSWORD CLIENTFIRST SERVERFIRST CBDATA
#                                      -> {client-final message, server signature}
#   Verify SERVERFINAL SERVERSIG       -> 1 when v= is SERVERSIG, else 0
#   Salted HASH PASSWORD SALT ITER     -> Hi(password, salt, i), for XEP-0480
#
# Messages in and out are Tcl strings, their UTF-8 bytes being what goes on
# the wire; CBDATA and the signature are byte strings. The password is
# encoded to UTF-8 and nothing more: no SASLprep, as the Rust session's sasl
# crate did none, so a password that signed in before signs in now.
#
# The iteration count is the server's to choose, and PBKDF2 runs on the
# event loop's thread: a count outside 1..1,000,000 is refused before any
# derivation (MAX_ITERATIONS, the Rust session's MAX_SCRAM_ITERATIONS), and
# {ClientKey ServerKey} are cached per hash, salt, count and password
# (RFC 5802 §5.1 allows a client to keep them), so the cost is paid once
# per password and not on every reconnect. The cache holds what proves the
# password and nothing that reveals it: a key is never logged, and the
# password is in the cache's index only as its SHA-256.
#
# Errors raise with -errorcode {TACKY SCRAM <WHAT>} and a message that names
# the fault and never a secret.

namespace eval ::tacky::session::scram {
    variable MAX_ITERATIONS 1000000
    # {hash salt iterations password-digest} -> {ClientKey ServerKey}, at most
    # CACHE_MAX of them, the oldest dropped first: one account has one salt
    # per mechanism, and a process seldom holds more than a few accounts.
    variable CACHE_MAX 16
    variable Cache [dict create]
}

proc ::tacky::session::scram::Fail {what message} {
    return -code error -level 2 -errorcode [list TACKY SCRAM $what] $message
}

proc ::tacky::session::scram::Hash {mechanism} {
    switch -- $mechanism {
        SCRAM-SHA-1 - SCRAM-SHA-1-PLUS { return sha-1 }
        SCRAM-SHA-256 - SCRAM-SHA-256-PLUS { return sha-256 }
    }
    Fail MECHANISM "not a SCRAM mechanism this client speaks: $mechanism"
}

# 18 random bytes in base64: 24 printable characters, none of them a comma.
proc ::tacky::session::scram::Nonce {} {
    return [binary encode base64 [tclcrypto::random 18]]
}

# RFC 5802 §5.1's saslname: `=` as =3D and `,` as =2C, the `=` first so the
# escapes stay as written. Both are legal in an XMPP localpart (RFC 7622).
proc ::tacky::session::scram::Name {user} {
    return [string map {= =3D , =2C} $user]
}

proc ::tacky::session::scram::ClientFirst {hash user nonce gs2} {
    if {$gs2 ni {n y} && ![string match p=?* $gs2]} {
        Fail GS2 "not a gs2 channel-binding flag: $gs2"
    }
    return "$gs2,,n=[Name $user],r=$nonce"
}

# The attributes of a SCRAM message, key -> value, the first of each kept.
proc ::tacky::session::scram::Attrs {message} {
    set attrs [dict create]
    foreach part [split $message ,] {
        if {[regexp {^([A-Za-z])=(.*)$} $part -> k v] && ![dict exists $attrs $k]} {
            dict set attrs $k $v
        }
    }
    return $attrs
}

proc ::tacky::session::scram::Iterations {serverFirst} {
    set attrs [Attrs $serverFirst]
    if {![dict exists $attrs i]} { return "" }
    set i [dict get $attrs i]
    if {![regexp {^[0-9]+$} $i]} { return "" }
    return [scan $i %lld]
}

proc ::tacky::session::scram::IterationsOk {i} {
    variable MAX_ITERATIONS
    return [expr {[string is entier -strict $i] && $i >= 1 && $i <= $MAX_ITERATIONS}]
}

# {ClientKey ServerKey} for a password under a salt and count, from the cache
# when this password was derived under them before.
proc ::tacky::session::scram::Keys {hash password salt iterations} {
    variable Cache
    variable CACHE_MAX
    set pw [encoding convertto utf-8 $password]
    set key [list $hash $salt $iterations [tclcrypto::digest sha-256 $pw]]
    if {[dict exists $Cache $key]} {
        return [dict get $Cache $key]
    }
    set salted [Salted $hash $password $salt $iterations]
    set keys [list [tclcrypto::hmac $hash $salted "Client Key"] \
                   [tclcrypto::hmac $hash $salted "Server Key"]]
    if {[dict size $Cache] >= $CACHE_MAX} {
        set Cache [dict remove $Cache [lindex [dict keys $Cache] 0]]
    }
    dict set Cache $key $keys
    return $keys
}

# Forget every cached key: for a test, or a host that wants nothing kept.
proc ::tacky::session::scram::Forget {} {
    variable Cache
    set Cache [dict create]
}

proc ::tacky::session::scram::Salted {hash password salt iterations} {
    if {![IterationsOk $iterations]} {
        variable MAX_ITERATIONS
        Fail ITERATIONS "the server asks for $iterations SCRAM iterations; this client spends between 1 and $MAX_ITERATIONS"
    }
    set len [dict get {sha-1 20 sha-256 32} $hash]
    return [tclcrypto::pbkdf2 $hash [encoding convertto utf-8 $password] $salt $iterations $len]
}

proc ::tacky::session::scram::ClientFinal {hash password clientFirst serverFirst cbdata} {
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
    if {[catch {binary decode base64 -strict [dict get $attrs s]} salt] || $salt eq ""} {
        Fail SALT "the server-first message's salt is not base64"
    }
    lassign [Keys $hash $password $salt $i] clientKey serverKey

    # c= is base64(gs2-header || cb-data): the binding, signed in.
    set withoutProof "c=[binary encode base64 [encoding convertto utf-8 $gs2header]$cbdata],r=$nonce"
    set authMessage [encoding convertto utf-8 "$bare,$serverFirst,$withoutProof"]
    set storedKey [tclcrypto::digest $hash $clientKey]
    set clientSignature [tclcrypto::hmac $hash $storedKey $authMessage]
    set proof [Xor $clientKey $clientSignature]
    return [list "$withoutProof,p=[binary encode base64 $proof]" \
                 [tclcrypto::hmac $hash $serverKey $authMessage]]
}

# The server-final message proves the server knew the password too. Not
# optional: skipping it leaves the client authenticated to anyone.
proc ::tacky::session::scram::Verify {serverFinal serverSig} {
    set attrs [Attrs $serverFinal]
    if {![dict exists $attrs v] || [dict exists $attrs e]} { return 0 }
    if {[catch {binary decode base64 -strict [dict get $attrs v]} v]} { return 0 }
    return [tclcrypto::equal $v $serverSig]
}

proc ::tacky::session::scram::Xor {a b} {
    binary scan $a cu* x
    binary scan $b cu* y
    return [binary format cu* [lmap p $x q $y {expr {$p ^ $q}}]]
}
