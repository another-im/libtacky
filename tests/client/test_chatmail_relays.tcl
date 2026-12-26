# One person at several addresses (chatmail core 5b0a5909): the list in the key
# (relays@chatmail.at, src/key.rs:225-247, src/pgp.rs:714-759), mail to all of
# it, mail from any of it, the keyupdate mail that tells of a change
# (src/keyupdate.rs, src/mimefactory.rs:2384-2438), and the group's members by
# their keys. The keys are fixtures/chatmail/relay-keys.txt. On the two accounts
# of chatmail_fixture.tcl.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

set ::mf::common [::mf::makeEnv]

namespace eval ::rl {
    variable NS https://ns.another.im/mail/0
    variable C ::tacky::xmpp::chatmail
    variable A ::tacky::xmpp::chatmail::autocrypt
    variable One dora@one.example
    variable Two dora@two.example
    variable Gid abcdefghijk
    variable Room abcdefghijk@delta.example.net?join
    variable K {}
    set f [open [file join [file dirname [file normalize [info script]]] fixtures chatmail relay-keys.txt]]
    foreach {n b} [read $f] { dict set K $n [binary decode base64 $b] }
    close $f
    proc bob {} { ::mf::contact c bob@example.org }
    proc key {n} { dict get $::rl::K $n }
    proc fpr {} { string toupper [::tacky::openpgp fingerprint [key plain]] }
}
proc ::rl::fail {script} {
    if {[catch {uplevel 1 $script} msg o]} { return [dict get $o -errorcode] }
    return ok
}
proc ::rl::feed {stanza} { c conn feed $stanza; ::mf::pump }
proc ::rl::bodies {addr} {
    lmap r [c message messagestore rows [::mf::contact c $addr]] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        dict get $r body
    }
}
proc ::rl::stanza {from id bytes {dkim pass}} {
    j message -type chat -from [::mf::contact c $from] -to ann@example.net -id $id {
        j mail -ns $::rl::NS -id $id -from $from -chat true {
            j to -body ann@example.net
            j auth -spf pass -dkim $dkim -domain [lindex [split $from @] 1]
            j encrypted -body [binary encode base64 $bytes]
        }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
        j body -body "Encrypted message from Delta Chat"
    }
}
# A mail to client c from the address FROM, signed by SECRET, the certificate
# CERT in it ("" for none).
proc ::rl::mail {from opts {cert two} {secret secret} {dkim pass}} {
    set o [dict merge [dict create from [dict create addr $from] to {ann@example.net} \
        msgid [binary encode hex [::tacky::crypto::random 16]]@localhost] $opts]
    if {$cert ne ""} { dict set o autocrypt [$::rl::A header $from [key $cert]] }
    stanza $from [dict get $o msgid] [::tacky::openpgp encrypt [dict get [$::rl::C compose $o] message] \
        -to [list [c ox public]] -sign [key $secret]] $dkim
}
proc ::rl::says {from text {cert two} {more {}}} { feed [mail $from [dict merge [dict create text $text] $more] $cert] }
# A keyupdate as core writes it (mimefactory.rs:2384-2438): unsigned, a report
# that names no mail, the key in its Autocrypt header.
proc ::rl::keyupdate {from cert} {
    set id [binary encode hex [::tacky::crypto::random 16]]@localhost
    set text [join [list "From: $from" "HP-Outer: From: $from" "Message-ID: <$id>" \
        "Autocrypt: [$::rl::A header $from [key $cert]]" "HP-Outer: Subject: \[...\]" \
        "To: \"hidden-recipients\": ;" "Date: [$::rl::C rfcdate [clock seconds]]" "Subject: Keyupdate" \
        "Content-Type: multipart/report; report-type=disposition-notification; boundary=\"b1\"; protected-headers=\"v1\"; hp=\"cipher\"" "" \
        "--b1" "Content-Type: text/plain" "" "This message updates the sender's encryption key and relay list." \
        "--b1" "Content-Type: message/disposition-notification" "" \
        "Disposition: automatic-action/MDN-sent-automatically; processed" "" "--b1--" ""] \r\n]
    feed [stanza $from $id [::tacky::openpgp encrypt $text -to [list [c ox public]] -compress 0]]
}
proc ::rl::up {} { ::mf::up; ::mf::keys }
# ... and bob, client e, a contact written to.
proc ::rl::known {} {
    up
    ::mf::firstWord e c "hello ann"
    c message send -chat [bob] -body "hi bob"
    ::mf::pump
}
# The addresses client c's next message to ADDR's chat goes to, and the chat.
proc ::rl::goesTo {addr} {
    set n [llength [::mf::mails c]]
    c message send -chat [::mf::contact c $addr] -body "hello"
    ::mf::pump
    set m [lindex [::mf::mails c] $n]
    if {$m eq ""} { return none }
    list [xsearch $m mail to -gather body] [expr {[xsearch $m -get @to] eq [::mf::contact c $addr]}]
}

