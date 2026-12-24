# tacky::xmpp::megolm: the rules of https://ns.another.im/megolm/0
# (docs/protocol/megolm-0.md) that need neither XMPP nor a store: the ids a
# JID fixes, what a PEP item must say to be taken as a device, the bytes the
# OMEMO binding signs. Pure functions over prepared JIDs (jid norm's form)
# and the typed JSON of tacky::xmpp::matrix; the device (modules/matrix.tcl)
# does the stanzas and the store.
#
# Ids (megolm-0 §1, §5, §6):
#
#   ::tacky::xmpp::megolm::user_id BARE -> "@local:domain", or "" for a
#          JID that has none: no localpart, a domain that is an IP literal,
#          an id over 255 bytes
#   ::tacky::xmpp::megolm::ace DOMAIN   -> the domain with every label an
#          A-label (lower case), "" for an IP literal or what cannot be one
#   ::tacky::xmpp::megolm::device_id BARE RESOURCE ED25519_B64 -> the
#          sixteen characters §1.2 computes; {MEGOLM ID why} for a key that
#          is not 32 bytes
#   ::tacky::xmpp::megolm::dm_room_id BARE_A BARE_B -> a 1:1 chat's room id
#   ::tacky::xmpp::megolm::room_id ROOMJID -> a XEP-0045 room's (a MUX
#          channel's); "" when the room's domain has no A-label form
#   ::tacky::xmpp::megolm::event_id ORIGIN_ID -> "$" ORIGIN_ID, "" for an
#          origin-id that cannot be one (empty, over 254 bytes)
#
# Items (§2):
#
#   ::tacky::xmpp::megolm::check_device BARE ITEMID ATTRID KEYS_TEXT ?USER?
#          (USER: the user id of a Matrix user's item a gateway serves,
#          whose device ids are its homeserver's)
#          -> {device_id D curve25519 B64 ed25519 B64 keys T name S}, T the
#          DeviceKeys as typed JSON; {MEGOLM ITEM why} when the three ids
#          are not one string, the user id is not BARE's, or the object
#          does not check (tacky::xmpp::matrix::check_device_keys)
#   ::tacky::xmpp::megolm::check_fallback USER DEVICE ED25519_B64 TEXT
#          -> {id signed_curve25519:ID key B64 object T}; {MEGOLM ITEM why}
#   ::tacky::xmpp::megolm::bound_to JID DEVICE ED25519_B64 -> 1 when DEVICE
#          is §1.2's id for that full JID and key (the strong rule of §2.1)
#
# One-time keys (§4.1):
#
#   ::tacky::xmpp::megolm::claim_order JIDS -> JIDS, each once, by their
#          lower-case UTF-8 bytes: of the listed claim services the first
#          is an account's, for its devices and for claimers alike
#
# The OMEMO binding (§8.3): the bytes each side signs.
#
#   ::tacky::xmpp::megolm::binding_omemo_bytes BARE DEVICE ED25519_B64
#          what the OMEMO identity signs (XEdDSA)
#   ::tacky::xmpp::megolm::binding_ed_bytes BARE OMEMO_DEVICE IDENTITY_RAW
#          what the device's Ed25519 key signs

package require tacky::crypto
package require tacky::xmpp::matrix
package provide tacky::xmpp::megolm 0.1

namespace eval ::tacky::xmpp::megolm {
    variable NS https://ns.another.im/megolm/0
    variable NS_OTK https://ns.another.im/megolm/0#otk
    variable F_CLAIM https://ns.another.im/megolm/0#claim
    variable ITEM_XSIGN cross-signing
    variable TAG_DEVICE "another.im megolm 0 device"
    variable TAG_DM "another.im megolm 0 dm"
    variable TAG_ROOM "another.im megolm 0 room"
    variable TAG_OMEMO "another.im megolm omemo 0"
    variable B32 ABCDEFGHIJKLMNOPQRSTUVWXYZ234567
    variable USER_MAX 255
}

proc ::tacky::xmpp::megolm::Fail {what args} {
    return -code error -level 2 -errorcode [list MEGOLM $what {*}[lrange $args 0 end-1]] \
        [lindex $args end]
}

proc ::tacky::xmpp::megolm::Utf8 {s} { encoding convertto utf-8 $s }

