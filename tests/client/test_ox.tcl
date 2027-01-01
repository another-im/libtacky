# tacky_ox (OpenPGP for XMPP, tacky/xmpp/encryption/openpgp/openpgp.tcl): the switch that
# makes the module, the account's key (XEP-0373) and messages under it
# (XEP-0374), on the fixture of ox_fixture.tcl: ann@example.net (c) and
# bob@example.org (e). The vectors are the XEP's own example and Gajim's
# (python-nbxmpp's create_signcrypt_node: jabber:client children, letters for
# the rpad), opened from their plaintext.
# protocols: openpgp
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::oxfixture

set ::oxf::common [::oxf::makeEnv]
set ::NS urn:xmpp:openpgp:0
set ::LIST urn:xmpp:openpgp:0:public-keys

proc ::oxf::rowsOf {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        set r
    }
}
proc ::oxf::last {cl chat} { lindex [rowsOf $cl $chat] end }
# The row as a host gets it.
proc ::oxf::shown {cl chat} { lindex [dict get [$cl message messagestore get latest $chat 50] messages] end }
# The plaintext XML XML encrypted to CL's key, signed with SIGN (a secret
# key): an <openpgp/> as a sender would write it.
proc ::oxf::sealed {cl xml {sign ""} args} {
    set a [list -to [list [$cl ox public]]]
    if {$sign ne ""} { lappend a -sign $sign }
    j openpgp -ns $::NS -body [binary encode base64 \
        [::tacky::openpgp encrypt [encoding convertto utf-8 $xml] {*}$a {*}$args]]
}
proc ::oxf::now {} { clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC }
proc ::oxf::xml {to body {time ""} {more ""}} {
    if {$time eq ""} { set time [now] }
    return "<signcrypt xmlns='$::NS'><to jid='$to'/><time stamp='$time'/><rpad>x</rpad><payload><body xmlns='jabber:client'>$body</body>$more</payload></signcrypt>"
}
proc ::oxf::opened {cl el {verify {}} {at ""}} {
    ::tacky::xmpp::ox opencrypt $el [$cl ox secret] [list [$cl ox public] {*}$verify] $at
}
# What CL's last message holds, opened with TO's key.
proc ::oxf::inside {cl to} {
    dict get [opened $to [lindex [xsearch [lastSent $cl] openpgp -ns $::NS] 0] [list [$cl ox public]]] payload
}
proc ::oxf::tags {nodes} { lmap n $nodes { dict get $n tag } }
# Both with a key, ann's chat with bob on OpenPGP and bob's with ann.
proc ::oxf::talk {} {
    up
    keys
    c ox set_enabled -jid bob@example.org -value 1
    e ox set_enabled -jid ann@example.net -value 1
    pump
}
proc ::oxf::say {cl body args} {
    $cl message send -chat [expr {$cl eq "c" ? "bob@example.org" : "ann@example.net"}] -body $body {*}$args
    pump
}
proc ::oxf::features {cl} { set [$cl caps info vars features] }
proc ::oxf::code {script} { catch {uplevel 1 $script} e o; dict getdef $o -errorcode "" }

# -- the switch ----------------------------------------------------------------

test ox-off-is-nothing-at-all {
    an account that did not turn OpenPGP on has no such module: nothing asked of or published to an OpenPGP node, nothing advertised, the methods refused {TACKY MODULE_OFF ox}, and a received message is the foreign-encryption notice
} {*}$::oxf::common -body {
    ::oxf::up {c e} {}
    c conn feed [j message -type chat -from bob@example.org/x -to ann@example.net -id m1 {
        j openpgp -ns $::NS -body aGk=
        j encryption -ns urn:xmpp:eme:0 -namespace $::NS -name OpenPGP
        j body -body "encrypted"
    }]
    ::oxf::pump
    set f [::oxf::features c]
    list [c has ox] [info commands ::c.ox] [llength [lmap a $::oxf::Asked(c) { if {![string match *openpgp* $a]} continue; set a }]] \
        [expr {$::NS in $f}] [expr {"$::LIST+notify" in $f}] \
        [dict get [::oxf::last c bob@example.org] encryption] [llength $::oxf::Dropped]
} -result {0 {} 0 0 0 unreadable:urn:xmpp:openpgp:0 0}

test ox-on-and-off-again {
    turned on in a session that is up it advertises and makes nothing until asked; the key made is on PEP; turned off, the list and the key are taken off PEP, the features go, the secret key stays in the store; on again it is the same key, published again
} {*}$::oxf::common -body {
    ::oxf::up {c e} {}
    c setting set -key openpgp_enabled -value 1
    ::oxf::pump
    set out [list [c has ox] [dict get [c ox status] state] [dict exists $::oxf::Pep ann@example.net $::LIST]]
    set ::got ""
    c ox ensure [list set ::got]
    ::oxf::pump
    set fpr $::got
    lappend out [string length $fpr] [dict get [c ox status] state] \
        [expr {[::tacky::openpgp fingerprint [::oxf::pubkeyOf ann@example.net]] eq $fpr}] \
        [dict get [::tacky::openpgp info [::oxf::pubkeyOf ann@example.net]] userids] \
        [expr {$::NS in [::oxf::features c]}]
    c setting set -key openpgp_enabled -value 0
    ::oxf::pump
    lappend out [c has ox] [expr {$::NS in [::oxf::features c]}] [dict exists $::oxf::Pep ann@example.net $::LIST] \
        [dict exists $::oxf::Pep ann@example.net $::LIST:$fpr]
    c setting set -key openpgp_enabled -value 1
    ::oxf::pump
    lappend out [expr {[c ox fingerprint] eq $fpr}] [dict exists $::oxf::Pep ann@example.net $::LIST:$fpr] \
        [dict get [c ox status] state]
} -result {1 none 0 40 ready 1 xmpp:ann@example.net 1 0 0 0 0 1 1 ready}

test ox-a-module-that-cannot-be-made-keeps-no-account-from-signing-in {
    OpenPGP on for an account whose program does not register the binding: the client is made without the module, and works
} {*}$::oxf::common -body {
    ::oxf::up {c e} {}
    rename ::tacky_ox ::tacky_ox_kept
    proc ::tacky_ox {args} { error "no binding" }
    set r [catch {c setting set -key openpgp_enabled -value 1}]
    set opts [list -host example.net -port 5222 -username zoe -password pass -resource phone -owner ::oxf::owner \
        -store-path [file join $::oxf::dir z.db] \
        -data-dir [file join $::oxf::dir e data] -cache-dir [file join $::oxf::dir e cache]]
    tacky_client z {*}$opts
    catch {z setting set -key openpgp_enabled -value 1}
    z destroy
    tacky_client z {*}$opts
    set out [list $r [c has ox] [z setting get -key openpgp_enabled] [z has ox] [z has message]]
    z destroy
    rename ::tacky_ox {}
    rename ::tacky_ox_kept ::tacky_ox
    set out
} -result {1 0 1 0 1}

test ox-a-beta-key-left-on-pep-goes {
    a 1.3 beta left its key in the store and on PEP, beside another client's, and this account has OpenPGP off: the first connect takes ours off the list and deletes its node, leaves the other client's, and does it once
} {*}$::oxf::common -body {
    set k [::tacky::openpgp keygen Ann ann@example.net]
    set f [dict get $k fpr]
    set other [string repeat AB 20]
    [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] ox key \
        [dict create fpr $f created 2026-11-20T00:00:00Z public [binary encode base64 [dict get $k public]] \
            secret [binary encode base64 [dict get $k secret]] published 1 stamp 1]]]
    dict set ::oxf::Pep ann@example.net $::LIST:$f [list x [j item -id x]]
    dict set ::oxf::Pep ann@example.net $::LIST [list current [::tacky::xmpp::client::ox::ListItem \
        [list [list $f 2026-11-20T00:00:00Z] [list $other 2026-01-01T00:00:00Z]]]]
    ::oxf::up c {}
    set left [lindex [dict get $::oxf::Pep ann@example.net $::LIST] 1]
    set out [list [xsearch $left public-keys-list pubkey-metadata -gather @v4-fingerprint] $::oxf::Deleted]
    set ::oxf::Asked(c) {}
    c conn fire_disconnect 0
    ::oxf::up c {}
    list {*}[string map [list $f OURS $other OTHER] $out] \
        [llength [lmap a $::oxf::Asked(c) { if {![string match *openpgp* $a]} continue; set a }]]
} -result {OTHER urn:xmpp:openpgp:0:public-keys:OURS 0}

# -- the key -------------------------------------------------------------------

test ox-another-clients-key-is-not-ours {
    PEP lists a key this device has no secret for: ensure refuses and says which, no key is made; with -new 1 this device's own goes beside it on the list
} {*}$::oxf::common -body {
    set other [string repeat CD 20]
    dict set ::oxf::Pep ann@example.net $::LIST [list current [::tacky::xmpp::client::ox::ListItem \
        [list [list $other 2026-01-01T00:00:00Z]]]]
    ::oxf::up c c
    set ::got ""; set ::err ""
    c ox ensure -acc ann@example.net -command [list set ::got] -onerror [list set ::err]
    ::oxf::pump
    set out [list $::got [string match "*$other is on another device*" $::err] [c ox fingerprint] [dict get [c ox status] state]]
    c ox ensure -acc ann@example.net -new 1 -command [list set ::got] -onerror [list set ::err]
    ::oxf::pump
    set list [lindex [dict get $::oxf::Pep ann@example.net $::LIST] 1]
    lappend out [expr {[c ox fingerprint] eq $::got}] \
        [string map [list $::got OURS $other OTHER] [xsearch $list public-keys-list pubkey-metadata -gather @v4-fingerprint]]
} -result {{} 1 {} elsewhere 1 {OURS OTHER}}

