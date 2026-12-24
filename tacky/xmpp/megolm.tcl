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
#   ::tacky::xmpp::megolm::user_jid MXID -> the bare JID whose user id is
#          MXID, "" when there is none (user_id's reverse, checked by it:
#          =xx undone, A-labels decoded); a rule, not a proof that the JID
#          exists or that MXID's server is the JID's
#   ::tacky::xmpp::megolm::gateway_jid MXID GATEWAY -> u%srv@GATEWAY, the bare
#          JID of a Matrix user behind a gateway (§1.1), "" for an MXID that
#          has none
#   ::tacky::xmpp::megolm::gateway_user_id BARE -> the MXID such a JID stands
#          for, "" when it stands for none: a room's, or one gateway_jid
#          would not write just so (one user has one JID). BARE prepared, as
#          a server sends it; whether its domain is a gateway is the caller's
#          to know
#   ::tacky::xmpp::megolm::gateway_room_jid ID GATEWAY -> the bare JID of a
#          Matrix room behind a gateway, ID a room id (`!opaque:srv`, or
#          `!` and 43 characters of room version 12, no server) or an alias
#          (`#alias:srv`); "" for an ID that has none, a user's among them
#   ::tacky::xmpp::megolm::gateway_room_id BARE -> the room id or alias such a
#          JID stands for, "" for none (a user's, or one gateway_room_jid
#          would not write just so)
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
package require tacky::xmpp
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

proc ::tacky::xmpp::megolm::user_jid {mxid} {
    if {![regexp {^@((?:[a-z0-9._/+-]|=[0-9a-f]{2})+):([a-z0-9.-]+)$} $mxid -> local domain]} { return "" }
    # Only a JID whose own user id is this one is the answer: that settles
    # an escape that need not be one, a localpart no server would prepare
    # so and an id that is too long.
    if {[catch {
        set bare [Unhex [string map {= \\} $local]]@[::jid::PrepDomain $domain]
        # A slash in LOCAL would make it another JID, a domain's resource.
        if {![jid valid $bare] || [jid resource $bare] ne "" || [jid norm $bare] ne $bare || [user_id $bare] ne $mxid} { set bare "" }
    }]} { return "" }
    return $bare
}

# TEXT with every \xx undone, its bytes read as UTF-8; an error for a broken
# escape and for bytes that are not UTF-8.
proc ::tacky::xmpp::megolm::Unhex {text} {
    if {[string is ascii $text] && [string first \\ $text] < 0} { return $text }
    set bytes [encoding convertto -profile strict utf-8 $text]
    if {[regexp {\\(?![0-9A-Fa-f]{2})} $bytes]} { error "a broken escape" }
    set out ""
    set at 0
    foreach m [regexp -all -inline -indices {\\..} $bytes] {
        append out [string range $bytes $at [lindex $m 0]-1] \
            [binary decode hex [string range $bytes [lindex $m 0]+1 [lindex $m 1]]]
        set at [expr {[lindex $m 1] + 1}]
    }
    append out [string range $bytes $at end]
    encoding convertfrom -profile strict utf-8 $out
}

