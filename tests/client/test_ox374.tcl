# tacky_ox's XEP-0374 (OpenPGP for XMPP Instant Messaging,
# tacky/xmpp/modules/ox.tcl) and the chatmail module's companion mode
# (chatmail.tcl, mail-0.md "Companion"), on the fixture of mail_fixture.tcl:
# ann@example.net (c) and bob@example.org (e). The <signcrypt/> both ways
# with its <to/>, <time/> and <rpad/>, the payload's unsafe children
# dropped, a received OX message stored as an openpgp row, and the vectors
# of the XEP's own example and of Gajim's (python-nbxmpp's
# create_signcrypt_node: jabber:client children, letters for the rpad)
# opened from their plaintext. Then ann's device as the companion of an OX
# client of hers: bob's mail relayed (<relay/> to his contact JID, the
# <openpgp/> to her own key, a file re-uploaded as aesgcm://), the
# gateway's relay dropped where the mail is the row, and the carbon of her
# OX client's message to bob mailed under its id.
# protocols: openpgp
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mailfixture

set ::mf::common [::mf::makeEnv]

proc ::mf::bobJid {} { ::mf::contact c bob@example.org }
proc ::mf::annJid {} { ::mf::contact e ann@example.net }
proc ::mf::companion {on} {
    [c cget -owner] setting set -key chatmail_companion -value $on
    c chatmail OnSetting chatmail_companion $on
}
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
# A carbon of what ann's other device (her OX client, resource dino) sent.
proc ::mf::sentCarbon {to id el} {
    c conn feed [j message -from ann@example.net -to ann@example.net/phone -type chat {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -ns jabber:client -type chat -from ann@example.net/dino -to $to -id $id {
                    j #as-is $el
                    j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
                    j body -body "Encrypted message (OpenPGP)"
                    j origin-id -ns urn:xmpp:sid:0 -id $id
                }
            }
        }
    }]
    ::mf::pump
}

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
    a <signcrypt/> and a companion's XEP-0027 text are v3 PKESKs + SEIPDv1 (-format v1: GnuPG's clients read no SEIPDv2), though our keys advertise SEIPDv2; chatmail mail stays auto (SEIPDv2)
} -constraints realOpenpgp {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set el [c ox signcrypt [list bob@example.org] [list [j body -body x]] [list [e ox public]]]
    set legacy [c chatmail LegacyEncrypt hi]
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
    set xml "<signcrypt xmlns='urn:xmpp:openpgp:0'><to jid='ann@example.net'/><time stamp='$t'/><payload><body xmlns='jabber:client'>ok</body><delay xmlns='urn:xmpp:delay' stamp='2001-01-01T00:00:00Z'/><stanza-id xmlns='urn:xmpp:sid:0' id='forged' by='ann@example.net'/><mail xmlns='urn:tacky:mail:0'/><openpgp xmlns='urn:xmpp:openpgp:0'>QQ==</openpgp></payload></signcrypt>"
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

# ---- the companion ------------------------------------------------------------

test companion-relays-a-mail {
    with chatmail_companion on, bob's encrypted mail is relayed: <relay from='bob@example.org' id='ox-<Message-ID>'> (not the Message-ID, the courier stanza's id) to his contact JID wrapping an <openpgp/> to ann's own key, <to/> ann, the body the mail's text; off, nothing is relayed
} {*}$::mf::common -body {
    ::mf::hello
    set none [llength [::mf::hints c relay]]
    ::mf::companion 1
    e message send -chat [::mf::annJid] -body "relay me"
    ::mf::pump
    set h [lindex [::mf::hints c relay] end]
    lassign $h to rel
    set msgid [xsearch [lindex [::mf::mails e] end] mail -get @id]
    set r [c ox opencrypt [xsearch $rel openpgp -ns urn:xmpp:openpgp:0 -get node]]
    ::mf::companion 0
    e message send -chat [::mf::annJid] -body "not relayed"
    ::mf::pump
    list $none [llength [::mf::hints c relay]] [expr {$to eq [::mf::bobJid]}] [xsearch $rel -get @from] \
        [expr {[xsearch $rel -get @id] eq "ox-$msgid"}] [dict get $r to] [dict get [lindex [dict get $r payload] 0] body] \
        [expr {[dict get $r signer] eq [c ox fingerprint]}] [dict get [::mf::last c [::mf::bobJid]] body]
} -result {0 1 1 bob@example.org 1 ann@example.net {relay me} 1 {not relayed}}