# ---- the list in the key --------------------------------------------------------------

test relays-read-from-a-key {
    the list its holder signed, five addresses at most, each once, what is no address left out (pgp.rs:723-747), and when; a list whose signature does not verify is none, a key without a list has none
} -body {
    lmap n {one two many none plain forged} {
        set r [$::rl::A relays [::tacky::openpgp minimal [::rl::key $n]]]
        list [dict get $r addrs] [expr {[dict get $r at] ? ([dict get $r at] - 1796083200) / 86400 : -1}]
    }
} -result {{dora@one.example 0} {{dora@one.example dora@two.example} 9} {{dora@one.example dora@two.example a@r.example b@r.example c@r.example} 11} {{} 13} {{} -1} {{} -1}}

test relays-junk-is-no-list {
    bytes that are no key, or a key cut short, say nothing
} -body {
    set k [::rl::key two]
    lmap b [list "" junk [string range $k 0 40] [string range $k 0 120] \xc2\xff\xff\xff\xff\xff [string repeat \xc2\x00 4000]] {
        dict get [$::rl::A relays $b] addrs
    }
} -result {{} {} {} {} {} {}}

# ---- to all of them, from any of them -----------------------------------------------------

test relays-a-message-goes-to-every-address {
    the mail is for each address of the contact's key, the stanza for the one contact (mimefactory.rs:619-632); a key that lists others only is mailed there; one without a list where it was heard from
} {*}$::mf::common -body {
    ::rl::up
    set out {}
    foreach cert {plain one two many} {
        ::rl::says $::rl::One hi $cert
        lappend out [::rl::goesTo $::rl::One]
    }
    ::rl::says other@somewhere.example hi other
    c chatmail SavePeer other@somewhere.example [dict replace [c chatmail Peer other@somewhere.example] public_key [::rl::key other]]
    c chatmail Put who/[string toupper [::tacky::openpgp fingerprint [::rl::key other]]] other@somewhere.example
    lappend out [::rl::goesTo other@somewhere.example]
} -result {{dora@one.example 1} {dora@one.example 1} {{dora@one.example dora@two.example} 1} {{dora@one.example dora@two.example a@r.example b@r.example c@r.example} 1} {{other@else.example dora@two.example} 1}}

test relays-mail-from-another-address-is-the-same-person {
    dora writes from her second address, signed by the same key, live and from the archive: it is in the chat with her, no second contact comes of it, and the answer goes to that chat; her receipt from there is hers
} {*}$::mf::common -body {
    ::rl::up
    ::rl::says $::rl::One one
    ::rl::says $::rl::Two two
    set s [::rl::mail $::rl::Two {text three}]
    set res [j result -ns urn:xmpp:mam:2 -id a1 {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp 2026-12-24T00:00:01Z
            j #as-is [dict replace $s ns jabber:client]
        }
    }]
    lassign [c message IngestMamBatch [::mf::contact c $::rl::Two] [dict create messages [list $res]]] parsed toStore
    c message messagestore store $toStore
    ::mf::pump
    c message send -chat [::mf::contact c $::rl::One] -body "got them"
    ::mf::pump
    set row [lindex [lmap r [c message messagestore rows [::mf::contact c $::rl::One]] { if {[dict get $r own_id] eq ""} continue; set r }] 0]
    ::rl::feed [::rl::mail $::rl::Two [dict create mdn_for [list [dict get $row own_id]]]]
    list [lsort [::rl::bodies $::rl::One]] [::rl::bodies $::rl::Two] [c chatmail Get peer/$::rl::Two] \
        [dict get [c message messagestore rowByOwnId [::mf::contact c $::rl::One] [dict get $row own_id]] remote_status]
} -result {{{got them} one three two} {} {} read}

