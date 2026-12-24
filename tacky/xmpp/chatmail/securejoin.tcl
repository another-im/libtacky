# tacky::xmpp::chatmail::securejoin -- SecureJoin's codes and steps
# (securejoin.delta.chat "Setup Contact protocol" and "Verified Group
# protocol"; header names and code schemes as chatmail core's src/
# securejoin.rs and src/qr.rs have them). No I/O: the module (modules/
# chatmail.tcl) keeps the invites and the joins and sends the steps.
#
#   securejoin::token             -> 24 characters of base64url (18 random
#                                    bytes): an INVITENUMBER or an AUTH
#   securejoin::code -fpr F -addr A ?-name N? -inv I -auth S ?-group NAME -gid ID?
#           ?-v3 1?
#       -> OPENPGP4FPR:<F>#a=<A>&n=<N>&i=<I>&s=<S> (&g=&x= for a group; v=3
#          first with -v3: SecureJoin v3 is answered), values percent-encoded,
#          a space as +
#   securejoin::link ...          -> the same as https://i.delta.chat/#<F>&a=...
#   securejoin::parse CODE        -> {fpr F addr A name N inv I auth S
#                                     group NAME gid ID v3 0|1 addrs {A ...}}
#       either scheme (and %23 for #, as iOS writes it); addrs A and the
#       inviter's further ones (r=), five at most; v3 for v=3 and for a code
#       with no INVITENUMBER; errors {CHATMAIL SECUREJOIN BAD_CODE} for
#       anything that is no invite with an address, a fingerprint and an AUTH
#   securejoin::step HEADERS      -> {step S kind vc|vg inv I auth A fpr F gid G}
#       from a message's (protected) headers, a dict of lower-cased name ->
#       value: S request (a Secure-Join-Invitenumber, whatever Secure-Join
#       says), request-pubkey and pubkey (v3's, sealed with `secret`),
#       auth-required, request-with-auth, contact-confirm,
#       member-added, deprecated, or "" when no SecureJoin message
#   securejoin::secret FPR AUTH   -> the passphrase v3's first two steps are
#                                    encrypted with (tacky::openpgp
#                                    symmetric_encrypt), FPR the inviter's
#   securejoin::sealed BYTES      -> 1 for a message under one passphrase, no
#                                    key, that costs a single hash to try, as
#                                    core writes them; core tries no other
#                                    (src/decrypt.rs), since each is tried
#                                    with every open invite. BYTES binary or
#                                    in ASCII armor, as a mail has it
#   securejoin::fprOk F           -> 1 for 40 hex digits
#   securejoin::body STEP         -> the text a step's message carries

namespace eval ::tacky::xmpp::chatmail::securejoin {
    variable INVITE_TTL [expr {7 * 86400}]
}

proc ::tacky::xmpp::chatmail::securejoin::token {} {
    string map {+ - / _ = ""} [binary encode base64 [::tacky::crypto::random 18]]
}

proc ::tacky::xmpp::chatmail::securejoin::fprOk {f} {
    regexp {^[0-9A-Fa-f]{40}$} $f
}

proc ::tacky::xmpp::chatmail::securejoin::IdOk {s} {
    regexp {^[A-Za-z0-9_-]{1,64}$} $s
}

proc ::tacky::xmpp::chatmail::securejoin::Enc {s} {
    set out ""
    foreach b [split [encoding convertto utf-8 $s] ""] {
        if {[regexp {[A-Za-z0-9._~-]} $b]} {
            append out $b
        } elseif {$b eq " "} {
            append out +
        } else {
            binary scan $b H2 h
            append out %[string toupper $h]
        }
    }
    return $out
}

proc ::tacky::xmpp::chatmail::securejoin::Dec {s} {
    set s [string map {+ " "} $s]
    set bytes ""
    set n [string length $s]
    for {set i 0} {$i < $n} {incr i} {
        set c [string index $s $i]
        if {$c eq "%" && [string is xdigit -strict [string range $s [expr {$i+1}] [expr {$i+2}]]]
                && $i + 2 < $n} {
            append bytes [binary decode hex [string range $s [expr {$i+1}] [expr {$i+2}]]]
            incr i 2
        } else {
            append bytes [encoding convertto utf-8 $c]
        }
    }
    if {[catch {encoding convertfrom -profile strict utf-8 $bytes} t]} {
        return -code error -errorcode {CHATMAIL SECUREJOIN BAD_CODE} "a name in the code is not UTF-8"
    }
    return $t
}

