# SecureJoin v3 for a first contact, as today's Delta Chat core speaks it
# (chatmail core 5b0a5909: src/securejoin.rs:486-551, src/securejoin/bob.rs:
# 325-355, src/mimefactory.rs:2214-2255, src/decrypt.rs:63-73, 243-257): the
# joiner asks for the inviter's key, and gets it, in mails sealed with a secret
# only the invite's code gives. Both roles, 1:1; the classic exchange is in
# test_chatmail.tcl and test_chatmail_safety.tcl. On the two accounts of
# chatmail_fixture.tcl.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

set ::mf::common [::mf::makeEnv]

namespace eval ::sj {
    variable NS https://ns.another.im/mail/0
    variable C ::tacky::xmpp::chatmail
    variable S ::tacky::xmpp::chatmail::securejoin
    variable Fpr [string repeat 0123456789 4]
    proc bob {} { ::mf::contact c bob@example.org }
    proc ann {} { ::mf::contact e ann@example.net }
}
proc ::sj::fail {script} {
    if {[catch {uplevel 1 $script} msg o]} { return [dict get $o -errorcode] }
    return ok
}
proc ::sj::feed {cl stanza} { $cl conn feed $stanza; ::mf::pump }
proc ::sj::verified {} {
    list [dict get [c chatmail contact -jid [bob]] verified] [dict get [e chatmail contact -jid [ann]] verified]
}
proc ::sj::rows {} { expr {[llength [c message messagestore rows [bob]]] + [llength [e message messagestore rows [ann]]]} }
proc ::sj::steps {} { lmap e [::mf::events chatmail <SecureJoin>] { list [dict get $e -role] [dict get $e -step] } }

# BYTES in ASCII armor with its checksum, as core writes every message (pgp.rs:
# 37-43 and 386, to_armored_string), by hand (RFC 9580 6).
proc ::sj::armored {bytes {headers {}}} {
    set crc 0xB704CE
    foreach b [split $bytes ""] {
        set crc [expr {$crc ^ ([scan $b %c] << 16)}]
        for {set i 0} {$i < 8} {incr i} {
            set crc [expr {$crc << 1}]
            if {$crc & 0x1000000} { set crc [expr {$crc ^ 0x1864CFB}] }
        }
    }
    set sum [binary encode base64 [binary format cS [expr {$crc >> 16}] [expr {$crc & 0xFFFF}]]]
    join [list "-----BEGIN PGP MESSAGE-----" {*}$headers "" {*}[regexp -all -inline {.{1,64}} [binary encode base64 $bytes]] \
        =$sum "-----END PGP MESSAGE-----" ""] \r\n
}
# The mail around it as mimefactory.rs:2038-2051 wraps it (wrap_encrypted_part),
# and what the gateway hands on: the content of the second part as it stands,
# armor and all.
proc ::sj::part {bytes} {
    set mail [join [list "Content-Type: multipart/encrypted; protocol=\"application/pgp-encrypted\"; boundary=\"b1\"" "" \
        "--b1" "Content-Type: application/pgp-encrypted" "Content-Transfer-Encoding: 7bit" "" "Version: 1" "" \
        "--b1" "Content-Type: application/octet-stream" "Content-Transfer-Encoding: 7bit" "" [armored $bytes] "--b1--" ""] \r\n]
    dict get [lindex [::tacky::xmpp::chatmail::mime leaves [::tacky::xmpp::chatmail::mime parse $mail]] end] body
}