test relays-an-address-proves-nobody {
    dora's key lists an address that is somebody else's here: what they sign stays theirs, and what she signs from there is hers; a key somebody only claims in the clear makes them nobody
} {*}$::mf::common -body {
    ::rl::up
    # eve says, unsigned, that dora's key is hers.
    set id Mr.claimclaimclaim1@evil.example
    ::rl::feed [j message -type chat -from [::mf::contact c eve@evil.example] -to ann@example.net -id $id {
        j mail -ns $::rl::NS -id $id -from eve@evil.example {
            j to -body ann@example.net
            j header -name Autocrypt -body [$::rl::A header eve@evil.example [::rl::key two]]
            j auth -spf pass -dkim pass -domain evil.example
        }
        j body -body "hi"
    }]
    set other [::tacky::openpgp keygen Two $::rl::Two]
    set o [dict create from [dict create addr $::rl::Two] to {ann@example.net} text "not dora" msgid x1@localhost \
        autocrypt [$::rl::A header $::rl::Two [dict get $other public]]]
    ::rl::feed [::rl::stanza $::rl::Two x1@localhost [::tacky::openpgp encrypt [dict get [$::rl::C compose $o] message] \
        -to [list [c ox public]] -sign [dict get $other secret]]]
    ::rl::says $::rl::One first
    ::rl::says $::rl::Two "dora from there"
    list [::rl::bodies eve@evil.example] [::rl::bodies $::rl::Two] [::rl::bodies $::rl::One]
} -result {hi {{not dora}} {first {dora from there}}}

test relays-a-contact-on-the-move-is-no-stranger {
    with messages_from_strangers off a contact who writes from an address never heard of gets through by the key, and somebody else does not
} {*}$::mf::common -body {
    ::rl::up
    ::rl::says $::rl::One one
    c message send -chat [::mf::contact c $::rl::One] -body "hello dora"
    ::mf::pump
    c setting set -key messages_from_strangers -value 0
    ::rl::says dora@new.example "moved"
    ::rl::feed [::rl::mail other@else.example {text "let me in"} other other-secret]
    list [::rl::bodies $::rl::One] [::rl::bodies dora@new.example] [::rl::bodies other@else.example] [c chatmail Get peer/other@else.example]
} -result {{one {hello dora} moved} {} {} {}}

test relays-a-key-nobody-proved-moves-no-mail {
    a list counts only in a key that spoke for the address: one from a header in the clear and one gossiped for a member say where nobody lives, and what we write goes to the address itself; one from a signed mail whose domain did not sign it is not taken at all
} {*}$::mf::common -body {
    ::rl::known
    # In the clear, under a name of somebody's.
    set id Mr.plantplantpl1@somewhere.example
    ::rl::feed [j message -type chat -from [::mf::contact c victim@somewhere.example] -to ann@example.net -id $id {
        j mail -ns $::rl::NS -id $id -from victim@somewhere.example {
            j to -body ann@example.net
            j header -name Autocrypt -body [$::rl::A header victim@somewhere.example [::rl::key other]]
            j auth -spf none -dkim none -domain somewhere.example
        }
        j body -body "hi"
    }]
    set out [list [::rl::goesTo victim@somewhere.example]]
    # Gossiped by a member bob is.
    set o [dict create from {addr bob@example.org} to {ann@example.net erin@example.com} text start msgid g1@localhost \
        group [dict create id $::rl::Gid name Team] gossip [list [$::rl::A header erin@example.com [::rl::key many] nopreference]]]
    ::rl::feed [::rl::stanza bob@example.org g1@localhost [::tacky::openpgp encrypt [dict get [$::rl::C compose $o] message] \
        -to [list [c ox public]] -sign [e ox secret]]]
    lappend out [::rl::goesTo erin@example.com]
    c message send -chat $::rl::Room -body "hello team"
    ::mf::pump
    lappend out [lsort [xsearch [lindex [::mf::mails c] end] mail to -gather body]]
    # Signed, and its domain says it is not from there.
    ::rl::feed [::rl::mail frank@example.com {text hi} two secret fail]
    lappend out [::rl::goesTo frank@example.com]
} -result {{victim@somewhere.example 1} {erin@example.com 1} {bob@example.org erin@example.com} none}

test relays-what-the-host-is-told-of-addresses {
    chatmail contact names the addresses messages to a contact go to
} {*}$::mf::common -body {
    ::rl::up
    ::rl::says $::rl::One hi two
    list [dict get [c chatmail contact -jid [::mf::contact c $::rl::One]] addrs] [dict get [c chatmail contact -jid [::mf::contact c new@x.example]] addrs]
} -result {{dora@one.example dora@two.example} new@x.example}

