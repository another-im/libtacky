# tacky::xmpp::megolm (tacky/xmpp/megolm.tcl): the rules of
# https://ns.another.im/megolm/0 that need no XMPP. The user id of a JID
# (escaping, A-labels, the JIDs that have none), the device id (its inputs
# each change it, the strong rule), the room and event ids, a device item
# taken and each way it is refused, the fallback key, the binding's bytes.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::crypto
package require tacky::matrixolmstandin
package require tacky::olm
package require tacky::xmpp::matrix
package require tacky::xmpp::megolm
fconfigure stdout -encoding utf-8
fconfigure stderr -encoding utf-8

namespace eval ::t {}
foreach p {user_id ace device_id bound_to dm_room_id room_id event_id check_device
           check_fallback binding_omemo_bytes binding_ed_bytes} {
    interp alias {} ::t::$p {} ::tacky::xmpp::megolm::$p
}
proc ::t::code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [lrange [dict get $opts -errorcode] 0 2]
}
proc ::t::acc {} { ::tacky::olm account new }
proc ::t::ed {acc} { dict get [::tacky::olm account identity $acc] ed25519 }
# A device of BARE at RESOURCE: {acc ed id keysText}.
proc ::t::device {bare resource} {
    set acc [::t::acc]
    set ed [::t::ed $acc]
    set id [::t::device_id $bare $resource $ed]
    set keys [::tacky::xmpp::matrix::device_keys $acc [::t::user_id $bare] $id]
    dict create acc $acc ed $ed id $id text [::tacky::xmpp::matrix::jtext $keys]
}

test megolm-rules-user-id-of-plain-jids {a localpart of Matrix's own alphabet stands for itself} -body {
    list [::t::user_id ann@example.org] [::t::user_id a.b_c-d/e+f@example.org]
} -result {@ann:example.org @a.b_c-d/e+f:example.org}

test megolm-rules-user-id-escapes-every-other-byte {=, a space, a quote and UTF-8 bytes are =xx, lower-case hex} -body {
    list [::t::user_id "a=b@example.org"] [::t::user_id "j d@example.org"] \
        [::t::user_id "é@example.org"] [::t::user_id "a%b@example.org"]
} -result {@a=3db:example.org @j=20d:example.org @=c3=a9:example.org @a=25b:example.org}

test megolm-rules-user-id-is-injective-on-the-escape {a literal "=3d" and an escaped "=" differ} -body {
    expr {[::t::user_id "a=3db@example.org"] ne [::t::user_id "a=b@example.org"]}
} -result 1

test megolm-rules-ace-writes-a-labels {RFC 3492's encoder against known names} -body {
    list [::t::ace bücher.example] [::t::ace münchen.de] [::t::ace 例え.jp] \
        [::t::ace Example.ORG.] [::t::ace xn--bcher-kva.example]
} -result {xn--bcher-kva.example xn--mnchen-3ya.de xn--r8jz45g.jp example.org xn--bcher-kva.example}

test megolm-rules-no-user-id {a domain JID, a full JID, an IP literal and an id over 255 bytes have none} -body {
    list [::t::user_id example.org] [::t::user_id ann@example.org/phone] [::t::user_id ann@192.0.2.1] \
        [::t::user_id {ann@[2001:db8::1]}] [::t::user_id [string repeat a 250]@example.org] \
        [::t::user_id ann@bad_label.org]
} -result {{} {} {} {} {} {}}

test megolm-rules-device-id-shape-and-inputs {sixteen base32 characters; the JID, the resource and the key each change it} -body {
    set a [::t::ed [::t::acc]]
    set b [::t::ed [::t::acc]]
    set id [::t::device_id ann@example.org phone $a]
    list [regexp {^[A-Z2-7]{16}$} $id] [expr {$id eq [::t::device_id ann@example.org phone $a]}] \
        [expr {$id ne [::t::device_id ann@example.org phone $b]}] \
        [expr {$id ne [::t::device_id ann@example.org tablet $a]}] \
        [expr {$id ne [::t::device_id bob@example.org phone $a]}]
} -result {1 1 1 1 1}