test ox-our-key-taken-off-the-list-goes-back-beside-the-others {
    another client publishes the list with its key alone: ours goes back on it, the other's kept; a list that names both is left alone
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set f [c ox fingerprint]
    set other [string repeat EF 20]
    set item [::tacky::xmpp::client::ox::ListItem [list [list $other 2030-01-01T00:00:00Z]]]
    dict set ::oxf::Pep ann@example.net $::LIST [list current $item]
    c conn feed [j message -type headline -from ann@example.net {
        j event -ns http://jabber.org/protocol/pubsub#event { j items -node $::LIST { j #as-is $item } } }]
    ::oxf::pump
    set list [lindex [dict get $::oxf::Pep ann@example.net $::LIST] 1]
    string map [list $f OURS $other OTHER] [lsort [xsearch $list public-keys-list pubkey-metadata -gather @v4-fingerprint]]
} -match glob -result {*OURS*}

test ox-an-upload-slot-for-an-openpgp-chat-says-encrypt {
    a host that uploads its own bytes asks for a slot for a chat set to OpenPGP: the slot says encrypt, as for an OMEMO chat, so nothing of the file goes up in the clear
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    c ox set_enabled -jid bob@example.org -value 1
    ::oxf::pump
    set ::slot {}
    c message upload_slot -chat bob@example.org -name a.txt -size 10 -command [list set ::slot] -onerror [list set ::slot]
    ::oxf::pump
    list [c message OpenpgpChosen bob@example.org] [expr {[catch {dict get $::slot encrypt} e] ? $::slot : $e}]
} -result {1 1}

test ox-backup-and-restore {
    backup puts the secret key on the whitelist node under a 24-character code that is told once and kept nowhere; another device of the account restores it with the code typed in any case and without dashes; a wrong code says so, and the key of a device that has another stays
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set ::b ""
    c ox backup -acc ann@example.net -command [list set ::b]
    ::oxf::pump
    set code [dict get $::b code]
    set out [list [regexp {^([1-9A-NP-Z]{4}-){5}[1-9A-NP-Z]{4}$} $code] [string match "*$code*" [[c store] module_get_text [c account_id] ox key]] \
        [dict get [c ox status] backup]]
    # bob's client plays ann's second device.
    set blob [lindex [dict get $::oxf::Pep ann@example.net urn:xmpp:openpgp:0:secret-key] 1]
    dict set ::oxf::Pep bob@example.org urn:xmpp:openpgp:0:secret-key [list current $blob]
    set ::e1 ""; set ::e2 ""
    e ox restore -acc bob@example.org -code $code -onerror [list set ::e1]
    ::oxf::pump
    [e store] commit [list [::tacky::core::storage::op_module_put_text [e account_id] ox key ""]]
    dict unset ::oxf::Pep bob@example.org $::LIST
    [e sync tier secret] own_delete openpgp-secret
    e setting set -key openpgp_enabled -value 0
    ::oxf::pump
    e setting set -key openpgp_enabled -value 1
    ::oxf::pump
    e ox restore -acc bob@example.org -code AAAA-BBBB-CCCC-DDDD-EEEE-FFFF \
        -onerror {apply {{text} { set ::e2 $text; set ::e2code [::tacky::xmpp::refusal::current] }}}
    ::oxf::pump
    e ox restore -acc bob@example.org -code [string tolower [string map {- " "} $code]] -command [list set ::got]
    ::oxf::pump
    lappend out [string match "this device holds another*" $::e1] $::e2 \
        [expr {$::got eq [c ox fingerprint]}] [expr {[e ox secret] eq [c ox secret]}] [dict get [e ox status] state] $::e2code
} -result {1 0 1 1 {the backup code does not open the key backup} 1 1 ready {code {OX BAD_CODE}}}

test ox-restore-says-none-only-where-the-server-does {
    `ox restore` with no backup node, and with a node that has no item: {OX NO_BACKUP}; one the server refuses, does not answer, or that the stream was lost under: an error of its own with the server's words, never "none", OFFLINE for the last; an item that holds no backup is said to be none
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set out {}
    rename ::oxf::iq ::oxf::iq__real
    proc ::oxf::iq {cl s} {
        if {$cl ne "c" || [xsearch $s pubsub items -get @node] ne "urn:xmpp:openpgp:0:secret-key"} { ::oxf::iq__real $cl $s; return }
        switch -- $::oxf::How {
            missing { ::oxf::refuse $cl $s item-not-found }
            empty { ::oxf::answer $cl $s result [j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:openpgp:0:secret-key }] }
            junk { ::oxf::answer $cl $s result [j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:openpgp:0:secret-key { j item -id current } }] }
            refused { ::oxf::refuse $cl $s forbidden }
        }
    }
    set tell [list apply {{args} { lappend ::oxf::r [dict getdef [::tacky::xmpp::refusal::current] code ""] [lindex $args end] }}]
    tacky::clock freeze
    try {
        foreach ::oxf::How {missing empty junk refused silent lost} {
            set ::oxf::r {}
            c ox restore -code AAAA-AAAA-AAAA-AAAA-AAAA-AAAA -command $tell -onerror $tell
            ::oxf::pump
            if {$::oxf::How eq "lost"} { c conn fire_disconnect gone; ::oxf::pump }
            tacky::clock advance 181000
            ::oxf::pump
            lappend out $::oxf::r
        }
    } finally {
        rename ::oxf::iq {}
        rename ::oxf::iq__real ::oxf::iq
    }
    set out
} -result {{{OX NO_BACKUP} {no key backup on the server}} {{OX NO_BACKUP} {no key backup on the server}} {{} {what the server has as the key backup is none}} {{} {the key backup could not be read from the server: forbidden (forbidden)}} {{} {the key backup could not be read from the server: No response from the server (remote-server-timeout)}} {{OX OFFLINE} {not connected}}}

test ox-turned-off-answers-what-is-under-way {
    `ox backup`, `ox restore` and `ox ensure` under way when OpenPGP is turned off: each answered once, with an error that says so
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set out {}
    foreach {who verb more} {c backup {} c restore {-code AAAA-AAAA} e ensure {-new 1}} {
        if {$verb eq "ensure"} {
            $who setting set -key openpgp_enabled -value 0
            ::oxf::pump
            [$who store] commit [list [::tacky::core::storage::op_module_delete [$who account_id] ox key]]
            $who setting set -key openpgp_enabled -value 1
        }
        set ::oxf::r {}
        $who ox $verb -command [list lappend ::oxf::r done] -onerror [list lappend ::oxf::r error] {*}$more
        $who setting set -key openpgp_enabled -value 0
        catch {::oxf::pump}
        ::oxf::pump
        lappend out $::oxf::r
        $who setting set -key openpgp_enabled -value 1
        ::oxf::pump
    }
    set out
} -result {{error {OpenPGP was turned off for the account}} {error {OpenPGP was turned off for the account}} {error {OpenPGP was turned off for the account}}}

test ox-an-account-backup-has-the-contacts-keys-not-ours {
    of the module's state a portable backup takes the contacts' keys with the user's trust, never the account's secret key
} {*}$::oxf::common -body {
    ::oxf::talk
    c ox trust -jid bob@example.org -fingerprint [e ox fingerprint] -state trusted
    set out {}
    foreach {key value} [[c store] module_prefix [c account_id] ox] {
        lappend out [list $key [::tacky_backup::ModuleStateKept ox $key] [string match "*secret*" $value]]
    }
    lsort $out
} -result {{key 0 1} {peer.bob@example.org 1 0}}

test ox-the-key-travels-in-the-sync-stores-secret-tier {
    the key made is put into the sync store's secret tier (sealed to verified devices alone); an entry another device put there is taken by one with no key, ignored by one that has another, and refused when it is not its fingerprint's
} {*}$::oxf::common -body {
    ::oxf::up {c e} {c e}
    ::oxf::keys
    set T [c sync tier secret]
    set v [::tacky::core::json::parse [dict get [$T own_get openpgp-secret] value]]
    set out [list [expr {[dict get $v fpr] eq [c ox fingerprint]}] \
        [expr {[binary decode base64 [dict get $v secret]] eq [c ox secret]}]]
    set k [::tacky::openpgp keygen "" xmpp:ann@example.net]
    proc ::entry {k fpr} {
        dict create ts 5 dev 1 del 0 value [::tacky::core::json::object fpr [::tacky::core::json::string $fpr] \
            created [::tacky::core::json::string 2026-12-01T00:00:00Z] \
            secret [::tacky::core::json::string [binary encode base64 [dict get $k secret]]]]
    }
    set before [c ox fingerprint]
    c ox TakeEntry [::entry $k [dict get $k fpr]]
    lappend out [expr {[c ox fingerprint] eq $before}]
    [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] ox key ""]]
    c ox Load
    c ox TakeEntry [::entry $k [string repeat A 40]]
    lappend out [c ox fingerprint]
    c ox TakeEntry [::entry $k [dict get $k fpr]]
    lappend out [expr {[c ox fingerprint] eq [dict get $k fpr]}]
} -result {1 1 1 {} 1}

# -- the package ---------------------------------------------------------------

