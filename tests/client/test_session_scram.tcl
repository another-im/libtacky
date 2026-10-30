# tacky/xmpp/session/scram.tcl: SCRAM-SHA-1 and SCRAM-SHA-256, with and without
# -PLUS, as pure procedures (R5 of the stream-core design). The arithmetic is
# checked against the RFCs' own exchanges (RFC 5802 for SHA-1, RFC 7677 for
# SHA-256) and against the exchange the Rust session's end-point client was
# held to (auth.rs, computed independently with Python's hmac and hashlib);
# the bounds against the Rust cases they replace: the iteration count refused
# before any derivation (spec_stream.rs:529, 543, 554 and auth.rs's
# the_end_point_client_refuses_...), the server nonce that must extend ours,
# and the `=`/`,` escapes in `n=` (auth.rs a_scram_username_with_...).
package require tcltest
namespace import ::tcltest::*
package require tacky::crypto

if {[info commands ::tacky::xmpp::session::scram::ClientFinal] eq ""} {
    source [file join [file dirname [file normalize [info script]]] .. .. tacky xmpp session scram.tcl]
}
namespace eval ::scramtest {
    namespace path ::tacky::xmpp::session::scram
}

# The error code's third word of a script that should fail, "" if it did not.
proc ::scramtest::fails {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "" }
    return [lindex [dict get $opts -errorcode] 2]
}

# The message of a script that should fail.
proc ::scramtest::message {script} {
    catch {uplevel 1 $script} msg
    return $msg
}

# RFC 7677 §3's exchange: user "user", password "pencil".
set ::scramtest::nonce256 rOprNGfwEbeRWgbNEkqO
set ::scramtest::first256 "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF\$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
# RFC 5802 §5's.
set ::scramtest::nonce1 fyko+d2lbbFgONRv9qkxdawL
set ::scramtest::first1 "r=fyko+d2lbbFgONRv9qkxdawL3rfcNHYJY1ZVvWVs7j,s=QSXCR+Q6sek8bf92,i=4096"

test scram-sha-256-matches-rfc-7677 {SCRAM-SHA-256 with gs2 n: the client-first, the proof and the server signature are RFC 7677's} -body {
    namespace eval ::scramtest {
        set cf [ClientFirst sha-256 user $nonce256 n]
        lassign [ClientFinal sha-256 pencil $cf $first256 ""] final sig
        list $cf $final [Verify "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=" $sig]
    }
} -result [list "n,,n=user,r=rOprNGfwEbeRWgbNEkqO" \
    "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF\$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=" 1]

test scram-sha-1-matches-rfc-5802 {SCRAM-SHA-1 with gs2 n, the mandatory-to-implement mechanism: RFC 5802's exchange, StoredKey from digest sha-1} -body {
    namespace eval ::scramtest {
        set cf [ClientFirst sha-1 user $nonce1 n]
        lassign [ClientFinal sha-1 pencil $cf $first1 ""] final sig
        list $final [Verify "v=rmF9pqV8S7suAoZWja4dJRkFsKQ=" $sig]
    }
} -result [list "c=biws,r=fyko+d2lbbFgONRv9qkxdawL3rfcNHYJY1ZVvWVs7j,p=v0X8v3Bz2T0CJGbJQyF0X+HI4Ts=" 1]

test scram-plus-end-point-signs-the-hash-in {SCRAM-SHA-256-PLUS over tls-server-end-point: c= carries the gs2 header and the certificate's hash, the proof and v= are the independent exchange's (auth.rs)} -body {
    namespace eval ::scramtest {
        set hash [binary format cu* [lseq 32]]
        set cf [ClientFirst sha-256 user $nonce256 p=tls-server-end-point]
        lassign [ClientFinal sha-256 pencil $cf $first256 $hash] final sig
        list $cf $final \
            [Verify "v=RwppMGddhz/J0lFYaRReBjXcQeNUFP5Qc76Lo5Exrig=" $sig] \
            [Verify "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=" $sig]
    }
} -result [list "p=tls-server-end-point,,n=user,r=rOprNGfwEbeRWgbNEkqO" \
    "c=cD10bHMtc2VydmVyLWVuZC1wb2ludCwsAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF\$k0,p=nY1Wus9a+gM2DrbQ1msXFgyhW6KM5ktOxWiU+/P/EGY=" \
    1 0]

test scram-plus-exporter-header {-PLUS over the exporter names tls-exporter in the gs2 header and signs header and bytes into c=} -body {
    namespace eval ::scramtest {
        set ex [binary format cu* [lrepeat 32 1]]
        set cf [ClientFirst sha-256 me abc p=tls-exporter]
        lassign [ClientFinal sha-256 pw $cf "r=abcdef,s=c2FsdA==,i=1" $ex] final
        set c [string range [lindex [split $final ,] 0] 2 end]
        list $cf [expr {[binary decode base64 $c] eq "p=tls-exporter,,$ex"}]
    }
} -result [list p=tls-exporter,,n=me,r=abc 1]

