# tacky::xmpp::chatmail::autocrypt -- Autocrypt Level 1 (autocrypt.org/
# level1.html): the `Autocrypt` and `Autocrypt-Gossip` headers both ways and
# one peer's state, a dict the caller keeps per address. No I/O, no clock but
# the NOW a caller passes.
#
#   autocrypt::parse VALUE        -> {addr A prefer mutual|nopreference keydata BYTES}
#                                    or "" for a header Level 1 says to ignore
#                                    (no addr, no keydata, an unknown critical
#                                    attribute, keydata not base64)
#   autocrypt::header ADDR KEY ?PREFER?  -> the header's value (keydata in one
#                                    line; mime::fold folds it)
#   autocrypt::state              -> an empty peer state
#   autocrypt::update STATE ADDR HEADER DATE NOW
#       -> the state after a message from ADDR dated DATE (unix seconds)
#          carrying HEADER (autocrypt::parse's dict, or "" for none):
#          Level 1 2.3. The effective date is DATE, or NOW when DATE is
#          later or missing. A header for another address is no header.
#   autocrypt::gossip STATE HEADER DATE NOW
#       -> the state after an Autocrypt-Gossip header for its address in a
#          decrypted message (Level 1 2.4: gossip_key and gossip_timestamp)
#   autocrypt::key STATE          -> {key BYTES source autocrypt|gossip|verified}
#                                    the key to encrypt to, or {} for none: a
#                                    verified key first, then the Autocrypt
#                                    key, then a gossiped one
#   autocrypt::recommend STATE    -> disable | discourage | available | encrypt
#                                    (Level 1 2.4.3, our own prefer mutual)
#
# A peer state: last_seen autocrypt_timestamp public_key prefer_encrypt
# gossip_timestamp gossip_key (Level 1's names), and verified_key (the key
# SecureJoin confirmed, never replaced by a header: only another SecureJoin
# changes it) with verified_at. Keys are binary transferable OpenPGP keys.

namespace eval ::tacky::xmpp::chatmail::autocrypt {
    # Level 1 2.4.3: a key unused this long before the last message is
    # stale.
    variable STALE [expr {35 * 86400}]
    variable MAX_KEY [expr {64 * 1024}]
}

proc ::tacky::xmpp::chatmail::autocrypt::parse {value} {
    variable MAX_KEY
    set out [dict create addr "" prefer nopreference keydata ""]
    set seen {}
    foreach attr [split $value ";"] {
        set attr [string trim $attr]
        if {$attr eq ""} continue
        set eq [string first = $attr]
        if {$eq <= 0} { return "" }
        set k [string tolower [string trim [string range $attr 0 [expr {$eq - 1}]]]]
        set v [string trim [string range $attr [expr {$eq + 1}] end]]
        if {[dict exists $seen $k]} { return "" }
        dict set seen $k 1
        switch -- $k {
            addr { dict set out addr [string tolower $v] }
            prefer-encrypt {
                dict set out prefer [expr {$v eq "mutual" ? "mutual" : "nopreference"}]
            }
            keydata {
                set clean [regsub -all {\s} $v ""]
                if {$clean eq "" || [catch {binary decode base64 -strict $clean} b]} { return "" }
                if {[string length $b] > $MAX_KEY} { return "" }
                dict set out keydata $b
            }
            default {
                # Level 1 2.1: an unknown attribute not starting with _ makes
                # the header unusable.
                if {[string index $k 0] ne "_"} { return "" }
            }
        }
    }
    if {![regexp {^[^@\s]+@[^@\s]+$} [dict get $out addr]] || [dict get $out keydata] eq ""} {
        return ""
    }
    return $out
}

proc ::tacky::xmpp::chatmail::autocrypt::header {addr key {prefer mutual}} {
    set v "addr=[string tolower $addr];"
    if {$prefer eq "mutual"} { append v " prefer-encrypt=mutual;" }
    append v " keydata=[binary encode base64 $key]"
    return $v
}

proc ::tacky::xmpp::chatmail::autocrypt::state {} {
    dict create last_seen 0 autocrypt_timestamp 0 public_key "" prefer_encrypt nopreference \
        gossip_timestamp 0 gossip_key "" verified_key "" verified_at 0
}

proc ::tacky::xmpp::chatmail::autocrypt::Effective {date now} {
    if {![string is entier -strict $date] || $date <= 0 || $date > $now} { return $now }
    return $date
}

proc ::tacky::xmpp::chatmail::autocrypt::update {st addr header date now} {
    set st [dict merge [state] $st]
    set eff [Effective $date $now]
    if {$header ne "" && [dict get $header addr] ne [string tolower $addr]} { set header "" }
    if {$header eq ""} {
        if {$eff > [dict get $st last_seen]} { dict set st last_seen $eff }
        return $st
    }
    if {$eff < [dict get $st autocrypt_timestamp]} { return $st }
    if {$eff > [dict get $st last_seen]} { dict set st last_seen $eff }
    dict set st autocrypt_timestamp $eff
    dict set st public_key [dict get $header keydata]
    dict set st prefer_encrypt [dict get $header prefer]
    return $st
}

proc ::tacky::xmpp::chatmail::autocrypt::gossip {st header date now} {
    set st [dict merge [state] $st]
    if {$header eq ""} { return $st }
    set eff [Effective $date $now]
    if {$eff < [dict get $st gossip_timestamp]} { return $st }
    dict set st gossip_timestamp $eff
    dict set st gossip_key [dict get $header keydata]
    return $st
}

proc ::tacky::xmpp::chatmail::autocrypt::key {st} {
    set st [dict merge [state] $st]
    if {[dict get $st verified_key] ne ""} {
        return [dict create key [dict get $st verified_key] source verified]
    }
    if {[dict get $st public_key] ne ""} {
        return [dict create key [dict get $st public_key] source autocrypt]
    }
    if {[dict get $st gossip_key] ne ""} {
        return [dict create key [dict get $st gossip_key] source gossip]
    }
    return {}
}

proc ::tacky::xmpp::chatmail::autocrypt::recommend {st} {
    variable STALE
    set st [dict merge [state] $st]
    if {[dict get $st verified_key] ne ""} { return encrypt }
    if {[dict get $st public_key] eq ""} {
        return [expr {[dict get $st gossip_key] ne "" ? "discourage" : "disable"}]
    }
    if {[dict get $st autocrypt_timestamp] + $STALE < [dict get $st last_seen]} { return discourage }
    if {[dict get $st prefer_encrypt] eq "mutual"} { return encrypt }
    return available
}

namespace eval ::tacky::xmpp::chatmail::autocrypt {
    namespace export *
    namespace ensemble create
}