proc ::tacky::xmpp::chatmail::securejoin::Params {args} {
    set o [dict merge {-name "" -group "" -gid "" -v3 0} $args]
    foreach k {-fpr -addr -inv -auth} {
        if {![dict exists $o $k] || [dict get $o $k] eq ""} {
            return -code error -errorcode {CHATMAIL SECUREJOIN BAD_CODE} "an invite needs $k"
        }
    }
    set q "[if {[dict get $o -v3]} {string cat v=3&}]a=[Enc [dict get $o -addr]]"
    if {[dict get $o -gid] ne ""} {
        append q "&g=[Enc [dict get $o -group]]&x=[dict get $o -gid]"
    } else {
        append q "&n=[Enc [dict get $o -name]]"
    }
    append q "&i=[dict get $o -inv]&s=[dict get $o -auth]"
    list [string toupper [dict get $o -fpr]] $q
}

proc ::tacky::xmpp::chatmail::securejoin::code {args} {
    lassign [Params {*}$args] fpr q
    return "OPENPGP4FPR:$fpr#$q"
}

proc ::tacky::xmpp::chatmail::securejoin::link {args} {
    lassign [Params {*}$args] fpr q
    return "https://i.delta.chat/#$fpr&$q"
}

proc ::tacky::xmpp::chatmail::securejoin::Bad {why} {
    return -code error -errorcode {CHATMAIL SECUREJOIN BAD_CODE} "not a Delta Chat invite: $why"
}

