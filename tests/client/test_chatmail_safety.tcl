# What the Delta Chat module (tacky/xmpp/networks/deltachat/deltachat.tcl) must never
# do, and what it must survive: nothing of it while the account has it off;
# nothing in the clear into a chat that was encrypted; SecureJoin steps
# forged, replayed or late; a contact's changed key; a mail that cannot be
# opened yet, or whose ciphertext does not come; strangers; one hostile
# mail. On the two accounts of chatmail_fixture.tcl.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

set ::mf::common [::mf::makeEnv]

namespace eval ::cs {
    variable NS https://ns.another.im/mail/0
    proc bob {} { ::mf::contact c bob@example.org }
    proc ann {} { ::mf::contact e ann@example.net }
}
proc ::cs::hello {} {
    ::mf::up
    ::mf::keys
    ::mf::firstWord e c "hello ann"
    c message send -chat [bob] -body "hi bob"
    ::mf::pump
}
proc ::cs::rows {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne "" || [dict get $r attached_ts] != 0} continue
        set r
    }
}
proc ::cs::last {cl chat} { lindex [rows $cl $chat] end }
proc ::cs::bodies {cl chat} { lmap r [rows $cl $chat] { dict get $r body } }
proc ::cs::fail {script} {
    if {[catch {uplevel 1 $script} msg o]} { return [dict get $o -errorcode] }
    return ok
}
# The stanza of a mail to client CL from MAILFROM at FROMJID: the message
# composed of OPTS, encrypted to CL, signed with SIGN ("" for none).
proc ::cs::mail {cl fromJid mailFrom opts sign args} {
    set o [dict merge [dict create -type chat -url "" -headers {}] $args]
    set opts [dict merge [dict create from [dict create addr $mailFrom] to [list [::mf::bare $cl]] \
        msgid Mr.[string range [binary encode hex [::tacky::crypto::random 12]] 0 22]@[lindex [split $mailFrom @] 1]] $opts]
    set c [::tacky::xmpp::chatmail compose $opts]
    if {[llength [dict get $o -headers]]} {
        dict set c message [join [lmap h [dict get $o -headers] { string cat [lindex $h 0] ": " [lindex $h 1] }] \r\n]\r\n[dict get $c message]
    }
    set ea [list -to [list [$cl ox public]]]
    if {$sign ne ""} { lappend ea -sign $sign }
    set ct [::tacky::openpgp encrypt [dict get $c message] {*}$ea]
    set msgid [dict get $opts msgid]
    if {[dict get $o -url] ne ""} { set ::cs::Ct $ct }
    j message -type [dict get $o -type] -from $fromJid -to [::mf::bare $cl] -id $msgid {
        j mail -ns $::cs::NS -id $msgid -from $mailFrom {
            j to -body [::mf::bare $cl]
            if {[dict get $o -url] ne ""} {
                j encrypted -url [dict get $o -url] -size [string length $ct]
            } else {
                j encrypted -body [binary encode base64 $ct]
            }
        }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
        j body -body "Encrypted message from Delta Chat"
        j origin-id -ns urn:xmpp:sid:0 -id $msgid
    }
}
proc ::cs::feed {cl stanza} { $cl conn feed $stanza; ::mf::pump }
# STANZA as the archive has it under ID at STAMP, filed as a page files it.
proc ::cs::archive {cl chat stanza id stamp} {
    set res [j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j #as-is [dict replace $stanza ns jabber:client]
        }
    }]
    lassign [$cl message IngestMamBatch $chat [dict create messages [list $res]]] parsed toStore
    $cl message messagestore store $toStore
    ::mf::pump
    return [lmap p $parsed { dict get $p verdict }]
}
proc ::cs::written {cl} { lmap m $::mf::Mails { if {[lindex $m 0] ne $cl} continue; lindex $m 1 } }

# ---- off ---------------------------------------------------------------------------

test chatmail-off-is-nothing {
    an account that has not turned it on has no module: nothing in its caps, a gateway's mail an ordinary message, the setting that turns it on named to a host that asks; the setting makes it at once, and takes it away
} {*}$::mf::common -body {
    ::mf::up c
    c setting set -key chatmail_enabled -value 0
    ::mf::pump
    proc ::cs::state {} {
        list [c has chatmail] [expr {[info commands ::c.chatmail] ne ""}] \
            [expr {$::cs::NS in [dict get [c caps own] features]}] [c message carriers] \
            [c lacks chatmail] [c optional chatmail]
    }
    set off [::cs::state]
    c conn clear
    c conn feed [j message -type chat -from [::cs::bob] -to ann@example.net -id x1 {
        j mail -ns $::cs::NS -id x1 -from bob@example.org { j encrypted -body QUJD }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
        j body -body "Encrypted message from Delta Chat"
    }]
    update
    set asked [lmap s [c conn get_written] { if {[string first example.net/ [xsearch $s -get @to]] || [dict get $s tag] ne "iq"} continue; set s }]
    set notice [dict get [::cs::last c [::cs::bob]] encryption]
    c setting set -key chatmail_enabled -value 1
    ::mf::pump
    set on [lrange [::cs::state] 0 3]
    c setting set -key chatmail_enabled -value ""
    ::mf::pump
    list $off $asked $notice $on [lrange [::cs::state] 0 3]
} -result {{0 0 0 {} chatmail chatmail_enabled} {} unreadable:urn:xmpp:openpgp:0 {1 1 1 chatmail} {0 0 0 {}}}

test chatmail-off-writes-nothing-into-a-chat-that-was-encrypted {
    the module turned off: a text, a file, an edit, a reaction, a forward and a resend into a chat that was encrypted are refused, and no stanza goes; the marker for a read goes nowhere and is no error; on again, the text goes encrypted
} {*}$::mf::common -body {
    ::cs::hello
    set chat [::cs::bob]
    set own [::cs::last c $chat]
    set id [row_id_of c $chat [dict get $own timestamp]]
    c setting set -key chatmail_enabled -value 0
    ::mf::pump
    set f [makeFile "bytes" note.txt]
    set n [llength $::mf::Mails]
    set ::mf::Dropped {}
    set out [lmap script {
        {c message send -chat $chat -body "in the clear?"}
        {c message send_file -chat $chat -path $f -name note.txt}
        {c message edit -chat $chat -id $id -body "changed"}
        {c message react -chat $chat -id $id -emoji 👍}
        {c message retract -chat $chat -id $id}
        {c message forward -chat $chat -id $id -to $chat}
    } { ::cs::fail $script }]
    ::mf::pump
    c message mark_displayed -chat $chat -id $id
    ::mf::pump
    set quiet [list [expr {[llength $::mf::Mails] - $n}] [llength [lmap d $::mf::Dropped { if {[xsearch [lindex $d 1] body] eq ""} continue; set d }]]]
    c setting set -key chatmail_enabled -value 1
    ::mf::pump
    c message send -chat $chat -body "again"
    ::mf::pump
    list [lsort -unique $out] {*}$quiet [expr {[xsearch [lindex [::cs::written c] end] mail encrypted] ne ""}] \
        [dict get [::cs::last e [::cs::ann]] body]
} -result {{{MESSAGE CARRIER_OFF chatmail}} 0 0 1 again}