test ox374-vector-xep-example {
    the XEP-0374 3.1 example signcrypt (its time 2014-07-10T17:06:00+02:00 held to that time) opens: <to/>, the body; held to now it is stale
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set xml {<signcrypt xmlns='urn:xmpp:openpgp:0'>
  <to jid='juliet@example.org'/>
  <time stamp='2014-07-10T17:06:00+02:00'/>
  <rpad>f0rm1l4n4-mT8y33j!Y%fRSrcd^ZE4Q7VDt1L%WEgR!kv</rpad>
  <payload>
    <body xmlns='jabber:client'>This is a secret message.</body>
  </payload>
</signcrypt>}
    set el [::oxf::sealed c $xml]
    set at [clock scan 2014-07-10T15:06:00Z -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
    set r [::oxf::opened c $el {} $at]
    list [dict get $r to] [dict get [lindex [dict get $r payload] 0] body] [expr {[dict get $r time] == $at}] \
        [::oxf::code {::oxf::opened c $el}]
} -result {juliet@example.org {This is a secret message.} 1 {OX STALE}}

test ox374-vector-gajim {
    a signcrypt as python-nbxmpp writes one (Gajim's create_signcrypt_node: every <to/>, the time in UTC, 30-50 letters of rpad, the stanza's children in jabber:client) opens with its body and an oob url
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set xml "<signcrypt xmlns=\"urn:xmpp:openpgp:0\"><to jid=\"ann@example.net\" /><to jid=\"juliet@capulet.lit\" /><time stamp=\"[::oxf::now]\" /><rpad>qWERtyuIOPasdfGHJKlzxcvBNMqwertyuiop</rpad><payload><body xmlns=\"jabber:client\">https://up.capulet.lit/a/pic.jpg</body><x xmlns=\"jabber:x:oob\"><url>https://up.capulet.lit/a/pic.jpg</url></x></payload></signcrypt>"
    set r [::oxf::opened c [::oxf::sealed c $xml]]
    list [dict get $r to] [lmap n [dict get $r payload] { list [dict get $n tag] [dict get $n ns] }] \
        [xsearch [lindex [dict get $r payload] 1] url -get body]
} -result {{ann@example.net juliet@capulet.lit} {{body {}} {x jabber:x:oob}} https://up.capulet.lit/a/pic.jpg}

test ox374-malformed-and-unsafe {
    no <to/>, no <time/>, another root, not base64, not ours: refused with the errorcode; a payload's delay, stanza-id, <mail/> and nested <openpgp/> are dropped
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set t [::oxf::now]
    set out {}
    foreach xml [list \
            "<signcrypt xmlns='urn:xmpp:openpgp:0'><time stamp='$t'/><payload><body xmlns='jabber:client'>x</body></payload></signcrypt>" \
            "<signcrypt xmlns='urn:xmpp:openpgp:0'><to jid='ann@example.net'/><payload><body xmlns='jabber:client'>x</body></payload></signcrypt>" \
            "<sign xmlns='urn:xmpp:openpgp:0'><to jid='ann@example.net'/><time stamp='$t'/><payload/></sign>"] {
        lappend out [::oxf::code {::oxf::opened c [::oxf::sealed c $xml]}]
    }
    lappend out [::oxf::code {::oxf::opened c [j openpgp -ns $::NS -body "%%%"]}]
    lappend out [::oxf::code {::oxf::opened c [::oxf::sealed e abc]}]
    set xml [::oxf::xml ann@example.net ok "" "<delay xmlns='urn:xmpp:delay' stamp='2001-01-01T00:00:00Z'/><stanza-id xmlns='urn:xmpp:sid:0' id='forged' by='ann@example.net'/><mail xmlns='https://ns.another.im/mail/0'/><openpgp xmlns='urn:xmpp:openpgp:0'>QQ==</openpgp>"]
    lappend out [::oxf::tags [dict get [::oxf::opened c [::oxf::sealed c $xml]] payload]]
} -result {{OX MALFORMED} {OX MALFORMED} {OX MALFORMED} {OX MALFORMED} {OX DECRYPT} body}

# -- a chat under OpenPGP ----------------------------------------------------

test ox-a-message-both-ways {
    ann's chat with bob set to OpenPGP: her message goes as one <openpgp/> with the notice body, the XEP-0380 hint, an origin-id and a <store/> beside it and nothing else, the words and the receipt request inside; bob's device shows it as an openpgp row signed by her key, trusted; her row is openpgp too
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::say c "hello bob"
    set s [::oxf::hand c e]
    set r [::oxf::shown e ann@example.net]
    set own [::oxf::last c bob@example.org]
    list [lsort [::oxf::tags [dict get $s children]]] [xsearch $s encryption -get @namespace] [xsearch $s body -get body] \
        [::oxf::tags [::oxf::inside c e]] [dict get $r content body] [dict get $r encryption] \
        [expr {[dict get $r sender_fp] eq "pgp:[c ox fingerprint]"}] [dict getdef $r untrusted_sender 0] \
        [dict get $own body] [dict get $own encryption] [string match "*hello bob*" [dict get $own raw_xml]]
} -result {{body encryption openpgp origin-id store} urn:xmpp:openpgp:0 {Encrypted message (OpenPGP)} {body active request markable} {hello bob} openpgp 1 0 {hello bob} openpgp 1}

test ox-a-reply-an-edit-a-reaction-and-a-retraction-are-sealed {
    what follows a message under OpenPGP names it from inside the envelope alone, and works at the other end: a reply, a correction, a reaction, a retraction
} {*}$::oxf::common -body {
    ::oxf::talk
    c setting set -key retract_hint -value 0
    ::oxf::say e "first"
    ::oxf::hand e c
    set first [::oxf::last c bob@example.org]
    ::oxf::say c "an answer" -reply_to_id [dict get [::oxf::shown c bob@example.org] id]
    set s [::oxf::hand c e]
    set out [list [expr {[xsearch $s reply -get node] eq "" && [xsearch $s fallback -get node] eq ""}] \
        [expr {[dict get [::oxf::last e ann@example.net] reply_id] ne ""}]]
    c message edit -chat bob@example.org -id [dict get [::oxf::shown c bob@example.org] id] -body "a better answer"
    ::oxf::pump
    set s [::oxf::hand c e]
    set r [::oxf::last e ann@example.net]
    lappend out [xsearch $s replace -get node] [dict get $r body] [llength [::oxf::rowsOf e ann@example.net]]
    c message react -chat bob@example.org -id [lindex [lmap m [dict get [c message messagestore get latest bob@example.org 9] messages] {dict get $m id}] 0] -emoji {👍}
    ::oxf::pump
    set s [::oxf::hand c e]
    lappend out [xsearch $s reactions -get node] [xsearch $s encryption -get @namespace] \
        [dict size [dict get [lindex [dict get [e message messagestore get latest ann@example.net 9] messages] 0] reactions]]
    c message retract -chat bob@example.org -id [dict get [::oxf::shown c bob@example.org] id]
    ::oxf::pump
    set s [::oxf::hand c e]
    lappend out [xsearch $s retract -get node] [dict get [::oxf::last e ann@example.net] retracted]
} -result {1 1 {} {a better answer} 2 {} urn:xmpp:openpgp:0 1 {} 1}

test ox-a-correction-made-off-line-is-sealed-and-goes-once {
    a correction and a retraction made with no connection in a chat under OpenPGP: shown at once, then once each inside the envelope, nothing of them in the clear
} {*}$::oxf::common -body {
    ::oxf::talk
    foreach b {one two} {
        ::oxf::say c $b
        # The server has it.
        {*}[c conn cget -onacked] [list [::oxf::hand c e]]
    }
    foreach r [::oxf::rowsOf c bob@example.org] { lappend ids [dict get $r id] }
    set ::oxf::Dropped {}
    c conn fire_disconnect gone
    update
    c message edit -chat bob@example.org -id [lindex $ids 0] -body "one, better"
    c message retract -chat bob@example.org -id [lindex $ids 1]
    set out [list [lmap r [::oxf::rowsOf c bob@example.org] { dict get $r body }]]
    c conn fire_ready 0
    ::oxf::pump
    set ::_client c
    catch { tacky_mam_answer [tacky_account_query] {} true c }
    ::oxf::pump
    c message RetryPending "" 1
    ::oxf::pump
    lappend out [llength $::oxf::Dropped] [lmap d $::oxf::Dropped {
        set s [lindex $d 1]
        list [llength [xsearch $s openpgp]] [string match "*better*" [::tacky::core::xml::write $s]] [llength [xsearch $s replace]]
    }]
} -result {{{one, better} {}} 2 {{1 0 0} {1 0 0}}}

test ox-a-forged-change-of-an-openpgp-row-does-nothing {
    a correction and a retraction of bob's message written by the server as him, in the clear or under OpenPGP with no signature or another key's: the row stays as it was
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::say e "the truth"
    ::oxf::hand e c
    set id [dict get [::oxf::last c bob@example.org] origin_id]
    set eve [::tacky::openpgp keygen "" xmpp:bob@example.org]
    set rep "<replace xmlns='urn:xmpp:message-correct:0' id='$id'/>"
    set ret "<retract xmlns='urn:xmpp:message-retract:1' id='$id'/>"
    set n 0
    foreach more [list $rep $ret] {
        foreach sign [list "" [dict get $eve secret]] {
            c conn feed [j message -type chat -from bob@example.org/laptop -to ann@example.net -id f[incr n] {
                j #as-is [::oxf::sealed c [::oxf::xml ann@example.net "a lie" "" $more] $sign]
            }]
        }
        c conn feed [j message -type chat -from bob@example.org/laptop -to ann@example.net -id f[incr n] {
            j body -body "a lie"
            j #as-is [::tacky::core::xml::parse $more]
        }]
    }
    ::oxf::pump
    set r [lindex [::oxf::rowsOf c bob@example.org] 0]
    list [dict get $r body] [dict get $r retracted] [dict get $r origin_id] 
} -match glob -result {{the truth} 0 *}

test ox-never-in-the-clear {
    a chat set to OpenPGP whose contact has no key, whose keys are all untrusted, or whose account turned OpenPGP off: the message fails with fail_reason encrypt and why, nothing is written, and it is OMEMO's nor anybody's
} {*}$::oxf::common -body {
    ::oxf::up {c e} c
    c ox set_enabled -jid bob@example.org -value 1
    ::oxf::pump
    set out {}
    ::oxf::say c one
    set r [::oxf::shown c bob@example.org]
    lappend out [dict get $r server_status] [dict get $r fail_reason] [dict get $r error] [dict get [c ox chat_state -jid bob@example.org] reason]
    e setting set -key openpgp_enabled -value 1
    e ox ensure [list set ::oxf::got(e)]
    ::oxf::pump
    c ox trust_list -jid bob@example.org -command [list set ::t]
    ::oxf::pump
    c ox trust -jid bob@example.org -fingerprint [e ox fingerprint] -state untrusted
    ::oxf::say c two
    lappend out [dict get [::oxf::shown c bob@example.org] error]
    c setting set -key openpgp_enabled -value 0
    ::oxf::pump
    ::oxf::say c three
    set r [::oxf::shown c bob@example.org]
    lappend out [dict get $r encryption] [dict get $r server_status] [string match "*OpenPGP, which is off*" [dict get $r error]] \
        [llength $::oxf::Dropped]
} -result {failed encrypt {they have no OpenPGP key} peer_no_key {none of their OpenPGP keys is trusted} openpgp failed 1 0}

test ox-a-first-message-waits-for-the-keys {
    a message written before the contact's keys were read is pending, then goes by itself once they are, in the order written; the account's own key is made for it too; one written offline goes at the next connect
} {*}$::oxf::common -body {
    ::oxf::up {c e} e
    e ox ensure [list set ::oxf::got(e)]
    ::oxf::pump
    c setting set -key openpgp_enabled -value 1
    c setting set -key openpgp.chat.bob@example.org -value 1
    c message send -chat bob@example.org -body one
    c message send -chat bob@example.org -body two
    set out [lmap r [::oxf::rowsOf c bob@example.org] { dict get $r server_status }]
    ::oxf::pump
    lappend out [lmap d $::oxf::Dropped { dict get [lindex [dict get [::oxf::opened e \
        [lindex [xsearch [lindex $d 1] openpgp -ns $::NS] 0]] payload] 0] body }]
} -result {pending pending {one two}}

test ox-a-message-written-as-the-chat-is-set-goes {
    a message written right after `ox set_enabled`, while that is still reading the contact's keys, goes once they are there; so does one written while the host's trust_list or a list event reads them
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set out {}
    foreach how {set_enabled trust_list event} {
        switch -- $how {
            set_enabled { c ox set_enabled -jid bob@example.org -value 1 }
            trust_list { c ox trust_list -jid bob@example.org -command [list set ::t] }
            event {
                c conn feed [j message -type headline -from bob@example.org -to ann@example.net/phone {
                    j event -ns http://jabber.org/protocol/pubsub#event { j items -node $::LIST {
                        j #as-is [::tacky::xmpp::client::ox::ListItem [list [list [e ox fingerprint] 2030-01-01T00:00:00Z]]] } } }]
            }
        }
        c message send -chat bob@example.org -body $how
        lappend out [dict get [::oxf::last c bob@example.org] server_status]
        ::oxf::pump
        lappend out [llength $::oxf::Dropped]
    }
    set out
} -result {pending 1 pending 2 pending 3}

test ox-a-message-written-as-the-chat-is-set-hears-of-no-key {
    a message written right after `ox set_enabled` on a device that has no key while the account's is on another: it fails with why once the server has said so, and does not wait for good
} {*}$::oxf::common -body {
    ::oxf::up {c e} {}
    ::oxf::publish ann@example.net 2026-01-01T00:00:00Z [list $::oxf::BobPub] e
    c setting set -key openpgp_enabled -value 1
    c ox set_enabled -jid bob@example.org -value 1
    c message send -chat bob@example.org -body words
    set out [dict get [::oxf::last c bob@example.org] server_status]
    ::oxf::pump
    set r [::oxf::shown c bob@example.org]
    lappend out [dict get $r server_status] [dict get $r fail_reason] \
        [string match "*on another device: restore it with the backup code, or verify that device" [dict get $r error]]
    # And the next one at once, with the same words.
    ::oxf::say c again
    lappend out [expr {[dict get [::oxf::shown c bob@example.org] error] eq [dict get $r error]}] [llength $::oxf::Dropped]
} -result {pending failed encrypt 1 1 0}

test ox-a-message-waits-for-no-key-for-ever {
    a message written right after `ox set_enabled` to a contact whose server never answers fails with why once the request has run out; tried again when the server says there is no key it fails with that, and goes once there is one
} {*}$::oxf::common -body {
    ::oxf::up {c e} c
    tacky::clock freeze
    set ::oxf::Mute bob@example.org
    c ox set_enabled -jid bob@example.org -value 1
    c message send -chat bob@example.org -body words
    ::oxf::pump
    set look {{} { set r [::oxf::shown c bob@example.org]; list [dict get $r server_status] [dict getdef $r fail_reason ""] [dict getdef $r error ""] }}
    set out [list [apply $look]]
    tacky::clock advance 61000
    ::oxf::pump
    lappend out [apply $look]
    set ::oxf::Mute {}
    foreach key {0 1} {
        if {$key} {
            e setting set -key openpgp_enabled -value 1
            e ox ensure [list set ::oxf::got(e)]
            ::oxf::pump
        }
        c ox trust_list -jid bob@example.org -command [list set ::t]
        c message retry -chat bob@example.org -id [dict get [::oxf::shown c bob@example.org] id]
        ::oxf::pump
        lappend out [apply $look]
    }
    lappend out [llength $::oxf::Dropped]
} -result {{pending {} {}} {failed encrypt {their OpenPGP keys could not be read}} {failed encrypt {they have no OpenPGP key}} {pending {} {}} 1}

test ox-a-send-waits-for-our-own-key-no-longer-than-a-bound {
    a message written on a device with no key while the server never says whether the account has one, in its key list or in the sync store: no key is made beside one that may exist, the message fails with what to do, and once the server answers a retry makes the key and goes
} {*}$::oxf::common -body {
    ::oxf::up {c e} e
    e ox ensure [list set ::oxf::got(e)]
    ::oxf::pump
    tacky::clock freeze
    set out {}
    foreach what {list sync} {
        set ::oxf::MuteNodes [expr {$what eq "list" ? $::LIST : ""}]
        c setting set -key openpgp_enabled -value 1
        if {$what eq "sync"} {
            set tier [c sync tier secret]
            oo::objdefine $tier method ready {} { return 0 }
        }
        c ox set_enabled -jid bob@example.org -value 1
        c message send -chat bob@example.org -body $what
        ::oxf::pump
        lappend out [dict get [::oxf::shown c bob@example.org] server_status]
        tacky::clock advance [expr {$what eq "list" ? 61000 : 121000}]
        ::oxf::pump
        set r [::oxf::shown c bob@example.org]
        lappend out [dict get $r server_status] [dict get $r fail_reason] [dict get $r error] [c ox fingerprint]
        if {$what eq "list"} { c setting set -key openpgp_enabled -value 0; ::oxf::pump }
    }
    oo::objdefine $tier deletemethod ready
    tacky::clock advance 61000
    c message retry -chat bob@example.org -id [dict get $r id]
    ::oxf::pump
    lappend out [expr {[c ox fingerprint] ne ""}] [llength $::oxf::Dropped]
} -result {pending failed encrypt {whether the account has an OpenPGP key could not be read from the server: try again later} {} pending failed encrypt {whether another device of the account has its OpenPGP key could not be read: try again later, or make a new key} {} 1 1}

test ox-a-link-that-drops-loses-nothing {
    the link drops while a contact's keys are being read for a message of ours and for one of his: a new session reads them again, ours goes and his is signed
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    c setting set -key openpgp.chat.bob@example.org -value 1
    set ::oxf::Mute bob@example.org
    ::oxf::say c "to bob"
    c conn feed [j message -type chat -from bob@example.org/x -to ann@example.net -id d1 {
        j #as-is [::oxf::sealed c [::oxf::xml ann@example.net "from bob"] [e ox secret]]
    }]
    ::oxf::pump
    set out [list [llength $::oxf::Dropped]]
    c bus publish <Interrupted>
    set ::oxf::Mute {}
    c conn fire_ready 0
    ::oxf::pump
    set r [::oxf::last c bob@example.org]
    lappend out [llength $::oxf::Dropped] [lmap r [::oxf::rowsOf c bob@example.org] {
        list [dict get $r body] [dict get $r server_status] [expr {[dict get $r sender_fp] eq "pgp:[e ox fingerprint]"}] }]
} -match glob -result {0 1 {{{to bob} pending 0} {{from bob} {} 1}}}

test ox-turned-off-for-a-chat-what-waited-fails {
    a message still waiting for keys when the user turns OpenPGP off for the chat is failed, not sent another way
} {*}$::oxf::common -body {
    ::oxf::up {c e} c
    set ::oxf::Mute bob@example.org
    c ox set_enabled -jid bob@example.org -value 1
    ::oxf::say c "a secret"
    set out [dict get [::oxf::shown c bob@example.org] server_status]
    c ox set_enabled -jid bob@example.org -value 0
    ::oxf::pump
    set r [::oxf::shown c bob@example.org]
    list $out [dict get $r server_status] [dict get $r fail_reason] [llength $::oxf::Dropped]
} -result {pending failed encrypt 0}

test ox-encrypted-or-not-at-all {
    require_encryption in a chat set to OpenPGP: a line, a correction, a reaction, an app's update and realtime data are taken and go sealed; one still waiting for keys when the chat is switched to the clear fails `not_encrypted`, a retry of it waits for the keys again, and nothing is in the clear
} {*}$::oxf::common -body {
    ::oxf::talk
    c omemo set_enabled -jid bob@example.org -value 0
    ::oxf::say c one -require_encryption 1
    set ts [dict get [::oxf::last c bob@example.org] timestamp]
    set id [row_id_of c bob@example.org $ts]
    c message edit -chat bob@example.org -id $id -body two -require_encryption 1
    c message react -chat bob@example.org -id $id -emoji \U1f44d -require_encryption 1
    c webxdc send_update -jid bob@example.org -app_id app -payload 1 -require_encryption 1
    c webxdc send_realtime -jid bob@example.org -app_id app -data x -require_encryption 1
    ::oxf::pump
    set out [lmap d $::oxf::Dropped { llength [xsearch [lindex $d 1] openpgp -ns $::NS] }]
    set n [llength $::oxf::Dropped]
    # One that waits for the keys of a contact who says nothing.
    set ::oxf::Mute carol@example.org
    c omemo set_enabled -jid carol@example.org -value 0
    c ox set_enabled -jid carol@example.org -value 1
    c message send -chat carol@example.org -body secret -require_encryption 1
    lappend out [dict get [::oxf::last c carol@example.org] server_status]
    c ox set_enabled -jid carol@example.org -value 0
    ::oxf::pump
    foreach again {0 1} {
        if {$again} {
            c message retry -chat carol@example.org -id [dict get [::oxf::shown c carol@example.org] id]
            ::oxf::pump
        }
        set r [::oxf::last c carol@example.org]
        lappend out [dict get $r server_status] [dict get $r fail_reason]
    }
    lappend out [expr {[llength $::oxf::Dropped] - $n}]
} -result {1 1 1 1 1 pending failed not_encrypted pending {} 0}

test ox-a-pin-a-timer-an-app-and-a-call-invite-are-sealed-too {
    what other modules write to a chat goes under its encryption: a message pinned for both, a disappearing timer, a web app's update; each is one <openpgp/> with nothing of it beside, and does its work at the other end. With OpenPGP turned off none of them goes, in the clear or at all
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::say c "pin me"
    ::oxf::hand c e
    set id [dict get [::oxf::shown c bob@example.org] id]
    set beside {{} { lsort [::oxf::tags [dict get [::oxf::lastSent c] children]] }}
    c chats pin_shared -jid bob@example.org -id $id
    ::oxf::pump
    ::oxf::hand c e
    set out [list [apply $beside] [llength [e chats shared_pins -jid ann@example.net]]]
    c ephemeral set_timer -jid bob@example.org -seconds 3600
    ::oxf::pump
    ::oxf::hand c e
    lappend out [apply $beside] [e ephemeral get_timer -jid ann@example.net]
    c webxdc Deliver bob@example.org [c webxdc Seal send_update bob@example.org] bob@example.org chat u1 \
        [list [j x -ns urn:xmpp:webxdc:0 { j json -ns urn:xmpp:json:0 -body {{"a":1}} }]] [list [j store -ns urn:xmpp:hints]]
    ::oxf::pump
    lappend out [apply $beside] [::oxf::tags [::oxf::inside c e]] [c groupcall Seal bob@example.org]
    set n [llength $::oxf::Dropped]
    c setting set -key openpgp_enabled -value 0
    ::oxf::pump
    lappend out [::oxf::code {c chats unpin_shared -jid bob@example.org -id $id}] \
        [catch {c ephemeral set_timer -jid bob@example.org -seconds 60}] \
        [catch {c webxdc Seal send_update bob@example.org}] [catch {c groupcall Seal bob@example.org}]
    ::oxf::pump
    lappend out [expr {[llength $::oxf::Dropped] - $n}]
} -result {{encryption openpgp origin-id store} 1 {encryption openpgp origin-id store} 3600 {encryption openpgp store} x seal {CHATS ENCRYPT} 1 1 1 0}

test ox-a-meeting-and-an-app-are-never-clear-in-an-openpgp-chat {
    an invitation to a meeting, a web app's update and a timer in a chat set to OpenPGP, in a client with OMEMO and one with no OMEMO at all: each is one <openpgp/> that names nothing of it; with OpenPGP turned off nothing goes
} {*}$::oxf::common -body {
    ::oxf::talk
    set seen {}
    set look {{} {
        set s [::oxf::lastSent c]
        list [expr {"openpgp" in [::oxf::tags [dict get $s children]]}] \
            [regexp {meet\.example|"a":1|call-invites|webxdc|ephemeral} $s]
    }}
    set var [info object namespace c]::_modules
    set all [set $var]
    foreach omemo {1 0} {
        if {!$omemo} { set $var [lsearch -all -inline -exact -not [set $var] omemo] }
        c meetings invite -jid bob@example.org -type jitsi -url https://meet.example/room
        ::oxf::pump
        lappend seen [apply $look]
        c webxdc Deliver bob@example.org [c webxdc Seal send_update bob@example.org] bob@example.org chat u$omemo \
            [list [j x -ns urn:xmpp:webxdc:0 { j json -ns urn:xmpp:json:0 -body {{"a":1}} }]] [list [j store -ns urn:xmpp:hints]]
        ::oxf::pump
        lappend seen [apply $look]
        c ephemeral set_timer -jid bob@example.org -seconds [expr {3600 + $omemo}]
        ::oxf::pump
        lappend seen [apply $look]
    }
    set $var $all
    c setting set -key openpgp_enabled -value 0
    ::oxf::pump
    set last [::oxf::lastSent c]
    lappend seen [catch {c meetings invite -jid bob@example.org -type jitsi -url https://meet.example/room}] \
        [catch {c webxdc Seal send_update bob@example.org}]
    ::oxf::pump
    lappend seen [expr {[::oxf::lastSent c] eq $last}]
} -result {{1 0} {1 0} {1 0} {1 0} {1 0} {1 0} 1 1 1}

test ox-an-opened-message-is-not-logged {
    log_redact_node of an opened message says nothing of its words
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set n [c ox Open [j message -type chat -from bob@example.org/x -to ann@example.net -id l1 {
        j #as-is [::oxf::sealed c [::oxf::xml ann@example.net "very private"] [e ox secret]] }] ""]
    list [string match "*very private*" $n] [string match "*very private*" [log_redact_node $n]]
} -result {1 0}

test ox-not-for-a-room-or-oneself {
    set_enabled refuses a room, a room's occupant and the chat with oneself; no message of a room is ever claimed
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    list [::oxf::code {c ox set_enabled -jid room@muc.example.net?join -value 1}] \
        [::oxf::code {c ox set_enabled -jid room@muc.example.net/nick -value 1}] \
        [::oxf::code {c ox set_enabled -jid ann@example.net -value 1}] \
        [c ox OnMessage [j message -type groupchat -from room@muc.example.net/x { j #as-is [::oxf::sealed c [::oxf::xml ann@example.net x]] }]]
} -result {{OX ROOM} {OX ROOM} {OX SELF} 0}

test ox-a-file-is-encrypted-and-its-key-inside {
    a file in an OpenPGP chat is uploaded encrypted under a name that says nothing, its aesgcm:// url and its description inside the envelope alone
} {*}$::oxf::common -body {
    ::oxf::talk
    set path [file join $::oxf::dir letter.txt]
    set f [open $path w]; puts $f "a file"; close $f
    c message send_file -chat bob@example.org -path $path
    ::oxf::pump
    set s [::oxf::hand c e]
    set blobs [array get ::oxf::Blobs]
    set r [::oxf::last e ann@example.net]
    list [string match "*letter*" $blobs] [string match "*a file*" $blobs] [string match "*aesgcm*" [::tacky::core::xml::write $s]] \
        [string match aesgcm://* [dict get [lindex [dict get $r attachments] 0] url]] [dict get [lindex [dict get $r attachments] 0] name] [dict get $r encryption]
} -result {0 0 0 1 letter.txt openpgp}

# -- receiving -----------------------------------------------------------------

test ox-an-unknown-signer-has-their-keys-read-once {
    a message from a contact whose key is not known waits for it to be read from their PEP and is then signed; one nobody signed, or a stranger's, is shown untrusted, the stranger's PEP never asked
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set feed {{from sign id body} {
        c conn feed [j message -type chat -from $from -to ann@example.net -id $id {
            j #as-is [::oxf::sealed c [::oxf::xml ann@example.net $body] $sign]
        }]
        ::oxf::pump
    }}
    set ::oxf::Asked(c) {}
    apply $feed bob@example.org/x [e ox secret] a1 signed
    set asked [llength $::oxf::Asked(c)]
    apply $feed bob@example.org/x "" a2 unsigned
    apply $feed bob@example.org/x "" a3 again
    set again [expr {[llength $::oxf::Asked(c)] - $asked}]
    set rows [dict get [c message messagestore get latest bob@example.org 9] messages]
    c setting set -key messages_from_strangers -value 1
    apply $feed eve@evil.example/x [e ox secret] a4 "from a stranger"
    list [lmap r $rows { list [dict get $r content body] [dict getdef $r untrusted_sender 0] }] $asked $again \
        [lsearch -all -inline -glob $::oxf::Asked(c) *evil*]
} -result {{{signed 0} {unsigned 1} {again 1}} 2 0 {}}

test ox-not-addressed-to-us-or-old-is-a-notice {
    a message bob wrote to someone else and the server handed to us, and one written two days ago handed over as new, are the notice, not words of his
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set old [clock format [expr {[clock seconds] - 172800}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
    foreach {to time id} [list juliet@example.org "" b1 ann@example.net $old b2] {
        c conn feed [j message -type chat -from bob@example.org/x -to ann@example.net -id $id {
            j #as-is [::oxf::sealed c [::oxf::xml $to "words" $time] [e ox secret]]
        }]
    }
    ::oxf::pump
    lmap r [::oxf::rowsOf c bob@example.org] { dict get $r encryption }
} -match regexp -result {^(unreadable:urn:xmpp:openpgp:0 ?)+$}

test ox-what-stands-beside-the-envelope-is-not-the-senders {
    a body, a correction and an oob url beside an <openpgp/> are the server's and dropped
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    c conn feed [j message -type chat -from bob@example.org/x -to ann@example.net -id b1 {
        j #as-is [::oxf::sealed c [::oxf::xml ann@example.net "his words"] [e ox secret]]
        j body -body "other words"
        j replace -ns urn:xmpp:message-correct:0 -id zz
        j x -ns jabber:x:oob { j url -body https://evil.example/x.jpg }
    }]
    ::oxf::pump
    set r [::oxf::last c bob@example.org]
    list [dict get $r body] [dict get $r attachments] [llength [::oxf::rowsOf c bob@example.org]]
} -result {{his words} {} 1}

test ox-our-own-copy-from-another-device {
    a carbon of what our other device wrote to bob opens with our key and is our row, signed by our key and trusted
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set el [::tacky::xmpp::ox signcrypt bob@example.org [list [j body -body "from my phone"]] \
        [list [e ox public] [c ox public]] [c ox secret]]
    c conn feed [j message -from ann@example.net -to ann@example.net/phone {
        j sent -ns urn:xmpp:carbons:2 { j forwarded -ns urn:xmpp:forward:0 {
            j message -ns jabber:client -type chat -from ann@example.net/other -to bob@example.org -id cc1 { j #as-is $el }
        } }
    }]
    ::oxf::pump
    set r [::oxf::shown c bob@example.org]
    list [dict get $r content body] [dict get $r is_outgoing] [dict getdef $r untrusted_sender 0] [dict get $r encryption]
} -result {{from my phone} 1 0 openpgp}

test ox-an-archived-message-is-told-its-signer-later {
    an archived message is opened as it is filed, its <time/> held to the archive's stamp; its signer, a contact whose keys were not known yet, is put on the row once they are read
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set stamp 2026-01-02T03:04:05Z
    set res [j result -ns urn:xmpp:mam:2 -id arch-ox-1 {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -ns jabber:client -type chat -from bob@example.org/dino -to ann@example.net -id ox1 {
                j #as-is [::oxf::sealed c [::oxf::xml ann@example.net "from the archive" $stamp] [e ox secret]]
                j body -body "Encrypted message (OpenPGP)"
            }
        }
    }]
    lassign [c message IngestMamBatch bob@example.org [dict create messages [list $res]]] parsed toStore
    c message messagestore store $toStore
    set before [dict get [::oxf::last c bob@example.org] sender_fp]
    ::oxf::pump
    set r [::oxf::last c bob@example.org]
    list [dict get $r body] [dict get $r encryption] $before [expr {[dict get $r sender_fp] eq "pgp:[e ox fingerprint]"}]
} -result {{from the archive} openpgp {} 1}

# -- several keys, trust ---------------------------------------------------------

# bob's list announces a second key, newer than the one his client signs
# with (another client of his, one key per device): K2's node beside his.
proc ::oxf::secondKey {} {
    set k [::tacky::openpgp keygen "" xmpp:bob@example.org]
    set f2 [string toupper [dict get $k fpr]]
    dict set ::oxf::Pep bob@example.org $::LIST:$f2 [list 2030-01-01T00:00:00Z \
        [j item -id 2030-01-01T00:00:00Z { j pubkey -ns $::NS -date 2030-01-01T00:00:00Z {
            j data -body [binary encode base64 [dict get $k public]] } }]]
    set item [::tacky::xmpp::client::ox::ListItem [list \
        [list [e ox fingerprint] 2026-01-01T00:00:00Z] [list $f2 2030-01-01T00:00:00Z]]]
    dict set ::oxf::Pep bob@example.org $::LIST [list current $item]
    c conn feed [j message -type headline -from bob@example.org -to ann@example.net/phone {
        j event -ns http://jabber.org/protocol/pubsub#event { j items -node $::LIST { j #as-is $item } } }]
    pump
    return $k
}
proc ::oxf::reads {cl secret} {
    set ct [binary decode base64 [xsearch [lastSent $cl] openpgp -ns $::NS -get body]]
    expr {![catch {::tacky::openpgp decrypt $ct -key $secret}]}
}

test ox-every-announced-key-until-one-is-trusted {
    a message goes to every key bob's list announces, the one that came by a PEP event too; once ann trusts one of them it goes to that one alone, and what the other signs is untrusted; the host hears of each change
} {*}$::oxf::common -body {
    ::oxf::talk
    set k2 [::oxf::secondKey]
    ::oxf::say c one
    set out [list [::oxf::reads c [e ox secret]] [::oxf::reads c [dict get $k2 secret]]]
    set ::_emitted {}
    c ox trust -jid bob@example.org -fingerprint [string tolower [e ox fingerprint]] -state trusted
    set ev [lindex [::oxf::events ox <TrustList>] end]
    ::oxf::say c two
    lappend out [::oxf::reads c [e ox secret]] [::oxf::reads c [dict get $k2 secret]]
    c conn feed [j message -type chat -from bob@example.org/x -to ann@example.net -id k2 {
        j #as-is [::oxf::sealed c [::oxf::xml ann@example.net "from the other"] [dict get $k2 secret]]
    }]
    ::oxf::pump
    lappend out [dict get [::oxf::shown c bob@example.org] untrusted_sender] \
        [lsort [lmap t [dict get $ev -trustList] { list [dict get $t trust] [dict get $t usable] [dict get $t active] }]] \
        [dict get [c ox chat_state -jid bob@example.org] keys] \
        [::oxf::code {c ox trust -jid bob@example.org -fingerprint [string repeat 0 40] -state trusted}]
} -result {1 1 1 0 1 {{trusted 1 1} {undecided 0 1}} 1 {OX NO_KEY}}

test ox-a-key-that-is-not-its-fingerprints-or-the-contacts-is-not-taken {
    a node that holds another key than its name says, and one whose user id is somebody else's, give no key of bob's; one with bob's address as mail writes it does; of a list of a thousand keys at most eight are read
} {*}$::oxf::common -body {
    ::oxf::up {c e} c
    set lie [string repeat 12 20]
    set entries [list [list $lie 2031-01-01T00:00:00Z]]
    set node {{f k} {
        dict set ::oxf::Pep bob@example.org $::LIST:$f [list x [j item -id x { j pubkey -ns $::NS {
            j data -body [binary encode base64 [dict get $k public]] } }]]
    }}
    apply $node $lie [::tacky::openpgp keygen "" xmpp:bob@example.org]
    foreach addr {eve@example.org bob@example.org} {
        set k [::tacky::openpgp keygen "" $addr]
        apply $node [dict get $k fpr] $k
        lappend entries [list [dict get $k fpr] 2030-01-01T00:00:00Z]
    }
    for {set i 0} {$i < 1000} {incr i} { lappend entries [list [format %040X $i] 2029-01-01T00:00:00Z] }
    dict set ::oxf::Pep bob@example.org $::LIST [list current [::tacky::xmpp::client::ox::ListItem $entries]]
    set ::oxf::Asked(c) {}
    c ox trust_list -jid bob@example.org -command [list set ::t]
    ::oxf::pump
    list [expr {[lmap t $::t { dict get $t fingerprint }] eq [list [dict get $k fpr]]}] [llength $::oxf::Asked(c)]
} -result {1 9}

# -- keys gone bad, replays, envelopes nobody signed ------------------------------

test ox-a-revoked-key-is-never-used-again {
    bob's client published his key and later revoked it: the message in between goes to it, none after; the host hears which key and the chat says why; the old copy served again afterwards, dated newer, changes nothing, and what the key signs is untrusted
} {*}$::oxf::common -body {
    ::oxf::up c c
    ::oxf::publish bob@example.org 2026-01-01T00:00:00Z [list $::oxf::BobPub] c
    c ox ensure [list set ::got]
    ::oxf::pump
    c ox set_enabled -jid bob@example.org -value 1
    ::oxf::pump
    ::oxf::say c one
    set out [list [::oxf::reads c $::oxf::BobSec]]
    set ::_emitted {}
    ::oxf::publish bob@example.org 2026-02-01T00:00:00Z [list $::oxf::BobRevoked] c
    set row [lindex [dict get [lindex [::oxf::events ox <TrustList>] end] -trustList] 0]
    set state {{} { set s [c ox chat_state -jid bob@example.org]; list [dict get $s sendable] [dict get $s reason] }}
    set n [llength $::oxf::Dropped]
    ::oxf::say c two
    lappend out [dict get $row revoked] [dict get $row usable] [dict get $row encrypts] {*}[apply $state]
    ::oxf::publish bob@example.org 2026-03-01T00:00:00Z [list $::oxf::BobPub] c
    ::oxf::say c three
    lappend out {*}[apply $state] [expr {[llength $::oxf::Dropped] - $n}] \
        [lmap r [::oxf::rowsOf c bob@example.org] { dict get $r server_status }]
    c conn feed [j message -type chat -from bob@example.org/x -to ann@example.net -id r1 {
        j #as-is [::oxf::sealed c [::oxf::xml ann@example.net "by the old key"] $::oxf::BobSec]
    }]
    ::oxf::pump
    lappend out [dict get [::oxf::shown c bob@example.org] untrusted_sender]
} -result {1 1 0 0 0 peer_key_unusable 0 peer_key_unusable 0 {pending failed failed} 1}

test ox-a-key-revoked-before-it-was-read-is-told-too {
    the first ann reads of bob's key is that he revoked it: it is on the host's list as such, and the chat says why nothing goes
} {*}$::oxf::common -body {
    ::oxf::up c c
    ::oxf::publish bob@example.org 2026-02-01T00:00:00Z [list $::oxf::BobRevoked] c
    c ox ensure [list set ::got]
    ::oxf::pump
    c ox trust_list -jid bob@example.org -command [list set ::t]
    ::oxf::pump
    set t [lindex $::t 0]
    list [dict get $t revoked] [dict get $t usable] [dict get $t encrypts] [dict get $t active] \
        [dict get [c ox chat_state -jid bob@example.org] reason]
} -result {1 0 0 1 peer_key_unusable}

test ox-an-expired-key-beside-a-good-one-stops-no-message {
    bob lists a key that expired in 2021 and a good one: the message goes to the good one; with the expired one alone it does not go, and the chat says why
} {*}$::oxf::common -body {
    ::oxf::up c c
    ::oxf::publish bob@example.org 2026-01-01T00:00:00Z [list $::oxf::BobExpired $::oxf::BobPub] c
    c ox ensure [list set ::got]
    ::oxf::pump
    c ox set_enabled -jid bob@example.org -value 1
    ::oxf::pump
    ::oxf::say c one
    set out [list [::oxf::reads c $::oxf::BobSec] [dict get [c ox chat_state -jid bob@example.org] keys] \
        [lsort [lmap t [c ox trust_list -jid bob@example.org] { dict get $t encrypts }]]]
    ::oxf::publish bob@example.org 2026-02-01T00:00:00Z [list $::oxf::BobExpired] c
    ::oxf::say c two
    lappend out [dict get [c ox chat_state -jid bob@example.org] reason] [dict get [::oxf::last c bob@example.org] server_status]
} -result {1 1 {0 1} peer_key_unusable failed}

# STANZA as the archive holds it under SID, stamped now, taken in by CL.
proc ::oxf::archived {cl chat stanza sid} {
    dict set stanza ns jabber:client
    set res [j result -ns urn:xmpp:mam:2 -id $sid { j forwarded -ns urn:xmpp:forward:0 {
        j delay -ns urn:xmpp:delay -stamp [now]
        j #as-is $stanza
    } }]
    lassign [$cl message IngestMamBatch $chat [dict create messages [list $res]]] parsed toStore
    $cl message messagestore store $toStore
    pump
}
proc ::oxf::words {cl chat} { lmap r [rowsOf $cl $chat] { dict get $r body } }

test ox-an-envelope-seen-before-is-no-new-message {
    bob's message handed over again under another id, live or from the archive, and once more under its own, is one row; its archive copy is that row too; ann's own message brought back as a carbon under another id is no second one of hers; the same words said twice are two
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::say e "pay him"
    set s [::oxf::hand e c]
    set again $s
    dict set again attrs id other
    dict set again children [lmap k [dict get $s children] { if {[dict get $k tag] eq "origin-id"} continue; set k }]
    c conn feed $again
    c conn feed $s
    ::oxf::pump
    ::oxf::archived c bob@example.org $again arch-1
    ::oxf::archived c bob@example.org $s arch-2
    set out [list [lmap r [::oxf::rowsOf c bob@example.org] { dict get $r body }]]
    ::oxf::say e "pay him"
    ::oxf::hand e c
    lappend out [::oxf::words c bob@example.org]
    ::oxf::say c "I agree"
    set mine [::oxf::lastSent c]
    dict set mine attrs id mine2
    dict set mine attrs from ann@example.net/other
    dict set mine attrs to bob@example.org
    dict set mine ns jabber:client
    dict set mine children [lmap k [dict get $mine children] { if {[dict get $k tag] eq "origin-id"} continue; set k }]
    c conn feed [j message -from ann@example.net -to ann@example.net/phone {
        j sent -ns urn:xmpp:carbons:2 { j forwarded -ns urn:xmpp:forward:0 { j #as-is $mine } } }]
    ::oxf::pump
    ::oxf::archived c bob@example.org $mine arch-3
    lappend out [llength [::oxf::rowsOf c bob@example.org]]
} -result {{{pay him}} {{pay him} {pay him}} 3}

test ox-an-old-correction-undoes-no-newer-one {
    a correction and a reaction the server held back and brings after newer ones, live or from the archive: the newer stand; in the order they were made, within one second too, the last one does
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::say e "zero"
    ::oxf::hand e c
    set id [dict get [::oxf::last c bob@example.org] origin_id]
    set at {{ago} { clock format [expr {[clock seconds] - $ago}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC }}
    set n 0
    set change {{ago body {how live} {emoji ""}} {
        upvar 1 at at id id n n
        set more [if {$emoji eq ""} { string cat "<replace xmlns='urn:xmpp:message-correct:0' id='$id'/>"
            } else { string cat "<reactions xmlns='urn:xmpp:reactions:0' id='$id'><reaction>$emoji</reaction></reactions>" }]
        set s [j message -type chat -from bob@example.org/laptop -to ann@example.net -id ed[incr n] {
            j #as-is [::oxf::sealed c [::oxf::xml ann@example.net $body [apply $at $ago] $more] [e ox secret]]
        }]
        if {$how eq "live"} { c conn feed $s; ::oxf::pump } else { ::oxf::archived c bob@example.org $s arch-ed$n }
        lindex [::oxf::words c bob@example.org] 0
    }}
    set out [list [apply $change 100 two] [apply $change 200 one] [apply $change 300 older archive] \
        [apply $change 50 three] [apply $change 50 four] [apply $change 20 five archive]]
    apply $change 10 x live 👍
    apply $change 30 x live 👎
    lappend out [dict keys [dict get [::oxf::shown c bob@example.org] reactions]] [llength [::oxf::rowsOf c bob@example.org]]
} -result {two two two three four five 👍 1}

test ox-what-nobody-signed-is-not-sealed {
    a pin of a sealed message, an app's update and a call's answer in an envelope without a signature, which anyone can make: not taken; bob's own, signed, are
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::say e "pin me"
    ::oxf::hand e c
    set id [dict get [::oxf::last c bob@example.org] origin_id]
    set out {}
    set n 0
    foreach sign [list "" [e ox secret]] {
        foreach more [list "<pin xmlns='https://ns.another.im/pin/0' id='$id' action='pin'/>" \
                "<x xmlns='urn:xmpp:webxdc:0'><json xmlns='urn:xmpp:json:0'>{\"a\":1}</json></x><thread xmlns='jabber:client'>app1</thread>"] {
            set xml "<signcrypt xmlns='$::NS'><to jid='ann@example.net'/><time stamp='[::oxf::now]'/><rpad>x[incr n]</rpad><payload>$more</payload></signcrypt>"
            c conn feed [j message -type chat -from bob@example.org/laptop -to ann@example.net -id u$n {
                j origin-id -ns urn:xmpp:sid:0 -id u$n
                j #as-is [::oxf::sealed c $xml $sign]
            }]
            ::oxf::pump
        }
        lappend out [llength [c chats shared_pins -jid bob@example.org]] [llength [::oxf::events webxdc <Update>]]
    }
    set row [dict create encryption openpgp sender_fp pgp:X]
    foreach r [list {encryption ""} {encryption openpgp sender_fp ""} {encryption openpgp sender_fp pgp:X}] {
        lappend out [::tacky_message::SealedRetractionOk $r $row]
    }
    set out
} -result {0 0 1 1 0 0 1}

test ox-an-archived-change-counts-once-its-signer-is-known {
    a pin in the archive, read before bob's key was: taken once the key is
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set res {}
    foreach {id more} {m1 {<body xmlns='jabber:client'>words</body>} m2 {<pin xmlns='https://ns.another.im/pin/0' id='m1' action='pin'/>}} {
        set xml "<signcrypt xmlns='$::NS'><to jid='ann@example.net'/><time stamp='[::oxf::now]'/><rpad>$id</rpad><payload>$more</payload></signcrypt>"
        lappend res [j result -ns urn:xmpp:mam:2 -id arch-$id { j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [::oxf::now]
            j message -ns jabber:client -type chat -from bob@example.org/x -to ann@example.net -id $id {
                j origin-id -ns urn:xmpp:sid:0 -id $id
                j #as-is [::oxf::sealed c $xml [e ox secret]]
            }
        } }]
    }
    lassign [c message IngestMamBatch bob@example.org [dict create messages $res]] parsed toStore
    c message messagestore store $toStore
    set before [llength [c chats shared_pins -jid bob@example.org]]
    ::oxf::pump
    list $before [llength [c chats shared_pins -jid bob@example.org]]
} -result {0 1}

test ox-the-envelopes-remembered-are-bounded {
    of the envelopes noted the newest by their signed time stay
} {*}$::oxf::common -body {
    ::oxf::talk
    set max $::tacky::xmpp::client::ox::SEEN_MAX
    set ::tacky::xmpp::client::ox::SEEN_MAX 5
    foreach t {9 3 8 1 7 2 6} { c ox Note d$t $t x }
    c ox PruneSeen
    set ::tacky::xmpp::client::ox::SEEN_MAX $max
    lmap {k v} [[c store] module_prefix [c account_id] ox seen.] { lindex $v 0 }
} -result {3 6 7 8 9}

# -- nothing goes another way (since 1.5.0-rc1) ------------------------------------

# What CL wrote as messages since the count N, each as XML.
proc ::oxf::wire {cl {n 0}} {
    lmap d [lrange $::oxf::Dropped $n end] {
        if {[lindex $d 0] ne $cl} continue
        ::tacky::core::xml::write [lindex $d 1]
    }
}
# {written? says-WORD? sealed?} of what CL wrote since N.
proc ::oxf::leaves {cl word {n 0}} {
    set w [wire $cl $n]
    list [llength $w] [regexp $word $w] [regexp {<openpgp} $w]
}
# ann's chat with bob in the clear, by her word.
proc ::oxf::clear {} { c omemo set_enabled -jid bob@example.org -value 0 }

test ox-resend-without-encryption-is-refused {
    a failed message of a chat set to OpenPGP, sent again with -plaintext 1: refused with why, the row as it was and nothing written; the same with OpenPGP turned off for the account, and for a message written under OpenPGP in a chat turned off since; a plain resend is tried under OpenPGP again
} {*}$::oxf::common -body {
    ::oxf::up {c e} c
    c ox set_enabled -jid bob@example.org -value 1
    ::oxf::pump
    ::oxf::say c SECRETWORD
    set id [dict get [::oxf::shown c bob@example.org] id]
    set out {}
    foreach how {on off-for-the-account off-for-the-chat} {
        if {$how eq "off-for-the-account"} { c setting set -key openpgp_enabled -value 0 }
        if {$how eq "off-for-the-chat"} { c setting set -key openpgp.chat.bob@example.org -value 0 }
        ::oxf::pump
        set ::_emitted {}
        c message resend -chat bob@example.org -id $id -plaintext 1
        ::oxf::pump
        set r [::oxf::shown c bob@example.org]
        lappend out [list [dict get $r server_status] [dict get $r fail_reason] [dict get $r encryption] \
            [string match "*OpenPGP*" [dict getdef [lindex [::oxf::events message <Status>] end] -error ""]] \
            [llength $::oxf::Dropped]]
    }
    c setting set -key openpgp.chat.bob@example.org -value 1
    c setting set -key openpgp_enabled -value 1
    e setting set -key openpgp_enabled -value 1
    e ox ensure [list set ::oxf::got(e)]
    ::oxf::pump
    c ox trust_list -jid bob@example.org -command [list set ::t]
    ::oxf::pump
    c message resend -chat bob@example.org -id $id
    ::oxf::pump
    lappend out [::oxf::leaves c SECRETWORD]
} -result {{failed encrypt openpgp 1 0} {failed encrypt openpgp 1 0} {failed encrypt openpgp 1 0} {1 0 1}}

test ox-a-full-jid-goes-by-the-contacts-choice {
    a message written to one device of a contact whose chat is set to OpenPGP is sealed; one written there with nothing to seal it fails
} {*}$::oxf::common -body {
    ::oxf::talk
    c message send -chat bob@example.org/laptop -body LEAKWORD
    ::oxf::pump
    set out [list [::oxf::leaves c LEAKWORD] [dict get [::oxf::last c bob@example.org/laptop] encryption]]
    c setting set -key openpgp_enabled -value 0
    ::oxf::pump
    set n [llength $::oxf::Dropped]
    c message send -chat bob@example.org/laptop -body LEAKWORD
    ::oxf::pump
    lappend out [dict get [::oxf::last c bob@example.org/laptop] fail_reason] [expr {[llength $::oxf::Dropped] - $n}]
} -result {{1 0 1} openpgp encrypt 0}

test ox-a-full-jids-message-waits-for-the-keys-too {
    a first message to one device of the contact, held while their keys are read, goes once they are
} {*}$::oxf::common -body {
    ::oxf::up {c e} e
    e ox ensure [list set ::oxf::got(e)]
    ::oxf::pump
    c setting set -key openpgp_enabled -value 1
    c setting set -key openpgp.chat.bob@example.org -value 1
    c message send -chat bob@example.org/laptop -body LEAKWORD
    set out [dict get [::oxf::last c bob@example.org/laptop] server_status]
    ::oxf::pump
    lappend out [::oxf::leaves c LEAKWORD]
} -result {pending {1 0 1}}

test ox-what-had-not-left-goes-sealed-once-the-chat-is-set {
    a message written in the clear while the link is down, then the chat set to OpenPGP: taken off the session's queue, and sent under OpenPGP when it is back, its row told so
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    ::oxf::clear
    c bus publish <Interrupted>
    c message send -chat bob@example.org -body LEAKWORD
    set oid [dict get [::oxf::last c bob@example.org] own_id]
    set out [list [dict get [::oxf::last c bob@example.org] encryption]]
    c conn clear
    set ::_emitted {}
    c ox set_enabled -jid bob@example.org -value 1
    lappend out [expr {[list $oid bob@example.org] in [c conn get_withdrawn]}] \
        [dict get [::oxf::last c bob@example.org] encryption] \
        [dict getdef [lindex [::oxf::events message <Status>] 0] -encryption none]
    c conn fire_ready 0
    ::oxf::pump
    lappend out [::oxf::leaves c LEAKWORD]
} -result {{} 1 openpgp openpgp {1 0 1}}

test ox-a-failed-message-of-before-goes-sealed-when-tried-again {
    a message that failed in the clear before the chat was set to OpenPGP, tried again: under OpenPGP
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    ::oxf::clear
    c message send -chat bob@example.org -body LEAKWORD
    set r [::oxf::last c bob@example.org]
    c message MarkOutgoingFailed bob@example.org [dict get $r own_id] delivery
    ::oxf::pump
    set n [llength $::oxf::Dropped]
    c ox set_enabled -jid bob@example.org -value 1
    ::oxf::pump
    c message retry -chat bob@example.org -id [dict get [::oxf::shown c bob@example.org] id]
    ::oxf::pump
    list [::oxf::leaves c LEAKWORD $n] [dict get [::oxf::last c bob@example.org] encryption]
} -result {{1 0 1} openpgp}

test ox-a-file-that-was-going-up-in-the-clear-is-not-sent {
    a file whose upload in the clear ends after the chat was set to OpenPGP fails; tried again it goes up encrypted, its message sealed
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    ::oxf::clear
    set path [file join $::oxf::dir letter.txt]
    set f [open $path w]; puts $f "a file"; close $f
    c message send_file -chat bob@example.org -path $path
    c setting set -key openpgp.chat.bob@example.org -value 1
    ::oxf::pump
    set out [list [dict get [::oxf::last c bob@example.org] server_status] [string match "*a file*" [array get ::oxf::Blobs]] \
        [llength [::oxf::wire c]]]
    array unset ::oxf::Blobs
    c message retry_upload -chat bob@example.org -id [dict get [::oxf::shown c bob@example.org] id]
    ::oxf::pump
    lappend out [string match "*a file*" [array get ::oxf::Blobs]] [::oxf::leaves c letter] [dict get [::oxf::last c bob@example.org] encryption]
} -result {failed 1 0 0 {1 0 1} openpgp}

test ox-the-last-gate-takes-no-words-in-the-clear {
    a message with words, a room's invitation or an app's data handed to the client for a chat set to OpenPGP by whatever path is refused; a call's signal, a chat state and a secret chat's own form pass
} {*}$::oxf::common -body {
    ::oxf::talk
    set out {}
    foreach {to kid} [list bob@example.org [j body -body words] bob@example.org/x [j body -body words] \
            bob@example.org [j x -ns jabber:x:conference -jid room@muc.example.org] \
            bob@example.org [j x -ns urn:xmpp:webxdc:0] \
            bob@example.org [j propose -ns urn:xmpp:jingle-message:0 -id s1] \
            bob@example.org [j composing -ns http://jabber.org/protocol/chatstates] \
            bob@example.org/x [j body -body "?OTR:AAMD"] carol@example.org [j body -body words]] {
        lappend out [lindex [::oxf::code {c write [j message -to $to -type chat -id g1 { j #as-is $kid }]}] 1]
    }
    set out
} -result {OPENPGP_REFUSED OPENPGP_REFUSED OPENPGP_REFUSED OPENPGP_REFUSED {} {} {} {}}

test ox-a-rooms-invitation-goes-sealed {
    an invitation to a room for a contact whose chat is set to OpenPGP: the room, the words and the password are inside, and it is an invitation at the other end; one that cannot be sealed is told as <InviteFailed> and not sent
} {*}$::oxf::common -body {
    ::oxf::talk
    c muc direct_invite -jid den@muc.example.org -to bob@example.org -reason LEAKWORD -password hunter2
    ::oxf::pump
    set s [::oxf::hand c e]
    set r [::oxf::last e ann@example.net]
    set out [list [::oxf::leaves c {LEAKWORD|hunter2|den@muc}] [string match "*den@muc.example.org*LEAKWORD*" $r]]
    c setting set -key openpgp_enabled -value 0
    ::oxf::pump
    set n [llength $::oxf::Dropped]
    set ::_emitted {}
    c muc direct_invite -jid den@muc.example.org -to bob@example.org -reason LEAKWORD
    ::oxf::pump
    lappend out [expr {[llength $::oxf::Dropped] - $n}] [llength [::oxf::events muc <InviteFailed>]]
} -result {{1 0 1} 1 0 1}

test ox-a-call-invitations-answer-is-sealed-too {
    the answer to a call or a meeting that came in the clear, and an invitation the user let go unencrypted, in a chat set to OpenPGP: sealed, or withheld when that cannot be
} {*}$::oxf::common -body {
    ::oxf::talk
    set spec {id a1 clear 1 ring 0 outer {} store 0 allow_clear 1 withheld {lappend ::held} unsealed {lappend ::unsealed}}
    set ::held {}
    set ::unsealed {}
    set node [j accept -ns urn:xmpp:call-invites:0 -id LEAKWORD]
    c groupcall Post bob@example.org [list $node] chat $spec
    ::oxf::pump
    set out [list [::oxf::leaves c LEAKWORD]]
    c setting set -key openpgp_enabled -value 0
    ::oxf::pump
    set n [llength $::oxf::Dropped]
    c groupcall Post bob@example.org [list $node] chat $spec
    ::oxf::pump
    lappend out [expr {[llength $::oxf::Dropped] - $n}] [llength $::held] [llength $::unsealed]
} -result {{1 0 1} 0 1 0}

test ox-an-app-takes-nothing-in-the-clear-without-omemo {
    a web app's update that comes in the clear in a chat set to OpenPGP is not taken, in a client with no OMEMO either
} {*}$::oxf::common -body {
    ::oxf::talk
    set var [info object namespace c]::_modules
    set all [set $var]
    set out [c webxdc ClearAccepted bob@example.org]
    set $var [lsearch -all -inline -exact -not [set $var] omemo]
    lappend out [c webxdc ClearAccepted bob@example.org] [c webxdc ClearAccepted carol@example.org]
    set $var $all
    set out
} -result {0 0 1}

# -- signals (since 1.5.0-rc1) -------------------------------------------------------

test ox-receipts-and-markers-go-sealed {
    a receipt and a read marker in a chat set to OpenPGP go inside an envelope though no server names sealed signals, and tick the message at the other end; with nothing to seal them with they are not sent
} {*}$::oxf::common -body {
    ::oxf::talk
    foreach cl {c e} { foreach k {send_chat_markers send_receipts} { catch {$cl setting set -key $k -value 1} } }
    ::oxf::say e hello
    set mid [xsearch [::oxf::lastSent e] -get @id]
    set n [llength $::oxf::Dropped]
    ::oxf::hand e c
    set out [list [::oxf::leaves c $mid $n] [lsort [::oxf::tags [::oxf::inside c e]]]]
    ::oxf::hand c e
    set n [llength $::oxf::Dropped]
    c message mark_displayed -chat bob@example.org -id [dict get [::oxf::shown c bob@example.org] id]
    ::oxf::pump
    lappend out [::oxf::leaves c $mid $n] [lsort [::oxf::tags [::oxf::inside c e]]]
    set ::_emitted {}
    ::oxf::hand c e
    lappend out [lsort -unique [lmap e $::_emitted { if {[lindex $e 0] ne "message"} continue; lindex $e 1 }]]
    ::oxf::say e again
    c setting set -key openpgp_enabled -value 0
    ::oxf::pump
    set n [llength $::oxf::Dropped]
    c message SendMarker bob@example.org displayed urn:xmpp:chat-markers:0 $mid bob@example.org
    ::oxf::pump
    lappend out [expr {[llength $::oxf::Dropped] - $n}]
} -result {{1 0 1} {received received} {1 0 1} displayed {<Readers> <Status>} 0}

test ox-a-retraction-is-sealed-or-refused {
    a retraction of a message sent under OpenPGP goes sealed, though the chat was turned off since; one that cannot be sealed is an error, the message stands and nothing is written, not even its id
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::say c one
    ::oxf::say c two
    set ids [lmap m [dict get [c message messagestore get latest bob@example.org 9] messages] { dict get $m id }]
    c ox set_enabled -jid bob@example.org -value 0
    ::oxf::clear
    ::oxf::pump
    set n [llength $::oxf::Dropped]
    c message retract -chat bob@example.org -id [lindex $ids 0]
    ::oxf::pump
    set out [list [::oxf::leaves c "was retracted" $n] [::oxf::tags [::oxf::inside c e]]]
    c ox set_enabled -jid bob@example.org -value 1
    ::oxf::pump
    c setting set -key openpgp_enabled -value 0
    ::oxf::pump
    set n [llength $::oxf::Dropped]
    lappend out [::oxf::code {c message retract -chat bob@example.org -id [lindex $ids 1]}]
    ::oxf::pump
    lappend out [dict get [::oxf::last c bob@example.org] retracted] [expr {[llength $::oxf::Dropped] - $n}]
} -result {{1 0 1} {retract body fallback} {TACKY_MESSAGE RETRACT ENCRYPTION} 0 0}

test ox-a-retraction-that-can-never-be-sealed-is-undone {
    a retraction made off line whose recipients nobody can seal to by then: the message reads again as before, with no word of a retraction in its history, and it is told
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::say c one
    {*}[c conn cget -onacked] [list [::oxf::hand c e]]
    set id [dict get [lindex [::oxf::rowsOf c bob@example.org] 0] id]
    c conn fire_disconnect gone
    update
    set ::_emitted {}
    # Its keys are to come, then turn out none.
    set ::oxf::Why TACKY_OMEMO_NOT_READY
    mock_rename ::tacky_ox encrypt_bodiless encrypt_bodiless.real
    mock_proc ::tacky_ox encrypt_bodiless {args} { return -code error -errorcode [list $::oxf::Why NO_KEY] "no key" }
    try {
        c message retract -chat bob@example.org -id $id
        set out [list [dict get [lindex [::oxf::rowsOf c bob@example.org] 0] retracted]]
        set ::oxf::Why TACKY_OMEMO_TERMINAL
        c conn fire_ready 0
        ::oxf::pump
        c message RetryPending "" 1
        ::oxf::pump
    } finally {
        mock_rename ::tacky_ox encrypt_bodiless {}
        mock_rename ::tacky_ox encrypt_bodiless.real encrypt_bodiless
    }
    set r [lindex [::oxf::rowsOf c bob@example.org] 0]
    foreach e $::_emitted {
        if {[lindex $e 1] eq "<EditRefused>"} { set told [lrange $e 2 end] }
    }
    lappend out [dict get $r body] [dict get $r retracted] [list [dict get $told -change] [dict get $told -condition]] \
        [llength [c message revisions -chat bob@example.org -id $id]]
} -result {1 one 0 {retract encrypt} 0}

test ox-off-line-refusals-have-their-code {
    ensure, backup and restore with no connection are each refused {OX OFFLINE}
} {*}$::oxf::common -body {
    ::oxf::up
    c conn fire_disconnect gone
    update
    rename ::tacky::xmpp::refusal::coded ::tacky::xmpp::refusal::coded.real
    proc ::tacky::xmpp::refusal::coded {code args} { lappend ::oxf::Codes $code }
    set ::oxf::Codes {}
    try {
        foreach m {ensure backup restore} { c ox $m -command list -onerror list; update }
    } finally {
        rename ::tacky::xmpp::refusal::coded {}
        rename ::tacky::xmpp::refusal::coded.real ::tacky::xmpp::refusal::coded
    }
    set ::oxf::Codes
} -result {{OX OFFLINE} {OX OFFLINE} {OX OFFLINE}}

# -- what waits, what is asked, what is old (since 1.5.0-rc1) --------------------------

test ox-a-message-waiting-for-its-signers-key-outlives-the-process {
    two messages of a contact whose key is being read when the module ends (words outside ASCII): read again by the next, in their order, signed, at the time they came, and kept no longer
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set ::oxf::Mute bob@example.org
    foreach {id words} {w1 "first \u00f5\u4e00" w2 second} {
        c conn feed [j message -type chat -from bob@example.org/x -to ann@example.net -id $id {
            j #as-is [::oxf::sealed c [::oxf::xml ann@example.net $words] [e ox secret]]
        }]
    }
    ::oxf::pump
    set kept {{} { llength [dict keys [[c store] module_prefix [c account_id] ox wait.]] }}
    set out [list [llength [::oxf::rowsOf c bob@example.org]] [apply $kept]]
    # The module gone as a process is: nothing handed on.
    c setting set -key openpgp_enabled -value 0
    c setting set -key openpgp_enabled -value 1
    set ::oxf::Mute {}
    c conn fire_ready 0
    ::oxf::pump
    lappend out [lmap r [::oxf::rowsOf c bob@example.org] {
        list [dict get $r body] [expr {[dict get $r sender_fp] eq "pgp:[e ox fingerprint]"}] }] [apply $kept]
} -result "0 2 {{{first \u00f5\u4e00} 1} {second 1}} 0"

test ox-a-strangers-key-list-is-not-read-on-an-event {
    a list event naming a key we know with another date: read again for a contact, not for one who is no contact any more
} {*}$::oxf::common -body {
    ::oxf::talk
    set out {}
    foreach {sub date} {both 2026-01-01T00:00:00Z none 2026-02-01T00:00:00Z} {
        ::oxf::contact c bob@example.org $sub
        set ::oxf::Asked(c) {}
        ::oxf::publish bob@example.org $date [list [e ox public]] c
        lappend out [expr {[llength [lsearch -all -glob $::oxf::Asked(c) bob*]] > 0}]
    }
    set out
} -result {1 0}

test ox-a-senders-delay-makes-no-old-message-new {
    a message signed two days ago that comes live with a <delay/> of that time by its sender or a stranger is the notice; with our own server's, for one it held while we were away, it is the message
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    set old [clock format [expr {[clock seconds] - 172800}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
    set out {}
    foreach {by id} {bob@example.org d1 bob@example.org/x d2 evil.example d3 example.net d4} {
        if {$by eq "example.net"} {
            # The window in which the server hands over what it held, after
            # three days away.
            c conn fire_ready 0
            foreach v {OfflineFloorUs HeardFloorUs} { set [c message stamps info vars $v] [expr {[clock microseconds] - 3 * 86400000000}] }
        }
        c conn feed [j message -type chat -from bob@example.org/x -to ann@example.net -id $id {
            j #as-is [::oxf::sealed c [::oxf::xml ann@example.net "words $id" $old] [e ox secret]]
            j delay -ns urn:xmpp:delay -from $by -stamp $old
        }]
        ::oxf::pump
    }
    lsort [lmap r [::oxf::rowsOf c bob@example.org] { list [dict get $r encryption] [dict get $r body] }]
} -result {{openpgp {words d4}} {unreadable:urn:xmpp:openpgp:0 {Encrypted message (OpenPGP)}} {unreadable:urn:xmpp:openpgp:0 {Encrypted message (OpenPGP)}} {unreadable:urn:xmpp:openpgp:0 {Encrypted message (OpenPGP)}}}

# -- files, at each place that decides how one goes ----------------------------------

# Every upload asked for, kept instead of made; its -command ends it.
proc ::oxf::holdUploads {body} {
    set ::oxf::Held {}
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} { lappend ::oxf::Held $args }
    try { uplevel 1 $body } finally {
        mock_rename ::tacky_file upload {}
        mock_rename ::tacky_file upload.real upload
    }
}
proc ::oxf::ends {n url} { {*}[dict get [lindex $::oxf::Held $n] -command] $url; pump }
proc ::oxf::encrypts {} { lmap u $::oxf::Held { dict get $u -encrypt } }
proc ::oxf::twoFiles {} {
    lmap n {one two} {
        set path [file join $::oxf::dir $n.txt]
        set f [open $path w]; puts $f "a file"; close $f
        dict create path $path
    }
}
proc ::oxf::choose {} { c setting set -key openpgp.chat.bob@example.org -value 1 }

test ox-an-album-of-a-chat-set-to-openpgp-since-goes-under-it {
    an album made in the clear whose first file failed to go up, the chat set to OpenPGP, tried again: its files go up encrypted and its row says openpgp; with a file up in the clear already it fails, and no more of it goes up
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    ::oxf::clear
    ::oxf::holdUploads {
        c message send_album -chat bob@example.org -files [::oxf::twoFiles]
        {*}[dict get [lindex $::oxf::Held 0] -onerror] "HTTP 500"
        ::oxf::choose
        c message retry_upload -chat bob@example.org -id [dict get [::oxf::shown c bob@example.org] id]
        set out [list [::oxf::encrypts] [dict get [::oxf::last c bob@example.org] encryption]]
        c setting set -key openpgp.chat.bob@example.org -value 0
        set ::oxf::Held {}
        c message send_album -chat bob@example.org -files [::oxf::twoFiles]
        ::oxf::choose
        ::oxf::ends 0 https://up.example/one.txt
        lappend out [::oxf::encrypts] [dict get [::oxf::last c bob@example.org] server_status]
    }
    lappend out [::oxf::leaves c up.example]
} -result {{0 1} openpgp 0 failed {0 0 0}}

test ox-an-album-goes-under-the-encryption-of-its-row {
    an album in a chat set to OpenPGP: its files go up encrypted, the announcement and the sources under OpenPGP, no link beside them; the switch turned off as the last file comes up changes nothing for it
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::clear
    lmap off {0 1} {
        c setting set -key openpgp.chat.bob@example.org -value 1
        set n [llength $::oxf::Dropped]
        ::oxf::holdUploads {
            c message send_album -chat bob@example.org -files [::oxf::twoFiles]
            ::oxf::ends 0 "aesgcm://up.example/1.txt#[string repeat 0a 12][string repeat 1b 32]"
            if {$off} { c setting set -key openpgp.chat.bob@example.org -value 0 }
            ::oxf::ends 1 "aesgcm://up.example/2.txt#[string repeat 0a 12][string repeat 1b 32]"
            set enc [::oxf::encrypts]
        }
        ::oxf::pump
        set w [::oxf::wire c $n]
        list $enc [llength $w] [llength [lsearch -all -glob $w *<openpgp*]] [regexp {up.example|<encrypted} $w] \
            [dict get [::oxf::last c bob@example.org] encryption]
    }
} -result {{{1 1} 3 3 0 openpgp} {{1 1} 3 3 0 openpgp}}

test ox-an-album-s-sources-in-a-chat-set-to-openpgp-since-are-sealed {
    an album announced in the clear, the chat set to OpenPGP before the server had its sources: written again they go under OpenPGP, no link of a file beside it
} {*}$::oxf::common -body {
    ::oxf::talk
    c setting set -key openpgp.chat.bob@example.org -value 0
    ::oxf::clear
    c message send_album -chat bob@example.org -files [lmap n {one two} {
        dict create url https://up.example/$n.png name $n.png size 1 mime image/png \
            hash [binary encode base64 [string repeat A 32]]
    }]
    ::oxf::pump
    set row [::oxf::last c bob@example.org]
    set ids [dict get $row attach src_ids]
    foreach id $ids { c message ClearWired $id }
    set attach [dict get $row attach]
    dict set attach src_pending [lmap id $ids att [dict get $row attachments] {
        dict create id $id sfs_id [dict get $att sfs_id] url [dict get $att url] ref [dict get $row own_id] }]
    c message messagestore setAttach bob@example.org [dict get $row timestamp] $attach
    ::oxf::choose
    set n [llength $::oxf::Dropped]
    c message FlushAttachTails
    ::oxf::pump
    ::oxf::leaves c up.example $n
} -result {2 0 1}

test ox-require-encryption-is-met-by-openpgp {
    send_file and send_album -require_encryption in a chat set to OpenPGP: taken, and what goes up is encrypted
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    ::oxf::clear
    ::oxf::choose
    ::oxf::holdUploads {
        c message send_file -chat bob@example.org -path [dict get [lindex [::oxf::twoFiles] 0] path] -require_encryption 1
        c message send_album -chat bob@example.org -files [::oxf::twoFiles] -require_encryption 1
        ::oxf::encrypts
    }
} -result {1 1}

test ox-a-forwarded-file-that-went-up-in-the-clear-is-not-sent-under-openpgp {
    an encrypted file forwarded into a chat in the clear goes up anew, unencrypted; the chat set to OpenPGP before it is up: the row fails and no link of it is told
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    ::oxf::clear
    set key "aesgcm://up.example/a.txt#[string repeat 0a 12][string repeat 1b 32]"
    c message messagestore store [list [dict create timestamp 5000000 chat_jid ann@example.net from_jid ann@example.net \
        body $key server_id s1 own_id o1 origin_id o1 encryption omemo server_status "" \
        attachments [list [dict create url $key name one.txt path [dict get [lindex [::oxf::twoFiles] 0] path] size 7 mime text/plain]]]]
    ::oxf::holdUploads {
        c message forward -chat ann@example.net -id [row_id_of c ann@example.net 5000000] -to bob@example.org
        set out [::oxf::encrypts]
        ::oxf::choose
        set n [llength $::oxf::Dropped]
        ::oxf::ends 0 https://up.example/anew.txt
    }
    list $out [dict get [::oxf::last c bob@example.org] server_status] [::oxf::leaves c up.example $n]
} -result {0 failed {0 0 0}}

test ox-no-file-goes-direct-in-an-openpgp-chat {
    a chat set to OpenPGP names no device for a direct transfer, whatever the contact's can take, and says unsupported
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    ::oxf::clear
    mock_rename ::tacky_jinglefile target target.real
    mock_proc ::tacky_jinglefile target {args} { return bob@example.org/x }
    mock_rename ::tacky_jinglefile refusal refusal.real
    mock_proc ::tacky_jinglefile refusal {args} { return offline }
    try {
        lmap set {0 1} {
            c setting set -key openpgp.chat.bob@example.org -value $set
            list [c message DirectTarget bob@example.org 10 1] [c message DirectOffer bob@example.org 10] \
                [c message DirectRefusal bob@example.org 10]
        }
    } finally {
        foreach m {target refusal} {
            mock_rename ::tacky_jinglefile $m {}
            mock_rename ::tacky_jinglefile $m.real $m
        }
    }
} -result {{bob@example.org/x 1 offline} {{} 0 unsupported}}

test ox-a-direct-file-s-message-is-sealed-in-a-chat-set-to-openpgp-since {
    a direct transfer begun in a chat in the clear and over once it is set to OpenPGP: the message that says a file was sent goes under OpenPGP
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    ::oxf::clear
    ::oxf::holdUploads {
        c message send_file -chat bob@example.org -path [dict get [lindex [::oxf::twoFiles] 0] path]
    }
    ::oxf::choose
    set r [::oxf::last c bob@example.org]
    set n [llength $::oxf::Dropped]
    c message OnP2pOutcome bob@example.org [dict get $r own_id] [dict get $r timestamp] \
        [lindex [dict get $r attachments] 0] "" [dict get [lindex [dict get $r attachments] 0] path] "" \
        ok p2p:sid1 sid1 bob@example.org/x
    ::oxf::pump
    list [::oxf::leaves c {one.txt|sid1} $n] [dict get [::oxf::last c bob@example.org] encryption]
} -result {{1 0 1} openpgp}

test ox-a-signal-waits-for-the-keys {
    a receipt in a chat set to OpenPGP whose keys are still on their way waits for them; with none to come it is dropped, never clear
} {*}$::oxf::common -body {
    ::oxf::talk
    lmap code {TACKY_OMEMO_NOT_READY TACKY_OMEMO_TERMINAL} {
        mock_rename ::tacky_message_sealing as as.real
        mock_proc ::tacky_message_sealing as {args} [list return -code error -errorcode $code "no keys"]
        try { c message SealedSignal bob@example.org {} } finally {
            mock_rename ::tacky_message_sealing as {}
            mock_rename ::tacky_message_sealing as.real as
        }
    }
} -result {{wait keys} drop}

test ox-an-album-s-sources-go-once-the-keys-came {
    an album announced in the clear, the chat set to OpenPGP before the server had its sources and before the contact's keys are here: they wait, and go under OpenPGP as the keys come, no link of a file beside them
} {*}$::oxf::common -body {
    ::oxf::up
    ::oxf::keys
    ::oxf::clear
    c message send_album -chat bob@example.org -files [lmap n {one two} {
        dict create url https://up.example/$n.png name $n.png size 1 mime image/png \
            hash [binary encode base64 [string repeat A 32]]
    }]
    ::oxf::pump
    set row [::oxf::last c bob@example.org]
    set ids [dict get $row attach src_ids]
    foreach id $ids { c message ClearWired $id }
    set attach [dict get $row attach]
    dict set attach src_pending [lmap id $ids att [dict get $row attachments] {
        dict create id $id sfs_id [dict get $att sfs_id] url [dict get $att url] ref [dict get $row own_id] }]
    c message messagestore setAttach bob@example.org [dict get $row timestamp] $attach
    # bob's keys are asked for now, and come with the pump.
    c ox set_enabled -jid bob@example.org -value 1
    set n [llength $::oxf::Dropped]
    c message FlushAttachTails
    set waits [llength [lsearch -all -glob [::oxf::wire c $n] *up.example*]]
    ::oxf::pump
    list $waits {*}[::oxf::leaves c up.example $n]
} -result {0 2 0 1}

test ox-a-message-whose-opener-fails-is-filed-and-opened-later {
    the opener of a live message raises (an error of ours, no missing key): the message has its row and says that it is not opened; once the opener works it is read in place (message.tcl Unopened)
} {*}$::oxf::common -body {
    ::oxf::talk
    ::oxf::say c "hello bob"
    mock_rename ::tacky_ox Open Open.real
    mock_proc ::tacky_ox Open {args} { error "a fault of ours" }
    catch {::oxf::hand c e}
    mock_rename ::tacky_ox Open {}
    mock_rename ::tacky_ox Open.real Open
    set out [list [::oxf::words e ann@example.net]]
    e message ReadKeyWaits
    ::tacky_messagestore TakeFaults
    lappend out [::oxf::words e ann@example.net] [dict get [::oxf::last e ann@example.net] encryption]
} -result {{{Message not opened yet: something went wrong here}} {{hello bob}} openpgp}

cleanupTests
