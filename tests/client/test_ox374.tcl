# tacky_ox's XEP-0374 (OpenPGP for XMPP Instant Messaging,
# tacky/xmpp/modules/ox.tcl), on the fixture of mail_fixture.tcl:
# ann@example.net (c) and bob@example.org (e). The <signcrypt/> both ways
# with its <to/>, <time/> and <rpad/>, the payload's unsafe children
# dropped, a received OX message stored as an openpgp row, and the vectors
# of the XEP's own example and of Gajim's (python-nbxmpp's
# create_signcrypt_node: jabber:client children, letters for the rpad)
# opened from their plaintext. Then a Delta Chat gateway's contact: an
# <openpgp/> from its JID is an OX row, and a mail is only a row (mail-0.md
# "Companion": the translation for other clients is the gateway's).
# protocols: openpgp
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mailfixture

set ::mf::common [::mf::makeEnv]

proc ::mf::bobJid {} { ::mf::contact c bob@example.org }
proc ::mf::annJid {} { ::mf::contact e ann@example.net }
proc ::mf::hello {} {
    ::mf::up
    ::mf::keys
    e message send -chat [::mf::annJid] -body "hello ann"
    ::mf::pump
    c message send -chat [::mf::bobJid] -body "hi bob"
    ::mf::pump
}
proc ::mf::rowsOf {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        set r
    }
}
proc ::mf::last {cl chat} { lindex [rowsOf $cl $chat] end }
# The plaintext XML XML encrypted to CL's key (signed with SIGN, a secret
# key): an <openpgp/> element as a sender would write it.
proc ::mf::sealed {cl xml {sign ""}} {
    set a [list -to [list [$cl ox public]]]
    if {$sign ne ""} { lappend a -sign $sign }
    set ct [::tacky::crypto::openpgp encrypt [encoding convertto utf-8 $xml] {*}$a]
    j openpgp -ns urn:xmpp:openpgp:0 -body [binary encode base64 $ct]
}
proc ::mf::now {} { clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC }
# ---- XEP-0374 ------------------------------------------------------------------

test ox374-disco-feature {
    urn:xmpp:openpgp:0 in our caps where OpenPGP is built (XEP-0374 2)
} {*}$::mf::common -body {
    ::mf::up c
    expr {"urn:xmpp:openpgp:0" in [dict get [c caps own] features]}
} -result 1

test ox374-signcrypt-round-trip {
    ann's <signcrypt/> to bob: <to/> names him, <time/> now, an <rpad/>, the payload's body in jabber:client; bob opens it with his key, the signer ann's fingerprint; ann opens her own copy too
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set el [c ox signcrypt [list bob@example.org] [list [j body -body "secret hello"]] [list [e ox public]]]
    set r [e ox opencrypt $el [list [c ox public]]]
    set mine [c ox opencrypt $el]
    set ct [binary decode base64 [dict get $el body]]
    set plain [dict get [::tacky::crypto::openpgp decrypt $ct -key [e ox secret]] plain]
    list [dict get $el tag] [dict get $el ns] [dict get $r to] \
        [expr {abs([dict get $r time] - [clock seconds]) < 5}] \
        [lmap n [dict get $r payload] { list [dict get $n tag] [dict get $n ns] [dict get $n body] }] \
        [expr {[dict get $r signer] eq [c ox fingerprint]}] [expr {[dict get $mine signer] eq [c ox fingerprint]}] \
        [regexp {<rpad>[A-Za-z0-9]*</rpad>} $plain] [string match "*<body xmlns='jabber:client'>secret hello</body>*" $plain]
} -result {openpgp urn:xmpp:openpgp:0 bob@example.org 1 {{body {} {secret hello}}} 1 1 1 1}

testConstraint realOpenpgp [expr {!$::tacky::crypto::openpgp_standin::installed}]
# The tag and version byte of each packet up to the SEIPD (new-format headers).
proc ::mf::packets {m} {
    set out {}
    set i 0
    while {$i < [string length $m]} {
        binary scan [string index $m $i] cu h
        set tag [expr {$h & 0x3f}]
        binary scan [string index $m [incr i]] cu l
        if {$l < 192} { set n $l; incr i
        } elseif {$l < 224} { binary scan [string index $m [expr {$i + 1}]] cu l2; set n [expr {(($l - 192) << 8) + $l2 + 192}]; incr i 2
        } elseif {$l == 255} { binary scan [string range $m [expr {$i + 1}] [expr {$i + 4}]] Iu n; incr i 5
        } else { set n 0; incr i }
        binary scan [string index $m $i] cu v
        lappend out [list $tag $v]
        if {$tag == 18} break
        incr i $n
    }
    return $out
}