proc ::tacky::xmpp::chatmail::securejoin::parse {code} {
    set code [string trim $code]
    if {[string length $code] > 4096} { Bad "too long" }
    set lower [string tolower $code]
    foreach prefix {https://i.delta.chat/# https://i.delta.chat#} {
        if {[string first $prefix $lower] == 0} {
            set rest [string range $code [string length $prefix] end]
            set amp [string first & $rest]
            if {$amp < 0} { Bad "no address" }
            set code "OPENPGP4FPR:[string range $rest 0 [expr {$amp - 1}]]#[string range $rest [expr {$amp + 1}] end]"
            set lower [string tolower $code]
            break
        }
    }
    if {[string first openpgp4fpr: $lower] != 0} { Bad "unknown scheme" }
    set payload [string range $code 12 end]
    set h [string first # $payload]
    if {$h < 0} {
        set h [string first %23 $payload]
        if {$h < 0} { Bad "no parameters" }
        set fpr [string range $payload 0 [expr {$h - 1}]]
        set frag [string range $payload [expr {$h + 3}] end]
    } else {
        set fpr [string range $payload 0 [expr {$h - 1}]]
        set frag [string range $payload [expr {$h + 1}] end]
    }
    set fpr [string toupper [string map {" " ""} $fpr]]
    if {![fprOk $fpr]} { Bad "no fingerprint" }
    set p {}
    foreach kv [split $frag &] {
        set eq [string first = $kv]
        if {$eq <= 0} continue
        set k [string range $kv 0 [expr {$eq - 1}]]
        if {![dict exists $p $k]} { dict set p $k [string range $kv [expr {$eq + 1}] end] }
    }
    set addr [string tolower [Dec [dict getdef $p a ""]]]
    if {![regexp {^[^@\s<>]+@[^@\s<>]+$} $addr]} { Bad "no address" }
    set addrs [list $addr]
    foreach a [lrange [split [dict getdef $p r ""] ,] 0 3] {
        set a [string tolower [Dec $a]]
        if {![regexp {^[^@\s<>]+@[^@\s<>]+$} $a]} { Bad "a bad address" }
        if {$a ni $addrs} { lappend addrs $a }
    }
    set inv [dict getdef $p i [dict getdef $p j ""]]
    set auth [dict getdef $p s ""]
    set gid [dict getdef $p x ""]
    if {$auth eq "" || ![IdOk $auth]} { Bad "no AUTH" }
    if {$inv ne "" && ![IdOk $inv]} { Bad "a bad INVITENUMBER" }
    if {$gid ne "" && ![regexp {^[A-Za-z0-9_-]{11,32}$} $gid]} { Bad "a bad group id" }
    if {[dict exists $p b]} { Bad "a broadcast channel" }
    set v3 [expr {[dict getdef $p v ""] eq "3" || $inv eq ""}]
    set name [Dec [dict getdef $p n ""]]
    set group [Dec [dict getdef $p g ""]]
    if {$gid ne "" && $group eq ""} { set gid "" }
    dict create fpr $fpr addr $addr name $name inv $inv auth $auth group $group gid $gid v3 $v3 addrs $addrs
}

# The SecureJoin step of a message whose headers (lower-cased names) are H.
proc ::tacky::xmpp::chatmail::securejoin::step {h} {
    set get [list apply {{h n} { if {[dict exists $h $n]} { string trim [dict get $h $n] } }} $h]
    set inv [{*}$get secure-join-invitenumber]
    set sj [string tolower [{*}$get secure-join]]
    set out [dict create step "" kind vc inv "" auth [{*}$get secure-join-auth] \
        fpr [string toupper [string map {" " ""} [{*}$get secure-join-fingerprint]]] \
        gid [{*}$get secure-join-group]]
    if {[string match vg-* $sj]} { dict set out kind vg }
    if {$inv ne ""} {
        dict set out step request
        dict set out inv $inv
        return $out
    }
    switch -- $sj {
        "" { return $out }
        vc-auth-required - vg-auth-required { dict set out step auth-required }
        vc-request-with-auth - vg-request-with-auth { dict set out step request-with-auth }
        vc-contact-confirm { dict set out step contact-confirm }
        vg-member-added { dict set out step member-added }
        vc-request-pubkey { dict set out step request-pubkey }
        vc-pubkey { dict set out step pubkey }
        vg-member-added-received - vc-contact-confirm-received { dict set out step deprecated }
        default { dict set out step unknown }
    }
    return $out
}

proc ::tacky::xmpp::chatmail::securejoin::secret {fpr auth} {
    return "securejoin/[string toupper $fpr]/$auth"
}

# RFC 9580: one Symmetric-Key Encrypted Session Key packet (5.3), version 4 or
# 6, its S2K the salted one (3.7.1.2), then the encrypted data (5.13).
proc ::tacky::xmpp::chatmail::securejoin::sealed {bytes} {
    # In armor (RFC 9580 6.2) the first bytes tell: one such packet and the
    # next one's tag are 195 at most.
    if {[regexp {^\s*-----BEGIN PGP MESSAGE-----[ \t]*\r?\n(?:[^\r\n:]+:[^\r\n]*\r?\n)*[ \t]*\r?\n(.*)$} [string range $bytes 0 4095] -> text]} {
        set text [lindex [regexp -inline {^[A-Za-z0-9+/]*} [regsub -all {[ \t\r\n]} $text ""]] 0]
        set text [string range $text 0 [expr {min([string length $text], 400) / 4 * 4 - 1}]]
        if {$text eq "" || [catch {binary decode base64 -strict $text} bytes]} { return 0 }
    }
    if {[binary scan $bytes cucucu tag len version] != 3 || $tag != 0xC3 || $len >= 192} { return 0 }
    set s2k [expr {$version == 4 ? 4 : $version == 6 ? 7 : 0}]
    if {!$s2k || ![binary scan $bytes @${s2k}cu how] || ![binary scan $bytes @[expr {$len + 2}]cu next]} { return 0 }
    expr {$how == 1 && $next == 0xD2}
}

proc ::tacky::xmpp::chatmail::securejoin::body {step} {
    return "Secure-Join: $step"
}

namespace eval ::tacky::xmpp::chatmail::securejoin {
    namespace export *
    namespace ensemble create
}