# The mail TO client CL FROM the address, BYTES its ciphertext, as the gateway
# hands it on; DKIM its verdict.
proc ::sj::handed {cl from bytes {dkim pass}} {
    set bytes [part $bytes]
    set id [binary encode hex [::tacky::crypto::random 16]]@localhost
    j message -type chat -from [::mf::contact $cl $from] -to [::mf::bare $cl] -id $id {
        j mail -ns $::sj::NS -id $id -from $from -chat true {
            j to -body [::mf::bare $cl]
            j auth -spf pass -dkim $dkim -domain [lindex [split $from @] 1]
            j encrypted -body [binary encode base64 $bytes]
        }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
        j body -body "Encrypted message from Delta Chat"
    }
}
# A sealed step as mimefactory.rs symm_encrypted_securejoin_message and
# render_queued_mail write it: no Chat-Version, no gossip, no name; KEY, the
# sender's key pair, attaches the Autocrypt header and signs (vc-pubkey).
proc ::sj::sealed {from step auth secret {key ""} {age 0}} {
    set l [list "From: $from" "HP-Outer: From: $from" "Message-ID: <[binary encode hex [::tacky::crypto::random 16]]@localhost>"]
    if {$key ne ""} { lappend l "Autocrypt: [::tacky::xmpp::chatmail::autocrypt header $from [dict get $key public]]" }
    lappend l "HP-Outer: Subject: \[...\]" "HP-Outer: To: \"hidden-recipients\": ;" "To: \"hidden-recipients\": ;" \
        "Date: [::tacky::xmpp::chatmail rfcdate [expr {[clock seconds] - $age}]]" "Subject: Secure-Join" \
        "Secure-Join: $step" "Secure-Join-Auth: $auth" \
        "Content-Type: text/plain; charset=\"utf-8\"; protected-headers=\"v1\"; hp=\"cipher\"" "" "Secure-Join"
    ::tacky::openpgp symmetric_encrypt [join $l \r\n] $secret {*}[if {$key ne ""} {list -sign [dict get $key secret]}]
}
proc ::sj::keyOf {cl} { dict create public [$cl ox public] secret [$cl ox secret] }
# The invite CODE read, and the secret it gives.
proc ::sj::secret {code} {
    set p [::tacky::xmpp::chatmail::securejoin parse $code]
    return "securejoin/[dict get $p fpr]/[dict get $p auth]"
}
proc ::sj::auth {code} { dict get [::tacky::xmpp::chatmail::securejoin parse $code] auth }
proc ::sj::mails {cl} { llength [::mf::mails $cl] }

# ---- the code and the seal ----------------------------------------------------------

test securejoin3-codes {
    a code of ours says v=3 beside the INVITENUMBER an older app asks with; the inviter's further addresses (r=) are read, five in all (qr.rs:453-465); one that is no address makes it no invite
} -body {
    set c [$::sj::S code -fpr $::sj::Fpr -addr ann@example.net -name Ann -inv inv12345678 -auth auth1234567 -v3 1]
    set p [$::sj::S parse $c]
    set l "https://i.delta.chat/#$::sj::Fpr&v=3&s=auth1234567&a=ann%40example.net&r="
    set more [$::sj::S parse "${l}a%40b.org,C%40d.org,e%40f.org,g%40h.org,i%40j.org&n=Ann"]
    list [string match "OPENPGP4FPR:$::sj::Fpr#v=3&*&i=inv12345678&*" $c] [dict get $p v3] [dict get $p inv] [dict get $p addrs] \
        [dict get $more addrs] [dict get $more v3] [::sj::fail { $::sj::S parse "${l}nobody&n=Ann" }]
} -result {1 1 inv12345678 ann@example.net {ann@example.net a@b.org c@d.org e@f.org g@h.org} 1 {CHATMAIL SECUREJOIN BAD_CODE}}

test securejoin3-steps-and-the-secret {
    the two sealed steps by their names, and the secret of a code: securejoin/<fingerprint>/<AUTH> (securejoin.rs:524)
} -body {
    list [dict get [$::sj::S step {secure-join vc-request-pubkey secure-join-auth A}] step] \
        [dict get [$::sj::S step {secure-join vc-pubkey secure-join-auth A}] step] [$::sj::S secret abcd A-1]
} -result {request-pubkey pubkey securejoin/ABCD/A-1}

test securejoin3-what-is-tried-with-a-secret {
    a message under one passphrase hashed once is tried, as core tries it (decrypt.rs:243-257); one with a dear way from the passphrase to the key, two passphrases, one to a key and junk are not
} -body {
    set k [::tacky::openpgp keygen Ann ann@example.net]
    set m [::tacky::openpgp symmetric_encrypt hello pw]
    set skesk [string range $m 0 [expr {[scan [string index $m 1] %c] + 1}]]
    lmap x [list $m [::tacky::openpgp secret_encrypt [dict get $k secret] pw] $skesk$m \
            [::tacky::openpgp encrypt hello -to [list [dict get $k public]]] $skesk "" \xc3 junk] { $::sj::S sealed $x }
} -result {1 0 0 0 0 0 0 0}