test ox374-gnupg-readable {
    a <signcrypt/> and a XEP-0027 text (chatmail::ox legacy_encrypt) are v3 PKESKs + SEIPDv1 (-format v1: GnuPG's clients read no SEIPDv2), though our keys advertise SEIPDv2; chatmail mail stays auto (SEIPDv2)
} -constraints realOpenpgp {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set el [c ox signcrypt [list bob@example.org] [list [j body -body x]] [list [e ox public]]]
    set legacy [::tacky::xmpp::chatmail::ox legacy_encrypt hi [list [c ox public]] [c ox secret]]
    set lct [::tacky::crypto::openpgp dearmor "-----BEGIN PGP MESSAGE-----\n\n[dict get $legacy body]\n-----END PGP MESSAGE-----\n"]
    list [::mf::packets [binary decode base64 [dict get $el body]]] [::mf::packets $lct] \
        [::mf::packets [::tacky::crypto::openpgp encrypt x -to [list [e ox public] [c ox public]]]]
} -result {{{1 3} {1 3} {18 1}} {{1 3} {18 1}} {{1 6} {1 6} {18 2}}}

test ox374-signer-unknown-is-empty {
    a signcrypt whose signature is by a key not offered to verify opens, its signer "" (the row unsigned)
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set el [c ox signcrypt [list bob@example.org] [list [j body -body x]] [list [e ox public]]]
    dict get [e ox opencrypt $el] signer
} -result {}

test ox374-vector-xep-example {
    the XEP-0374 3.1 example signcrypt (its time 2014-07-10T17:06:00+02:00 held to that time) opens: <to/>, the body; held to now it is stale
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set xml {<signcrypt xmlns='urn:xmpp:openpgp:0'>
  <to jid='juliet@example.org'/>
  <time stamp='2014-07-10T17:06:00+02:00'/>
  <rpad>f0rm1l4n4-mT8y33j!Y%fRSrcd^ZE4Q7VDt1L%WEgR!kv</rpad>
  <payload>
    <body xmlns='jabber:client'>This is a secret message.</body>
  </payload>
</signcrypt>}
    set el [::mf::sealed c $xml]
    set at [clock scan 2014-07-10T15:06:00Z -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
    set r [c ox opencrypt $el {} $at]
    set stale [catch {c ox opencrypt $el} e opts]
    list [dict get $r to] [dict get [lindex [dict get $r payload] 0] body] [dict get $r time] $stale \
        [dict get $opts -errorcode]
} -result [list juliet@example.org {This is a secret message.} [clock scan 2014-07-10T15:06:00Z -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC] 1 {OX STALE}]

test ox374-vector-gajim {
    a signcrypt as python-nbxmpp writes one (Gajim's create_signcrypt_node: every <to/>, the time in UTC, 30-50 letters of rpad, the stanza's children in jabber:client) opens with its body and an oob url
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set xml "<signcrypt xmlns=\"urn:xmpp:openpgp:0\"><to jid=\"ann@example.net\" /><to jid=\"juliet@capulet.lit\" /><time stamp=\"[::mf::now]\" /><rpad>qWERtyuIOPasdfGHJKlzxcvBNMqwertyuiop</rpad><payload><body xmlns=\"jabber:client\">https://up.capulet.lit/a/pic.jpg</body><x xmlns=\"jabber:x:oob\"><url>https://up.capulet.lit/a/pic.jpg</url></x></payload></signcrypt>"
    set r [c ox opencrypt [::mf::sealed c $xml]]
    list [dict get $r to] [lmap n [dict get $r payload] { list [dict get $n tag] [dict get $n ns] }] \
        [xsearch [lindex [dict get $r payload] 1] url -get body]
} -result {{ann@example.net juliet@capulet.lit} {{body {}} {x jabber:x:oob}} https://up.capulet.lit/a/pic.jpg}

test ox374-malformed-and-unsafe {
    no <to/>, no <time/>, another root, not base64, not ours: refused with the errorcode; a payload's delay, stanza-id, <mail/> and nested <openpgp/> are dropped
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set t [::mf::now]
    set out {}
    foreach xml [list \
            "<signcrypt xmlns='urn:xmpp:openpgp:0'><time stamp='$t'/><payload><body xmlns='jabber:client'>x</body></payload></signcrypt>" \
            "<signcrypt xmlns='urn:xmpp:openpgp:0'><to jid='ann@example.net'/><payload><body xmlns='jabber:client'>x</body></payload></signcrypt>" \
            "<sign xmlns='urn:xmpp:openpgp:0'><to jid='ann@example.net'/><time stamp='$t'/><payload/></sign>"] {
        catch {c ox opencrypt [::mf::sealed c $xml]} e o
        lappend out [dict get $o -errorcode]
    }
    catch {c ox opencrypt [j openpgp -ns urn:xmpp:openpgp:0 -body "%%%"]} e o
    lappend out [dict get $o -errorcode]
    set other [::tacky::crypto::openpgp encrypt abc -to [list [e ox public]]]
    catch {c ox opencrypt [j openpgp -ns urn:xmpp:openpgp:0 -body [binary encode base64 $other]]} e o
    lappend out [dict get $o -errorcode]
    set xml "<signcrypt xmlns='urn:xmpp:openpgp:0'><to jid='ann@example.net'/><time stamp='$t'/><payload><body xmlns='jabber:client'>ok</body><delay xmlns='urn:xmpp:delay' stamp='2001-01-01T00:00:00Z'/><stanza-id xmlns='urn:xmpp:sid:0' id='forged' by='ann@example.net'/><mail xmlns='https://ns.another.im/mail/0'/><openpgp xmlns='urn:xmpp:openpgp:0'>QQ==</openpgp></payload></signcrypt>"
    lappend out [lmap n [dict get [c ox opencrypt [::mf::sealed c $xml]] payload] { dict get $n tag }]
} -result {{OX MALFORMED} {OX MALFORMED} {OX MALFORMED} {OX MALFORMED} {OX DECRYPT} body}

test ox374-a-received-message-is-an-openpgp-row {
    bob's OX client writes to ann (ox send, as Dino does): one <message/> with <openpgp/>, the XEP-0380 hint and the notice body; ann's device reads bob's key from his PEP, opens it and stores the body as an openpgp row signed by bob's key; a second one with a file reference keeps its oob url
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set ::sent ""
    e ox send ann@example.net "hello from dino" "" [list set ::sent]
    ::mf::pump
    set s [lindex [lindex $::mf::Dropped end] 1]
    dict set s attrs from bob@example.org/dino
    c conn feed $s
    ::mf::pump
    e ox send ann@example.net "" https://up.example.org/f/a.jpg
    ::mf::pump
    set s2 [lindex [lindex $::mf::Dropped end] 1]
    dict set s2 attrs from bob@example.org/dino
    c conn feed $s2
    ::mf::pump
    set rows [::mf::rowsOf c bob@example.org]
    set r [lindex $rows 0]
    list [expr {[xsearch $s -get @id] eq $::sent}] [xsearch $s encryption -get @namespace] [xsearch $s body -get body] \
        [dict get $r body] [dict get $r encryption] [expr {[dict get $r sender_fp] eq "pgp:[e ox fingerprint]"}] \
        [llength $rows] [string match *a.jpg* [dict get [lindex $rows 1] body]]
} -result {1 urn:xmpp:openpgp:0 {Encrypted message (OpenPGP)} {hello from dino} openpgp 1 2 1}

# bob's list announces a second key, newer than the one his client signs
# with (another client of his, one key per device): K2's node beside his.
proc ::mf::secondKey {} {
    set k [::tacky::crypto::openpgp keygen bob bob@example.org]
    set f2 [string toupper [dict get $k fpr]]
    set f1 [e ox fingerprint]
    dict set ::mf::Pep bob@example.org urn:xmpp:openpgp:0:public-keys:$f2 [list 2030-01-01T00:00:00Z \
        [j item -id 2030-01-01T00:00:00Z { j pubkey -ns urn:xmpp:openpgp:0 -date 2030-01-01T00:00:00Z {
            j data -body [binary encode base64 [dict get $k public]] } }]]
    dict set ::mf::Pep bob@example.org urn:xmpp:openpgp:0:public-keys [list current \
        [j item -id current { j public-keys-list -ns urn:xmpp:openpgp:0 {
            j pubkey-metadata -v4-fingerprint $f1 -date 2026-01-01T00:00:00Z
            j pubkey-metadata -v4-fingerprint $f2 -date 2030-01-01T00:00:00Z } }]]
    return $k
}

test ox374-a-signer-among-several-announced-keys-is-known {
    bob's list announces two keys, the newer not the one his message is signed with: ann's device reads both and the row is signed by bob's key (XEP-0374: clients MUST expect several keys)
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    ::mf::secondKey
    e ox send ann@example.net "from my older device"
    ::mf::pump
    set s [lindex [lindex $::mf::Dropped end] 1]
    dict set s attrs from bob@example.org/dino
    c conn feed $s
    ::mf::pump
    set r [::mf::last c bob@example.org]
    list [dict get $r body] [expr {[dict get $r sender_fp] eq "pgp:[e ox fingerprint]"}]
} -result {{from my older device} 1}

test ox374-send-encrypts-to-every-announced-key {
    ann's OX message to bob, whose list announces two keys, is encrypted to both: his client's key opens it, and the other key does too
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set k2 [::mf::secondKey]
    c ox send bob@example.org "to all of bob"
    ::mf::pump
    set s [lindex [lindex $::mf::Dropped end] 1]
    set ct [binary decode base64 [xsearch $s openpgp -ns urn:xmpp:openpgp:0 -get body]]
    list [expr {![catch {::tacky::crypto::openpgp decrypt $ct -key [e ox secret]}]}] \
        [expr {![catch {::tacky::crypto::openpgp decrypt $ct -key [dict get $k2 secret]}]}]
} -result {1 1}

test ox374-an-archived-message-opens {
    an archived OX message from bob (MAM) is opened as it is filed, its <time/> held to the archive's stamp
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set stamp 2026-01-02T03:04:05Z
    set xml "<signcrypt xmlns='urn:xmpp:openpgp:0'><to jid='ann@example.net'/><time stamp='$stamp'/><rpad/><payload><body xmlns='jabber:client'>from the archive</body></payload></signcrypt>"
    set el [::mf::sealed c $xml [e ox secret]]
    set res [j result -ns urn:xmpp:mam:2 -id arch-ox-1 {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -ns jabber:client -type chat -from bob@example.org/dino -to ann@example.net -id ox1 {
                j #as-is $el
                j body -body "Encrypted message (OpenPGP)"
            }
        }
    }]
    lassign [c message IngestMamBatch bob@example.org [dict create messages [list $res]]] parsed toStore
    c message messagestore store $toStore
    set r [::mf::last c bob@example.org]
    list [dict get $r body] [dict get $r encryption]
} -result {{from the archive} openpgp}

# ---- a Delta Chat gateway's contacts --------------------------------------------

test ox374-a-gateway-contacts-openpgp-is-an-ox-row {
    an <openpgp/> with no <mail/> from a contact JID at the Delta Chat gateway is an OX message like any other, live and archived (chatmail leaves it to ox), on a device with mail on
} {*}$::mf::common -body {
    ::mf::hello
    set before [llength [::mf::rowsOf c [::mf::bobJid]]]
    set el [c ox signcrypt [list ann@example.net] [list [j body -body "from the gateway"]]]
    set m [j message -type chat -from [::mf::bobJid] -to ann@example.net -id ox-1 {
        j #as-is $el
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
        j body -body "Encrypted message (OpenPGP)"
    }]
    c conn feed $m
    ::mf::pump
    set r [::mf::last c [::mf::bobJid]]
    list [expr {[llength [::mf::rowsOf c [::mf::bobJid]]] - $before}] [dict get $r body] [dict get $r encryption] \
        [expr {[c chatmail decryptForwarded $m] eq $m}]
} -result {1 {from the gateway} openpgp 1}

test ox374-a-mail-goes-nowhere-else {
    bob's encrypted mail is a row and nothing more: no hint to the gateway relays it or hands his key over, and nothing is written to his contact JID
} {*}$::mf::common -body {
    ::mf::hello
    set hints [llength [lsearch -all -exact -index 0 $::mf::Hints c]]
    set mails [llength [::mf::mails c]]
    e message send -chat [::mf::annJid] -body "just a mail"
    ::mf::pump
    list [expr {[llength [lsearch -all -exact -index 0 $::mf::Hints c]] - $hints}] \
        [expr {[llength [::mf::mails c]] - $mails}] [dict get [::mf::last c [::mf::bobJid]] body]
} -result {0 0 {just a mail}}

cleanupTests