test scram-gs2-y-and-flag-check {y says "could bind, was not offered -PLUS" (RFC 5802 §6); anything but n, y or p=TYPE is refused} -body {
    namespace eval ::scramtest {
        list [ClientFirst sha-1 me abc y] [fails {ClientFirst sha-1 me abc p=}] [fails {ClientFirst sha-1 me abc x}]
    }
} -result [list y,,n=me,r=abc GS2 GS2]

test scram-username-escaped-in-n {a localpart with , or = is written =2C and =3D in n=, = first (the Rust session sent it raw until auth.rs's fix)} -body {
    namespace eval ::scramtest {
        list [Name a,b=c] [Name plain] [Name =2C] [ClientFirst sha-256 x,y=z r1 n]
    }
} -result [list a=2Cb=3Dc plain =3D2C n,,n=x=2Cy=3Dz,r=r1]

test scram-iterations-out-of-range-refused-before-deriving {0, 1000001 and 2^32-1 iterations end the exchange at once, naming the count, with nothing derived (spec_stream.rs:529)} -body {
    namespace eval ::scramtest {
        set out {}
        foreach i {0 1000001 4294967295} {
            set t0 [clock milliseconds]
            set code [fails {ClientFinal sha-256 pencil "n,,n=user,r=$nonce256" "r=${nonce256}srv,s=c2FsdA==,i=$i" ""}]
            set msg [message {ClientFinal sha-256 pencil "n,,n=user,r=$nonce256" "r=${nonce256}srv,s=c2FsdA==,i=$i" ""}]
            lappend out $code [string match "*asks for $i SCRAM iterations; this client spends between 1 and 1000000*" $msg] \
                [expr {[clock milliseconds] - $t0 < 1000}]
        }
        set out
    }
} -result {ITERATIONS 1 1 ITERATIONS 1 1 ITERATIONS 1 1}

test scram-iterations-missing-or-not-a-number-refused {a count that is missing, not a number or past any integer is refused too (spec_stream.rs:543)} -body {
    namespace eval ::scramtest {
        list [fails {ClientFinal sha-256 pw "n,,n=u,r=abc" "r=abcd,s=c2FsdA==,i=many" ""}] \
             [fails {ClientFinal sha-256 pw "n,,n=u,r=abc" "r=abcd,s=c2FsdA==,i=" ""}] \
             [fails {ClientFinal sha-256 pw "n,,n=u,r=abc" "r=abcd,s=c2FsdA==,i=99999999999999999999" ""}] \
             [fails {ClientFinal sha-256 pw "n,,n=u,r=abc" "r=abcd,s=c2FsdA==" ""}] \
             [Iterations "r=x,s=c2FsdA==,i=4096"] [Iterations "r=x,s=c2FsdA==,i=many"] [Iterations "r=x,s=c2FsdA=="]
    }
} -result {ITERATIONS ITERATIONS ITERATIONS SERVERFIRST 4096 {} {}}

test scram-ordinary-count-answered {an ordinary count is answered: the bounds are 1 and 1000000 inclusive (spec_stream.rs:554)} -body {
    namespace eval ::scramtest {
        list [IterationsOk 1] [IterationsOk 1000000] [IterationsOk 0] [IterationsOk 1000001] [IterationsOk x] \
            [string match c=biws,r=* [lindex [ClientFinal sha-256 pw "n,,n=u,r=abc" "r=abcd,s=c2FsdA==,i=4096" ""] 0]]
    }
} -result {1 1 0 0 0 1}

test scram-server-nonce-must-extend-ours {a server nonce that is somebody else's, or ours with nothing added, is refused (RFC 5802 §5.1)} -body {
    namespace eval ::scramtest {
        list [fails {ClientFinal sha-256 pencil "n,,n=user,r=$nonce256" "r=somebodyelse,s=c2FsdA==,i=4096" ""}] \
             [fails {ClientFinal sha-256 pencil "n,,n=user,r=$nonce256" "r=$nonce256,s=c2FsdA==,i=4096" ""}]
    }
} -result {NONCE NONCE}

test scram-mandatory-extension-and-bad-salt-refused {m= (a mandatory extension) and a salt that is not base64 end the exchange} -body {
    namespace eval ::scramtest {
        list [fails {ClientFinal sha-256 pw "n,,n=u,r=abc" "m=ext,r=abcd,s=c2FsdA==,i=1" ""}] \
             [fails {ClientFinal sha-256 pw "n,,n=u,r=abc" "r=abcd,s=***,i=1" ""}] \
             [fails {ClientFinal sha-256 pw "garbage" "r=abcd,s=c2FsdA==,i=1" ""}]
    }
} -result {EXTENSION SALT CLIENTFIRST}

test scram-verify-refuses-what-does-not-prove {v= other than ours, none, an e= and a v= that is not base64 all fail the server's proof} -body {
    namespace eval ::scramtest {
        set sig [binary decode base64 6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=]
        list [Verify "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=" $sig] \
             [Verify "v=RwppMGddhz/J0lFYaRReBjXcQeNUFP5Qc76Lo5Exrig=" $sig] \
             [Verify "" $sig] [Verify "e=invalid-proof" $sig] [Verify "v=***" $sig] \
             [Verify "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=,e=x" $sig]
    }
} -result {1 0 0 0 0 0}

test scram-keys-handed-back-and-taken-in {ClientFinal hands back {ClientKey ServerKey} and, given them again, derives nothing and gives the same proof; the keys are those RFC 7677's exchange derives (design §3.4: the caller keeps them per hash, salt and count)} -body {
    namespace eval ::scramtest {
        set sf "r=abcdsrv,s=[binary encode base64 cache-salt],i=200000"
        # "Derives nothing" counted, not timed: the second call made 5 times
        # faster failed when a loaded machine took the process off its core
        # during it (one run of the tree in 11 beside another).
        set ::scramtest::derived 0
        set count {apply {args { incr ::scramtest::derived }}}
        trace add execution ::tacky::xmpp::session::scram::Salted enter $count
        lassign [ClientFinal sha-256 pw "n,,n=u,r=abcd" $sf ""] a sa keys
        set first $::scramtest::derived
        lassign [ClientFinal sha-256 pw "n,,n=u,r=abcd" $sf "" $keys] b sb keys2
        set second [expr {$::scramtest::derived - $first}]
        trace remove execution ::tacky::xmpp::session::scram::Salted enter $count
        lassign [ClientFinal sha-256 pencil "n,,n=user,r=$nonce256" $first256 ""] - - k7677
        set salted [tacky::crypto::pbkdf2 sha-256 pencil [binary decode base64 W22ZaJ0SNY7soEsUEjb6gQ==] 4096 32]
        list [expr {$a eq $b && $sa eq $sb && $keys eq $keys2}] [expr {$first == 1 && $second == 0}] \
            [expr {$k7677 eq [list [tacky::crypto::hmac sha-256 $salted "Client Key"] [tacky::crypto::hmac sha-256 $salted "Server Key"]]}] \
            [Salt "r=x,s=c2FsdA==,i=1"] [Salt "r=x,i=1"] [Salt "r=x,s=***,i=1"]
    }
} -result {1 1 1 salt {} {}}

test scram-keeps-no-state {scram.tcl keeps nothing between calls: no namespace variable but the bound} -body {
    lsort [info vars ::tacky::xmpp::session::scram::*]
} -result ::tacky::xmpp::session::scram::MAX_ITERATIONS

test scram-salted-is-pbkdf2-for-xep-0480 {Salted is Hi(password, salt, i), XEP-0480's task data (sasl2_stream.rs's known answer), and keeps to the same bounds} -body {
    namespace eval ::scramtest {
        list [binary encode base64 [Salted sha-256 secret salt 4096]] [fails {Salted sha-256 secret salt 2000000}]
    }
} -result {YJpitbaHumWSsSpVLHn+O/GeThRaFnt5W3rKteifoPY= ITERATIONS}