test securejoin3-the-seal-in-armor {
    a mail's OpenPGP part is ASCII-armored (RFC 3156, pgp.rs:386), and is handed on so: the same is said of it as of the bytes, with armor headers and with bare line feeds too; armor around a mail to a key, or around nothing, is none
} -body {
    set k [::tacky::openpgp keygen Ann ann@example.net]
    set m [::tacky::openpgp symmetric_encrypt hello pw]
    set a [::sj::armored $m]
    lmap x [list [::sj::part $m] $a [::sj::armored $m {{Version: x} {Comment: a: b}}] [string map {\r ""} $a] \n$a \
            [::sj::armored [::tacky::openpgp encrypt hello -to [list [dict get $k public]]]] \
            [::sj::armored [::tacky::openpgp secret_encrypt [dict get $k secret] pw]] \
            [::sj::armored ""] "-----BEGIN PGP MESSAGE-----" [string repeat "-----BEGIN PGP MESSAGE-----\r\n" 5000]] { $::sj::S sealed $x }
} -result {1 1 1 1 1 0 0 0 0 0}

test securejoin3-as-the-older-gateway-hands-it {
    mail-0.md says the part comes with its armor taken off: a gateway that does so is understood too
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [dict get [c chatmail invite] code]
    set ::mf::Deaf e
    set s [::sj::handed c bob@example.org x]
    set ct [binary encode base64 [::sj::sealed bob@example.org vc-request-pubkey [::sj::auth $code] [::sj::secret $code]]]
    dict set s children [lmap n [dict get $s children] {
        if {[dict get $n tag] eq "mail"} { dict set n children [list [j encrypted -body $ct]] }
        set n
    }]
    ::sj::feed c $s
    ::sj::mails c
} -result 1

# ---- the exchange ---------------------------------------------------------------------

test securejoin3-verifies-both-sides {
    bob joins with ann's code: every mail is encrypted, the first two under the code's secret, and nothing outside says what they are; bob's asks unsigned and gives no key of his, ann's brings hers, signed; both end verified, no step is a row
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set inv [c chatmail invite]
    ::mf::pump
    set code [dict get $inv code]
    set to [e chatmail join -code $code]
    ::mf::pump
    set all [list {*}[::mf::mails e] {*}[::mf::mails c]]
    set plain [lmap x [list [lindex [::mf::mails e] 0] [lindex [::mf::mails c] 0]] {
        set d [::tacky::openpgp symmetric_decrypt [binary decode base64 [xsearch $x mail encrypted -get body]] [::sj::secret $code] \
            -verify [list [c ox public]]]
        set r [$::sj::C read [dict get $d plain]]
        # No Chat-Version, as core's have none (mimefactory.rs:2198-2230).
        if {[dict exists $r headers chat-version]} { error "a Chat-Version in a sealed step" }
        list [dict get $r securejoin step] [dict get $r securejoin auth] [dict get $d valid] \
            [expr {[dict get $r autocrypt] ne ""}] [dict get $r from] [dict get $r to]
    }]
    set auth [::sj::auth $code]
    list [string match *v=3* [dict get $inv link]] [expr {$to eq [::sj::ann]}] \
        [lsort -unique [lmap m $all { list [expr {[xsearch $m mail encrypted -get node] ne ""}] [llength [xsearch $m mail header]] [xsearch $m mail mime] }]] \
        [expr {$plain eq [list [list request-pubkey $auth 0 0 {name {} addr bob@example.org} {}] \
            [list pubkey $auth 1 1 {name {} addr ann@example.net} {}]]}] \
        [::sj::verified] [::sj::rows] [lsort -unique [::sj::steps]]
} -result {1 1 {{1 0 {}}} 1 {1 1} 0 {{inviter auth-required} {inviter done} {joiner done} {joiner request} {joiner request-with-auth}}}

test securejoin3-a-link-without-an-invitenumber {
    a link with no i= is answered (qr.rs:489-495); its request goes to every address it names, the exchange to the first; a group's without i= is still refused, one with it goes the classic way
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [dict get [c chatmail invite] code]
    regsub {&i=[^&]*} $code {\&r=ann%40relay.example} code
    e chatmail join -code $code
    ::mf::pump
    set out [list [xsearch [lindex [::mf::mails e] 0] mail to -gather body] [xsearch [lindex [::mf::mails e] 1] mail to -gather body] [::sj::verified]]
    c chatmail PutGroup abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net}]
    set group [dict get [c chatmail invite -room abcdefghijk@delta.example.net] code]
    regsub {&i=[^&]*} $group {} none
    set n [::sj::mails e]
    lappend out [string match *v=3* $group] [::sj::fail { e chatmail join -code $none }]
    e chatmail join -code $group
    ::mf::pump
    lappend out [expr {[xsearch [lindex [::mf::mails e] $n] mail mime -get body] ne ""}]
} -result {{ann@example.net ann@relay.example} ann@example.net {1 1} 0 {CHATMAIL REFUSED v3} 1}