# §1.1's escaping of a Matrix user behind a gateway: the ASCII a localpart
# may hold and no server changes stands for itself, but % and \; every other
# byte, a capital's among them (a server folds the case of a localpart, and
# @Bob is not @bob), is \xx.
proc ::tacky::xmpp::megolm::GwEscape {text} {
    if {[regexp {^[a-z0-9._-]*$} $text]} { return $text }
    set out ""
    foreach byte [split [encoding convertto -profile strict utf-8 $text] ""] {
        if {[regexp {^[a-z0-9._=+~!$*(),;\[\]^{}|`#?-]$} $byte]} {
            append out $byte
        } else {
            append out \\[binary encode hex $byte]
        }
    }
    return $out
}

# {USER SERVER} of a Matrix user id that may have a gateway JID, {} for any
# other: a colon in USER cannot be, the server beginning at the first one. A
# server's name is ASCII (an XMPP domain's is its `ace`).
proc ::tacky::xmpp::megolm::SplitMxid {mxid} {
    variable USER_MAX
    if {![regexp {^@([^:\0]+):([\x01-\x7f]+)$} $mxid -> user server]} { return {} }
    if {[catch {encoding convertto -profile strict utf-8 $mxid} bytes]} { return {} }
    if {[string length $bytes] > $USER_MAX} { return {} }
    return [list $user $server]
}

# The localpart of USER at SERVER. A `!` or `#` in front is a room's or an
# alias's address at the gateway, so a user's is escaped. The server's name by
# the same bytes: a plain one is itself, a port's colon could not be in a JID.
proc ::tacky::xmpp::megolm::GwLocal {user server} {
    set local [GwEscape $user]
    if {[string index $local 0] in {! #}} {
        set local \\[binary encode hex [string index $local 0]][string range $local 1 end]
    }
    return $local%[GwEscape $server]
}

proc ::tacky::xmpp::megolm::gateway_jid {mxid gateway} {
    lassign [SplitMxid $mxid] user server
    if {$user eq "" || $gateway eq ""} { return "" }
    if {[catch {jid norm [GwLocal $user $server]@$gateway} bare]} { return "" }
    if {![jid valid $bare] || [jid resource $bare] ne ""} { return "" }
    return $bare
}

proc ::tacky::xmpp::megolm::gateway_user_id {bare} {
    if {[catch {jid explode $bare e}]} { return "" }
    set at [string last % $e(username)]
    if {$at < 1} { return "" }
    if {[catch {
        set user [Unhex [string range $e(username) 0 $at-1]]
        set server [Unhex [string range $e(username) $at+1 end]]
    }]} { return "" }
    set mxid @$user:$server
    if {[SplitMxid $mxid] ne [list $user $server]} { return "" }
    # Written back it is this localpart byte for byte, or it is no user's: a
    # second spelling (\62ob, a raw letter outside ASCII) would be a second
    # contact beside the real one, its trust and its block apart. A room's
    # address falls here too.
    if {[GwLocal $user $server] ne $e(username)} { return "" }
    return $mxid
}

# {SIGIL NAME SERVER} of a room id or an alias that may have a gateway JID,
# {} for any other; SERVER "" for an id that names none (room version 12: `!`
# and 43 base64url characters, the hash of the room's create event).
proc ::tacky::xmpp::megolm::SplitRoomId {id} {
    variable USER_MAX
    if {[regexp {^!([A-Za-z0-9_-]{43})$} $id -> name]} { return [list ! $name ""] }
    if {![regexp {^([!#])([^:\0]+):([\x01-\x7f]+)$} $id -> sigil name server]} { return {} }
    if {[catch {encoding convertto -profile strict utf-8 $id} bytes]} { return {} }
    if {[string length $bytes] > $USER_MAX} { return {} }
    return [list $sigil $name $server]
}

# The localpart of a room: its sigil bare, which no user's is, the rest by the
# bytes of a user's.
proc ::tacky::xmpp::megolm::GwRoomLocal {sigil name server} {
    set local $sigil[GwEscape $name]
    if {$server ne ""} { append local % [GwEscape $server] }
    return $local
}

proc ::tacky::xmpp::megolm::gateway_room_jid {id gateway} {
    lassign [SplitRoomId $id] sigil name server
    if {$sigil eq "" || $gateway eq ""} { return "" }
    if {[catch {jid norm [GwRoomLocal $sigil $name $server]@$gateway} bare]} { return "" }
    if {![jid valid $bare] || [jid resource $bare] ne ""} { return "" }
    return $bare
}

proc ::tacky::xmpp::megolm::gateway_room_id {bare} {
    if {[catch {jid explode $bare e}]} { return "" }
    set local $e(username)
    set at [string last % $local]
    if {[catch {
        if {$at < 0} {
            set id [string index $local 0][Unhex [string range $local 1 end]]
        } else {
            set id [string index $local 0][Unhex [string range $local 1 $at-1]]
            append id : [Unhex [string range $local $at+1 end]]
        }
    }]} { return "" }
    lassign [SplitRoomId $id] sigil name server
    # As a user's: written back it is this localpart, or it is no room's.
    if {$sigil eq "" || [GwRoomLocal $sigil $name $server] ne $local} { return "" }
    return $id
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