test megolm-rules-device-id-has-no-field-confusion {the 0x00 separators keep (ann, x/phone) and (ann/x, phone) apart} -body {
    set a [::t::ed [::t::acc]]
    expr {[::t::device_id a@b.example cd $a] ne [::t::device_id a@b.examplec d $a]}
} -result 1

test megolm-rules-device-id-against-an-independent-computation {SHA-256 and base32 computed here by hand} -body {
    set a [::t::ed [::t::acc]]
    set raw [::tacky::xmpp::matrix::unb64 $a]
    set h [::tacky::crypto::digest sha-256 "another.im megolm 0 device\x00ann@example.org\x00phone\x00$raw"]
    binary scan [string range $h 0 9] B* bits
    set want ""
    foreach {b0 b1 b2 b3 b4} [split $bits ""] {
        append want [string index ABCDEFGHIJKLMNOPQRSTUVWXYZ234567 [expr 0b$b0$b1$b2$b3$b4]]
    }
    expr {$want eq [::t::device_id ann@example.org phone $a]}
} -result 1

test megolm-rules-device-id-refuses-a-key-that-is-none {} -body {
    list [::t::code {::t::device_id ann@example.org phone AAAA}] \
        [::t::code {::t::device_id ann@example.org phone "not base64!"}]
} -result {{MEGOLM ID key} {MEGOLM ID key}}

test megolm-rules-bound-to-is-the-strong-rule {the id is that full JID's and key's, and no other's} -body {
    set a [::t::ed [::t::acc]]
    set id [::t::device_id ann@example.org phone $a]
    list [::t::bound_to ann@example.org/phone $id $a] [::t::bound_to ann@example.org/tablet $id $a] \
        [::t::bound_to ann@example.org $id $a] [::t::bound_to eve@example.org/phone $id $a] \
        [::t::bound_to ann@example.org/phone $id [::t::ed [::t::acc]]] \
        [::t::bound_to ann@example.org/a/b [::t::device_id ann@example.org a/b $a] $a]
} -result {1 0 0 0 0 1}

test megolm-rules-dm-room-id-is-one-for-both-ends {symmetric, named after the lesser JID's domain, other pairs differ} -body {
    set r [::t::dm_room_id bob@example.net ann@example.org]
    list [expr {$r eq [::t::dm_room_id ann@example.org bob@example.net]}] \
        [regexp {^![A-Za-z0-9_-]{43}:example\.org$} $r] \
        [expr {$r ne [::t::dm_room_id ann@example.org bob@example.org]}]
} -result {1 1 1}

test megolm-rules-room-id {a room's id is its JID's, and never a 1:1 chat's} -body {
    set r [::t::room_id team.dev@mux.example.org]
    list [regexp {^![A-Za-z0-9_-]{43}:mux\.example\.org$} $r] \
        [expr {$r ne [::t::room_id team.ops@mux.example.org]}] \
        [expr {$r ne [::t::dm_room_id team.dev@mux.example.org team.dev@mux.example.org]}]
} -result {1 1 1}

test megolm-rules-event-id {} -body {
    list [::t::event_id a1b2] [::t::event_id ""] [::t::event_id [string repeat x 255]]
} -result {{$a1b2} {} {}}

test megolm-rules-check-device-takes-a-true-item {} -body {
    set d [::t::device ann@example.org phone]
    set got [::t::check_device ann@example.org [dict get $d id] [dict get $d id] [dict get $d text]]
    list [expr {[dict get $got device_id] eq [dict get $d id]}] \
        [expr {[dict get $got ed25519] eq [dict get $d ed]}] \
        [expr {[dict get $got curve25519] ne ""}]
} -result {1 1 1}

test megolm-rules-check-device-refusals {ids that are not one, another user's node, a forged key, no JSON} -body {
    set d [::t::device ann@example.org phone]
    set id [dict get $d id]
    set text [dict get $d text]
    set other [dict get [::t::device ann@example.org tablet] id]
    set forged [string map [list [dict get $d ed] [::t::ed [::t::acc]]] $text]
    list [::t::code {::t::check_device ann@example.org $other $other $text}] \
        [::t::code {::t::check_device ann@example.org $id $other $text}] \
        [::t::code {::t::check_device ann@example.org lowercaseidxxxxxx lowercaseidxxxxxx $text}] \
        [::t::code {::t::check_device eve@example.org $id $id $text}] \
        [::t::code {::t::check_device ann@example.org $id $id $forged}] \
        [::t::code {::t::check_device ann@example.org $id $id "\x7b"}] \
        [::t::code {::t::check_device ann@192.0.2.1 $id $id $text}]
} -result {{MEGOLM ITEM keys} {MEGOLM ITEM id} {MEGOLM ITEM id} {MEGOLM ITEM keys} {MEGOLM ITEM keys} {MEGOLM ITEM json} {MEGOLM ITEM user}}