# RFC 3492 Punycode, the encoding half: the tail of an A-label for a label
# that has a code point outside ASCII.
proc ::tacky::xmpp::megolm::PunyEncode {label} {
    set cps {}
    foreach ch [split $label ""] { lappend cps [scan $ch %c] }
    set out ""
    foreach cp $cps { if {$cp < 128} { append out [format %c $cp] } }
    set b [string length $out]
    set h $b
    if {$b > 0} { append out - }
    set n 128
    set delta 0
    set bias 72
    set total [llength $cps]
    while {$h < $total} {
        set m 0x110000
        foreach cp $cps { if {$cp >= $n && $cp < $m} { set m $cp } }
        incr delta [expr {($m - $n) * ($h + 1)}]
        set n $m
        foreach cp $cps {
            if {$cp < $n} { incr delta }
            if {$cp != $n} continue
            set q $delta
            for {set k 36} {1} {incr k 36} {
                set t [expr {$k <= $bias ? 1 : ($k >= $bias + 26 ? 26 : $k - $bias)}]
                if {$q < $t} break
                append out [Digit [expr {$t + ($q - $t) % (36 - $t)}]]
                set q [expr {($q - $t) / (36 - $t)}]
            }
            append out [Digit $q]
            set bias [Adapt $delta [expr {$h + 1}] [expr {$h == $b}]]
            set delta 0
            incr h
        }
        incr delta
        incr n
    }
    return $out
}

proc ::tacky::xmpp::megolm::Adapt {delta numpoints first} {
    set delta [expr {$first ? $delta / 700 : $delta / 2}]
    incr delta [expr {$delta / $numpoints}]
    set k 0
    while {$delta > 455} {
        set delta [expr {$delta / 35}]
        incr k 36
    }
    expr {$k + 36 * $delta / ($delta + 38)}
}

proc ::tacky::xmpp::megolm::Digit {d} {
    string index abcdefghijklmnopqrstuvwxyz0123456789 $d
}