test companion-relays-a-file-as-aesgcm {
    a picture with a caption: the caption under ox-<Message-ID>, the picture under ox-<Message-ID>.1 as Dino sends files (the aesgcm:// url as the body and a jabber:x:oob), uploaded anew encrypted (XEP-0454)
} {*}$::mf::common -body {
    ::mf::hello
    ::mf::companion 1
    set bytes [binary format a*c* "\x89PNG" {13 10 26 10 0 1 2 3 255}]
    set path [makeFile "" pic.png]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    e message send_file -chat [::mf::annJid] -path $path -name pic.png -mime image/png -caption "look"
    ::mf::pump
    set msgid [xsearch [lindex [::mf::mails e] end] mail -get @id]
    set out {}
    foreach h [::mf::hints c relay] {
        set rel [lindex $h 1]
        set p [dict get [c ox opencrypt [xsearch $rel openpgp -ns urn:xmpp:openpgp:0 -get node]] payload]
        set url [expr {[llength $p] > 1 ? [xsearch [lindex $p 1] url -get body] : ""}]
        lappend out [string map [list ox-$msgid M] [xsearch $rel -get @id]] [string match aesgcm://* [dict get [lindex $p 0] body]] \
            [expr {$url eq [dict get [lindex $p 0] body]}]
        if {$url ne ""} {
            set https [string map {aesgcm:// https://} [lindex [split $url #] 0]]
            lappend out [expr {[info exists ::mf::Blobs($https)] && $::mf::Blobs($https) ne $bytes}]
        }
    }
    set out
} -result {M 0 0 M.1 1 1 1}

test companion-a-mail-relayed-once {
    the same mail again (a stream replay) is not relayed a second time
} {*}$::mf::common -body {
    ::mf::hello
    ::mf::companion 1
    e message send -chat [::mf::annJid] -body "once"
    ::mf::pump
    set m [lindex [::mf::mails e] end]
    c chatmail Open [j message -type chat -from [::mf::bobJid] -to ann@example.net -id [xsearch $m -get @id] {
        j mail -ns urn:tacky:mail:0 -id [xsearch $m mail -get @id] -from bob@example.org {
            j to -body ann@example.net
            j encrypted -body [xsearch $m mail encrypted -get body]
        }
    }] live
    ::mf::pump
    llength [::mf::hints c relay]
} -result 1

test companion-archived-mail-relayed-only-since-on {
    an archived mail from before the companion was on is not relayed; one after it is
} {*}$::mf::common -body {
    ::mf::hello
    ::mf::companion 1
    set since [c chatmail Get companion/since]
    set out {}
    foreach {id stamp} [list Mr.before0000001@example.org [expr {$since - 3600}] Mr.after00000001@example.org [expr {$since + 1}]] {
        set m [::tacky::xmpp::chatmail compose [dict create msgid $id from {addr bob@example.org name Bob} \
            to {ann@example.net} text "archived $id"]]
        set ct [::tacky::crypto::openpgp encrypt [dict get $m message] -to [list [c ox public]] -sign [e ox secret]]
        set node [j message -ns jabber:client -type chat -from [::mf::bobJid] -to ann@example.net -id $id {
            j mail -ns urn:tacky:mail:0 -id $id -from bob@example.org {
                j to -body ann@example.net
                j encrypted -body [binary encode base64 $ct]
            }
        }]
        c chatmail decryptForwarded $node [expr {$stamp * 1000000}] {}
        ::mf::pump
        lappend out [llength [::mf::hints c relay]]
    }
    set out
} -result {0 1}

test companion-the-gateways-relay-is-dropped {
    an <openpgp/> with no <mail/> from a contact JID (the gateway's relay) is no row on a device with mail on, live or archived; with mail off it is an OX message like any other
} {*}$::mf::common -body {
    ::mf::hello
    set before [llength [::mf::rowsOf c [::mf::bobJid]]]
    set el [c ox signcrypt [list ann@example.net] [list [j body -body "relayed"]]]
    set relay [j message -type chat -from [::mf::bobJid] -to ann@example.net -id Mr.relay00000001@example.org {
        j #as-is $el
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
        j body -body "Encrypted message (OpenPGP)"
        j origin-id -ns urn:xmpp:sid:0 -id Mr.relay00000001@example.org
    }]
    c conn feed $relay
    ::mf::pump
    set live [llength [::mf::rowsOf c [::mf::bobJid]]]
    set arch [c chatmail decryptForwarded $relay]
    [c cget -owner] setting set -key mail_enabled -value 0
    c conn feed $relay
    ::mf::pump
    [c cget -owner] setting set -key mail_enabled -value ""
    set r [::mf::last c [::mf::bobJid]]
    list [expr {$live - $before}] $arch [dict get $r body] [dict get $r encryption]
} -result {0 {} relayed openpgp}

test companion-mails-our-ox-clients-message {
    the carbon of ann's OX client's message to bob's contact JID: opened (signed by ann's key, <to/> bob's JID), mailed encrypted to bob under the OX message's id (stanza id and origin-id; <mail id/> a Message-ID of ann's); bob reads it; the carbon again mails nothing; without the companion setting nothing is mailed
} {*}$::mf::common -body {
    ::mf::hello
    set n0 [llength [::mf::mails c]]
    set el [c ox signcrypt [list [::mf::bobJid]] [list [j body -body "from dino"]] {}]
    ::mf::sentCarbon [::mf::bobJid] dino-1 $el
    set off [expr {[llength [::mf::mails c]] - $n0}]
    ::mf::companion 1
    ::mf::sentCarbon [::mf::bobJid] dino-2 $el
    set m [lindex [::mf::mails c] end]
    ::mf::sentCarbon [::mf::bobJid] dino-2 $el
    list $off [expr {[llength [::mf::mails c]] - $n0}] [xsearch $m -get @id] [xsearch $m origin-id -get @id] \
        [regexp {^Mr\.[A-Za-z0-9_-]+@example\.net$} [xsearch $m mail -get @id]] \
        [expr {[xsearch $m mail encrypted -get body] ne ""}] [dict get [::mf::last e [::mf::annJid]] body]
} -result {0 1 dino-2 dino-2 1 1 {from dino}}

test companion-mails-a-file-of-our-ox-client {
    the OX client's file (an aesgcm:// url as body and oob): fetched, decrypted and attached to the mail; bob gets the file, not the url
} {*}$::mf::common -body {
    ::mf::hello
    ::mf::companion 1
    set bytes [binary format a*c* "GIF89a" {1 2 3 4 5}]
    set path [makeFile "" up.gif]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    set ::u ""
    c file upload -id up1 -path $path -name up.gif -encrypt 1 -command [list set ::u]
    ::mf::pump
    set el [c ox signcrypt [list [::mf::bobJid]] [list [j body -body $::u] [j x -ns jabber:x:oob { j url -body $::u }]] {}]
    ::mf::sentCarbon [::mf::bobJid] dino-f $el
    ::mf::pump
    set r [::mf::last e [::mf::annJid]]
    set att [lindex [dict get $r attachments] 0]
    list [string match aesgcm://* $::u] [xsearch [lindex [::mf::mails c] end] -get @id] [dict get $att name] \
        [string match *aesgcm* [dict get $r body]]
} -result {1 dino-f up.gif 0}

test companion-refuses-a-carbon-not-signed-by-us {
    an OX message to bob whose signature is not by ann's key (or that names another <to/>) is not mailed
} {*}$::mf::common -body {
    ::mf::hello
    ::mf::companion 1
    set n0 [llength [::mf::mails c]]
    set t [::mf::now]
    set xml "<signcrypt xmlns='urn:xmpp:openpgp:0'><to jid='[::mf::bobJid]'/><time stamp='$t'/><rpad/><payload><body xmlns='jabber:client'>forged</body></payload></signcrypt>"
    ::mf::sentCarbon [::mf::bobJid] dino-x [::mf::sealed c $xml [e ox secret]]
    set el [c ox signcrypt [list carol@example.net] [list [j body -body "elsewhere"]] {}]
    ::mf::sentCarbon [::mf::bobJid] dino-y $el
    expr {[llength [::mf::mails c]] - $n0}
} -result 0

test companion-legacy-relays-xep-0027 {
    chatmail_companion legacy: bob's mail relayed as XEP-0027 (<relay id='pgp-<Message-ID>'> wrapping <x xmlns='jabber:x:encrypted'> of the text, armor without its header lines, to ann's own key); a file as the https url of <name>.pgp, an OpenPGP message of the file to ann's key; both: both forms
} {*}$::mf::common -body {
    ::mf::hello
    ::mf::companion legacy
    e message send -chat [::mf::annJid] -body "old school"
    ::mf::pump
    set msgid [xsearch [lindex [::mf::mails e] end] mail -get @id]
    lassign [lindex [::mf::hints c relay] end] to rel
    set x [xsearch $rel x -ns jabber:x:encrypted -get node]
    set plain [dict get [::tacky::crypto::openpgp decrypt [::tacky::crypto::openpgp dearmor "-----BEGIN PGP MESSAGE-----\n\n[dict get $x body]\n-----END PGP MESSAGE-----\n"] -key [c ox secret]] plain]
    set out [list [expr {[xsearch $rel -get @id] eq "pgp-$msgid"}] [string match "-----*" [dict get $x body]] $plain]
    set bytes [binary format a*c* "\x89PNG" {13 10 26 10 9 9}]
    set path [makeFile "" pic.png]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    e message send_file -chat [::mf::annJid] -path $path -name pic.png -mime image/png
    ::mf::pump
    lassign [lindex [::mf::hints c relay] end] to rel
    set x [xsearch $rel x -ns jabber:x:encrypted -get node]
    set url [dict get [::tacky::crypto::openpgp decrypt [::tacky::crypto::openpgp dearmor "-----BEGIN PGP MESSAGE-----\n\n[dict get $x body]\n-----END PGP MESSAGE-----\n"] -key [c ox secret]] plain]
    lappend out [string match https://*/pic.png.pgp $url] \
        [expr {[dict get [::tacky::crypto::openpgp decrypt $::mf::Blobs($url) -key [c ox secret]] plain] eq $bytes}]
    ::mf::companion both
    set n [llength [::mf::hints c relay]]
    e message send -chat [::mf::annJid] -body "both ways"
    ::mf::pump
    lappend out [lsort [lmap h [lrange [::mf::hints c relay] $n end] { string range [xsearch [lindex $h 1] -get @id] 0 2 }]]
} -result {1 0 {old school} 1 1 {ox- pgp}}

test companion-mails-a-legacy-carbon {
    the carbon of ann's XEP-0027 client's message (Dino's <x xmlns='jabber:x:encrypted'>, unsigned, to her key) is mailed under its id; a file (the https url of a <name>.pgp) is fetched, opened and attached
} {*}$::mf::common -body {
    ::mf::hello
    ::mf::companion 1
    proc legacy {text} {
        set a [::tacky::crypto::openpgp armor [::tacky::crypto::openpgp encrypt [encoding convertto utf-8 $text] -to [list [c ox public]]]]
        set lines [lrange [split [string trim $a] \n] 1 end-1]
        set i [lsearch -exact $lines ""]
        j x -ns jabber:x:encrypted -body [join [lrange $lines [expr {$i + 1}] end] \n]
    }
    ::mf::sentCarbon [::mf::bobJid] dino-l1 [legacy "from dino legacy"]
    set m [lindex [::mf::mails c] end]
    set out [list [xsearch $m -get @id] [dict get [::mf::last e [::mf::annJid]] body]]
    set bytes "GIF89a-legacy"
    set url https://upload.example.net/get/99/cat.gif.pgp
    set ::mf::Blobs($url) [::tacky::crypto::openpgp encrypt $bytes -to [list [c ox public]]]
    ::mf::sentCarbon [::mf::bobJid] dino-l2 [legacy $url]
    ::mf::pump
    set r [::mf::last e [::mf::annJid]]
    lappend out [xsearch [lindex [::mf::mails c] end] -get @id] [dict get [lindex [dict get $r attachments] 0] name]
} -result {dino-l1 {from dino legacy} dino-l2 cat.gif}

test companion-hands-contact-keys-to-the-gateway {
    on, the companion hands the gateway each contact's key once (<contactkey addr fpr>base64</contactkey> to the contact's JID); off, none; contact -export answers the key armored
} {*}$::mf::common -body {
    ::mf::hello
    set before [llength [::mf::hints c contactkey]]
    ::mf::companion 1
    ::mf::pump
    set h [::mf::hints c contactkey]
    lassign [lindex $h 0] to ck
    e message send -chat [::mf::annJid] -body "again"
    ::mf::pump
    set ex [c chatmail contact -jid [::mf::bobJid] -export 1]
    list $before [llength [::mf::hints c contactkey]] [expr {$to eq [::mf::bobJid]}] [xsearch $ck -get @addr] \
        [expr {[xsearch $ck -get @fpr] eq [e ox fingerprint]}] \
        [expr {[binary decode base64 [dict get $ck body]] eq [e ox public]}] \
        [string match "-----BEGIN PGP PUBLIC KEY BLOCK-----*" [dict get $ex key]] \
        [dict exists [c chatmail contact -jid [::mf::bobJid]] key]
} -result {0 1 1 bob@example.org 1 1 1 0}

test companion-legacy-relay-dropped-on-mail-devices {
    a jabber:x:encrypted with no <mail/> from a contact JID (the gateway's XEP-0027 relay) is no row where mail is on, live or archived
} {*}$::mf::common -body {
    ::mf::hello
    set before [llength [::mf::rowsOf c [::mf::bobJid]]]
    set relay [j message -type chat -from [::mf::bobJid] -to ann@example.net -id pgp-x {
        j x -ns jabber:x:encrypted -body QUJD
        j body -body "This message is encrypted"
    }]
    c conn feed $relay
    ::mf::pump
    list [expr {[llength [::mf::rowsOf c [::mf::bobJid]]] - $before}] [c chatmail decryptForwarded $relay]
} -result {0 {}}

cleanupTests