test megolm-rules-check-fallback {a signed fallback key is taken; another device's, two keys and no object are refused} -body {
    set bare ann@example.org
    set user [::t::user_id $bare]
    set d [::t::device $bare phone]
    set e [::t::device $bare tablet]
    ::tacky::olm account generate_fallback_key [dict get $d acc]
    set text [::tacky::xmpp::matrix::jtext \
        [::tacky::xmpp::matrix::fallback_key_json [dict get $d acc] $user [dict get $d id]]]
    set got [::t::check_fallback $user [dict get $d id] [dict get $d ed] $text]
    list [string match signed_curve25519:* [dict get $got id]] [expr {[dict get $got key] ne ""}] \
        [::t::code {::t::check_fallback $user [dict get $e id] [dict get $e ed] $text}] \
        [::t::code {::t::check_fallback $user [dict get $d id] [dict get $d ed] "{}"}] \
        [::t::code {::t::check_fallback $user [dict get $d id] [dict get $d ed] {[]}}]
} -result {1 1 {MEGOLM ITEM fallback} {MEGOLM ITEM fallback} {MEGOLM ITEM json}}

test megolm-rules-binding-bytes {each side's bytes name the JID, the other side's device and key, 0x00 between} -body {
    set a [::t::ed [::t::acc]]
    set raw [::tacky::xmpp::matrix::unb64 $a]
    set id [::t::device_id ann@example.org phone $a]
    list [expr {[::t::binding_omemo_bytes ann@example.org $id $a]
                eq "another.im megolm omemo 0\x00ann@example.org\x00$id\x00$raw"}] \
        [expr {[::t::binding_ed_bytes ann@example.org 31415 $raw]
                eq "another.im megolm omemo 0\x00ann@example.org\x0031415\x00$raw"}] \
        [::t::code {::t::binding_ed_bytes ann@example.org 0 $raw}] \
        [::t::code {::t::binding_ed_bytes ann@example.org 7 short}] \
        [::t::code {::t::binding_omemo_bytes ann@example.org $id AAAA}]
} -result {1 1 {MEGOLM ID binding} {MEGOLM ID binding} {MEGOLM ID key}}


test megolm-rules-an-encrypted-file-at-an-https-url \
    {megolm-0 §6: media_url of an https url with its EncryptedFile is megolm+https with the key in the fragment, which media_parse reads back; a plain https url, an http one and a keyless megolm+https are no media url} -body {
    set M ::tacky::xmpp::matrix
    set enc [${M}::encrypt_file "some bytes"]
    set f [${M}::jput [dict get $enc file] url [${M}::jstr https://upload.example.org/get/1/a.bin]]
    set url [${M}::media_url https://upload.example.org/get/1/a.bin $f]
    set p [${M}::media_parse $url]
    list [regexp {^megolm\+https://upload\.example\.org/get/1/a\.bin#[0-9a-f]{160}$} $url] \
        [dict get $p mxc] [expr {[string length [dict get $p key]] == 32 && [string length [dict get $p iv]] == 16}] \
        [::t::code {::tacky::xmpp::matrix::media_url https://upload.example.org/get/1/a.bin}] \
        [::t::code {::tacky::xmpp::matrix::media_url http://upload.example.org/a $f}] \
        [${M}::media_parse megolm+https://upload.example.org/get/1/a.bin] \
        [${M}::media_parse "megolm+https://upload.example.org/a b#[string repeat 0 160]"] \
        [${M}::media_parse https://upload.example.org/a#[string repeat 0 160]]
} -result {1 https://upload.example.org/get/1/a.bin 1 {MATRIX MEDIA mxc} {MATRIX MEDIA mxc} {} {} {}}