proc ::tacky::xmpp::megolm::ace {domain} {
    set domain [string tolower [string trimright $domain .]]
    if {$domain eq "" || [string first : $domain] >= 0 || [string first \[ $domain] >= 0} {
        return ""
    }
    if {[regexp {^[0-9]+(\.[0-9]+){3}$} $domain]} { return "" }
    set labels {}
    foreach label [split $domain .] {
        if {$label eq ""} { return "" }
        if {![string is ascii $label]} {
            if {[catch {PunyEncode $label} tail]} { return "" }
            set label xn--$tail
        }
        if {![regexp {^[a-z0-9]([a-z0-9-]*[a-z0-9])?$} $label] || [string length $label] > 63} {
            return ""
        }
        lappend labels $label
    }
    set out [join $labels .]
    if {[string length $out] > 253} { return "" }
    return $out
}

# enc(L) of §1.1: the bytes Matrix's localpart grammar has but `=` stand for
# themselves, every other byte is =xx.
proc ::tacky::xmpp::megolm::EncLocal {local} {
    set out ""
    foreach byte [split [Utf8 $local] ""] {
        if {[regexp {^[a-z0-9._/+-]$} $byte]} {
            append out $byte
        } else {
            append out =[binary encode hex $byte]
        }
    }
    return $out
}

proc ::tacky::xmpp::megolm::user_id {bare} {
    variable USER_MAX
    set at [string last @ $bare]
    if {$at <= 0 || [string first / $bare $at] >= 0} { return "" }
    set local [string range $bare 0 [expr {$at - 1}]]
    set domain [ace [string range $bare [expr {$at + 1}] end]]
    if {$domain eq ""} { return "" }
    set id @[EncLocal $local]:$domain
    if {[string length $id] > $USER_MAX} { return "" }
    return $id
}

proc ::tacky::xmpp::megolm::claim_order {jids} {
    set by [dict create]
    foreach j $jids { dict set by [Utf8 [string tolower $j]] $j }
    lmap k [lsort [dict keys $by]] { dict get $by $k }
}

proc ::tacky::xmpp::megolm::KeyBytes {b64} {
    if {[catch {::tacky::xmpp::matrix::unb64 $b64} raw] || [string length $raw] != 32} {
        Fail ID key "not a 32-byte key"
    }
    return $raw
}

proc ::tacky::xmpp::megolm::Base32 {bytes} {
    variable B32
    binary scan $bytes B* bits
    set out ""
    for {set i 0} {$i + 5 <= [string length $bits]} {incr i 5} {
        append out [string index $B32 [expr 0b[string range $bits $i [expr {$i + 4}]]]]
    }
    return $out
}

proc ::tacky::xmpp::megolm::B64Url {bytes} {
    string map {+ - / _} [string trimright [binary encode base64 $bytes] =]
}

proc ::tacky::xmpp::megolm::device_id {bare resource ed25519} {
    variable TAG_DEVICE
    set raw [KeyBytes $ed25519]
    set h [::tacky::crypto::digest sha-256 \
        [Utf8 $TAG_DEVICE]\x00[Utf8 $bare]\x00[Utf8 $resource]\x00$raw]
    Base32 [string range $h 0 9]
}

proc ::tacky::xmpp::megolm::bound_to {jid device ed25519} {
    set slash [string first / $jid]
    if {$slash < 0} { return 0 }
    if {[catch {device_id [string range $jid 0 [expr {$slash - 1}]] \
                    [string range $jid [expr {$slash + 1}] end] $ed25519} want]} {
        return 0
    }
    ::tacky::crypto::equal $want $device
}

proc ::tacky::xmpp::megolm::DomainOf {bare} {
    string range $bare [expr {[string last @ $bare] + 1}] end
}

proc ::tacky::xmpp::megolm::dm_room_id {a b} {
    variable TAG_DM
    set ua [Utf8 $a]
    set ub [Utf8 $b]
    if {[string compare $ua $ub] > 0} { lassign [list $ub $ua $b] ua ub a }
    set domain [ace [DomainOf $a]]
    if {$domain eq ""} { return "" }
    return ![B64Url [::tacky::crypto::digest sha-256 [Utf8 $TAG_DM]\x00$ua\x00$ub]]:$domain
}

proc ::tacky::xmpp::megolm::room_id {room} {
    variable TAG_ROOM
    set domain [ace [DomainOf $room]]
    if {$domain eq ""} { return "" }
    return ![B64Url [::tacky::crypto::digest sha-256 [Utf8 $TAG_ROOM]\x00[Utf8 $room]]]:$domain
}

proc ::tacky::xmpp::megolm::event_id {oid} {
    if {$oid eq "" || [string length [Utf8 $oid]] > 254} { return "" }
    return \$$oid
}

proc ::tacky::xmpp::megolm::check_device {bare itemId attrId text {user ""}} {
    set J ::tacky::xmpp::matrix
    # USER given: a Matrix user's item as a gateway serves it (megolm-0
    # §10), whose device ids are its homeserver's.
    set foreign [expr {$user ne ""}]
    if {!$foreign} { set user [user_id $bare] }
    if {$user eq ""} { Fail ITEM user "the JID has no user id" }
    if {$itemId eq "" || $itemId ne $attrId
        || (!$foreign && ![regexp {^[A-Z2-7]{16}$} $itemId])
        || ($foreign && ![regexp {^[^\u0000-\u001f/]{1,255}$} $itemId])} {
        Fail ITEM id "the item's ids are not one device id"
    }
    if {[catch {${J}::jparse $text} t]} { Fail ITEM json "the device keys are not JSON" }
    if {[catch {${J}::check_device_keys $t $user $itemId} keys]} {
        Fail ITEM keys $keys
    }
    dict create device_id $itemId curve25519 [dict get $keys curve25519] \
        ed25519 [dict get $keys ed25519] keys $t \
        name [${J}::jval $t unsigned device_display_name]
}

proc ::tacky::xmpp::megolm::check_fallback {user device ed25519 text} {
    set J ::tacky::xmpp::matrix
    if {[catch {${J}::jparse $text} t] || [${J}::jkind $t] ne "object"} {
        Fail ITEM json "the fallback key is not a JSON object"
    }
    set ids [${J}::jkeys $t]
    if {[llength $ids] != 1 || ![string match signed_curve25519:* [lindex $ids 0]]} {
        Fail ITEM fallback "not one signed_curve25519 key"
    }
    set id [lindex $ids 0]
    set obj [${J}::jget $t $id]
    if {[catch {${J}::check_key_object $obj $user $device $ed25519} key]} {
        Fail ITEM fallback $key
    }
    dict create id $id key $key object $obj
}

proc ::tacky::xmpp::megolm::binding_omemo_bytes {bare device ed25519} {
    variable TAG_OMEMO
    return [Utf8 $TAG_OMEMO]\x00[Utf8 $bare]\x00[Utf8 $device]\x00[KeyBytes $ed25519]
}

proc ::tacky::xmpp::megolm::binding_ed_bytes {bare omemoDevice identity} {
    variable TAG_OMEMO
    if {![string is wideinteger -strict $omemoDevice] || $omemoDevice <= 0
        || [string length $identity] != 32} {
        Fail ID binding "not an OMEMO device and its 32-byte identity"
    }
    return [Utf8 $TAG_OMEMO]\x00[Utf8 $bare]\x00[Utf8 [expr {wide($omemoDevice)}]]\x00$identity
}