test scram-hash-and-nonce {mechanisms map to tackycrypto's names; a nonce is 24 base64 characters, no comma, fresh each time} -body {
    namespace eval ::scramtest {
        set a [Nonce]; set b [Nonce]
        list [Hash SCRAM-SHA-1] [Hash SCRAM-SHA-1-PLUS] [Hash SCRAM-SHA-256] [Hash SCRAM-SHA-256-PLUS] \
            [fails {Hash SCRAM-SHA-512}] [string length $a] [string first , $a] [expr {$a ne $b}]
    }
} -result {sha-1 sha-1 sha-256 sha-256 MECHANISM 24 -1 1}

test scram-errors-carry-no-secret {no error a server can provoke repeats the password} -body {
    namespace eval ::scramtest {
        set out {}
        foreach sf [list "r=x,s=c2FsdA==,i=1" "r=abcd,s=c2FsdA==,i=0" "m=1,r=abcd" "r=abcd,s=*,i=1"] {
            lappend out [string first s3cret-pw [message {ClientFinal sha-256 s3cret-pw "n,,n=u,r=abc" $sf ""}]]
        }
        set out
    }
} -result {-1 -1 -1 -1}

test scram-non-ascii-password-is-utf-8 {a password above ASCII is its UTF-8 bytes, as the Rust session's sasl crate took it (no SASLprep)} -body {
    namespace eval ::scramtest {
        set want [tacky::crypto::pbkdf2 sha-256 [encoding convertto utf-8 "pässwörd"] salt 1 32]
        expr {[Salted sha-256 "pässwörd" salt 1] eq $want}
    }
} -result 1