test relays-a-contacts-group-mail-from-a-new-address-is-not-lost {
    with strangers kept out a contact writes to a group from an address never heard of, before the mail that adds her: it waits as a row, and is in the group once she is a member; the same from somebody else leaves the question about them alone
} {*}$::mf::common -body {
    ::rl::known
    ::rl::says $::rl::One hi
    c message send -chat [::mf::contact c $::rl::One] -body "hello dora"
    ::mf::pump
    set o [dict create from {addr bob@example.org} to {ann@example.net} text start group [dict create id $::rl::Gid name Team] \
        date [expr {[clock seconds] - 60}] msgid g1@localhost]
    set bobs [list apply {{o} { ::rl::feed [::rl::stanza bob@example.org [dict get $o msgid] [::tacky::openpgp encrypt \
        [dict get [$::rl::C compose $o] message] -to [list [c ox public]] -sign [e ox secret]]] }}]
    {*}$bobs $o
    c setting set -key messages_from_strangers -value 0
    set team [dict create text "me first" to {ann@example.net bob@example.org} group [dict create id $::rl::Gid name Team]]
    ::rl::feed [::rl::mail dora@newer.example $team]
    ::rl::feed [::rl::mail other@else.example $team other other-secret]
    set out [list [lmap r [c message messagestore rows [::mf::contact c dora@newer.example]] { dict get $r unreadable }] \
        [llength [c message messagestore rows [::mf::contact c other@else.example]]] [llength [c chatmail Keys held/*]]]
    {*}$bobs [dict merge $o [dict create to [list ann@example.net $::rl::One] text add member_added $::rl::One msgid g2@localhost date [clock seconds]]]
    lappend out [lsort [lmap r [c message messagestore rows $::rl::Room] { dict get $r body }]] [llength [c chatmail Keys held/*]]
} -result {waiting 1 1 {add {me first} start} 0}

test relays-an-archived-group-mail-from-a-new-address-waits-too {
    the same from the archive, the address one her key lists: it is a row that waits in the chat with that address, and is in the group once she is a member
} {*}$::mf::common -body {
    ::rl::known
    ::rl::says $::rl::One hi
    c message send -chat [::mf::contact c $::rl::One] -body "hello dora"
    ::mf::pump
    set o [dict create from {addr bob@example.org} to {ann@example.net} text start group [dict create id $::rl::Gid name Team] \
        date [expr {[clock seconds] - 60}] msgid g1@localhost]
    set bobs [list apply {{o} { ::rl::feed [::rl::stanza bob@example.org [dict get $o msgid] [::tacky::openpgp encrypt \
        [dict get [$::rl::C compose $o] message] -to [list [c ox public]] -sign [e ox secret]]] }}]
    {*}$bobs $o
    c setting set -key messages_from_strangers -value 0
    set m [::rl::mail $::rl::Two [dict create text "me first" to {ann@example.net bob@example.org} group [dict create id $::rl::Gid name Team]]]
    c message CatchupPage [dict create messages [list [j result -ns urn:xmpp:mam:2 -id arch1 {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [clock format [expr {[clock seconds] - 30}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
            j #as-is [dict replace $m ns jabber:client]
        }
    }]]] ""
    ::mf::pump
    set out [list [lmap r [c message messagestore rows [::mf::contact c $::rl::Two]] { dict get $r unreadable }] [llength [c chatmail Keys held/*]]]
    {*}$bobs [dict merge $o [dict create to [list ann@example.net $::rl::One] text add member_added $::rl::One msgid g2@localhost date [clock seconds]]]
    lappend out [lsort [lmap r [c message messagestore rows $::rl::Room] { dict get $r body }]] [llength [c chatmail Keys held/*]]
} -result {waiting 1 {add {me first} start} 0}

foreach how {live archived} {
    test relays-a-members-group-mail-from-the-keys-other-address-$how "
        with strangers kept out dora, a member of bob's group at one address, writes in it from the other her key lists, $how: it is in the group, once, at its time
    " {*}$::mf::common -body [string map [list @HOW@ $how] {
        ::rl::known
        set o [dict create from {addr bob@example.org} to [list ann@example.net $::rl::One] text start msgid g1@localhost \
            group [dict create id $::rl::Gid name Team]]
        set mime "Chat-Group-Member-Fpr: [c ox fingerprint] [::rl::fpr]\r\n[dict get [$::rl::C compose $o] message]"
        ::rl::feed [::rl::stanza bob@example.org g1@localhost [::tacky::openpgp encrypt $mime -to [list [c ox public]] -sign [e ox secret]]]
        c setting set -key messages_from_strangers -value 0
        set team [dict create to {ann@example.net bob@example.org} group [dict create id $::rl::Gid name Team]]
        ::rl::feed [::rl::mail $::rl::One [dict merge $team {text one}]]
        set m [::rl::mail $::rl::Two [dict merge $team {text two}]]
        set ago 0
        if {"@HOW@" eq "live"} { ::rl::feed $m } else {
            set ago 3600
            c message CatchupPage [dict create messages [list [j result -ns urn:xmpp:mam:2 -id arch1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [clock format [expr {[clock seconds] - $ago}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
                    j #as-is [dict replace $m ns jabber:client]
                }
            }]]] ""
            ::mf::pump
        }
        set rows [c message messagestore rows $::rl::Room]
        set two [lindex [lmap r $rows { if {[dict get $r body] ne "two"} continue; set r }] 0]
        list [lsort [lmap r $rows { dict get $r body }]] \
            [expr {abs([clock seconds] - $ago - [dict get $two timestamp] / 1000000) < 30}] [llength [::rl::bodies $::rl::Two]]
    }] -result {{one start two} 1 0}
}

test relays-a-contact-let-in-once-lets-nobody-in {
    with strangers kept out a contact's large mail comes by url from an address her key lists: it is read, and what comes in the clear from that address after it is a stranger's still
} {*}$::mf::common -body {
    ::rl::up
    ::rl::says $::rl::One hi
    c message send -chat [::mf::contact c $::rl::One] -body "hello dora"
    ::mf::pump
    c setting set -key messages_from_strangers -value 0
    set s [::rl::mail $::rl::Two {text "a large one"}]
    set url https://upload.example.org/get/91/a.pgp
    set ::mf::Blobs($url) [binary decode base64 [xsearch $s mail encrypted -get body]]
    dict set s children [lmap n [dict get $s children] {
        if {[dict get $n tag] eq "mail"} {
            dict set n children [lmap x [dict get $n children] {
                if {[dict get $x tag] eq "encrypted"} { set x [j encrypted -url $url -size [string length $::mf::Blobs($url)]] }
                set x
            }]
        }
        set n
    }]
    ::rl::feed $s
    ::rl::feed [j message -type chat -from [::mf::contact c $::rl::Two] -to ann@example.net -id clear1 { j body -body "let me in" }]
    list [::rl::bodies $::rl::One] [::rl::bodies $::rl::Two]
} -result {{hi {hello dora} {a large one}} {}}

# ---- keyupdate -----------------------------------------------------------------------------

test relays-keyupdate-teaches-addresses-alone {
    an unsigned mail with a newer list for a key we hold, whoever sent it: mail goes to the new addresses, it is no row, and the key stays as it was, whatever else the new certificate lacks or says; an older one changes nothing
} {*}$::mf::common -body {
    ::rl::up
    ::rl::says $::rl::One hi one
    set key [dict get [c chatmail Peer $::rl::One] public_key]
    set out {}
    foreach {from cert} [list dora@new.example two $::rl::One one $::rl::One subless $::rl::One many $::rl::One two] {
        ::rl::keyupdate $from $cert
        lappend out [lindex [::rl::goesTo $::rl::One] 0]
    }
    lappend out [expr {[dict get [c chatmail Peer $::rl::One] public_key] eq $key}] [::rl::bodies dora@new.example] \
        [expr {"Keyupdate" in [::rl::bodies $::rl::One]}] [c chatmail Get peer/dora@new.example]
} -result {{dora@one.example dora@two.example} {dora@one.example dora@two.example} {dora@one.example dora@two.example} {dora@one.example dora@two.example a@r.example b@r.example c@r.example} {dora@one.example dora@two.example a@r.example b@r.example c@r.example} 1 {} 0 {}}

test relays-keyupdate-refused {
    a list whose signature does not verify, one in a key its holder revoked, one of a key we do not hold: nothing changes, no key and no contact comes of it, none is a row; a newer signature without a list takes the list back
} {*}$::mf::common -body {
    ::rl::up
    ::rl::says $::rl::One hi two
    set st [c chatmail Peer $::rl::One]
    set out {}
    foreach cert {forged revoked other} { ::rl::keyupdate $::rl::One $cert; lappend out [lindex [::rl::goesTo $::rl::One] 0] }
    lappend out [expr {[dict get [c chatmail Peer $::rl::One] public_key] eq [dict get $st public_key]}] [llength [c chatmail Keys peer/*]]
    ::rl::keyupdate $::rl::One none
    lappend out [lindex [::rl::goesTo $::rl::One] 0] [lsort -unique [::rl::bodies $::rl::One]]
} -result {{dora@one.example dora@two.example} {dora@one.example dora@two.example} {dora@one.example dora@two.example} 1 1 dora@one.example {hello hi}}

# ---- SecureJoin from another address -------------------------------------------------------

test relays-securejoin-answered-from-another-address {
    the inviter of a link with two addresses answers from the second: the join goes on, to both, and the contact verified is the one the link names first
} {*}$::mf::common -body {
    ::rl::up
    set secret securejoin/[::rl::fpr]/auth1234567
    c chatmail join -code "https://i.delta.chat/#[::rl::fpr]&v=3&s=auth1234567&a=dora%40one.example&r=dora%40two.example&n=Dora"
    ::mf::pump
    set text [join [list "From: $::rl::Two" "Message-ID: <k1@localhost>" "Autocrypt: [$::rl::A header $::rl::Two [::rl::key two]]" \
        "To: \"hidden-recipients\": ;" "Date: [$::rl::C rfcdate [clock seconds]]" "Subject: Secure-Join" "Secure-Join: vc-pubkey" \
        "Secure-Join-Auth: auth1234567" "Content-Type: text/plain; protected-headers=\"v1\"; hp=\"cipher\"" "" "Secure-Join"] \r\n]
    ::rl::feed [::rl::stanza $::rl::Two k1@localhost [::tacky::openpgp symmetric_encrypt $text $secret -sign [::rl::key secret]]]
    set m [lindex [::mf::mails c] end]
    set out [list [xsearch $m mail to -gather body] [dict get [c chatmail Get join/$::rl::One] step]]
    ::rl::says $::rl::Two "Secure-Join: vc-contact-confirm" two {securejoin {Secure-Join vc-contact-confirm}}
    lappend out [dict get [c chatmail contact -jid [::mf::contact c $::rl::One]] verified] \
        [dict get [c chatmail contact -jid [::mf::contact c $::rl::Two]] verified] [c chatmail Keys join/*]
    ::rl::says $::rl::Two "hello ann"
    lappend out [::rl::bodies $::rl::One] [::rl::bodies $::rl::Two]
} -result {{dora@one.example dora@two.example} auth-sent 1 0 {} {{hello ann}} {}}

test relays-a-code-does-not-take-a-contact-over {
    a code is its author's text: one that names a contact's address with another key than the one we have is refused until the user agrees, verified or not, and its steps count from the code's own addresses alone
} {*}$::mf::common -body {
    ::rl::known
    set link "https://i.delta.chat/#[::rl::fpr]&i=inv1234567&s=auth1234567&n=X&a="
    set out [list [expr {[::rl::fail { c chatmail join -code ${link}bob%40example.org }] eq [list CHATMAIL KEY_DIFFERS [::rl::fpr]]}] \
        [c chatmail Keys join/*]]
    # Of somebody new: dora's key answers from an address the code does not name.
    c chatmail join -code ${link}frank%40example.com
    ::mf::pump
    ::rl::says mallory@evil.example "Secure-Join: vc-auth-required" two {securejoin {Secure-Join vc-auth-required}}
    lappend out [dict get [c chatmail Get join/frank@example.com] step] [c chatmail Get peer/frank@example.com]
    ::rl::says frank@example.com "Secure-Join: vc-auth-required" two {securejoin {Secure-Join vc-auth-required}}
    lappend out [dict get [c chatmail Get join/frank@example.com] step] \
        [expr {[dict get [c chatmail contact -jid [::rl::bob]] fpr] eq [e ox fingerprint]}]
} -result {1 {} requested {} auth-sent 1}

test relays-a-code-with-a-contacts-key-is-that-contact {
    a code whose key a contact has is a join with them, whatever address it names first: their mail stays in the chat with them while it is open, nobody else gets their key, and it ends with them verified, the steps coming from the code's address
} {*}$::mf::common -body {
    ::rl::up
    ::rl::says $::rl::One hi
    set to [c chatmail join -code "https://i.delta.chat/#[::rl::fpr]&i=inv1234567&s=auth1234567&n=X&a=eve%40evil.example&r=dora%40one.example"]
    ::mf::pump
    set out [list [expr {$to eq [::mf::contact c $::rl::One]}] [c chatmail Keys join/*]]
    ::rl::says $::rl::One "still me"
    lappend out [::rl::bodies $::rl::One] [::rl::bodies eve@evil.example] [c chatmail Get peer/eve@evil.example]
    # Her own code, from the address she has now.
    c chatmail join -code "https://i.delta.chat/#[::rl::fpr]&i=inv1234567&s=auth1234567&n=Dora&a=dora%40two.example"
    ::mf::pump
    lappend out [xsearch [lindex [::mf::mails c] end] mail to -gather body]
    ::rl::says $::rl::Two "Secure-Join: vc-auth-required" two {securejoin {Secure-Join vc-auth-required}}
    ::rl::says $::rl::Two "Secure-Join: vc-contact-confirm" two {securejoin {Secure-Join vc-contact-confirm}}
    lappend out [dict get [c chatmail contact -jid [::mf::contact c $::rl::One]] verified] [c chatmail Keys join/*] [c chatmail Get peer/$::rl::Two]
} -result {1 join/dora@one.example {hi {still me}} {} {} dora@two.example 1 {} {}}

test relays-an-invite-of-ours-asked-from-another-address {
    who joins by our invite from an address of theirs we did not know is the contact we had, verified
} {*}$::mf::common -body {
    ::rl::up
    ::rl::says $::rl::One hi
    set code [dict get [c chatmail invite] code]
    set p [::tacky::xmpp::chatmail::securejoin parse $code]
    set auth [dict get $p auth]
    set text [join [list "From: $::rl::Two" "Message-ID: <q1@localhost>" "To: \"hidden-recipients\": ;" \
        "Date: [$::rl::C rfcdate [clock seconds]]" "Subject: Secure-Join" "Secure-Join: vc-request-pubkey" "Secure-Join-Auth: $auth" \
        "Content-Type: text/plain; protected-headers=\"v1\"; hp=\"cipher\"" "" "Secure-Join"] \r\n]
    ::rl::feed [::rl::stanza $::rl::Two q1@localhost [::tacky::openpgp symmetric_encrypt $text securejoin/[dict get $p fpr]/$auth]]
    ::rl::says $::rl::Two "Secure-Join: vc-request-with-auth" two [dict create \
        securejoin [list Secure-Join vc-request-with-auth Secure-Join-Auth $auth Secure-Join-Fingerprint [::rl::fpr]] \
        gossip [list [$::rl::A header ann@example.net [c ox public]]]]
    list [dict get [c chatmail contact -jid [::mf::contact c $::rl::One]] verified] \
        [c chatmail Get peer/$::rl::Two] [xsearch [lindex [::mf::mails c] end] mail to -gather body]
} -result {1 {} {dora@one.example dora@two.example}}

# ---- groups ----------------------------------------------------------------------------------

# Bob's mail to the group, dora in it at the address AT, her key named.
proc ::rl::group {at {more {}}} {
    set o [dict merge [dict create from {addr bob@example.org} to [list ann@example.net $at] text start \
        msgid [binary encode hex [::tacky::crypto::random 16]]@localhost \
        group [dict create id $::rl::Gid name Team fprs [list [c ox fingerprint] [::rl::fpr]]]] $more]
    feed [stanza bob@example.org [dict get $o msgid] [::tacky::openpgp encrypt [dict get [$::rl::C compose $o] message] \
        -to [list [c ox public]] -sign [e ox secret]]]
}

test relays-a-member-is-a-key {
    bob's app knows dora by her second address: the member is the contact we have, by the key it names; the gateway is told her key and both addresses; our mail goes to both, its To names her once; her words from either address are hers in the room
} {*}$::mf::common -body {
    ::rl::known
    ::rl::says $::rl::One hi
    ::rl::group $::rl::Two
    set hint [lindex [lindex [::mf::hints c members] end] 1]
    set out [list [dict get [c chatmail Group $::rl::Gid] members] \
        [lsort [lmap m [xsearch $hint member -gather node] { list [xsearch $m -get @fpr] [xsearch $m addr -gather body] [xsearch $m -get @addr] }]]]
    c message send -chat $::rl::Room -body "hello team"
    ::mf::pump
    set m [lindex [::mf::mails c] end]
    set r [$::rl::C read [dict get [::tacky::openpgp decrypt [binary decode base64 [xsearch $m mail encrypted -get body]] -key [c ox secret]] plain]]
    lappend out [lsort [xsearch $m mail to -gather body]] [dict get $r to]
    ::rl::feed [::rl::mail $::rl::Two [dict create text "me too" to {ann@example.net bob@example.org} group [dict create id $::rl::Gid name Team]]]
    lappend out [lmap r [c message messagestore rows $::rl::Room] { if {[dict get $r body] ne "me too"} continue; dict get $r from_jid }]
    expr {$out eq [list {ann@example.net bob@example.org dora@one.example} \
        [lsort [list [list [e ox fingerprint] bob@example.org {}] [list [::rl::fpr] {dora@one.example dora@two.example} {}]]] \
        {bob@example.org dora@one.example dora@two.example} {bob@example.org dora@one.example} \
        [list abcdefghijk@delta.example.net/dora@one.example]] ? "as it should be" : $out}
} -result {as it should be}

test relays-members-for-an-older-gateway {
    a gateway that answers the members by key with bad-request is told them by address, and from then on at once
} {*}$::mf::common -body {
    ::rl::known
    ::rl::says $::rl::One hi
    set ::mf::OldMembers 1
    ::rl::group $::rl::One
    set out [lmap h [::mf::hints c members] { lsort [xsearch [lindex $h 1] member -gather @addr] }]
    ::rl::group $::rl::One [dict create to {ann@example.net dora@one.example erin@example.com} member_added erin@example.com text add \
        group [dict create id $::rl::Gid name Team]]
    lappend out [lmap h [lrange [::mf::hints c members] 2 end] { lsort [xsearch [lindex $h 1] member -gather @addr] }]
} -result {{{} {}} {bob@example.org dora@one.example} {{bob@example.org dora@one.example erin@example.com}}}

test relays-the-gateway-hears-of-a-members-move {
    a newer list of a member's key goes to the gateway with the group's members
} {*}$::mf::common -body {
    ::rl::known
    ::rl::says $::rl::One hi one
    ::rl::group $::rl::One
    set n [llength [::mf::hints c members]]
    ::rl::keyupdate $::rl::One two
    set hints [lrange [::mf::hints c members] $n end]
    list [llength $hints] [lsort [xsearch [lindex [lindex $hints 0] 1] member addr -gather body]]
} -result {1 {bob@example.org dora@one.example dora@two.example}}

::tcltest::test relays-a-call-from-another-address-is-the-contacts-call {
    dora, whose key is known, calls from her second address: the call rings as hers, in the chat with her; her end mail from the first address ends that same call; a start mail from her second address signed by another key rings nobody
} {*}$::mf::common -body {
    ::rl::up
    ::rl::says $::rl::One one
    c message send -chat [::mf::contact c $::rl::One] -body "got it"
    ::mf::pump
    set f [open [file join [file dirname [file normalize [info script]]] fixtures sdp-browsers firefox-157.0-voice-offer.sdp] rb]
    set sdp [encoding convertfrom utf-8 [read $f]]
    close $f
    set word "=?utf-8?B?[binary encode base64 [encoding convertto utf-8 $sdp]]?="
    set call [list [list Chat-Content call] [list Chat-Webrtc-Room $word]]
    set other [::tacky::openpgp keygen Dora $::rl::Two]
    set o [dict create from [dict create addr $::rl::Two] to {ann@example.net} msgid forged1@localhost text call extra $call \
        autocrypt [$::rl::A header $::rl::Two [dict get $other public]]]
    ::rl::feed [::rl::stanza $::rl::Two forged1@localhost [::tacky::openpgp encrypt [dict get [$::rl::C compose $o] message] \
        -to [list [c ox public]] -sign [dict get $other secret]]]
    set forged [llength [::mf::events calls <Incoming>]]
    ::rl::feed [::rl::mail $::rl::Two [dict create msgid call1@localhost text call extra $call]]
    set rang [lindex [::mf::events calls <Incoming>] end]
    ::rl::feed [::rl::mail $::rl::One [dict create text ended in_reply_to call1@localhost extra [list [list Chat-Content call-ended]]]]
    set ended [lindex [::mf::events calls <Ended>] end]
    list $forged [dict get $rang -sid] [expr {[dict get $rang -from] eq [::mf::contact c $::rl::One]}] \
        [dict get $ended -sid] [dict get $ended -outcome]
} -result {0 call1@localhost 1 call1@localhost missed}

cleanupTests
