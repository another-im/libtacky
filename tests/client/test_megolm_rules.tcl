# tacky::xmpp::megolm (tacky/xmpp/encryption/olm/megolm-rules.tcl): the rules of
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
           check_fallback binding_omemo_bytes binding_ed_bytes user_jid gateway_jid gateway_user_id
           gateway_room_jid gateway_room_id} {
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

# -- the reverse, and a Matrix user behind a gateway -----------------------------

test megolm-rules-user-jid-reverses-user-id {user_jid gives back the JID user_id was asked with, escapes, letters outside ASCII and an A-label domain included} -body {
    lmap j {ann@example.org a.b_c-d+f@example.org a=b@example.org {a\20b@example.org} jürgen@example.org ann@münchen.de %@x} {
        expr {[::t::user_jid [::t::user_id $j]] eq $j}
    }
} -result {1 1 1 1 1 1 1}

test megolm-rules-user-jid-refuses-what-no-jid-has {an id that is none, a capital, an escape user_id would not write, a broken one, bytes that are not UTF-8, a character no localpart holds, an IP literal, a port, an id too long} -body {
    lmap m [list ann @ann ann:x.org @:x.org @Ann:x.org @a=61:x.org @a=4:x.org @a=FC:x.org @a=fc:x.org @a=40b:x.org \
            @a=20b:x.org @a/b:x.org @a:1.2.3.4 @a:x.org:8448 @a:x..org @a:X.org @[string repeat a 250]:x.org] { ::t::user_jid $m }
} -result [lrepeat 17 {}]

test megolm-rules-gateway-jid {a Matrix user's JID behind a gateway: what stands for itself, and everything else as \xx} -body {
    lmap m [list @bob:matrix.org @Bob:matrix.org "@a.b_c=d-e+f~g!h\$i*j(k)l,m;n\[o\]p^q{r}s|t`u#v?w:x.org" \
            "@ \"%&'/<>@\\:x.org" @é:x.org @a\x7f\n:x.org @a:x.org:8448 {@a:[2001:db8::1]:8448} @\U1F600:x.org] {
        ::t::gateway_jid $m mx.example
    }
} -result [list bob%matrix.org@mx.example {\42ob%matrix.org@mx.example} \
    "a.b_c=d-e+f~g!h\$i*j(k)l,m;n\[o\]p^q{r}s|t`u#v?w%x.org@mx.example" \
    {\20\22\25\26\27\2f\3c\3e\40\5c%x.org@mx.example} {\c3\a9%x.org@mx.example} {a\7f\0a%x.org@mx.example} \
    {a%x.org\3a8448@mx.example} {a%[2001\3adb8\3a\3a1]\3a8448@mx.example} {\f0\9f\98\80%x.org@mx.example}]

test megolm-rules-gateway-jid-round-trip {every id with a JID comes back from it, also after a server prepared the JID, and no two share one} -body {
    set ids [list @Bob:x.org @bob:x.org @BOB:x.org @a%b:x.org @a%25b:x.org {@a\25b:x.org} {@\5c:x.org} {@\:x.org} {@\\:x.org} \
        {@a\:x.org} "@ lead and trail :x.org" @é:x.org @e\u0301:x.org @\ufb01:x.org @\u0130:x.org @\u200b:x.org @ß:x.org \
        @a:X.org @a:x.org:1 @%:x.org @a:b%c @@:x.org @a/b:x.org {@$[]{}:x.org} @#x:x.org @!x:x.org @##:x.org {@\23x:x.org} @[string repeat é 122]:x.org]
    for {set i 1} {$i < 256} {incr i} { if {$i != 58} { lappend ids @a[format %c $i]z:x.org } }
    set seen {}
    set bad {}
    foreach id $ids {
        set j [::t::gateway_jid $id mx.example]
        if {$j eq "" || ![jid valid $j] || [jid norm [string toupper $j]] ne $j
                || [::t::gateway_user_id $j] ne $id || [dict exists $seen $j]} { lappend bad $id }
        dict set seen $j 1
    }
    list $bad [llength $ids] [expr {[dict size $seen] - [llength $ids]}]
} -result {{} 283 0}

test megolm-rules-gateway-user-id-of-one-spelling-only {a JID that reads as an id but is not how the id is written is nobody's: an escape there need not be, a raw letter outside ASCII, a raw percent or capital in the user, hex in upper case, a second spelling of the server} -body {
    set out {}
    foreach {j right} {{\62ob%x.org@g} bob%x.org@g é%x.org@g {\c3\a9%x.org@g} a%b%x.org@g {a\25b%x.org@g}
            {a\2Fb%x.org@g} {a\2fb%x.org@g} Bob%x.org@g {\42ob%x.org@g} {bob%x\2eorg@g} bob%x.org@g} {
        lappend out [::t::gateway_user_id $j] [::t::gateway_user_id $right]
    }
    set out
} -result {{} @bob:x.org {} @é:x.org {} @a%b:x.org {} @a/b:x.org {} @Bob:x.org {} @bob:x.org}

test megolm-rules-gateway-jid-is-never-a-rooms {a user id beginning with # or ! is escaped there and there alone, and comes back; a room's address reads as no user} -body {
    set out {}
    foreach m {@#x:example.org @!x:example.org @x#y!:example.org @##:example.org} {
        set j [::t::gateway_jid $m g]
        lappend out $j [expr {[::t::gateway_user_id $j] eq $m}]
    }
    lappend out [::t::gateway_user_id #x%example.org@g] [::t::gateway_user_id !x%example.org@g]
} -result {{\23x%example.org@g} 1 {\21x%example.org@g} 1 x#y!%example.org@g 1 {\23#%example.org@g} 1 {} {}}

test megolm-rules-gateway-user-id-refuses {a JID of no such shape, a broken escape, bytes that are not UTF-8, a NUL, a colon in the user (its server would be another), an id over 255 bytes} -body {
    lmap j [list g bob@g %x.org@g bob%@g {a\%x.org@g} {a\2%x.org@g} {a\zz%x.org@g} {a\ff%x.org@g} {a\c0\af%x.org@g} \
            {a\ed\a0\80%x.org@g} {a\00%x.org@g} {a\3aevil.org%x.org@g} [string repeat a 250]%x.org@g "a b%x@g"] {
        ::t::gateway_user_id $j
    }
} -result [lrepeat 14 {}]

test megolm-rules-gateway-jid-refuses {an id that is none, a NUL, one over 255 bytes, a gateway that is no domain} -body {
    list [::t::gateway_jid bob:x.org g] [::t::gateway_jid @bob g] [::t::gateway_jid @:x.org g] [::t::gateway_jid @bob: g] \
        [::t::gateway_jid @a\0:x.org g] [::t::gateway_jid @[string repeat a 250]:x.org g] [::t::gateway_jid @bob:x.org ""] \
        [::t::gateway_jid @bob:x.org "a b"] [::t::gateway_jid @bob:x.org g/r]
} -result {{} {} {} {} {} {} {} {} {}}

test megolm-rules-gateway-room-jid {a room's JID behind a gateway: the sigil bare, the rest as a user's localpart, the id split at its first colon} -body {
    lmap id {!AbC:example.org #Räume:example.org !a%b:x.org !#x:x.org ##x:x.org !a:x.org:8448 !a:[::1]:8448} { ::t::gateway_room_jid $id g }
} -result {{!\41b\43%example.org@g} {#\52\c3\a4ume%example.org@g} {!a\25b%x.org@g} !#x%x.org@g ##x%x.org@g {!a%x.org\3a8448@g} {!a%[\3a\3a1]\3a8448@g}}

test megolm-rules-gateway-room-jid-round-trip {every room id and alias comes back from its JID, also after a server prepared it, no two share one, and none reads as a user's; nor a user's as a room's} -body {
    set ids [list !AbC:x.org !abc:x.org !a%x.org:y.org !a:x.org {!a\25x.org:y.org} #A:x.org #a:x.org !a:X.org !a:x.org:1 !!:x.org !#:x.org \
        #!:x.org !%:% #%:% {!\:x.org} {! :x.org} !é:x.org #é:x.org !31hneApxJ_1o-63DmFrpeqnkFfWppnzWso1JvH3ogLM \
        !31HNEApxJ_1o-63DmFrpeqnkFfWppnzWso1JvH3ogLM ![string repeat É 124]:x.org]
    for {set i 1} {$i < 256} {incr i} { if {$i != 58} { lappend ids !a[format %c $i]z:x.org #a[format %c $i]z:x.org } }
    set seen {}
    set bad {}
    foreach id $ids {
        set j [::t::gateway_room_jid $id mx.example]
        if {$j eq "" || ![jid valid $j] || [jid norm [string toupper $j]] ne $j || [::t::gateway_room_id $j] ne $id
                || [::t::gateway_user_id $j] ne "" || [dict exists $seen $j]} { lappend bad $id }
        dict set seen $j 1
        # The user of the same letters, its sigil part of the name.
        if {[string first : $id] < 0} { append id :x.org }
        if {[string length [encoding convertto utf-8 $id]] > 254} continue
        set u [::t::gateway_jid @$id mx.example]
        if {$u eq "" || [::t::gateway_room_id $u] ne "" || [::t::gateway_user_id $u] ne "@$id"} { lappend bad @$id }
    }
    list $bad [expr {[dict size $seen] - [llength $ids]}]
} -result {{} 0}

test megolm-rules-gateway-room-refuses {ids and JIDs that are no room's: a user's, no sigil, a name of no version 12 or an alias with no server, an empty name, a NUL, over 255 bytes, a gateway that makes the JID too long; a JID spelt otherwise} -body {
    list [lmap id [list @a:x.org a:x.org #a !a ![string repeat a 42] ![string repeat a 44] ![string repeat a 42]= #[string repeat a 43] !a:bücher.example #a:bücher.example #a: !a: ! !:x.org #:x.org !a\0:x.org ![string repeat a 249]:x.org ![string repeat é 128]] {
        ::t::gateway_room_jid $id g
    }] [::t::gateway_room_jid !a:x.org [string repeat a 1024]] [::t::gateway_room_jid !a:x.org ""] [::t::gateway_room_jid !a:x.org g/r] \
    [lmap j [list g a%x.org@g {\21a%x.org@g} #a@g !a@g ![string repeat a 42]@g ![string repeat a 44]@g #[string repeat a 43]@g {!a%b\c3\bccher.example@g} !@g !%x.org@g !a%@g !é%x.org@g {!\61%x.org@g} {!\c3\A9%x.org@g} !A%x.org@g !a%b%x.org@g \
            {!a\3ab%x.org@g} {!a\3ax.org@g} {!a\2@g} {!a\ff@g} {!a\00@g} ![string repeat a 249]%x.org@g] { ::t::gateway_room_id $j }]
} -result [list [lrepeat 18 {}] {} {} {} [lrepeat 23 {}]]

test megolm-rules-gateway-room-of-version-12 {an id of 43 base64url characters and no server has no percent in its JID, comes back from it, and with a server too is another room} -body {
    set id !AbC_-hneApxJ1o63DmFrpeqnkFfWppnzWso1JvH3ogL
    set j [::t::gateway_room_jid $id g]
    list [string length $id] $j [expr {[::t::gateway_room_id $j] eq $id}] [::t::gateway_room_id [string map {@ %x.org@} $j]]
} -result {44 {!\41b\43_-hne\41px\4a1o63\44m\46rpeqnk\46f\57ppnz\57so1\4av\483og\4c@g} 1 !AbC_-hneApxJ1o63DmFrpeqnkFfWppnzWso1JvH3ogL:x.org}

# fixtures/gateway-ids/vectors.tsv: the vectors a gateway's own side was
# checked by (tab-separated: group, direction, input, expected, what the
# library gave, the localpart; hex of UTF-8, "-" for nothing), two changed since:
# a server name outside ASCII is no valid id.
test megolm-rules-gateway-vectors {the gateway's vectors, both ways, byte for byte} -body {
    set f [open [file join [file dirname [info script]] fixtures gateway-ids vectors.tsv]]
    set lines [split [string trim [read $f] \n] \n]
    close $f
    set text {{hex} { if {$hex eq "-"} { return "" }; encoding convertfrom utf-8 [binary decode hex $hex] }}
    set bad {}
    foreach line $lines {
        lassign [split $line \t] group way input want
        set input [apply $text $input]
        set code [catch {
            switch -- $way {
                write { ::t::gateway_jid $input matrix.example.com }
                read { ::t::gateway_user_id $input }
                user_jid { ::t::user_jid $input }
                escape { jid escape $input }
                unescape { jid unescape $input }
                default { error "no way $way" }
            }
        } got]
        if {$want eq "!error" ? !$code : $code || $got ne [apply $text $want]} { lappend bad $group/$way/$input $got }
    }
    list [llength $lines] $bad
} -result {147 {}}

test megolm-rules-gateway-room-id-at-the-bound {255 bytes of id are a room, with a localpart three times as long inside a JID's 1023} -body {
    set id !\U1F600[string repeat É 122]:x.org
    set j [::t::gateway_room_jid $id mx.example]
    list [string length [encoding convertto utf-8 $id]] [string length [jid bare $j]] [expr {[::t::gateway_room_id $j] eq $id}]
} -result {255 762 1}