test chatmail-no-other-module-writes-in-the-clear {
    a chat that was encrypted, the module on and off: an invitation to a meeting, a group call, a WebXDC update, a poll, a timer and a bare stanza of any of them are refused, and nothing of them goes; typing and the read marker still go
} {*}$::mf::common -body {
    ::cs::hello
    set chat [::cs::bob]
    set update [j message -to $chat -type chat { j x -ns urn:xmpp:webxdc:0 { j json -ns urn:xmpp:json:0 -body "{}" } }]
    set ring [j message -to $chat -type chat { j invite -ns urn:xmpp:call-invites:0 { j external -uri https://meet.example/x } }]
    set out {}
    foreach on {1 0} {
        c setting set -key chatmail_enabled -value $on
        ::mf::pump
        set ::mf::Dropped {}
        lappend out {*}[lsort -unique [lmap script {
            {c meetings invite -jid $chat -type jitsi -url https://meet.example/room}
            {c ephemeral set_timer -jid $chat -seconds 60}
            {c polls send -jid $chat -question q -options {a b}}
            {c groupcall invite -jid call@conference.example.net -to $chat}
            {c message RefuseSecret $chat "a WebXDC update"}
            {c write $update}
            {c write $ring}
        } { lrange [::cs::fail $script] 0 1 }]]
        c write [j message -to $chat -type chat { j composing -ns http://jabber.org/protocol/chatstates }]
        ::mf::pump
        lappend out [lsort -unique [lmap d $::mf::Dropped { lmap k [dict get [lindex $d 1] children] { dict get $k tag } }]]
    }
    set out
} -result {{CHATMAIL REFUSED} {MESSAGE CARRIER_REFUSED} composing {MESSAGE CARRIER_OFF} {MESSAGE CARRIER_REFUSED} composing}

test chatmail-a-gateway-is-known-before-it-answers {
    a chat with a contact of a gateway found in an earlier session is a mail chat before this session's disco: a message written offline goes as a mail; one to a gateway that no longer says it is one is refused where the chat was encrypted
} {*}$::mf::common -body {
    ::cs::hello
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    set early [c chatmail Routes [::cs::bob]]
    c chatmail GatewaySaid delta.example.net 0
    list $early [::cs::fail { c message send -chat [::cs::bob] -body x }]
} -result {1 {MESSAGE CARRIER_OFF chatmail}}

test chatmail-a-key-not-here-is-no-clear-mail {
    a second device that has the encrypted chat but not the contact's key (peer states are a device's own): its message fails, naming the contact, and nothing is written
} {*}$::mf::common -body {
    ::cs::hello
    c chatmail Del peer/bob@example.org
    set n [llength $::mf::Mails]
    c message send -chat [::cs::bob] -body "secret"
    ::mf::pump
    set r [::cs::last c [::cs::bob]]
    list [expr {[llength $::mf::Mails] - $n}] [dict get $r server_status] [dict get $r fail_text]
} -result {0 failed {no key yet for bob@example.org}}

test chatmail-resend-goes-as-the-chat-does {
    a message failed for want of a key, sent again once the key is here, also with -plaintext: it goes encrypted and its row says so; one deleted here before its turn never goes
} {*}$::mf::common -body {
    ::cs::hello
    set saved [c chatmail Get peer/bob@example.org]
    c chatmail Del peer/bob@example.org
    c message send -chat [::cs::bob] -body "secret"
    ::mf::pump
    c chatmail Put peer/bob@example.org $saved
    c message resend -chat [::cs::bob] -id [row_id_of c [::cs::bob] [dict get [::cs::last c [::cs::bob]] timestamp]] -plaintext 1
    ::mf::pump
    set r [::cs::last c [::cs::bob]]
    set out [list [expr {[xsearch [lindex [::cs::written c] end] mail encrypted] ne ""}] [dict get $r encryption] \
        [dict get $r remote_status] [dict get [::cs::last e [::cs::ann]] body]]
    set n [llength [::cs::written c]]
    set ts [c message send -chat [::cs::bob] -body "never mind"]
    c message delete -chat [::cs::bob] -ids [list [row_id_of c [::cs::bob] $ts]]
    ::mf::pump
    list {*}$out [expr {[llength [::cs::written c]] - $n}]
} -result {1 openpgp delivered secret 0}

test chatmail-a-mail-that-never-opened-here-is-still-an-encrypted-chat {
    a contact whose only mail does not decrypt here, one whose mail came before the key, and one whose mail came while the module was off: nothing goes in the clear to any of them
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set other [::tacky::openpgp keygen X x@example.org]
    set say [list apply {{addr secret pub} {
        set c [::tacky::xmpp::chatmail compose [dict create from [dict create addr $addr] to ann@example.net msgid Mr.notforus[string range $addr 0 0]0001@example.org text x]]
        set ct [::tacky::openpgp encrypt [dict get $c message] -to [list $pub] -sign $secret]
        ::cs::feed c [j message -type chat -from [::mf::contact c $addr] -to ann@example.net -id Mr.notforus[string range $addr 0 0]0001@example.org {
            j mail -ns $::cs::NS -id Mr.notforus[string range $addr 0 0]0001@example.org -from $addr { j encrypted -body [binary encode base64 $ct] }
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
            j body -body "Encrypted message from Delta Chat"
        }]
    }}]
    {*}$say a@example.org [dict get $other secret] [dict get $other public]
    set key [set [info object namespace c.ox]::Key]
    set mine [c ox public]
    set [info object namespace c.ox]::Key {}
    {*}$say b@example.org [dict get $other secret] $mine
    set [info object namespace c.ox]::Key $key
    c setting set -key chatmail_enabled -value 0
    ::mf::pump
    {*}$say d@example.org [dict get $other secret] [dict get $other public]
    c setting set -key chatmail_enabled -value 1
    ::mf::pump
    set n [llength $::mf::Mails]
    lmap a {a b d} {
        set chat [::mf::contact c $a@example.org]
        c message send -chat $chat -body "in the clear?"
        ::mf::pump
        list [dict get [::cs::last c $chat] server_status] [expr {[llength $::mf::Mails] - $n}]
    }
} -result {{failed 0} {failed 0} {failed 0}}

test chatmail-the-client-writes-no-other-message-to-a-mail-chat {
    whatever builds it, a <message/> with a body and no <mail/> is not written to a mail chat; a chat state is
} {*}$::mf::common -body {
    ::mf::up c
    list [::cs::fail { c write [j message -to [::cs::bob] -type chat { j body -body hi }] }] \
        [::cs::fail { c write [j message -to [::cs::bob] -type chat { j composing -ns http://jabber.org/protocol/chatstates }] }] \
        [::cs::fail { c message RefuseSecret [::cs::bob] "a poll" }]
} -result {{MESSAGE CARRIER_REFUSED chatmail} ok {CHATMAIL REFUSED {a poll}}}

test chatmail-an-address-is-its-jid-both-ways {
    XEP-0106 as the gateway writes it: a backslash is escaped only before what would read as an escape
} {*}$::mf::common -body {
    ::mf::up c
    lmap a {bob@example.org o'neil/x@example.org {a\b@example.org} {a\40b@example.org}} {
        set j [::tacky_chatmail::JidOf $a delta.example.net]
        list $j [expr {[c chatmail AddrOf $j] eq $a}]
    }
} -result {{{bob\40example.org@delta.example.net} 1} {{o\27neil\2fx\40example.org@delta.example.net} 1} {{a\b\40example.org@delta.example.net} 1} {{a\5c40b\40example.org@delta.example.net} 1}}

# ---- the key -----------------------------------------------------------------------

test chatmail-a-mail-its-domain-did-not-sign-teaches-no-key {
    a mail in a contact's name with dkim fail, signed by the key its own inner
    header names: the key held stays, nothing is told, the next send is to
    that key; by the key held, such a mail still says the name
} {*}$::mf::common -body {
    ::cs::hello
    set eve [::tacky::openpgp keygen Ann ann@example.net]
    set out {}
    foreach {secret public name} [list [dict get $eve secret] [dict get $eve public] Eve [c ox secret] [c ox public] Annie] {
        set ::_emitted {}
        set hdr [::tacky::xmpp::chatmail::autocrypt header ann@example.net $public]
        set s [::cs::mail e [::cs::ann] ann@example.net [dict create text "new phone" autocrypt $hdr \
            from [dict create addr ann@example.net name $name]] $secret]
        set mail [xsearch $s mail -get node]
        dict lappend mail children [j auth -spf fail -dkim fail -domain example.net]
        dict set s children [lmap k [dict get $s children] { expr {[dict get $k tag] eq "mail" ? $mail : $k} }]
        ::cs::feed e $s
        set peer [e chatmail Peer ann@example.net]
        lappend out [expr {[dict get [e chatmail contact -jid [::cs::ann]] fpr] eq [c ox fingerprint]}] \
            [llength [::mf::events chatmail <KeyChanged>]] [expr {[dict get $peer name] eq $name}]
    }
    set out
} -result {1 0 0 1 0 1}

# STANZA with its mail's DKIM verdict VERDICT.
proc ::cs::dkim {stanza verdict} {
    dict set stanza children [lmap k [dict get $stanza children] {
        if {[dict get $k tag] eq "mail"} { dict lappend k children [j auth -spf $verdict -dkim $verdict -domain example.org] }
        set k
    }]
    return $stanza
}
test chatmail-a-mail-in-a-contacts-name-is-a-notice {
    a mail its domain did not sign (dkim fail), unsigned or signed by a key we do not hold for the sender: words, a reaction, a receipt, a correction, a retraction and a group's words are each the notice and touch nothing, live and from the archive; by the key held, or with dkim pass, all come as ever
} {*}$::mf::common -body {
    ::cs::hello
    set eve [::tacky::openpgp keygen Bob bob@example.org]
    set theirs m1.theirs@example.org
    ::cs::feed c [::cs::dkim [::cs::mail c [::cs::bob] bob@example.org [dict create text "said" msgid $theirs] [e ox secret]] fail]
    set ours [dict get [lindex [lmap r [::cs::rows c [::cs::bob]] { if {[dict get $r body] ne "hi bob"} continue; set r }] 0] own_id]
    set state [list apply {{ours theirs} {
        set a [c message messagestore rowByOwnId [::cs::bob] $ours]
        set b [c message messagestore rowByTarget [::cs::bob] $theirs]
        list [dict get $b body] [dict get $b retracted] [dict get $a remote_status] \
            [llength [dict getdef [c message messagestore RowToDict $a] reactions {}]] [c chatmail Keys group/*]
    }} $ours $theirs]
    set was [{*}$state]
    set out [list [lindex $was 0]]
    foreach {secret public} [list "" "" [dict get $eve secret] [dict get $eve public]] {
        set ac [if {$public ne ""} {dict create autocrypt [::tacky::xmpp::chatmail::autocrypt header bob@example.org $public]}]
        foreach opts [list {text forged} [list text x reaction 👍 in_reply_to $ours] [list mdn_for $ours] \
                [list text changed edit_of $theirs] [list delete_of $theirs] {text forged group {id abcdefghijk name T}}] {
            set n [llength [::cs::rows c [::cs::bob]]]
            ::cs::feed c [::cs::dkim [::cs::mail c [::cs::bob] bob@example.org [dict merge $opts $ac] $secret] fail]
            set last [::cs::last c [::cs::bob]]
            lappend out [expr {[llength [::cs::rows c [::cs::bob]]] - $n}][expr {[dict get $last encryption] eq "unreadable:urn:xmpp:openpgp:0"}][expr {[{*}$state] eq $was}]
        }
        set old [::cs::dkim [::cs::mail c [::cs::bob] bob@example.org [dict merge {text forged} $ac] $secret] fail]
        ::cs::archive c [::cs::bob] $old arch[incr fArch] [clock format [expr {[clock seconds] - 100}] -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC]
    }
    lappend out [expr {"forged" in [::cs::bodies c [::cs::bob]]}]
    ::cs::feed c [::cs::dkim [::cs::mail c [::cs::bob] bob@example.org [list text really edit_of $theirs] [e ox secret]] fail]
    lappend out [lindex [{*}$state] 0]
    ::cs::feed c [::cs::dkim [::cs::mail c [::cs::bob] bob@example.org {text unsigned} ""] pass]
    lappend out [dict get [::cs::last c [::cs::bob]] body]
} -result {said 111 111 111 111 111 111 111 111 111 111 111 111 0 really unsigned}

test chatmail-a-changed-key-is-told-and-a-header-changes-none {
    a cleartext mail's Autocrypt header does not replace a key held; a mail signed by a new key does, for a contact nobody verified, and the host is told; a verified contact's changes nothing and its row is not trusted
} {*}$::mf::common -body {
    ::cs::hello
    set eve [::tacky::openpgp keygen Ann ann@example.net]
    set hdr [::tacky::xmpp::chatmail::autocrypt header ann@example.net [dict get $eve public]]
    ::cs::feed e [j message -type chat -from [::cs::ann] -to bob@example.org -id clear1 {
        j mail -ns $::cs::NS -id clear1 -from ann@example.net -date 2030-01-01T00:00:00Z { j header -name Autocrypt -body $hdr }
        j body -body "in the clear"
    }]
    set out [list [expr {[dict get [e chatmail contact -jid [::cs::ann]] fpr] eq [c ox fingerprint]}]]
    set ::_emitted {}
    ::cs::feed e [::cs::mail e [::cs::ann] ann@example.net [dict create text "new phone" autocrypt $hdr] [dict get $eve secret]]
    lappend out [expr {[dict get [e chatmail contact -jid [::cs::ann]] fpr] eq [dict get $eve fpr]}] \
        [lmap ev [::mf::events chatmail <KeyChanged>] { list [expr {[dict get $ev -fpr] eq [dict get $eve fpr]}] [expr {[dict get $ev -old] eq [c ox fingerprint]}] [dict get $ev -verified] }]
    # Another key than the one held now: the user agrees.
    e chatmail join -code [::mf::classic [dict get [c chatmail invite] code]] -replace_key 1
    ::mf::pump
    ::cs::feed e [::cs::mail e [::cs::ann] ann@example.net [dict create text "again a new one" autocrypt $hdr] [dict get $eve secret]]
    set r [::cs::last e [::cs::ann]]
    set seen [lindex [e message messagestore get ids [::cs::ann] [list [dict get $r timestamp]]] 0]
    lappend out [dict get $r body] [dict get $r sender_fp] [dict getdef $seen untrusted_sender 0] \
        [expr {[dict get [e chatmail contact -jid [::cs::ann]] fpr] eq [c ox fingerprint]}]
} -result {1 1 {{1 1 0}} {again a new one} {} 1 1}

# ann starts over: another key, nothing known.
proc ::cs::startOver {} {
    set new [::tacky::openpgp keygen Ann ann@example.net]
    c ox Save [dict create fpr [dict get $new fpr] created 2026-12-24T00:00:00Z published 0 stamp 1 \
        public [binary encode base64 [dict get $new public]] secret [binary encode base64 [dict get $new secret]]]
    c ox Publish
    ::mf::pump
    c chatmail Del peer/bob@example.org
    return $new
}

test chatmail-a-verified-key-is-replaced-by-the-users-word-alone {
    ann, verified by bob, comes back with another key and answers his new invite: his verified key stays, he is asked (<KeyChanged> verified 1), and accept_key ends it verified on both sides; a wrong fingerprint is no answer
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    e chatmail join -code [::mf::classic [dict get [c chatmail invite] code]]
    ::mf::pump
    set old [c ox fingerprint]
    set new [::cs::startOver]
    set code [::mf::classic [dict get [e chatmail invite] code]]
    set ::_emitted {}
    c chatmail join -code $code
    ::mf::pump
    set mid [e chatmail contact -jid [::cs::ann]]
    set told [lmap ev [::mf::events chatmail <KeyChanged>] { if {![dict get $ev -verified]} continue; expr {[dict get $ev -fpr] eq [dict get $new fpr] && [dict get $ev -old] eq $old} }]
    set wrong [::cs::fail { e chatmail accept_key -jid [::cs::ann] -fpr [string repeat A 40] }]
    e chatmail accept_key -jid [::cs::ann] -fpr [dict get $new fpr]
    ::mf::pump
    list [expr {[dict get $mid fpr] eq $old}] $told $wrong \
        [expr {[dict get [e chatmail contact -jid [::cs::ann]] fpr] eq [dict get $new fpr]}] \
        [dict get [c chatmail contact -jid [::cs::bob]] verified]
} -result {1 1 {CHATMAIL NO_OFFER} 1 1}

test chatmail-a-code-with-another-key-asks-first {
    a code naming another key than the one verified for its address is refused, naming the key, until the user agrees
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    e chatmail join -code [::mf::classic [dict get [c chatmail invite] code]]
    ::mf::pump
    set new [::cs::startOver]
    set code [::mf::classic [dict get [c chatmail invite] code]]
    set refused [::cs::fail { e chatmail join -code $code }]
    ::mf::pump
    set held [expr {[dict get [e chatmail contact -jid [::cs::ann]] fpr] ne [dict get $new fpr]}]
    set again $::tacky::xmpp::client::chatmail::ANSWER_AGAIN
    set ::tacky::xmpp::client::chatmail::ANSWER_AGAIN 0
    e chatmail join -code $code -replace_key 1
    ::mf::pump
    set ::tacky::xmpp::client::chatmail::ANSWER_AGAIN $again
    list [expr {$refused eq [list CHATMAIL KEY_DIFFERS [dict get $new fpr]]}] $held \
        [expr {[dict get [e chatmail contact -jid [::cs::ann]] fpr] eq [dict get $new fpr]}] \
        [dict get [c chatmail contact -jid [::cs::bob]] verified]
} -result {1 1 1 1}

test chatmail-an-answer-to-no-question {
    a request-with-auth that knows the code but whose address and key never asked, and one whose domain did not sign it, verify nobody
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c chatmail invite
    set key [lindex [c chatmail Keys invite/*] 0]
    set inv [string range $key 7 end]
    set auth [dict get [c chatmail Get $key] auth]
    set me [::tacky::xmpp::chatmail::autocrypt header ann@example.net [c ox public]]
    set bobs [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]
    set step {
        ::cs::mail c [::cs::bob] bob@example.org [dict create text x gossip [list $me] autocrypt $bobs \
            securejoin [list Secure-Join vc-request-with-auth Secure-Join-Auth $auth Secure-Join-Fingerprint [e ox fingerprint]]] [e ox secret]
    }
    ::cs::feed c [eval $step]
    set out [dict get [c chatmail contact -jid [::cs::bob]] verified]
    set ask {j message -type chat -from [::cs::bob] -to ann@example.net -id ask$n {
        j mail -ns $::cs::NS -id ask$n -from bob@example.org {
            j header -name Autocrypt -body $bobs
            j header -name Secure-Join -body vc-request
            j header -name Secure-Join-Invitenumber -body $inv
            j auth -spf pass -dkim $dkim -domain example.org
        }
    }}
    set n 1; set dkim fail
    ::cs::feed c [eval $ask]
    lappend out [llength [::cs::written c]]
    set n 2; set dkim pass
    ::cs::feed c [eval $ask]
    lappend out [llength [::cs::written c]]
    set s [eval $step]
    set mail [xsearch $s mail -get node]
    dict lappend mail children [j auth -spf fail -dkim fail -domain example.org]
    dict set s children [lmap k [dict get $s children] { expr {[dict get $k tag] eq "mail" ? $mail : $k} }]
    ::cs::feed c $s
    lappend out [dict get [c chatmail contact -jid [::cs::bob]] verified]
    ::cs::feed c [eval $step]
    lappend out [dict get [c chatmail contact -jid [::cs::bob]] verified]
} -result {0 0 1 0 1}

# ---- SecureJoin ---------------------------------------------------------------------

test chatmail-securejoin-steps-count-once {
    every step ann's device got is handed to it again, byte for byte: no mail goes out and nothing changes; an old request-with-auth under a new Message-ID does not bring back a key verified before
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    e chatmail join -code [::mf::classic [dict get [c chatmail invite] code]]
    ::mf::pump
    set st [c chatmail Peer bob@example.org]
    set n [llength [::cs::written c]]
    c chatmail configure
    foreach m [::cs::written e] {
        set mail [xsearch $m mail -get node]
        set kids [list $mail]
        c conn feed [j message -type chat -from [::cs::bob] -to ann@example.net -id [xsearch $m -get @id] {
            j mail -ns $::cs::NS -id [xsearch $mail -get @id] -from bob@example.org {
                j header -name Autocrypt -body [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]
                foreach h [xsearch $mail header -gather node] { j #as-is $h }
                foreach h [xsearch $mail encrypted -gather node] { j #as-is $h }
            }
        }]
    }
    ::mf::pump
    set again [list [expr {[llength [::cs::written c]] - $n}] [expr {[c chatmail Peer bob@example.org] eq $st}]]
    # The invite's AUTH, which bob knows, in an older step of another key.
    set auth [dict get [c chatmail Get [lindex [c chatmail Keys invite/*] 0]] auth]
    set k [::tacky::openpgp keygen Bob bob@example.org]
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text x date [expr {[clock seconds] - 86400}] \
        securejoin [list Secure-Join vc-request-with-auth Secure-Join-Auth $auth Secure-Join-Fingerprint [dict get $k fpr]] \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header bob@example.org [dict get $k public]] \
        gossip [list [::tacky::xmpp::chatmail::autocrypt header ann@example.net [c ox public]]]] [dict get $k secret]]
    list {*}$again [expr {[dict get [c chatmail contact -jid [::cs::bob]] fpr] eq [e ox fingerprint]}]
} -result {0 1 1}

test chatmail-securejoin-refuses-what-does-not-fit {
    a request-with-auth with a wrong AUTH, one whose fingerprint is not the signer's, one that does not gossip our key back, and one after the invite ran out verify nobody
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c chatmail invite
    set key [lindex [c chatmail Keys invite/*] 0]
    set auth [dict get [c chatmail Get $key] auth]
    c chatmail Put $key [dict replace [c chatmail Get $key] asked [list [list bob@example.org [e ox fingerprint]] 1]]
    set me [::tacky::xmpp::chatmail::autocrypt header ann@example.net [c ox public]]
    set step [list apply {{auth fpr gossip} {
        ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text x gossip $gossip \
            securejoin [list Secure-Join vc-request-with-auth Secure-Join-Auth $auth Secure-Join-Fingerprint $fpr] \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]] [e ox secret]]
        dict get [c chatmail contact -jid [::cs::bob]] verified
    }}]
    set out [list [{*}$step wrong [e ox fingerprint] [list $me]] [{*}$step $auth [c ox fingerprint] [list $me]] \
        [{*}$step $auth [e ox fingerprint] {}]]
    c chatmail Put $key [dict replace [c chatmail Get $key] expires 1]
    lappend out [{*}$step $auth [e ox fingerprint] [list $me]]
} -result {0 0 0 0}

test chatmail-securejoin-an-old-answer-is-no-answer {
    the inviter's genuine step of an earlier join (dated before this one was asked) does not move it on; one dated after does
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set ::mf::Deaf c
    set code [::mf::classic [dict get [c chatmail invite] code]]
    e chatmail join -code $code
    ::mf::pump
    lmap age {86400 0} {
        ::cs::feed e [::cs::mail e [::cs::ann] ann@example.net [dict create text x date [expr {[clock seconds] - $age}] \
            securejoin {Secure-Join vc-auth-required} \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header ann@example.net [c ox public]]] [c ox secret]]
        dict get [e chatmail Get join/ann@example.net] step
    }
} -result {requested auth-sent}

test chatmail-securejoin-while-we-were-away {
    the joiner's steps come from the archive, not live: they are answered, and the joiner ends verified; no step is a row
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [::mf::classic [dict get [c chatmail invite] code]]
    ::mf::pump
    # bob's gateway mail is kept from ann and brought by her archive.
    set ::mf::Deaf c
    set n 0
    e chatmail join -code $code
    for {set i 0} {$i < 2} {incr i} {
        ::mf::pump
        set m [lindex [::cs::written e] end]
        set mail [xsearch $m mail -get node]
        ::cs::archive c [::cs::bob] [j message -type chat -from [::cs::bob] -to ann@example.net -id [xsearch $m -get @id] {
            j mail -ns $::cs::NS -id [xsearch $mail -get @id] -from bob@example.org {
                j header -name Autocrypt -body [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]
                foreach h [xsearch $mail header -gather node] { j #as-is $h }
                foreach h [xsearch $mail encrypted -gather node] { j #as-is $h }
            }
            j body -body "Encrypted message from Delta Chat"
        }] arch$i 2026-12-24T00:00:0${i}Z
    }
    list [dict get [c chatmail contact -jid [::cs::bob]] verified] [dict get [e chatmail contact -jid [::cs::ann]] verified] \
        [llength [::cs::rows c [::cs::bob]]]
} -result {1 1 0}

# ---- groups: who says so, and where it is shown --------------------------------

# A group mail as today's core sends it: from outside a mail like any other
# (type chat, no group anywhere), the group inside. MORE are compose's OPTS,
# HEADERS a list of further inner {Name value}.
proc ::cs::groupMail {cl fromJid from sign gid name to more {headers {}}} {
    set msgid [string map {- ""} [binary encode hex [::tacky::crypto::random 16]]]@localhost
    mail $cl $fromJid $from [dict merge [dict create msgid $msgid to $to group [dict create id $gid name $name]] $more] $sign -headers $headers
}
proc ::cs::members {cl gid} { dict getdef [$cl chatmail Group $gid] members {} }

test chatmail-a-group-mail-looks-like-any-other-from-outside {
    a mail in bob's own envelope, naming a group only in its protected headers: it is in the group's chat, under his name, not in the one with him; his correction, reaction and retraction act on it there, another member's do not; a private mail handed into the room by the gateway is in the chat with him
} {*}$::mf::common -body {
    ::cs::hello
    set gid abcdefghijk
    set room $gid@delta.example.net?join
    set to {ann@example.net carol@example.com}
    set carol [::tacky::openpgp keygen Carol carol@example.com]
    set gossip [list [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $carol public] nopreference]]
    set say [list apply {{more args} { ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] abcdefghijk Team {ann@example.net carol@example.com} $more] }}]
    {*}$say [dict create text "hello team" from {name Bob addr bob@example.org} gossip $gossip]
    set r [::cs::last c $room]
    set id [dict get $r origin_id]
    set out [list [dict get $r body] [dict get $r from_jid] [::cs::bodies c [::cs::bob]] [::cs::members c $gid]]
    set carols [list apply {{key more} { ::cs::feed c [::cs::groupMail c [::mf::contact c carol@example.com] carol@example.com $key abcdefghijk Team {ann@example.net bob@example.org} $more] }} [dict get $carol secret]]
    {*}$carols [dict create text "not hers" edit_of $id in_reply_to $id]
    {*}$carols [dict create delete_of [list $id]]
    {*}$say [dict create text "hello, team" edit_of $id in_reply_to $id]
    {*}$say [dict create reaction 👍 in_reply_to $id]
    set r [c message messagestore rowByTarget $room $id]
    lappend out [dict get $r body] [dict get $r retracted] [dict size [c message messagestore reactionsForMessage $room [dict get $r timestamp]]]
    {*}$say [dict create delete_of [list $id]]
    lappend out [dict get [c message messagestore rowByTarget $room $id] retracted]
    ::cs::archive c $room [::cs::mail c $gid@delta.example.net/Bob bob@example.org {text private} [e ox secret] -type groupchat] ra1 2026-12-24T00:00:01Z
    lappend out [::cs::bodies c [::cs::bob]] [expr {"private" in [::cs::bodies c $room]}]
} -result {{hello team} abcdefghijk@delta.example.net/Bob {{hello ann} {hi bob}} {ann@example.net bob@example.org carol@example.com} {hello, team} 0 1 1 {private {hello ann} {hi bob}} 0}

test chatmail-an-unsigned-mail-names-no-group {
    unsigned mails in bob's name with group ids, one of a group of ours: words in the chat with him, no room and no record, and no receipt of a group's; a signed one of a new group past what is kept is a notice and makes no room either
} {*}$::mf::common -body {
    ::cs::hello
    ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] abcdefghijk Team {ann@example.net} {text start}]
    set team abcdefghijk@delta.example.net?join
    c message send -chat $team -body "ours"
    ::mf::pump
    set ours [::cs::last c $team]
    foreach gid {zzzzzzzzzz1 zzzzzzzzzz2 abcdefghijk} {
        ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org "" $gid T {ann@example.net} [dict create text "in $gid"]]
    }
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create mdn_for [list [dict get $ours own_id]]] ""]
    set out [list [lrange [::cs::bodies c [::cs::bob]] 2 end] [::cs::bodies c $team] \
        [dict get [::cs::last c $team] remote_status] [llength [c chatmail Keys group/*]]]
    set was $::tacky::xmpp::client::chatmail::GROUPS_MAX
    set ::tacky::xmpp::client::chatmail::GROUPS_MAX 0
    ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] zzzzzzzzzz3 T {ann@example.net} {text more}]
    set ::tacky::xmpp::client::chatmail::GROUPS_MAX $was
    lappend out [dict get [::cs::last c [::cs::bob]] encryption] [lsort [c message messagestore roomChats]]
} -result {{{in zzzzzzzzzz1} {in zzzzzzzzzz2} {in abcdefghijk}} {start ours} none 1 unreadable:urn:xmpp:openpgp:0 abcdefghijk@delta.example.net?join}

test chatmail-a-member-writes-under-no-other-members-nick {
    in a group bob takes carol's address for his name, her name with her address, her name, in other letters too, and one she wrote under before (also after a restart): his address stands beside it each time; carol's own rows, and bob's under his own name or address, keep their nicks
} {*}$::mf::common -body {
    ::cs::hello
    set carol [::tacky::openpgp keygen Carol carol@example.com]
    set hdr [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $carol public]]
    set room abcdefghijk@delta.example.net?join
    set bobs [list apply {{hdr name} {
        ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] abcdefghijk Team {ann@example.net carol@example.com} \
            [dict create text x gossip [list $hdr] from [dict create addr bob@example.org name $name]]]
        jid resource [dict get [::cs::last c abcdefghijk@delta.example.net?join] from_jid]
    }} $hdr]
    set carols [list apply {{key hdr name} {
        ::cs::feed c [::cs::groupMail c [::mf::contact c carol@example.com] carol@example.com $key abcdefghijk Team {ann@example.net bob@example.org} \
            [dict create text y autocrypt $hdr from [dict create addr carol@example.com name $name]]]
        jid resource [dict get [::cs::last c abcdefghijk@delta.example.net?join] from_jid]
    }} [dict get $carol secret] $hdr]
    set out [list [{*}$bobs Bob] [{*}$carols ""] [{*}$bobs carol@example.com] [{*}$carols Carol] [{*}$bobs "Carol (carol@example.com)"] \
        [{*}$bobs Carol] [{*}$bobs CAROL] [{*}$carols Caroline] [{*}$bobs Carol]]
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    c chatmail OnReady
    ::mf::pump
    lappend out [{*}$bobs carol] [{*}$bobs Bob] [{*}$bobs bob@example.org] [{*}$carols Carol]
} -result {Bob carol@example.com {carol@example.com (bob@example.org)} Carol {Carol (carol@example.com) (bob@example.org)} {Carol (bob@example.org)} {CAROL (bob@example.org)} Caroline {Carol (bob@example.org)} {carol (bob@example.org)} Bob bob@example.org Carol}

test chatmail-a-group-somebody-unknown-states {
    a group stated by somebody we never wrote to, twice: shown, but told to no gateway and written to by nobody; once we write to them it is a group of ours
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set eve [::tacky::openpgp keygen Eve eve@evil.example]
    set hdr [::tacky::xmpp::chatmail::autocrypt header eve@evil.example [dict get $eve public]]
    set jid [::mf::contact c eve@evil.example]
    set room abcdefghijk@delta.example.net?join
    foreach t {one two} {
        ::cs::feed c [::cs::groupMail c $jid eve@evil.example [dict get $eve secret] abcdefghijk Team {ann@example.net ghost@evil.example} [dict create text $t autocrypt $hdr]]
    }
    set out [list [::cs::bodies c $room] [llength [::mf::hints c members]] [::cs::fail { c message send -chat $room -body x }]]
    c message send -chat $jid -body "who is this?"
    ::mf::pump
    c message send -chat $room -body "hello"
    list {*}$out [llength [::mf::hints c members]] [dict get [c chatmail Group abcdefghijk] by]
} -result {{one two} 0 {CHATMAIL GROUP_UNKNOWN} 1 {}}

test chatmail-a-key-taken-from-a-forged-mail-speaks-for-nobody {
    bob is known; a mail in his name signed by another key replaces it for mail (<KeyChanged>), and that key's next mail changes no group of his and states none; accepted by the user it does
} {*}$::mf::common -body {
    ::cs::hello
    ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] abcdefghijk Team {ann@example.net} {text hi}]
    set eve [::tacky::openpgp keygen Bob bob@example.org]
    set hdr [::tacky::xmpp::chatmail::autocrypt header bob@example.org [dict get $eve public]]
    foreach t {1 2} {
        ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [dict get $eve secret] abcdefghijk Team {ann@example.net ghost@evil.example} \
            [dict create text $t autocrypt $hdr member_added ghost@evil.example]]
    }
    set out [list [::cs::members c abcdefghijk] [expr {[dict get [c chatmail contact -jid [::cs::bob]] fpr] eq [dict get $eve fpr]}]]
    c chatmail accept_key -jid [::cs::bob] -fpr [dict get $eve fpr]
    ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [dict get $eve secret] abcdefghijk Team {ann@example.net dave@example.com} \
        [dict create text 3 autocrypt $hdr member_added dave@example.com]]
    lappend out [::cs::members c abcdefghijk]
} -result {{ann@example.net bob@example.org} 1 {ann@example.net bob@example.org dave@example.com}}

test chatmail-the-inviters-list-is-the-list {
    a group seeded before our join, with a ghost in it, by a mail in the inviter's name: when the join by the invite ends, the list is what the inviter signed
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set eve [::tacky::openpgp keygen Ann ann@example.net]
    set room [c chatmail create_group -name Team]
    ::mf::pump
    set gid [c chatmail GidOf $room]
    set code [dict get [c chatmail invite -room $room] code]
    ::mf::firstWord e c "hello"
    ::cs::feed e [::cs::groupMail e [::cs::ann] ann@example.net [dict get $eve secret] $gid Team {bob@example.org ghost@evil.example} \
        [dict create text seeded autocrypt [::tacky::xmpp::chatmail::autocrypt header ann@example.net [dict get $eve public]]]]
    set before [::cs::members e $gid]
    # Another key than the seeder's: the user agrees.
    e chatmail join -code $code -replace_key 1
    ::mf::pump
    set g [e chatmail Group $gid]
    list $before [dict get $g members] [dict get $g by] [expr {[dict get [e chatmail contact -jid [::cs::ann]] fpr] eq [c ox fingerprint]}]
} -result {{ann@example.net bob@example.org ghost@evil.example} {ann@example.net bob@example.org} {} 1}

test chatmail-a-new-members-first-words {
    carol is added by bob, whose signed mail gossips her key: her first mail ever, in that group, is hers and may add a member there; she is not trusted, her key speaks in no other group, and gossip never takes the place of a key we have
} {*}$::mf::common -body {
    ::cs::hello
    set carol [::tacky::openpgp keygen Carol carol@example.com]
    set eve [::tacky::openpgp keygen Eve eve@evil.example]
    set cj [::mf::contact c carol@example.com]
    set hdr [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $carol public]]
    set say [list apply {{gid more} { ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] $gid T {ann@example.net carol@example.com} $more] }}]
    {*}$say abcdefghijk [dict create text add member_added carol@example.com gossip [list $hdr]]
    {*}$say zzzzzzzzzzz [dict create text "no key said"]
    set out {}
    foreach gid {abcdefghijk zzzzzzzzzzz} {
        ::cs::feed c [::cs::groupMail c $cj carol@example.com [dict get $carol secret] $gid T {ann@example.net bob@example.org dave@example.com} \
            [dict create text "first words" autocrypt $hdr member_added dave@example.com]]
        lappend out [::cs::members c $gid]
    }
    set r [::cs::last c abcdefghijk@delta.example.net?join]
    lappend out [dict get $r body] [dict getdef [c message messagestore RowToDict $r] untrusted_sender 0] \
        [dict get [c chatmail contact -jid $cj] verified]
    # Another key for her, gossiped by bob: hers stays.
    {*}$say abcdefghijk [dict create text again gossip [list [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $eve public]]]]
    lappend out [expr {[dict get [c chatmail contact -jid $cj] fpr] eq [dict get $carol fpr]}]
} -result {{ann@example.net bob@example.org carol@example.com dave@example.com} {ann@example.net bob@example.org carol@example.com} {first words} 1 0 1}

test chatmail-an-old-mail-puts-no-earlier-key-of-a-member-back {
    bob's mails to a group say carol's key: a newer mail replaces an older one's, an older mail read after it does not; one of the same time does; and a group kept before the dates were holds its keys as its newest mail's
} {*}$::mf::common -body {
    ::cs::hello
    set gid abcdefghijk
    set now [clock seconds]
    set fprs {}
    foreach n {1 2 3} {
        set k [::tacky::openpgp keygen Carol carol@example.com]
        dict set fprs $n [string toupper [dict get $k fpr]]
        dict set hdrs $n [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $k public]]
    }
    set say [list apply {{gid hdr at more} {
        ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] $gid T {ann@example.net carol@example.com} \
            [dict create text x$at gossip [list $hdr] date $at {*}$more]]
    }} $gid]
    set has [list apply {{gid} { dict getdef [dict getdef [c chatmail Group $gid] keys {}] carol@example.com "" }} $gid]
    set out {}
    foreach {n ago more} {1 100 {member_added carol@example.com} 2 50 {} 1 80 {} 3 50 {} 1 51 {} 2 10 {}} {
        {*}$say [dict get $hdrs $n] [expr {$now - $ago}] $more
        lappend out [lsearch -exact [dict values $fprs] [{*}$has]]
    }
    # A record of before.
    set g [c chatmail Group $gid]
    c chatmail PutGroup $gid [dict remove $g keys_at]
    foreach {n ago} {1 60 3 5} {
        {*}$say [dict get $hdrs $n] [expr {$now - $ago}] {}
        lappend out [lsearch -exact [dict values $fprs] [{*}$has]]
    }
    set out
} -result {0 1 1 2 2 1 1 2}

test chatmail-who-is-no-member-is-not-heard {
    dave writes to the group before the mail that adds him is here: his words wait, and are read once it is; after he was removed, what he writes is a notice in the chat with him, while what he wrote before stays
} {*}$::mf::common -body {
    ::cs::hello
    set room abcdefghijk@delta.example.net?join
    set dave [::tacky::openpgp keygen Dave dave@example.com]
    set hdr [::tacky::xmpp::chatmail::autocrypt header dave@example.com [dict get $dave public]]
    set dj [::mf::contact c dave@example.com]
    set now [clock seconds]
    set bobs [list apply {{more} { ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] abcdefghijk T {ann@example.net} $more] }}]
    set daves [list apply {{key hdr dj text at} { ::cs::feed c [::cs::groupMail c $dj dave@example.com $key abcdefghijk T {ann@example.net bob@example.org} [dict create text $text autocrypt $hdr date $at]] }} [dict get $dave secret] $hdr $dj]
    {*}$bobs [dict create text start date [expr {$now - 100}]]
    {*}$daves early [expr {$now - 50}]
    set out [list [::cs::bodies c $room] [dict get [::cs::last c $dj] unreadable]]
    {*}$bobs [dict create text add member_added dave@example.com date [expr {$now - 60}]]
    lappend out [lsort [::cs::bodies c $room]] [llength [::cs::rows c $dj]]
    {*}$bobs [dict create text removed member_removed dave@example.com date [expr {$now - 20}]]
    {*}$daves late [expr {$now - 10}]
    lappend out [lsort [::cs::bodies c $room]] [dict get [::cs::last c $dj] encryption]
} -result {start waiting {add early start} 0 {add early removed start} unreadable:urn:xmpp:openpgp:0}

test chatmail-the-list-as-todays-core-states-it {
    Chat-Group-Member-Timestamps and Chat-Group-Member-Fpr with To and Chat-Group-Past-Members: who was added and removed when is merged by the times, not by which mail came last, and the keys named are the members' in that group
} {*}$::mf::common -body {
    ::cs::hello
    set carol [::tacky::openpgp keygen Carol carol@example.com]
    set now [clock seconds]
    set f [string repeat 0 40]
    set state [list apply {{text at to past stamps fprs} {
        ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] abcdefghijk T $to [dict create text $text date $at] \
            [list {*}[if {[llength $past]} {list [list Chat-Group-Past-Members [join $past ,]]}] \
                [list Chat-Group-Member-Timestamps $stamps] [list Chat-Group-Member-Fpr $fprs]]]
        ::cs::members c abcdefghijk
    }}]
    set a [expr {$now - 1000}]
    set out {}
    lappend out [{*}$state one [expr {$now - 100}] {ann@example.net carol@example.com} {} "$a $a" "$f [dict get $carol fpr]"]
    lappend out [{*}$state two [expr {$now - 50}] {ann@example.net} {carol@example.com} "$a [expr {$now - 60}]" "$f [dict get $carol fpr]"]
    # Written before it knew of the removal, and later on the way.
    lappend out [{*}$state three [expr {$now - 40}] {ann@example.net carol@example.com dave@example.com} {} "$a $a [expr {$now - 45}]" "$f $f $f"]
    lappend out [{*}$state four [expr {$now - 30}] {ann@example.net carol@example.com} {} "$a [expr {$now - 35}]" "$f [dict get $carol fpr]"]
    lappend out [expr {[dict get [c chatmail Group abcdefghijk] keys carol@example.com] eq [dict get $carol fpr]}]
} -result {{ann@example.net bob@example.org carol@example.com} {ann@example.net bob@example.org} {ann@example.net bob@example.org dave@example.com} {ann@example.net bob@example.org carol@example.com dave@example.com} 1}

test chatmail-words-signed-for-somebody-else {
    what bob signed for carol, encrypted anew to ann: with his signature naming its recipients or not, it is shown untrusted with no signer, teaches no key and moves no group; ann's own mail to carol handed into the chat with bob is a notice
} {*}$::mf::common -body {
    ::cs::hello
    ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] abcdefghijk T {ann@example.net} {text start}]
    ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] abcdefghijk T {carol@example.com} \
        [dict create text "to carol" member_added eve@evil.example]]
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org {text "for carol" to carol@example.com} [e ox secret]]
    set r [::cs::last c [::cs::bob]]
    set out [list [::cs::members c abcdefghijk] [dict get $r body] [dict get $r sender_fp] [dict getdef [c message messagestore RowToDict $r] untrusted_sender 0]]
    set s [::cs::mail c ann@example.net/tablet ann@example.net {text "mine to carol" to carol@example.com} [c ox secret]]
    dict set s attrs to [::cs::bob]
    ::cs::feed c [j message -from ann@example.net -to ann@example.net/phone { j sent -ns urn:xmpp:carbons:2 {
        j forwarded -ns urn:xmpp:forward:0 { j #as-is [dict replace $s ns jabber:client] } } }]
    lappend out [dict get [::cs::last c [::cs::bob]] encryption]
} -result {{ann@example.net bob@example.org} {for carol} {} 1 unreadable:urn:xmpp:openpgp:0}

test chatmail-its-key-is-not-an-announcement-of-openpgp {
    Delta Chat on and openpgp_enabled off: disco#info names Delta Chat and neither XEP-0373 nor XEP-0374; openpgp_enabled turned on it names both, off again none, the module and its key there throughout
} {*}$::mf::common -body {
    ::cs::hello
    set out {}
    set look {{} { list [expr {$::cs::NS in [dict get [c caps own] features]}] \
        [lsearch -all -inline -regexp [dict get [c caps own] features] {^urn:xmpp:openpgp:(im:)?0$}] [c has ox] [expr {[c ox public] ne ""}] }}
    lappend out [apply $look]
    foreach on {1 0} {
        c setting set -key openpgp_enabled -value $on
        ::mf::pump
        lappend out [apply $look]
    }
    set out
} -result {{1 {} 1 1} {1 {urn:xmpp:openpgp:0 urn:xmpp:openpgp:im:0} 1 1} {1 {} 1 1}}

# ---- strangers ----------------------------------------------------------------------

test chatmail-strangers {
    with messages_from_strangers off a stranger's mail is dropped, clear or encrypted, and teaches no key; one who answers our invite gets through SecureJoin and is no stranger after it
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c setting set -key messages_from_strangers -value 0
    ::mf::firstWord e c "you do not know me"
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text "nor me" \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]] [e ox secret]]
    set out [list [::cs::bodies c [::cs::bob]] [c chatmail Get peer/bob@example.org]]
    set code [::mf::classic [dict get [c chatmail invite] code]]
    # With an invite open, a stranger's mail that is no step is still none of ours.
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text "still not"] [e ox secret]]
    lappend out [::cs::bodies c [::cs::bob]]
    # Bob has a chat with ann already (his first word) and no key of hers:
    # the code is his to take by his own word.
    e chatmail join -code $code -replace_key 1
    ::mf::pump
    e message send -chat [::cs::ann] -body "now you do"
    ::mf::pump
    lappend out [dict get [c chatmail contact -jid [::cs::bob]] verified] [::cs::bodies c [::cs::bob]]
} -result {{} {} {} 1 {{now you do}}}

# ---- a mail that cannot be opened yet ---------------------------------------------

test chatmail-a-mail-before-the-key-opens-when-the-key-comes {
    encrypted mails that came before this device had the account's key, live and from the archive, are placeholders (`waiting`) and read as messages once the key is here, in their places; an edit among them is applied and is no row
} {*}$::mf::common -body {
    ::cs::hello
    set key [c ox secret]
    set saved [set [info object namespace c.ox]::Key]
    set a [::cs::mail c [::cs::bob] bob@example.org [dict create text one msgid Mr.waitwaitwait1@example.org] [e ox secret]]
    set b [::cs::mail c [::cs::bob] bob@example.org [dict create text two msgid Mr.waitwaitwait2@example.org] [e ox secret]]
    set ed [::cs::mail c [::cs::bob] bob@example.org [dict create text "one, changed" edit_of Mr.waitwaitwait1@example.org \
        in_reply_to Mr.waitwaitwait1@example.org msgid Mr.waitwaitwait3@example.org] [e ox secret]]
    set [info object namespace c.ox]::Key {}
    c ox Emit
    ::cs::feed c $a
    ::cs::archive c [::cs::bob] $b arch-w2 2026-12-24T01:00:00Z
    ::cs::feed c $ed
    set wait [lmap r [::cs::rows c [::cs::bob]] { if {[dict get $r unreadable] eq ""} continue; dict get $r unreadable }]
    set shown [dict get [lindex [c message messagestore get ids [::cs::bob] [list [dict get [::cs::last c [::cs::bob]] timestamp]]] 0] encryption]
    set [info object namespace c.ox]::Key $saved
    c ox Emit
    ::mf::pump
    list $wait $shown [lsort [lmap r [::cs::rows c [::cs::bob]] { if {[dict get $r own_id] ne "" || [dict get $r body] eq "hello ann"} continue; list [dict get $r body] [dict get $r encryption] [dict get $r unreadable] }]]
} -result {{waiting waiting waiting} unreadable:urn:xmpp:openpgp:0 {{two openpgp {}} {{one, changed} openpgp {}}}}

test chatmail-a-ciphertext-that-did-not-come-is-asked-again {
    a live mail by url whose server refuses it is a placeholder, and reads as a message after the next sign-in; one the server no longer has stays the notice and is not asked again
} {*}$::mf::common -body {
    ::cs::hello
    set had [lmap r [::cs::rows c [::cs::bob]] { dict get $r id }]
    set u1 https://upload.example.org/get/71/a.pgp
    set u2 https://upload.example.org/get/72/b.pgp
    set ::mf::Status($u1) 403
    set s1 [::cs::mail c [::cs::bob] bob@example.org [dict create text "late"] [e ox secret] -url $u1]
    set ct $::cs::Ct
    ::cs::feed c $s1
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text "gone"] [e ox secret] -url $u2]
    # The two mails' rows by their ids, not by their place: one that opens
    # moves to the Date its sender signed, a whole second, which may be the
    # one our own message was sent in (message.tcl CarrierAt).
    set ids {}
    set first [lmap r [::cs::rows c [::cs::bob]] {
        if {[dict get $r id] in $had} continue
        lappend ids [dict get $r id]
        dict get $r unreadable
    }]
    unset ::mf::Status($u1)
    set ::mf::Blobs($u1) $ct
    set ::_emitted {}
    c chatmail OnDown
    c chatmail OnReady
    ::mf::pump
    set asked [lmap e [::mf::events file <Transfer>] { file tail [dict get $e -url] }]
    list $first $asked [lmap id $ids {
        foreach r [::cs::rows c [::cs::bob]] { if {[dict get $r id] eq $id} break }
        list [dict get $r body] [dict get $r encryption]
    }]
} -result {{waiting {}} a.pgp {{late openpgp} {{Encrypted message (Delta Chat)} unreadable:urn:xmpp:openpgp:0}}}

test chatmail-a-placeholder-is-asked-for-ever-more-rarely {
    a mail whose url never answers is fetched anew at the first sign-ins, then no more than its gaps allow, and is the notice for good after the bound; two that name the same url while it is fetched are one fetch, and each opens once; one that opens leaves no count behind
} {*}$::mf::common -body {
    ::cs::hello
    c chatmail OnReady
    ::mf::pump
    set u https://upload.example.org/get/91/a.pgp
    set ::mf::Status($u) 403
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text late] [e ox secret] -url $u]
    set ct $::cs::Ct
    set again [list apply {{} {
        set ::_emitted {}
        c chatmail RetryWaiting
        c chatmail RetryWaiting
        ::mf::pump
        llength [::mf::events file <Transfer>]
    }}]
    set out {}
    lappend out [lmap _ {1 2 3 4 5 6 7} { {*}$again }]
    set k [lindex [c chatmail Keys late/*] 0]
    set back [list apply {{k s} {
        set l [c chatmail Get $k]
        c chatmail Put $k [dict replace $l at [expr {[dict get $l at] - $s}]]
    }} $k]
    {*}$back 3601
    lappend out [lmap _ {1 2} { {*}$again }]
    {*}$back 3601
    lappend out [{*}$again]
    {*}$back 3601
    lappend out [{*}$again] [dict get [c chatmail Get $k] n]
    # Another key of ours: from the start.
    c chatmail Put $k [dict replace [c chatmail Get $k] fpr AA]
    lappend out [{*}$again] [dict get [c chatmail Get $k] n]
    c chatmail Put $k [dict replace [c chatmail Get $k] n 24 at 0]
    lappend out [{*}$again] [dict get [::cs::last c [::cs::bob]] unreadable] [c chatmail Keys late/*]
    set v https://upload.example.org/get/92/a.pgp
    set ::mf::Status($v) 403
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text fine] [e ox secret] -url $v]
    set ct $::cs::Ct
    {*}$again
    unset ::mf::Status($v)
    set ::mf::Blobs($v) $ct
    lappend out [{*}$again] [dict get [::cs::last c [::cs::bob]] body] [c chatmail Keys late/*]
} -result {{1 1 1 1 1 0 0} {1 0} 0 1 7 1 1 0 {} {} 1 fine {}}

test chatmail-older-placeholders-have-their-turn {
    of more placeholders than one time reads, the newest are read each time and the older ones in turn
} -setup {
    set was $::tacky::xmpp::client::chatmail::RETRY_MAX
    set ::tacky::xmpp::client::chatmail::RETRY_MAX 4
    eval [dict get $::mf::common -setup]
} -cleanup {
    eval [dict get $::mf::common -cleanup]
    set ::tacky::xmpp::client::chatmail::RETRY_MAX $was
} -body {
    ::cs::hello
    c chatmail OnReady
    ::mf::pump
    for {set i 1} {$i <= 9} {incr i} {
        set ::mf::Status(https://upload.example.org/get/$i/a.pgp) 403
        ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text x$i] [e ox secret] -url https://upload.example.org/get/$i/a.pgp]
    }
    lmap _ {1 2 3 4 5} {
        c chatmail RetryWaiting
        set ::_emitted {}
        ::mf::pump
        lsort [lmap e [::mf::events file <Transfer>] { lindex [split [dict get $e -url] /] 4 }]
    }
} -result {{6 7 8 9} {4 5 8 9} {2 3 8 9} {1 8 9} {6 7 8 9}}

test chatmail-many-groups-of-one-contact-shut-out-no-other {
    past the bound a new group takes the place of the least lately heard one we never wrote to or are not in; one we wrote to stays, and is the only one that can refuse a new one
} -setup {
    set was $::tacky::xmpp::client::chatmail::GROUPS_MAX
    set ::tacky::xmpp::client::chatmail::GROUPS_MAX 4
    eval [dict get $::mf::common -setup]
} -cleanup {
    eval [dict get $::mf::common -cleanup]
    set ::tacky::xmpp::client::chatmail::GROUPS_MAX $was
} -body {
    ::cs::hello
    set now [clock seconds]
    set says [list apply {{now gid ago} {
        ::cs::feed c [::cs::groupMail c [::cs::bob] bob@example.org [e ox secret] $gid T$gid {ann@example.net} [dict create text x date [expr {$now - $ago}]]]
        lmap k [c chatmail Keys group/*] { dict get [c chatmail Get $k] name }
    }} $now]
    {*}$says groupgroup1 900
    c message send -chat groupgroup1@delta.example.net?join -body "ours"
    ::mf::pump
    {*}$says groupgroup2 600
    {*}$says groupgroup3 700
    set out [list [{*}$says groupgroup4 500]]
    lappend out [{*}$says groupgroup5 400] [{*}$says groupgroup6 300]
    foreach n {4 5 6} { c message send -chat groupgroup$n@delta.example.net?join -body "ours" }
    ::mf::pump
    lappend out [{*}$says groupgroup7 200]
} -result {{Tgroupgroup1 Tgroupgroup2 Tgroupgroup3 Tgroupgroup4} {Tgroupgroup1 Tgroupgroup2 Tgroupgroup4 Tgroupgroup5} {Tgroupgroup1 Tgroupgroup4 Tgroupgroup5 Tgroupgroup6} {Tgroupgroup1 Tgroupgroup4 Tgroupgroup5 Tgroupgroup6}}

test chatmail-a-receipt-is-kept-till-it-is-written {
    the first who asks for a receipt under a Message-ID is told, not who asks under it later; read again before the receipt left it is one receipt, and one that was in the line when the module went away leaves at the next read
} {*}$::mf::common -body {
    ::cs::hello
    c chatmail SavePeer carol@example.com [dict replace [c chatmail Peer carol@example.com] \
        public_key [dict get [::tacky::openpgp keygen Carol carol@example.com] public]]
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text x request_mdn 1] [e ox secret]]
    set row [::cs::last c [::cs::bob]]
    set id [dict get $row origin_id]
    c chatmail AskedReceipt $id carol@example.com
    set out [list [c chatmail Get mdn/$id]]
    set n [llength [::mf::mails c]]
    c chatmail Displayed [::cs::bob] [dict get $row timestamp]
    c chatmail Displayed [::cs::bob] [dict get $row timestamp]
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    c chatmail OnReady
    ::mf::pump
    lappend out [expr {[llength [::mf::mails c]] - $n}]
    c chatmail Displayed [::cs::bob] [dict get $row timestamp]
    c chatmail Displayed [::cs::bob] [dict get $row timestamp]
    ::mf::pump
    c chatmail Displayed [::cs::bob] [dict get $row timestamp]
    ::mf::pump
    lappend out [expr {[llength [::mf::mails c]] - $n}] [c chatmail Keys mdn/*]
} -result {bob@example.org 0 1 {}}

test chatmail-a-fetch-is-given-up-by-its-kind-of-failure {
    a ciphertext whose host answers 404 or 410, or that is over its size, is the notice for good; one that failed for any other reason waits, whatever words of the host's name are in it
} {*}$::mf::common -body {
    ::cs::hello
    set n 0
    lmap why {"status 404" "status 410" "too large"
            "connecting to upload.hannover.example:443: Connection refused" "resolving status404.exceed.example: no address"
            "TLS with toolarge.example:443: closed" "response head too large" "status 500" timeout} {
        set u https://upload.example.org/get/8[incr n]/a.pgp
        set s [::cs::mail c [::cs::bob] bob@example.org [dict create text x$n] [e ox secret] -url $u]
        set ::cs::Why $why
        rename ::mf::owner ::mf::owner_was
        proc ::mf::owner {args} {
            if {[lrange $args 0 1] eq "http DownloadSealed"} { error $::cs::Why }
            ::mf::owner_was {*}$args
        }
        try { ::cs::feed c $s } finally { rename ::mf::owner {}; rename ::mf::owner_was ::mf::owner }
        dict get [::cs::last c [::cs::bob]] unreadable
    }
} -result {{} {} {} waiting waiting waiting waiting waiting waiting}

test chatmail-a-live-mail-on-its-way-survives-the-process {
    a live mail whose ciphertext is still fetched when the client goes is read by the next one: kept until it is here
} {*}$::mf::common -body {
    ::cs::hello
    set u https://upload.example.org/get/73/a.pgp
    set s [::cs::mail c [::cs::bob] bob@example.org [dict create text "kept"] [e ox secret] -url $u]
    c conn feed $s
    # The client goes before the answer.
    c setting set -key chatmail_enabled -value 0
    set before [::cs::bodies c [::cs::bob]]
    set ::mf::Blobs($u) $::cs::Ct
    c setting set -key chatmail_enabled -value 1
    c chatmail OnReady
    ::mf::pump
    list $before [::cs::bodies c [::cs::bob]] [c chatmail Keys wait/*]
} -result {{{hello ann} {hi bob}} {{hello ann} {hi bob} kept} {}}

test chatmail-a-mail-that-ends-the-process-is-given-up {
    a large mail at which the process ended is opened again at the next sign-in, and once it did so three times it is the notice and not read any more; one that opens leaves no count
} {*}$::mf::common -body {
    ::cs::hello
    set was $::tacky::xmpp::client::chatmail::LARGE
    set ::tacky::xmpp::client::chatmail::LARGE 100
    set out {}
    try {
        foreach {n ended} {1 0 2 2 3 3} {
            set u https://upload.example.org/get/9$n/a.pgp
            set s [::cs::mail c [::cs::bob] bob@example.org [dict create text "large $n"] [e ox secret] -url $u]
            set ::mf::Blobs($u) $::cs::Ct
            # What the processes that ended here have left behind.
            if {$ended} { c chatmail Put try/[xsearch $s -get @id] $ended }
            ::cs::feed c $s
            lappend out [dict get [::cs::last c [::cs::bob]] body] [llength [c chatmail Keys try/*]] [llength [c chatmail Keys wait/*]]
        }
    } finally { set ::tacky::xmpp::client::chatmail::LARGE $was }
    set out
} -result {{large 1} 0 0 {large 2} 0 0 {Encrypted message (Delta Chat)} 0 0}

test chatmail-a-stranger-with-an-invite-open-sends-small-mails {
    with strangers off and an invite of ours open a stranger's mail is opened for the step it may be; one over STEP_MAX is not even parsed, and a contact's of that size is
} {*}$::mf::common -body {
    ::cs::hello
    c setting set -key messages_from_strangers -value 0
    c chatmail invite
    set carol [::tacky::openpgp keygen X carol@example.com]
    set trace {::tacky::xmpp::chatmail::read enter {apply {args { incr ::cs::Parsed }}}}
    trace add execution {*}$trace
    set out {}
    set was $::tacky::xmpp::client::chatmail::STEP_MAX
    set ::tacky::xmpp::client::chatmail::STEP_MAX 50000
    foreach text [list small [string repeat ab 50000]] {
        set ::cs::Parsed 0
        ::cs::feed c [::cs::mail c [::mf::contact c carol@example.com] carol@example.com [dict create text $text] [dict get $carol secret]]
        lappend out $::cs::Parsed
    }
    set ::cs::Parsed 0
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text $text] [e ox secret]]
    lappend out $::cs::Parsed
    set ::tacky::xmpp::client::chatmail::STEP_MAX $was
    trace remove execution {*}$trace
    set out
} -result {1 0 1}

test chatmail-a-mail-with-no-ciphertext-is-a-notice {
    an <encrypted size/> with neither url nor content (the gateway could not hand it on) is kept as the notice, not lost
} {*}$::mf::common -body {
    ::cs::hello
    ::cs::feed c [j message -type chat -from [::cs::bob] -to ann@example.net -id Mr.lostlostlost1@example.org {
        j mail -ns $::cs::NS -id Mr.lostlostlost1@example.org -from bob@example.org { j encrypted -size 100000 }
        j body -body "Encrypted message from Delta Chat"
    }]
    dict get [::cs::last c [::cs::bob]] encryption
} -result unreadable:urn:xmpp:openpgp:0

# ---- one hostile mail ---------------------------------------------------------------

test chatmail-a-bomb-is-a-notice {
    a small ciphertext that opens to 40 MiB, a mail of thousands of parts, one nested deep and one of tens of thousands of recipients are each the notice, and hold the client no longer than it takes to refuse them
} {*}$::mf::common -body {
    ::cs::hello
    set H "From: bob@example.org\r\nTo: ann@example.net\r\nMessage-ID: <%s>\r\nContent-Type: "
    set deep x
    for {set i 0} {$i < 20} {incr i} { set deep "Content-Type: multipart/mixed; boundary=d$i\r\n\r\n--d$i\r\n$deep\r\n--d$i--\r\n" }
    set at [clock milliseconds]
    set out {}
    foreach {name m} [list \
            zeros "text/plain\r\n\r\n[string repeat 0 [expr {40 * 1024 * 1024}]]" \
            parts "multipart/mixed; boundary=b\r\n\r\n[string repeat "--b\r\n\r\nx\r\n" 5000]--b--" \
            deep "multipart/mixed; boundary=b\r\n\r\n--b\r\n$deep\r\n--b--" \
            many "text/plain\r\nCc: x\r\nReferences: <a@b>\r\n\r\nx"] {
        set id Mr.bomb${name}bomb1@example.org
        set plain [format $H $id]$m
        if {$name eq "many"} { set plain [string map [list "To: ann@example.net" "To: [string repeat "a@b.c," 40000]"] $plain] }
        set ct [::tacky::openpgp encrypt $plain -to [list [c ox public]] -sign [e ox secret] -compress 1]
        c conn feed [j message -type chat -from [::cs::bob] -to ann@example.net -id $id {
            j mail -ns $::cs::NS -id $id -from bob@example.org { j encrypted -body [binary encode base64 $ct] }
        }]
        ::mf::pump
        lappend out [dict get [::cs::last c [::cs::bob]] encryption]
    }
    list [lsort -unique $out] [expr {[clock milliseconds] - $at < 20000}] [llength [c chatmail Group x]]
} -result {unreadable:urn:xmpp:openpgp:0 1 0}

test chatmail-what-strangers-can-make-us-keep-is-bounded {
    peers known by a header alone, groups, a group's members and receipts asked for: the oldest go or the new are not kept; a verified contact stays
} -setup {
    set saved {}
    foreach {v n} {PEERS_MAX 150 GROUPS_MAX 3 MEMBERS_MAX 4 MDNS_MAX 101} {
        lappend saved $v [set ::tacky::xmpp::client::chatmail::$v]
        set ::tacky::xmpp::client::chatmail::$v $n
    }
    eval [dict get $::mf::common -setup]
} -cleanup {
    eval [dict get $::mf::common -cleanup]
    foreach {v n} $saved { set ::tacky::xmpp::client::chatmail::$v $n }
} -body {
    ::mf::up
    ::mf::keys
    e chatmail join -code [::mf::classic [dict get [c chatmail invite] code]]
    ::mf::pump
    set st [dict merge [c chatmail Peer nobody@x.org]]
    for {set i 0} {$i < 300} {incr i} { c chatmail SavePeer s$i@x.org [dict replace $st last_seen $i] }
    set peers [llength [c chatmail Keys peer/*]]
    for {set i 0} {$i < 8} {incr i} {
        ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text x request_mdn 1 \
            group [dict create id groupgroup$i-- name G$i]] [e ox secret]]
    }
    set gid [string range [lindex [c chatmail Keys group/*] 0] 6 end]
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text x member_added z@x.org \
        to {ann@example.net a1@x.org a2@x.org a3@x.org a4@x.org} group [dict create id $gid name G]] [e ox secret]]
    for {set i 0} {$i < 300} {incr i} { c chatmail AskedReceipt m$i@x bob@example.org }
    list [expr {$peers <= 151}] [dict get [c chatmail contact -jid [::cs::bob]] verified] [llength [c chatmail Keys group/*]] \
        [llength [dict get [c chatmail Group $gid] members]] [expr {[llength [c chatmail Keys mdn/*]] <= 102}]
} -result {1 1 3 2 1}

test chatmail-what-xml-cannot-say-is-left-out {
    controls and non-characters in a mail's text, its sender's name, a file's name and a group's: the row is there without them
} {*}$::mf::common -body {
    ::cs::hello
    set bad "a\x00b\x01c\uFFFEd"
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text $bad from [dict create name $bad addr bob@example.org] \
        files [list [dict create name x\uFFFFy.txt mime text/plain data x]]] [e ox secret]]
    set r [::cs::last c [::cs::bob]]
    list [dict get $r body] [dict get [lindex [dict get $r attachments] 0] name] [dict get [c chatmail Peer bob@example.org] name]
} -result {abcd xy.txt abcd}

test chatmail-what-nobody-signed-does-nothing {
    an unsigned mail (anyone has our public key) with a reaction, a receipt, a retraction or an edit of a message changes none; bob's own retraction of two of his messages takes both
} {*}$::mf::common -body {
    ::cs::hello
    foreach n {1 2 3} {
        ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text t$n msgid Mr.threethree$n@example.org] [e ox secret]]
    }
    set mine [dict get [lindex [::cs::rows c [::cs::bob]] 1] own_id]
    set before [llength [::cs::rows c [::cs::bob]]]
    foreach o [list [list reaction 👍 in_reply_to $mine] [list mdn_for $mine] [list delete_of Mr.threethree1@example.org] \
            [list edit_of Mr.threethree1@example.org text forged in_reply_to Mr.threethree1@example.org]] {
        ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org $o ""]
    }
    set own [c message messagestore rowByOwnId [::cs::bob] $mine]
    set t1 [c message messagestore rowByTarget [::cs::bob] Mr.threethree1@example.org]
    set out [list [dict get $own remote_status] [dict getdef [c message messagestore RowToDict $own] reactions {}] [dict get $t1 body] [dict get $t1 retracted]]
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org {delete_of {Mr.threethree1@example.org Mr.threethree3@example.org}} [e ox secret]]
    list {*}$out [lmap n {1 2 3} { dict get [c message messagestore rowByTarget [::cs::bob] Mr.threethree$n@example.org] retracted }]
} -result {delivered {} t1 0 {1 0 1}}

test chatmail-clear-words-on-encrypted-messages {
    a clear <displayed/>, <reactions/> and a clear timer from the contact's JID, live and from the archive, do nothing in an encrypted chat; the gateway's delivery receipt still counts
} {*}$::mf::common -body {
    ::cs::hello
    set chat [::cs::bob]
    set own [::cs::last c $chat]
    set id [dict get $own origin_id]
    set mk [list apply {{id n kids} { j message -type chat -from [::cs::bob]/gw -to ann@example.net -id clear$n { foreach k $kids { j #as-is $k } } }}]
    set n 0
    foreach kids [list [list [j displayed -ns urn:xmpp:chat-markers:0 -id $id]] \
            [list [j reactions -ns urn:xmpp:reactions:0 -id $id { j reaction -body 👍 }]] \
            [list [j ephemeral -ns urn:xmpp:ephemeral:0 -timer 60] [j body -body "clear words"]]] {
        ::cs::feed c [{*}$mk $id [incr n] $kids]
        ::cs::archive c $chat [{*}$mk $id [incr n] $kids] ac$n 2026-12-24T00:00:0${n}Z
    }
    set row [c message messagestore rowByOwnId $chat [dict get $own own_id]]
    list [dict get $row remote_status] [dict size [c message messagestore reactionsForMessage $chat [dict get $row timestamp]]] \
        [c ephemeral timerOf $chat] [expr {"clear words" in [::cs::bodies c $chat]}]
} -result {delivered 0 0 1}

test chatmail-an-old-correction-takes-nothing-back {
    two corrections of a message, the older by its signed Date arriving last, or again after a restart: the newer stays
} {*}$::mf::common -body {
    ::cs::hello
    set now [clock seconds]
    set id Mr.editededited1@example.org
    set say [list apply {{text at more} { ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict merge [dict create text $text date $at] $more] [e ox secret]] }}]
    {*}$say first [expr {$now - 100}] [dict create msgid $id]
    {*}$say newest [expr {$now - 10}] [dict create edit_of $id in_reply_to $id]
    {*}$say older [expr {$now - 50}] [dict create edit_of $id in_reply_to $id]
    set out [dict get [c message messagestore rowByTarget [::cs::bob] $id] body]
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    {*}$say "older again" [expr {$now - 50}] [dict create edit_of $id in_reply_to $id]
    list $out [dict get [c message messagestore rowByTarget [::cs::bob] $id] body]
} -result {newest newest}

test chatmail-a-text-that-reads-as-a-number {
    a message 0x10 and a group of that name: the text and the subject stay as written
} {*}$::mf::common -body {
    ::cs::hello
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org {text "0x10"} [e ox secret]]
    set c [::tacky::xmpp::chatmail compose {from {name 007 addr bob@example.org} to ann@example.net msgid Mr.subjectsubj1@example.org text x
        group {id abcdefghijk name 0x10}}]
    list [dict get [::cs::last c [::cs::bob]] body] [dict get [::tacky::xmpp::chatmail::read [dict get $c message]] subject]
} -result {0x10 0x10}

# ---- order, receipts, forwards, groups ------------------------------------------------

test chatmail-mails-leave-in-the-order-they-were-written {
    a big file and a text right after it: the text waits for the file's upload; an album is a mail each, its caption on the last
} {*}$::mf::common -body {
    ::cs::hello
    set big [makeFile "" big.jpg]
    set f [open $big wb]; puts -nonewline $f [string repeat [::tacky::crypto::random 50000] 3]; close $f
    c message send_file -chat [::cs::bob] -path $big -name big.jpg -mime image/jpeg
    c message send -chat [::cs::bob] -body "after"
    c message send_album -chat [::cs::bob] -files [list [dict create path $big name 1.jpg] [dict create path $big name 2.jpg]] -caption "two"
    ::mf::pump
    list [lmap m [lrange [::cs::written c] end-3 end] { expr {[xsearch $m mail encrypted -get @url] ne "" ? "url" : "inline"} }] \
        [lsort [lmap r [lrange [::cs::rows e [::cs::ann]] end-3 end] {
            list [dict get $r body] [lmap a [dict get $r attachments] { dict get $a name }]
        }]]
} -result {{url inline url url} {{after {}} {two 2.jpg} {{} 1.jpg} {{} big.jpg}}}

test chatmail-a-read-answers-every-mail-that-asked {
    three mails read at once: one receipt mail naming the three, encrypted; ann's rows are read; no XEP-0333 marker goes
} {*}$::mf::common -body {
    ::cs::hello
    foreach t {one two three} { c message send -chat [::cs::bob] -body $t }
    ::mf::pump
    set n [llength [::cs::written e]]
    set ::mf::Dropped {}
    e message mark_displayed -chat [::cs::ann] -id [row_id_of e [::cs::ann] [dict get [::cs::last e [::cs::ann]] timestamp]]
    ::mf::pump
    set new [lrange [::cs::written e] $n end]
    set d [::tacky::xmpp::chatmail decrypt [binary decode base64 [xsearch [lindex $new 0] mail encrypted -get body]] [c ox secret] -sender bob@example.org]
    e message mark_displayed -chat [::cs::ann] -id [row_id_of e [::cs::ann] [dict get [::cs::last e [::cs::ann]] timestamp]]
    ::mf::pump
    list [llength $new] [llength [dict get $d read mdn_for]] [expr {[llength [::cs::written e]] - $n}] $::mf::Dropped \
        [lmap r [::cs::rows c [::cs::bob]] { if {[dict get $r own_id] eq ""} continue; dict get $r remote_status }]
} -result {1 4 1 {} {read read read read}}

test chatmail-a-groups-receipt {
    bob reads ann's message in a group: his receipt goes to her alone and names no group; it is a reader of the message in the group's chat, and nothing in the one with him
} {*}$::mf::common -body {
    ::cs::hello
    set room [c chatmail create_group -name Team -members [list [::cs::bob]]]
    ::mf::pump
    c message send -chat $room?join -body "for the team"
    ::mf::pump
    set gid [c chatmail GidOf $room]
    set theirs [e chatmail RoomJid $gid]?join
    set n [llength [::cs::written e]]
    e message mark_displayed -chat $theirs -id [row_id_of e $theirs [dict get [::cs::last e $theirs] timestamp]]
    ::mf::pump
    set m [lindex [::cs::written e] end]
    set row [::cs::last c $room?join]
    list [dict get [::cs::last e $theirs] body] [expr {[llength [::cs::written e]] - $n}] [xsearch $m mail to -gather body] [xsearch $m -get @type] \
        [lmap r [c message readers -chat $room?join -id [row_id_of c $room?join [dict get $row timestamp]]] { dict get $r nick }] \
        [::cs::bodies c [::cs::bob]]
} -result {{for the team} 1 ann@example.net chat bob@example.org {{hello ann} {hi bob}}}

test chatmail-forwards-in-and-out {
    a text of another chat forwarded into a mail chat goes as Delta Chat's forward, encrypted, naming nobody; a file of a mail chat goes on to another mail chat as its bytes; a mail chat's words go out to another chat
} {*}$::mf::common -body {
    ::cs::hello
    c message messagestore store [list [dict create timestamp 1700000000000000 chat_jid juliet@example.net from_jid juliet@example.net \
        body "psst" server_id s1 own_id "" origin_id o1 encryption "" server_status ""]]
    c message forward -chat juliet@example.net -id [row_id_of c juliet@example.net 1700000000000000] -to [::cs::bob]
    ::mf::pump
    set plain [dict get [::tacky::openpgp decrypt [binary decode base64 [xsearch [lindex [::cs::written c] end] mail encrypted -get body]] -key [e ox secret]] plain]
    set out [list [dict get [::cs::last e [::cs::ann]] body] [expr {[xsearch [lindex [::cs::written c] end] mail encrypted] ne ""}] \
        [string match *juliet* $plain]]
    set f [makeFile "the bytes" note.txt]
    e message send_file -chat [::cs::ann] -path $f -name note.txt -mime text/plain
    ::mf::pump
    set r [::cs::last c [::cs::bob]]
    c message forward -chat [::cs::bob] -id [row_id_of c [::cs::bob] [dict get $r timestamp]] -to [::cs::bob]
    ::mf::pump
    set att [lindex [dict get [::cs::last e [::cs::ann]] attachments] 0]
    set ::got ""
    e file read -url [dict get $att url] -command [list set ::got]
    ::mf::pump
    lappend out [dict get $att name] [string match *bytes* [expr {[catch {dict get $::got data} d] ? $::got : [binary decode base64 $d]}]]
} -result {psst 1 0 note.txt 1}

test chatmail-the-timer-goes-with-the-mail {
    a chat with a XEP-0466 timer: the mail says it (Ephemeral-Timer), and the other side's chat has it
} {*}$::mf::common -body {
    ::cs::hello
    ::cs::feed c [::cs::mail c [::cs::bob] bob@example.org [dict create text "short-lived" ephemeral 3600 \
        date [clock seconds]] [e ox secret]]
    set there [c ephemeral timerOf [::cs::bob]]
    c message send -chat [::cs::bob] -body "so is this"
    ::mf::pump
    list $there [e ephemeral timerOf [::cs::ann]]
} -result {3600 3600}

test chatmail-a-group-we-left-or-were-removed-from {
    a member we have no key of is refused before the group changes; a group we were removed from takes no message; one that names a member's removal goes to them too
} {*}$::mf::common -body {
    ::cs::hello
    set none [::cs::fail { c chatmail create_group -name T -members [list [::mf::contact c nobody@x.org]] }]
    set room [c chatmail create_group -name Team -members [list [::cs::bob]]]
    ::mf::pump
    set gid [c chatmail GidOf $room]
    set add [::cs::fail { c chatmail add_member -room $room -jid [::mf::contact c nobody@x.org] }]
    set mem [lsort [dict get [e chatmail Group $gid] members]]
    c chatmail remove_member -room $room -jid [::cs::bob]
    ::mf::pump
    list $none $add $mem [dict get [e chatmail Group $gid] members] \
        [::cs::fail { e message send -chat [e chatmail RoomJid $gid]?join -body "still here" }]
} -result {{CHATMAIL NO_MEMBER_KEY} {CHATMAIL NO_MEMBER_KEY} {ann@example.net bob@example.org} ann@example.net {CHATMAIL NOT_MEMBER}}

test chatmail-what-the-archive-teaches {
    a group's mails met first in the archive, the newest before the oldest: the members and the name are the newest's, gossiped keys are learnt, and an older name does not come back
} {*}$::mf::common -body {
    ::cs::hello
    set carol [::tacky::openpgp keygen Carol carol@example.com]
    set gossip [list [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $carol public] nopreference]]
    set room abcdefghijk@delta.example.net
    set to {ann@example.net carol@example.com}
    set new [::cs::mail c $room/Bob bob@example.org [dict create text new date 1793000000 to $to gossip $gossip \
        msgid Gr.abcdefghijk.n1@example.org group {id abcdefghijk name New}] [e ox secret] -type groupchat]
    set old [::cs::mail c $room/Bob bob@example.org [dict create text old date 1792000000 to {ann@example.net} \
        msgid Gr.abcdefghijk.o1@example.org group {id abcdefghijk name Old} member_removed carol@example.com] [e ox secret] -type groupchat]
    ::cs::archive c $room?join $new r2 2026-11-01T00:00:02Z
    ::cs::archive c $room?join $old r1 2026-11-01T00:00:01Z
    set g [c chatmail Group abcdefghijk]
    list [dict get $g name] [lsort [dict get $g members]] \
        [dict get [c chatmail contact -jid [::mf::contact c carol@example.com]] source]
} -result {New {ann@example.net bob@example.org carol@example.com} gossip}

::tcltest::cleanupTests