test securejoin3-as-core-asks-and-answers {
    core's own two mails, written as mimefactory.rs writes them: the request gets ann's key, the answer moves bob's join on
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [dict get [c chatmail invite] code]
    set auth [::sj::auth $code]
    set ::mf::Deaf {c e}
    ::sj::feed c [::sj::handed c bob@example.org [::sj::sealed bob@example.org vc-request-pubkey $auth [::sj::secret $code]]]
    set out [list [::sj::mails c] [xsearch [lindex [::mf::mails c] 0] mail to -gather body]]
    e chatmail join -code $code
    ::mf::pump
    ::sj::feed e [::sj::handed e ann@example.net [::sj::sealed ann@example.net vc-pubkey $auth [::sj::secret $code] [::sj::keyOf c]]]
    lappend out [dict get [e chatmail Get join/ann@example.net] step] [::sj::rows]
} -result {1 bob@example.org auth-sent 0}

# ---- who is answered ----------------------------------------------------------------------

test securejoin3-who-is-not-answered {
    a request under another secret, one that names another AUTH inside than the secret's, one whose From is not its sender, one its domain did not sign, one for a group's code, one after the invite ran out: no mail goes out, none is a row; the genuine one is answered, once however often it comes in 20 seconds
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c chatmail PutGroup abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net}]
    set group [dict get [c chatmail invite -room abcdefghijk@delta.example.net] code]
    set code [dict get [c chatmail invite] code]
    lassign [list [::sj::auth $code] [::sj::secret $code]] auth secret
    set ask [list apply {{from auth secret {by bob@example.org} {dkim pass}} {
        ::sj::feed c [::sj::handed c $by [::sj::sealed $from vc-request-pubkey $auth $secret] $dkim]
        ::sj::mails c
    }}]
    set out [list [{*}$ask bob@example.org $auth ${secret}x] [{*}$ask bob@example.org other $secret] \
        [{*}$ask eve@evil.example $auth $secret] [{*}$ask bob@example.org $auth $secret bob@example.org fail] \
        [{*}$ask bob@example.org [::sj::auth $group] [::sj::secret $group]]]
    set k [lindex [lmap k [c chatmail Keys invite/*] { if {[dict get [c chatmail Get $k] auth] ne $auth} continue; set k }] 0]
    set i [c chatmail Get $k]
    c chatmail Put $k [dict replace $i expires 1]
    lappend out [{*}$ask bob@example.org $auth $secret]
    c chatmail Put $k $i
    set ::mf::Deaf e
    lappend out [{*}$ask bob@example.org $auth $secret] [{*}$ask bob@example.org $auth $secret] [llength [c message messagestore rows [::sj::bob]]]
} -result {0 0 0 0 0 0 1 1 0}

test securejoin3-the-key-that-answers-is-the-first {
    the sealed request names no key: the first that comes back with the AUTH from that address is the one it stands for, and another one after it asks anew or is refused
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [dict get [c chatmail invite] code]
    set auth [::sj::auth $code]
    set ::mf::Deaf e
    set back [list apply {{auth key fpr} {
        set o [dict create from {addr bob@example.org} to {ann@example.net} text x msgid [binary encode hex [::tacky::crypto::random 12]]@localhost \
            securejoin [list Secure-Join vc-request-with-auth Secure-Join-Auth $auth Secure-Join-Fingerprint $fpr] \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header bob@example.org [dict get $key public]] \
            gossip [list [::tacky::xmpp::chatmail::autocrypt header ann@example.net [c ox public]]]]
        ::sj::feed c [::sj::handed c bob@example.org [::tacky::openpgp encrypt [dict get [::tacky::xmpp::chatmail compose $o] message] \
            -to [list [c ox public]] -sign [dict get $key secret]]]
        dict get [c chatmail contact -jid [::sj::bob]] fpr
    }}]
    set eve [::tacky::openpgp keygen Bob bob@example.org]
    set bob [e ox fingerprint]
    # Nobody asked yet.
    {*}$back $auth [::sj::keyOf e] $bob
    set out [dict get [c chatmail contact -jid [::sj::bob]] verified]
    ::sj::feed c [::sj::handed c bob@example.org [::sj::sealed bob@example.org vc-request-pubkey $auth [::sj::secret $code]]]
    lappend out [expr {[{*}$back $auth [::sj::keyOf e] $bob] eq $bob}] [dict get [c chatmail contact -jid [::sj::bob]] verified]
    set ::_emitted {}
    lappend out [expr {[{*}$back $auth $eve [dict get $eve fpr]] eq $bob}] [llength [::mf::events chatmail <KeyChanged>]]
} -result {0 1 1 1 0}

test securejoin3-what-is-no-answer {
    the joiner waits on: an answer signed by another key than the code's (told once as failed), one unsigned, one dated before the join, one from another address than the code's; the genuine one moves it on, a second time nothing
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set ::mf::Deaf {c e}
    set code [dict get [c chatmail invite] code]
    lassign [list [::sj::auth $code] [::sj::secret $code]] auth secret
    e chatmail join -code $code
    ::mf::pump
    set eve [::tacky::openpgp keygen Eve ann@example.net]
    set got [list apply {{bytes {from ann@example.net}} {
        ::sj::feed e [::sj::handed e $from $bytes]
        dict get [e chatmail Get join/ann@example.net] step
    }}]
    set k [::sj::keyOf c]
    set out [list [{*}$got [::sj::sealed ann@example.net vc-pubkey $auth $secret $eve]] [{*}$got [::sj::sealed ann@example.net vc-pubkey $auth $secret $eve]] \
        [{*}$got [::sj::sealed ann@example.net vc-pubkey $auth $secret]] [{*}$got [::sj::sealed ann@example.net vc-pubkey $auth $secret $k 86400]] \
        [{*}$got [::sj::sealed eve@evil.example vc-pubkey $auth $secret $k] eve@evil.example]]
    set n [::sj::mails e]
    lappend out [llength [lsearch -all [::sj::steps] {joiner failed}]]
    set s [::sj::sealed ann@example.net vc-pubkey $auth $secret $k]
    lappend out [{*}$got $s] [{*}$got $s] [expr {[::sj::mails e] - $n}] [::sj::verified]
} -result {requested requested requested requested requested 1 auth-sent auth-sent 1 {0 0}}

# ---- away, strangers, other devices -------------------------------------------------------

test securejoin3-while-we-were-away {
    the joiner's mails come from the archive: they are answered, both end verified, no step is a row
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [dict get [c chatmail invite] code]
    set ::mf::Deaf c
    e chatmail join -code $code
    for {set i 0} {$i < 2} {incr i} {
        ::mf::pump
        set m [lindex [::mf::mails e] end]
        set res [j result -ns urn:xmpp:mam:2 -id arch$i {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2026-12-24T00:00:0${i}Z
                j #as-is [dict replace [::sj::handed c bob@example.org [binary decode base64 [xsearch $m mail encrypted -get body]]] ns jabber:client]
            }
        }]
        lassign [c message IngestMamBatch [::sj::bob] [dict create messages [list $res]]] parsed toStore
        c message messagestore store $toStore
        ::mf::pump
    }
    list [::sj::verified] [::sj::rows]
} -result {{1 1} 0}

test securejoin3-strangers-with-the-code-get-through {
    with messages_from_strangers off who has the code of an open invite is answered and ends verified; a sealed mail under a secret of nobody's is not answered and only asks about its sender
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c setting set -key messages_from_strangers -value 0
    set code [dict get [c chatmail invite] code]
    ::sj::feed c [::sj::handed c eve@evil.example [::sj::sealed eve@evil.example vc-request-pubkey x securejoin/x/x]]
    set out [list [::sj::mails c] [llength [c message messagestore rows [::mf::contact c eve@evil.example]]]]
    e chatmail join -code $code
    ::mf::pump
    lappend out [::sj::verified]
} -result {0 1 {1 1}}

test securejoin3-another-device-of-ours-sees-nothing {
    a device without the invite or the join: neither the joiner's request, nor our own sealed mail sent by the other device, is a row or answered
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [dict get [c chatmail invite] code]
    foreach k [c chatmail Keys invite/*] { c chatmail Del $k }
    ::sj::feed c [::sj::handed c bob@example.org [::sj::sealed bob@example.org vc-request-pubkey [::sj::auth $code] [::sj::secret $code]]]
    set s [::sj::handed c bob@example.org [::sj::sealed ann@example.net vc-pubkey [::sj::auth $code] [::sj::secret $code] [::sj::keyOf c]]]
    dict set s attrs [dict create type chat from ann@example.net/tablet to [::sj::bob] id [xsearch $s -get @id]]
    ::sj::feed c [j message -from ann@example.net -to ann@example.net/phone { j sent -ns urn:xmpp:carbons:2 {
        j forwarded -ns urn:xmpp:forward:0 { j #as-is [dict replace $s ns jabber:client] } } }]
    list [::sj::mails c] [llength [c message messagestore rows [::sj::bob]]]
} -result {0 0}

::tcltest::cleanupTests
