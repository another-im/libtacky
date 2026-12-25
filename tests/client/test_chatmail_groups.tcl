# Delta Chat groups as today's core sends them (chatmail core 5b0a5909,
# 2.74.0-dev; the mails below are built to the shape its source writes, the
# line named at each test): the member list stated with its times and keys,
# Message-IDs that name no group, a member told of the own removal, mails that
# wait for the one that adds their signer. On the two accounts of
# chatmail_fixture.tcl.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

set ::mf::common [::mf::makeEnv]

namespace eval ::cg {
    variable NS https://ns.another.im/mail/0
    variable C ::tacky::xmpp::chatmail
    variable Gid abcdefghijk
    variable Room abcdefghijk@delta.example.net?join
    proc bob {} { ::mf::contact c bob@example.org }
    proc ann {} { ::mf::contact e ann@example.net }
}
proc ::cg::hello {} {
    ::mf::up
    ::mf::keys
    ::mf::firstWord e c "hello ann"
    c message send -chat [bob] -body "hi bob"
    ::mf::pump
}
proc ::cg::fail {script} {
    if {[catch {uplevel 1 $script} msg o]} { return [dict get $o -errorcode] }
    return ok
}
proc ::cg::rows {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne "" || [dict get $r attached_ts] != 0} continue
        set r
    }
}
proc ::cg::bodies {cl chat} { lmap r [rows $cl $chat] { dict get $r body } }
proc ::cg::members {cl gid} { dict getdef [$cl chatmail Group $gid] members {} }
proc ::cg::feed {cl stanza} { $cl conn feed $stanza; ::mf::pump }
proc ::cg::rfc3339 {t} { clock format $t -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC }

# A mail to client c in the 1:1 chat with FROM, as every encrypted mail comes
# (no group outside, mimefactory.rs:257-292, 337-362), signed with SIGN.
# OPTS are compose's, HEADERS further inner {Name value}s, RECEIVED the
# gateway's clock on <mail/> (unix seconds).
proc ::cg::mail {from sign opts {headers {}} {received ""}} {
    variable NS
    variable C
    set opts [dict merge [dict create from [dict create addr $from] to {ann@example.net} \
        msgid [binary encode hex [::tacky::crypto::random 16]]@localhost] $opts]
    set msg [dict get [$C compose $opts] message]
    if {[llength $headers]} {
        set msg [join [lmap h $headers { string cat [lindex $h 0] ": " [lindex $h 1] }] \r\n]\r\n$msg
    }
    set ct [::tacky::openpgp encrypt $msg -to [list [c ox public]] -sign $sign]
    set id [dict get $opts msgid]
    set at [if {$received ne ""} {list -received [rfc3339 $received]}]
    j message -type chat -from [::mf::contact c $from] -to ann@example.net -id $id {
        j mail -ns $NS -id $id -from $from -chat true {*}$at {
            j to -body ann@example.net
            j encrypted -body [binary encode base64 $ct]
        }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
        j body -body "Encrypted message from Delta Chat"
        j origin-id -ns urn:xmpp:sid:0 -id $id
    }
}
# One to the group: TO its To header; PAST, STAMPS and FPRS as core states the
# list (mimefactory.rs:1056-1123), left out where empty.
proc ::cg::groupMail {from sign to more {past {}} {stamps {}} {fprs {}}} {
    set h {}
    if {[llength $past]} { lappend h [list Chat-Group-Past-Members [join $past ", "]] }
    if {[llength $stamps]} { lappend h [list Chat-Group-Member-Timestamps [join $stamps " "]] }
    if {[llength $fprs]} { lappend h [list Chat-Group-Member-Fpr [join $fprs " "]] }
    mail $from $sign [dict merge [dict create to $to group [dict create id $::cg::Gid name Team]] $more] $h
}
# Bob's.
proc ::cg::says {to more args} {
    feed c [groupMail bob@example.org [e ox secret] $to $more {*}$args]
}
# ADDR known to client c by a key: the key.
proc ::cg::known {addr} {
    set k [::tacky::openpgp keygen X $addr]
    c chatmail SavePeer $addr [dict replace [c chatmail Peer $addr] public_key [dict get $k public]]
    return $k
}
# The mails client c wrote, and one of them opened and read; H a header of it.
proc ::cg::written {} { ::mf::mails c }
proc ::cg::inside {m} {
    variable C
    $C read [dict get [::tacky::openpgp decrypt [binary decode base64 [xsearch $m mail encrypted -get body]] -key [c ox secret]] plain]
}
proc ::cg::H {r name} { dict getdef [dict get $r headers] $name "" }

# ---- the package ---------------------------------------------------------------

test chatmail-compose-states-the-member-list {
    Chat-Group-Past-Members, Chat-Group-Member-Timestamps and Chat-Group-Member-Fpr as mimefactory.rs:1056-1123 writes them, To first and the past members after; they read back; nothing of them outside an encrypted mail
} -body {
    set C ::tacky::xmpp::chatmail
    set f1 [string repeat A1 20]
    set f2 [string repeat B2 20]
    set o [dict create from {addr ann@example.net} to {bob@example.org} msgid Mr.x@example.net text hi \
        group [dict create id abcdefghijk name Team past {carol@example.com} stamps {1700000001 1700000002} fprs [list $f1 $f2]]]
    set r [$C read [dict get [$C compose $o] message]]
    set h [dict get $r headers]
    set clear [$C compose [dict replace $o protect 0]]
    list [dict get $h chat-group-past-members] [dict get $h chat-group-member-timestamps] \
        [expr {[dict get $h chat-group-member-fpr] eq "$f1 $f2"}] \
        [dict get $r group past] [dict get $r group stamps] [expr {[dict get $r group fprs] eq [list bob@example.org $f1]}] \
        [lsearch -all -inline [lmap x [dict get $clear headers] { lindex $x 0 }] Chat-Group-*]
} -result {carol@example.com {1700000001 1700000002} 1 carol@example.com {bob@example.org 1700000001 0 carol@example.com 1700000002 1} 1 {Chat-Group-ID Chat-Group-Name}}

test chatmail-read-keys-stated-for-the-members-alone {
    a Chat-Group-Member-Fpr that is shorter than To and the past members together but covers To is read for To, as core does (receive_imf.rs:208-225); one shorter than To says nothing
} -body {
    set C ::tacky::xmpp::chatmail
    set f [string repeat A1 20]
    set out {}
    foreach to {{bob@example.org} {bob@example.org dave@example.com}} {
        set r [$C read [dict get [$C compose [dict create from {addr ann@example.net} to $to msgid Mr.x@example.net text hi \
            group [dict create id abcdefghijk name Team past {carol@example.com} fprs [list $f]]]] message]]
        lappend out [expr {[dict get $r group fprs] eq [list bob@example.org $f]}] [dict get $r group fprs]
    }
    lset out 1 {}
    set out
} -result {1 {} 0 {}}

# ---- what we write ---------------------------------------------------------------

test chatmail-a-group-mail-states-its-list {
    a message to a group of ours: Mr.<rand>@<domain> for its Message-ID, whatever its kind; inside, the time each member of To was added and the key we encrypt to
} {*}$::mf::common -body {
    ::cg::hello
    set room [c chatmail create_group -name Team -members [list [::cg::bob]]]
    ::mf::pump
    set n [llength [::cg::written]]
    c message send -chat $room?join -body "for the team"
    ::mf::pump
    set m [lindex [::cg::written] end]
    set r [::cg::inside $m]
    set ids [lmap x [lrange [::cg::written] $n-1 end] { regexp {^Mr\.[A-Za-z0-9_-]{24}@example\.net$} [xsearch $x mail -get @id] }]
    set stamp [::cg::H $r chat-group-member-timestamps]
    list $ids [xsearch $m -get @type] [expr {[dict get $r msgid] eq [xsearch $m -get @id]}] [dict get $r to] \
        [expr {[string is entier -strict $stamp] && abs([clock seconds] - $stamp) < 60}] \
        [expr {[::cg::H $r chat-group-member-fpr] eq [e ox fingerprint]}] \
        [::cg::H $r chat-group-past-members] [expr {[c chatmail GidOf $room] eq [::cg::H $r chat-group-id]}]
} -result {{1 1} groupchat 1 bob@example.org 1 1 {} 1}

test chatmail-a-refused-group-message-fails {
    the gateway answers a message to a group of ours with an error, whether this device is in the room or never came in (its join refused): the message is failed with the gateway's words, not left waiting; an error by another JID or for another id fails nothing, and no chat with the room's bare JID comes of it
} {*}$::mf::common -body {
    ::cg::hello
    set out {}
    foreach joined {1 0} {
        set room [c chatmail create_group -name Team$joined -members [list [::cg::bob]]]
        ::mf::pump
        if {!$joined} { c muc leave -jid $room; ::mf::pump }
        c message send -chat $room?join -body "for the team"
        ::mf::pump
        set id [xsearch [lindex [::cg::written] end] -get @id]
        foreach {from of} [list $room other@example.net mallory@evil.example $id $room $id] {
            ::cg::feed c [j message -type error -from $from -to [c cget -jid] -id $of {
                j error -type modify {
                    j bad-request -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "no such room"
                }
            }]
            lappend out [dict get [lindex [::cg::rows c $room?join] end] server_status]
        }
        lappend out [llength [::cg::rows c $room]]
    }
    set out
} -result {pending pending failed 0 pending pending failed 0}

# STANZA's ciphertext moved to URL, as the gateway hands over a large mail.
proc ::cg::byUrl {stanza url} {
    set ct [binary decode base64 [xsearch $stanza mail encrypted -get body]]
    set ::mf::Blobs($url) $ct
    dict set stanza children [lmap n [dict get $stanza children] {
        if {[dict get $n tag] eq "mail"} {
            dict set n children [lmap x [dict get $n children] {
                if {[dict get $x tag] eq "encrypted"} { set x [j encrypted -url $url -size [string length $ct]] }
                set x
            }]
        }
        set n
    }]
    return $stanza
}
# The account's catch-up brings STANZAS, a page.
proc ::cg::caught {args} {
    set n 0
    c message CatchupPage [dict create messages [lmap s $args {
        j result -ns urn:xmpp:mam:2 -id arch[incr n]-[clock microseconds] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [rfc3339 [expr {[clock seconds] - 30 + $n}]]
                j #as-is [dict replace $s ns jabber:client]
            }
        }
    }]] ""
    ::mf::pump
}

test chatmail-a-fellow-member-is-no-stranger-in-the-group {
    with messages_from_strangers off, carol, whom we have never written to, is in a group bob made: what she writes in it is shown there, live, from the archive, large (by url, also when the first fetch fails) and with her receipt; her mail to us alone, one in the group signed by another key, and one of a group we are not in leave nothing but one question about her
} {*}$::mf::common -body {
    ::cg::hello
    c setting set -key messages_from_strangers -value 0
    foreach who {carol mallory} { set ::cg::Fellows($who) [::tacky::openpgp keygen X carol@example.com] }
    set to {ann@example.net carol@example.com}
    ::cg::says $to [dict create text start] {} {} [list [c ox fingerprint] [dict get $::cg::Fellows(carol) fpr]]
    set team [dict create id $::cg::Gid name Team]
    # As core writes every mail: its own Autocrypt header inside.
    set mail [list apply {{who group text {url ""}} {
        set k [dict get $::cg::Fellows($who) secret]
        set o [dict create to [expr {[llength $group] ? {ann@example.net bob@example.org} : {ann@example.net}}] text $text \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $::cg::Fellows($who) public]]]
        if {[llength $group]} { dict set o group $group }
        set s [::cg::mail carol@example.com $k $o]
        if {$url ne ""} { set s [::cg::byUrl $s $url] }
        return $s
    }}]
    set U https://upload.example.org/get/
    ::cg::feed c [{*}$mail carol $team live]
    ::cg::feed c [{*}$mail carol {} "to you alone"]
    ::cg::feed c [{*}$mail mallory $team forged]
    ::cg::feed c [{*}$mail carol [dict create id zyxwvutsrqp name Other] elsewhere]
    set out [list [::cg::bodies c $::cg::Room]]
    ::cg::caught [{*}$mail carol $team archived] [{*}$mail carol {} "to you alone, archived"] [{*}$mail mallory $team "forged, archived"] \
        [{*}$mail carol $team "archived, large" ${U}a]
    lappend out [lsort [lmap b [::cg::bodies c $::cg::Room] { if {$b in {start live}} continue; set b }]]
    ::cg::feed c [{*}$mail carol $team large ${U}b]
    ::cg::feed c [{*}$mail carol {} "large, to you alone" ${U}c]
    lappend out [lindex [::cg::bodies c $::cg::Room] end]
    set ::mf::Status(${U}d) 500
    ::cg::feed c [{*}$mail carol $team "large, later" ${U}d]
    lappend out [lindex [::cg::bodies c $::cg::Room] end] [llength [c chatmail Keys wait/*]]
    unset ::mf::Status(${U}d)
    c conn fire_disconnect gone
    c conn clear
    ::mf::up c
    lappend out [lindex [::cg::bodies c $::cg::Room] end] [llength [c chatmail Keys wait/*]]
    # Her receipt for our line names the group by the message alone.
    c message send -chat $::cg::Room -body "ours"
    ::mf::pump
    set row [lindex [::cg::rows c $::cg::Room] end]
    ::cg::feed c [::cg::mail carol@example.com [dict get $::cg::Fellows(carol) secret] [dict create to {ann@example.net} autocrypt [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $::cg::Fellows(carol) public]] mdn_for [list [dict get $row own_id]]]]
    lappend out [dict get [lindex [::cg::rows c $::cg::Room] end] remote_status]
    lappend out [llength [c message messagestore rows [::mf::contact c carol@example.com]]] \
        [llength [c message messagestore rows zyxwvutsrqp@delta.example.net?join]] \
        [llength [lsort -unique [lmap r [::cg::rows c $::cg::Room] { dict get $r body }]]]/[llength [::cg::rows c $::cg::Room]]
} -result {{start live} {archived {archived, large}} large large 1 {large, later} 0 read 1 0 7/7}

test chatmail-a-fellow-member-is-made-no-contact {
    with messages_from_strangers off the name of a member we have no chat with is not told to the gateway, which would make her a contact and a request of hers; let in, her next mail's name is
} {*}$::mf::common -body {
    ::cg::hello
    c setting set -key messages_from_strangers -value 0
    set k [::tacky::openpgp keygen X carol@example.com]
    ::cg::says {ann@example.net carol@example.com} [dict create text start] {} {} [list [c ox fingerprint] [dict get $k fpr]]
    set out {}
    foreach strangers {0 1} {
        c setting set -key messages_from_strangers -value $strangers
        set ::mf::Hints {}
        ::cg::feed c [::cg::mail carol@example.com [dict get $k secret] [dict create from {addr carol@example.com name Carol} \
            to {ann@example.net bob@example.org} text "line $strangers" group [dict create id $::cg::Gid name Team] \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $k public]]]]
        lappend out [lmap h $::mf::Hints {
            if {[dict get [lindex $h 2] tag] ne "name"} continue
            dict get [lindex $h 2] body }]
    }
    lappend out [::cg::bodies c $::cg::Room]
} -result {{} Carol {start {line 0} {line 1}}}

test chatmail-a-fellow-member-kept-out-gets-no-receipt {
    with messages_from_strangers off, reading the group sends its receipt to bob, whom we know, and none to carol, whom we do not: a mail to her alone would make her a contact at the gateway; let in, her next line gets one
} {*}$::mf::common -body {
    ::cg::hello
    c setting set -key messages_from_strangers -value 0
    set k [::tacky::openpgp keygen X carol@example.com]
    ::cg::says {ann@example.net carol@example.com} [dict create text start] {} {} [list [c ox fingerprint] [dict get $k fpr]]
    set out {}
    foreach strangers {0 1} {
        c setting set -key messages_from_strangers -value $strangers
        ::cg::feed c [::cg::mail carol@example.com [dict get $k secret] [dict create from {addr carol@example.com name Carol} \
            to {ann@example.net bob@example.org} text "carol $strangers" request_mdn 1 group [dict create id $::cg::Gid name Team] \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $k public]]]]
        ::cg::says {ann@example.net carol@example.com} [dict create text "bob $strangers" request_mdn 1]
        set n [llength [::cg::written]]
        set last [lindex [::cg::rows c $::cg::Room] end]
        c message mark_displayed -chat $::cg::Room -id [row_id_of c $::cg::Room [dict get $last timestamp]]
        ::mf::pump
        lappend out [lsort [lmap m [lrange [::cg::written] $n end] { xsearch $m mail to -get body }]]
    }
    lappend out [::cg::bodies c $::cg::Room] [llength [c chatmail Keys mdn/*]]
} -result {bob@example.org {bob@example.org carol@example.com} {start {carol 0} {bob 0} {carol 1} {bob 1}} 0}

test chatmail-what-was-dropped-teaches-when-it-comes-again {
    with strangers kept out carol, a member of a group of ours, writes to us alone and starts a group of her own: dropped, with one question about her; let in later, the archive brings both again and they are taken whole: her key, by which we can answer, and the group with its members
} {*}$::mf::common -body {
    ::cg::hello
    c setting set -key messages_from_strangers -value 0
    set k [::tacky::openpgp keygen X carol@example.com]
    set ac [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $k public]]
    ::cg::says {ann@example.net carol@example.com} [dict create text start] {} {} [list [c ox fingerprint] [dict get $k fpr]]
    set one [::cg::mail carol@example.com [dict get $k secret] [dict create to {ann@example.net} text "to you" autocrypt $ac]]
    set two [::cg::mail carol@example.com [dict get $k secret] [dict create to {ann@example.net bob@example.org} \
        text "new group" autocrypt $ac group {id zyxwvutsrqp name Other}]]
    ::cg::feed c $one
    ::cg::feed c $two
    set carol [::mf::contact c carol@example.com]
    set out [list [llength [c message messagestore rows $carol]]]
    c setting set -key messages_from_strangers -value 1
    ::cg::caught $one $two
    lappend out [::cg::bodies c $carol] [expr {[dict get [c chatmail Peer carol@example.com] public_key] ne ""}] \
        [::cg::fail { c message send -chat $carol -body "hello carol" }] \
        [::cg::bodies c zyxwvutsrqp@delta.example.net?join] [::cg::members c zyxwvutsrqp]
} -result {1 {{to you}} 1 ok {{new group}} {ann@example.net bob@example.org carol@example.com}}

test chatmail-a-removal-as-core-states-it {
    carol removed: the mail goes to her too, but To names who is left and Chat-Group-Past-Members her, removed later than she was added though both were in one second (chat.rs:3469-3490 MAX(add_timestamp+1, now)); the next mails go on saying so, for 60 days (mimefactory.rs:668)
} {*}$::mf::common -body {
    ::cg::hello
    set carol [::cg::known carol@example.com]
    set cj [::mf::contact c carol@example.com]
    set room [c chatmail create_group -name Team -members [list [::cg::bob] $cj]]
    ::mf::pump
    c chatmail remove_member -room $room -jid $cj
    ::mf::pump
    set m [lindex [::cg::written] end]
    set r [::cg::inside $m]
    lassign [::cg::H $r chat-group-member-timestamps] bobIn carolOut
    set out [list [lsort [xsearch $m mail to -gather body]] [dict get $r to] [::cg::H $r chat-group-past-members] \
        [dict get $r group member_removed] [expr {$carolOut > $bobIn}] \
        [expr {[::cg::H $r chat-group-member-fpr] eq [list [e ox fingerprint] [string toupper [dict get $carol fpr]]]}]]
    set gid [c chatmail GidOf $room]
    lappend out [::cg::members e $gid]
    c message send -chat $room?join -body "after her"
    ::mf::pump
    set m [lindex [::cg::written] end]
    lappend out [xsearch $m mail to -gather body] [::cg::H [::cg::inside $m] chat-group-past-members]
    # Two months on nobody needs telling.
    set g [c chatmail Group $gid]
    set old [expr {[clock seconds] - 61 * 86400}]
    dict set g times carol@example.com [list 0 $old]
    dict set g former carol@example.com $old
    c chatmail PutGroup $gid $g
    c message send -chat $room?join -body "later"
    ::mf::pump
    lappend out [::cg::H [::cg::inside [lindex [::cg::written] end]] chat-group-past-members]
} -result {{bob@example.org carol@example.com} bob@example.org carol@example.com carol@example.com 1 1 {ann@example.net bob@example.org} bob@example.org carol@example.com {}}

test chatmail-who-is-left-alone-names-oneself {
    the only other member removed: To is our own address, as core has it (mimefactory.rs:735-743), and the removed one learns it from Chat-Group-Past-Members
} {*}$::mf::common -body {
    ::cg::hello
    set room [c chatmail create_group -name Team -members [list [::cg::bob]]]
    ::mf::pump
    set gid [c chatmail GidOf $room]
    set was [::cg::members e $gid]
    c chatmail remove_member -room $room -jid [::cg::bob]
    ::mf::pump
    set r [::cg::inside [lindex [::cg::written] end]]
    list $was [dict get $r to] [::cg::H $r chat-group-past-members] \
        [expr {[::cg::H $r chat-group-member-fpr] eq [list [c ox fingerprint] [e ox fingerprint]]}] [::cg::members e $gid]
} -result {{ann@example.net bob@example.org} ann@example.net bob@example.org 1 ann@example.net}

test chatmail-a-keyless-local-member-states-no-keys {
    a member of our own domain without a key: core matches the keys to To by their places and drops what is no key (mimeparser.rs:1884-1893), so no key is stated for anybody then; the times are
} {*}$::mf::common -body {
    ::cg::hello
    c chatmail PutGroup $::cg::Gid [dict create id $::cg::Gid name Team members {ann@example.net bob@example.org dave@example.net} \
        listed_at [clock seconds]]
    c message send -chat $::cg::Room -body "hello"
    ::mf::pump
    set r [::cg::inside [lindex [::cg::written] end]]
    list [dict get $r to] [::cg::H $r chat-group-member-timestamps] [::cg::H $r chat-group-member-fpr]
} -result {{bob@example.org dave@example.net} {0 0} {}}

test chatmail-an-old-list-states-no-times {
    a list nobody confirmed for 60 days (a backup restored) is not stated as news (chat.rs:1533-1539, mimefactory.rs:1087-1090); a member's mail makes it current again
} {*}$::mf::common -body {
    ::cg::hello
    set now [clock seconds]
    c chatmail PutGroup $::cg::Gid [dict create id $::cg::Gid name Team members {ann@example.net bob@example.org} \
        changed_at [expr {$now - 61 * 86400}] listed_at [expr {$now - 61 * 86400}]]
    c message send -chat $::cg::Room -body "anybody here?"
    ::mf::pump
    set r [::cg::inside [lindex [::cg::written] end]]
    set out [list [::cg::H $r chat-group-member-timestamps] [expr {[::cg::H $r chat-group-member-fpr] eq [e ox fingerprint]}]]
    ::cg::says {ann@example.net} {text yes}
    c message send -chat $::cg::Room -body "good"
    ::mf::pump
    lappend out [::cg::H [::cg::inside [lindex [::cg::written] end]] chat-group-member-timestamps]
} -result {{} 1 0}

# ---- what we read ------------------------------------------------------------------

test chatmail-our-removal-by-core {
    bob removes us with a mail of core's: To names who is left, we are in Chat-Group-Past-Members alone, and we are out; words to the group that only name us among the past members are not signed for us
} {*}$::mf::common -body {
    ::cg::hello
    ::cg::known carol@example.com
    set now [clock seconds]
    set in [expr {$now - 500}]
    ::cg::says {ann@example.net carol@example.com} [dict create text hi date [expr {$now - 100}]] {} [list $in $in]
    set was [::cg::members c $::cg::Gid]
    ::cg::says {carol@example.com} [dict create text "not for ann" date [expr {$now - 80}]] {ann@example.net} [list $in [expr {$now - 90}]]
    set out [list $was [::cg::members c $::cg::Gid]]
    ::cg::says {carol@example.com} [dict create text "Member ann@example.net was removed." member_removed ann@example.net \
        date [expr {$now - 50}]] {ann@example.net} [list $in [expr {$now - 50}]]
    lappend out [::cg::members c $::cg::Gid] [::cg::fail { c message send -chat $::cg::Room -body "still here" }]
} -result {{ann@example.net bob@example.org carol@example.com} {ann@example.net bob@example.org carol@example.com} {bob@example.org carol@example.com} {CHATMAIL NOT_MEMBER}}

test chatmail-who-we-added-may-leave {
    carol, whose key we have but whom we never wrote to, is in a group of ours, added with it or later: her own word that she leaves is taken; the same said with another key, one that took hers' place with us since too, is not
} {*}$::mf::common -body {
    ::cg::hello
    set carol [::cg::known carol@example.com]
    set cj [::mf::contact c carol@example.com]
    set other [::tacky::openpgp keygen X carol@example.com]
    set out {}
    foreach how {created added} {
        if {$how eq "created"} {
            set room [c chatmail create_group -name Team -members [list [::cg::bob] $cj]]
        } else {
            set room [c chatmail create_group -name Team -members [list [::cg::bob]]]
            c chatmail add_member -room $room -jid $cj
        }
        ::mf::pump
        set gid [c chatmail GidOf $room]
        set peer [c chatmail Peer carol@example.com]
        foreach {key replaced} [list [dict get $other secret] 0 [dict get $other secret] 1 [dict get $carol secret] 0] {
            c chatmail SavePeer carol@example.com [expr {$replaced
                ? [dict replace $peer public_key [dict get $other public]] : $peer}]
            ::cg::feed c [::cg::mail carol@example.com $key [dict create to {ann@example.net bob@example.org} \
                text "Member carol@example.com was removed." date [clock seconds] \
                group [dict create id $gid name Team member_removed carol@example.com] member_removed carol@example.com]]
            lappend out [expr {"carol@example.com" in [::cg::members c $gid]}]
        }
    }
    set out
} -result {1 1 0 1 1 0}

test chatmail-the-stated-times-decide-not-the-mail {
    where the times are stated they alone say who is in (receive_imf.rs:2583-2594): bob adds dave with a list that still has carol, whose removal he had not heard of, and she stays out
} {*}$::mf::common -body {
    ::cg::hello
    set now [clock seconds]
    set in [expr {$now - 1000}]
    ::cg::says {ann@example.net carol@example.com} [dict create text one date [expr {$now - 100}]] {} [list $in $in]
    ::cg::says {ann@example.net} [dict create text two date [expr {$now - 90}]] {carol@example.com} [list $in [expr {$now - 90}]]
    ::cg::says {ann@example.net carol@example.com dave@example.com} [dict create text add member_added dave@example.com \
        date [expr {$now - 50}]] {} [list $in $in [expr {$now - 50}]]
    ::cg::members c $::cg::Gid
} -result {ann@example.net bob@example.org dave@example.com}

test chatmail-a-list-without-times-claims-none {
    a group first heard of by a mail that states no times: when its members came is not known (receive_imf.rs:2322-2336 adds them at 0), so a removal dated before that mail still counts, and our mail claims no time for them
} {*}$::mf::common -body {
    ::cg::hello
    ::cg::known carol@example.com
    ::cg::known dave@example.com
    set now [clock seconds]
    ::cg::says {ann@example.net carol@example.com dave@example.com} [dict create text one date [expr {$now - 10}]]
    ::cg::says {ann@example.net dave@example.com} [dict create text two date [expr {$now - 20}]] {carol@example.com} \
        [list 0 0 [expr {$now - 20}]]
    set out [list [::cg::members c $::cg::Gid]]
    c message send -chat $::cg::Room -body "hello"
    ::mf::pump
    set r [::cg::inside [lindex [::cg::written] end]]
    foreach {a t gone} [dict get $r group stamps] { lappend out $a [expr {$t == 0 ? 0 : $now - $t}] }
    set out
} -result {{ann@example.net bob@example.org dave@example.com} bob@example.org 10 dave@example.com 0 carol@example.com 20}

# ---- whose key, whose name -----------------------------------------------------------

test chatmail-compose-names-the-key-and-the-names-time {
    Chat-Group-Member-Added-Fpr, Chat-Group-Member-Removed-Fpr beside the address and Chat-Group-Name-Timestamp beside the name (mimefactory.rs:1504-1509, 1532-1558); the removed key and the time read back
} -body {
    set C ::tacky::xmpp::chatmail
    set f [string repeat A1 20]
    set base [dict create from {addr ann@example.net} to {bob@example.org} msgid Mr.x@example.net text hi \
        group {id abcdefghijk name Team name_stamp 1700000000}]
    set out {}
    foreach how {added removed} {
        set r [$C read [dict get [$C compose [dict merge $base [dict create member_$how carol@example.com member_${how}_fpr $f]]] message]]
        lappend out [expr {[::cg::H $r chat-group-member-$how-fpr] eq $f}] [dict get $r group name_stamp] \
            [expr {[dict get $r group member_removed_fpr] eq $f}]
    }
    set out
} -result {1 1700000000 0 1 1700000000 1}

test chatmail-our-changes-name-the-key-and-the-names-time {
    who is added or removed is named by the key too, and a group's name with the time it was given: core finds a removed member by the key (receive_imf.rs:2489-2497) and settles the name by the time (receive_imf.rs:2719-2760)
} {*}$::mf::common -body {
    ::cg::hello
    set carol [::cg::known carol@example.com]
    set cj [::mf::contact c carol@example.com]
    set room [c chatmail create_group -name Team -members [list [::cg::bob]]]
    ::mf::pump
    set r [::cg::inside [lindex [::cg::written] end]]
    set t0 [::cg::H $r chat-group-name-timestamp]
    set out [list [expr {[::cg::H $r chat-group-member-added-fpr] eq [e ox fingerprint]}] \
        [expr {[string is entier -strict $t0] && abs([clock seconds] - $t0) < 60}]]
    c chatmail add_member -room $room -jid $cj
    c chatmail remove_member -room $room -jid $cj
    c chatmail rename_group -room $room -name "Dream Team"
    ::mf::pump
    lassign [lmap m [lrange [::cg::written] end-2 end] { ::cg::inside $m }] add remove rename
    set f [string toupper [dict get $carol fpr]]
    lappend out [expr {[::cg::H $add chat-group-member-added-fpr] eq $f}] [expr {[::cg::H $remove chat-group-member-removed-fpr] eq $f}] \
        [expr {[::cg::H $rename chat-group-name-timestamp] > $t0}] [dict get [e chatmail Group [c chatmail GidOf $room]] name]
} -result {1 1 1 1 1 {Dream Team}}

test chatmail-a-groups-name-goes-by-its-time {
    the name with the newest Chat-Group-Name-Timestamp is the group's, whichever mail comes last; at one time the lesser of two names, that everybody ends with the same; a mail that states no time and says of no change renames nothing
} {*}$::mf::common -body {
    ::cg::hello
    set now [clock seconds]
    set say [list apply {{name at {stamp ""} {changed ""}} {
        ::cg::feed c [::cg::mail bob@example.org [e ox secret] [dict create text x date $at name_changed $changed \
            group [dict create id $::cg::Gid name $name]] [if {$stamp ne ""} {list [list Chat-Group-Name-Timestamp $stamp]}]]
        dict get [c chatmail Group $::cg::Gid] name
    }}]
    list [{*}$say One [expr {$now - 100}] [expr {$now - 500}]] [{*}$say Zero [expr {$now - 90}] [expr {$now - 600}]] \
        [{*}$say Two [expr {$now - 80}] [expr {$now - 400}]] [{*}$say Stale [expr {$now - 70}]] \
        [{*}$say Apple [expr {$now - 60}] [expr {$now - 400}]] [{*}$say Zebra [expr {$now - 50}] [expr {$now - 400}]] \
        [{*}$say Late [expr {$now - 450}] "" Two] [{*}$say New [expr {$now - 40}] "" Apple]
} -result {One One Two Two Apple Apple Apple New}

test chatmail-a-removal-is-of-the-key-it-names {
    Chat-Group-Member-Removed-Fpr says who is removed, whatever the address beside it: a key nobody in the group has removes nobody, another key at our address is not us, and a member's key under an earlier address is that member
} {*}$::mf::common -body {
    ::cg::hello
    set carol [::cg::known carol@example.com]
    set now [clock seconds]
    ::cg::says {ann@example.net carol@example.com} [dict create text one date [expr {$now - 100}]]
    set out {}
    foreach {addr fpr past} [list carol@example.com [string repeat 0 40] {} ann@example.net [string repeat 0 40] ann@example.net \
            carol@old.example [dict get $carol fpr] {}] {
        set h [list [list Chat-Group-Member-Removed-Fpr $fpr]]
        if {$past ne ""} { lappend h [list Chat-Group-Past-Members $past] }
        ::cg::feed c [::cg::mail bob@example.org [e ox secret] [dict create text bye date $now member_removed $addr \
            to [if {$past eq ""} {list ann@example.net carol@example.com} else {list carol@example.com}] \
            group [dict create id $::cg::Gid name Team]] $h]
        lappend out [::cg::members c $::cg::Gid]
    }
    set out
} -result {{ann@example.net bob@example.org carol@example.com} {ann@example.net bob@example.org carol@example.com} {ann@example.net bob@example.org}}

# ---- rows that wait --------------------------------------------------------------

# The account's key taken from client c, and given back.
proc ::cg::lock {} {
    set v [info object namespace c.ox]::Key
    set ::cg::Saved [set $v]
    set $v {}
    c ox Emit
}
proc ::cg::unlock {} {
    set [info object namespace c.ox]::Key $::cg::Saved
    c ox Emit
    ::mf::pump
}

test chatmail-a-row-that-waits-moves-when-it-opens {
    a mail that cannot be opened yet stands where the gateway got it (`received`); opened, it moves to the Date its sender signed, told as <Removed> and <New> under its one id, and rings no second time; `received` that lies ahead or weeks back is not believed
} {*}$::mf::common -body {
    ::cg::hello
    set now [clock seconds]
    set got [expr {$now - 3600}]
    set sent [expr {$now - 7200}]
    set mine [list apply {{text sent got} {
        ::cg::mail bob@example.org $::cg::Key [dict create text $text date $sent] {} $got
    }}]
    set ::cg::Key [e ox secret]
    set stanzas [list [{*}$mine held $sent $got] [{*}$mine ahead [expr {$now + 60}] [expr {$now + 9000}]] \
        [{*}$mine old [expr {$now + 60}] [expr {$now - 30 * 86400}]]]
    ::cg::lock
    foreach s $stanzas { ::cg::feed c $s }
    set waits [lmap r [::cg::rows c [::cg::bob]] { if {[dict get $r unreadable] ne "waiting"} continue; dict get $r timestamp }]
    set out [list [expr {[lindex $waits 0] == $got * 1000000}] [lmap t [lrange $waits 1 end] { expr {$t >= $now * 1000000} }]]
    set ::_emitted {}
    ::cg::unlock
    set row [lindex [lmap r [::cg::rows c [::cg::bob]] { if {[dict get $r body] ne "held"} continue; set r }] 0]
    lappend out [expr {[dict get $row timestamp] == $sent * 1000000}] [dict get $row unreadable] \
        [lmap e [::mf::events message <Removed>] { expr {[dict get $e -timestamp] == $got * 1000000} }] \
        [llength [lmap e [::mf::events message <New>] { if {[dict get $e -message timestamp] != $sent * 1000000} continue; set e }]] \
        [expr {[llength [lmap e [::mf::events notify <Notify>] { if {[dict get $e -body] ne "held"} continue; set e }]] <= 1}]
} -result {1 {1 1} 1 {} 1 1 1}

test chatmail-a-date-does-not-bury-a-row {
    a row that waited moves back to its signed Date by a week at the most, never forward: one dated a month ago stays where it stood, and so does one nobody signed
} {*}$::mf::common -body {
    ::cg::hello
    set now [clock seconds]
    set got [expr {$now - 60}]
    set stanzas [list [::cg::mail bob@example.org [e ox secret] [dict create text buried date [expr {$now - 30 * 86400}]] {} $got] \
        [::cg::mail bob@example.org [dict get [::tacky::openpgp keygen X x@evil.example] secret] \
            [dict create text unsigned date [expr {$now - 7200}]] {} [expr {$got + 5}]]]
    ::cg::lock
    foreach s $stanzas { ::cg::feed c $s }
    ::cg::unlock
    lmap r [::cg::rows c [::cg::bob]] {
        if {[dict get $r body] ni {buried unsigned}} continue
        list [dict get $r body] [expr {[dict get $r timestamp] / 1000000 - $got}]
    }
} -result {{buried 0} {unsigned 5}}

test chatmail-a-row-does-not-become-read-by-moving {
    the user reads the chat, then a mail that waited unread moves to a Date below where they read to: it stays unread (unread_again `waited`), is counted, and is read when the user reads it; one they had passed as a placeholder is not made unread, and in the group's chat it holds as in the contact's
} {*}$::mf::common -body {
    ::cg::hello
    set now [clock seconds]
    ::cg::says {ann@example.net} [dict create text start date [expr {$now - 9000}]]
    set mine [list ::cg::mail bob@example.org [e ox secret]]
    set held [{*}$mine [dict create text held date [expr {$now - 7200}]]]
    set inGroup [::cg::groupMail bob@example.org [e ox secret] {ann@example.net} [dict create text "held there" date [expr {$now - 7000}]]]
    set seen [{*}$mine [dict create text seen date [expr {$now - 7100}]]]
    set read [list apply {{chat} {
        c message mark_own_read -chat $chat -id [row_id_of c $chat [dict get [lindex [::cg::rows c $chat] end] timestamp]]
    }}]
    ::cg::lock
    ::cg::feed c $seen
    {*}$read [::cg::bob]
    {*}$read $::cg::Room
    ::cg::feed c $held
    ::cg::feed c $inGroup
    ::cg::unlock
    set out {}
    foreach {chat body} [list [::cg::bob] held [::cg::bob] seen $::cg::Room "held there"] {
        set r [lindex [lmap r [::cg::rows c $chat] { if {[dict get $r body] ne $body} continue; set r }] 0]
        lappend out [dict get $r unread_again]
    }
    lappend out [c message messagestore unreadCount [::cg::bob]] [c message messagestore unreadCount $::cg::Room]
    set ts [dict get [lindex [lmap r [::cg::rows c [::cg::bob]] { if {[dict get $r body] ne "held"} continue; set r }] 0] timestamp]
    c message mark_own_read -chat [::cg::bob] -id [row_id_of c [::cg::bob] $ts]
    lappend out [c message messagestore unreadCount [::cg::bob]]
} -result {waited {} waited 1 1 0}

# Mails of COUNT people nobody added to the group.
proc ::cg::outsiders {count {pad 0}} {
    set now [clock seconds]
    for {set i 1} {$i <= $count} {incr i} {
        set k [::tacky::openpgp keygen X p$i@example.com]
        ::cg::feed c [::cg::groupMail p$i@example.com [dict get $k secret] {ann@example.net bob@example.org} \
            [dict create text "words $i[string repeat x $pad]" date $now \
                autocrypt [::tacky::xmpp::chatmail::autocrypt header p$i@example.com [dict get $k public]]]]
    }
}
proc ::cg::waiting {count} {
    set out {}
    for {set i 1} {$i <= $count} {incr i} {
        lappend out {*}[lmap r [::cg::rows c [::mf::contact c p$i@example.com]] { dict get $r unreadable }]
    }
    return $out
}

set ::cg::bounded [list -setup {
    set saved {}
    foreach v {HELD_MAX HELD_BYTES HELD_MAX_SENDER HELD_BYTES_SENDER} { lappend saved $v [set ::tacky::xmpp::client::chatmail::$v] }
    eval [dict get $::mf::common -setup]
} -cleanup {
    eval [dict get $::mf::common -cleanup]
    foreach {v n} $saved { set ::tacky::xmpp::client::chatmail::$v $n }
}]

test chatmail-mails-of-unknown-signers-wait-by-number {
    the group's mails whose signer nobody named yet: past the bound the oldest is given up and stays the notice, without its ciphertext; the ones still waiting open when their signer is added, and are counted no more
} {*}$::cg::bounded -body {
    ::cg::hello
    set ::tacky::xmpp::client::chatmail::HELD_MAX 2
    ::cg::says {ann@example.net} [dict create text start date [expr {[clock seconds] - 100}]]
    ::cg::outsiders 3
    set out [list [::cg::waiting 3] [llength [c chatmail Keys held/*]]]
    set given [lindex [::cg::rows c [::mf::contact c p1@example.com]] 0]
    lappend out [dict get $given encryption] [string match *<encrypted* [dict get $given raw_xml]]
    ::cg::says {ann@example.net p1@example.com p3@example.com} [dict create text add member_added p3@example.com]
    lappend out [lsort [::cg::bodies c $::cg::Room]] [llength [c chatmail Keys held/*]]
} -result {{{} waiting waiting} 2 unreadable:urn:xmpp:openpgp:0 0 {add start {words 3}} 1}

test chatmail-mails-of-unknown-signers-wait-by-size-and-time {
    the same by the bytes of what waits, and after 14 days at the next sign-in; what waits for the account's own key is under neither bound
} {*}$::cg::bounded -body {
    ::cg::hello
    set ::tacky::xmpp::client::chatmail::HELD_BYTES 1
    ::cg::says {ann@example.net} [dict create text start date [expr {[clock seconds] - 100}]]
    ::cg::outsiders 2
    # The newest is kept, alone.
    set out [list [::cg::waiting 2]]
    set key [lindex [c chatmail Keys held/*] 0]
    c chatmail Put $key [dict replace [c chatmail Get $key] at [expr {[clock seconds] - 15 * 86400}]]
    set s [::cg::mail bob@example.org [e ox secret] {text later}]
    ::cg::lock
    ::cg::feed c $s
    c chatmail Prune
    lappend out [::cg::waiting 2] [llength [c chatmail Keys held/*]] [dict get [lindex [::cg::rows c [::cg::bob]] end] unreadable]
    ::cg::unlock
    set out
} -result {{{} waiting} {{} {}} 0 waiting}

# STANZA as the archive has it under ID, a page of its own.
proc ::cg::paged {chat stanza id} {
    set res [j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [rfc3339 [clock seconds]]
            j #as-is [dict replace $stanza ns jabber:client]
        }
    }]
    lassign [c message IngestMamBatch $chat [dict create messages [list $res]]] parsed toStore
    c message messagestore store $toStore
    ::mf::pump
}

test chatmail-a-mail-that-waits-may-come-twice {
    one mail live and then from the archive, one from the archive and then live, one in two pages: each goes on waiting as it did, and opens when its signer is in the group
} {*}$::mf::common -body {
    ::cg::hello
    ::cg::says {ann@example.net} [dict create text start date [expr {[clock seconds] - 100}]]
    set k [::tacky::openpgp keygen X p1@example.com]
    set chat [::mf::contact c p1@example.com]
    foreach n {1 2 3} {
        set s [::cg::groupMail p1@example.com [dict get $k secret] {ann@example.net bob@example.org} [dict create text "words $n" \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header p1@example.com [dict get $k public]]]]
        switch $n {
            1 { ::cg::feed c $s; ::cg::paged $chat $s a1 }
            2 { ::cg::paged $chat $s a2; ::cg::feed c $s }
            3 { ::cg::paged $chat $s a3; ::cg::paged $chat $s b3 }
        }
    }
    set out [list [::cg::waiting 1] [llength [c chatmail Keys held/*]]]
    ::cg::says {ann@example.net p1@example.com} [dict create text add member_added p1@example.com date [expr {[clock seconds] + 1}]]
    lappend out [lsort [::cg::bodies c $::cg::Room]] [llength [c chatmail Keys held/*]]
} -result {{waiting waiting waiting} 3 {add start {words 1} {words 2} {words 3}} 0}

test chatmail-an-old-date-lets-nobody-in {
    somebody never in the group dates a mail before its last change: it waits like any other; what a former member wrote before the removal is shown, one we only heard of among the past members too, and what they date after it is a notice
} {*}$::mf::common -body {
    ::cg::hello
    set now [clock seconds]
    set in [expr {$now - 1000}]
    # carol was in it and is out, by the first mail we have of the group.
    ::cg::says {ann@example.net} [dict create text start date [expr {$now - 10}]] {carol@example.com} [list $in [expr {$now - 100}]]
    foreach {n addr at} [list 1 p1@example.com [expr {$now - 500}] 2 carol@example.com [expr {$now - 500}] 3 carol@example.com [expr {$now - 50}]] {
        set k [::tacky::openpgp keygen X $addr]
        ::cg::feed c [::cg::groupMail $addr [dict get $k secret] {ann@example.net bob@example.org} [dict create text "words $n" date $at \
            autocrypt [::tacky::xmpp::chatmail::autocrypt header $addr [dict get $k public]]]]
    }
    list [::cg::waiting 1] [lsort [::cg::bodies c $::cg::Room]] [lmap r [::cg::rows c [::mf::contact c carol@example.com]] { dict get $r unreadable }]
} -result {waiting {start {words 2}} {{}}}

test chatmail-what-waits-is-not-let-in-by-another-change {
    a mail of somebody not in the group waits; a later change of the group that does not name them lets it in no more than before
} {*}$::cg::bounded -body {
    ::cg::hello
    set now [clock seconds]
    ::cg::says {ann@example.net} [dict create text start date [expr {$now - 100}]]
    set k [::tacky::openpgp keygen X p1@example.com]
    ::cg::feed c [::cg::groupMail p1@example.com [dict get $k secret] {ann@example.net bob@example.org} [dict create text "words" date [expr {$now - 50}] \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header p1@example.com [dict get $k public]]]]
    ::cg::says {ann@example.net dave@example.com} [dict create text add member_added dave@example.com date $now]
    set out [list [::cg::waiting 1] [lsort [::cg::bodies c $::cg::Room]]]
    ::cg::says {ann@example.net dave@example.com p1@example.com} [dict create text more member_added p1@example.com date [expr {$now + 1}]]
    lappend out [lsort [::cg::bodies c $::cg::Room]]
} -result {waiting {add start} {add more start words}}

test chatmail-one-sender-does-not-fill-what-waits {
    one address sends mail after mail to the group nobody added it to: its own oldest are given up, by number and by bytes, and somebody else's older one still waits and opens
} {*}$::cg::bounded -body {
    ::cg::hello
    ::cg::says {ann@example.net} [dict create text start date [expr {[clock seconds] - 100}]]
    ::cg::outsiders 1
    set out {}
    foreach {n bytes} {2 100000000 100 1} {
        set ::tacky::xmpp::client::chatmail::HELD_MAX_SENDER $n
        set ::tacky::xmpp::client::chatmail::HELD_BYTES_SENDER $bytes
        set k [::tacky::openpgp keygen X flood@example.com]
        for {set i 0} {$i < 4} {incr i} {
            ::cg::feed c [::cg::groupMail flood@example.com [dict get $k secret] {ann@example.net bob@example.org} \
                [dict create text "flood $i" date [clock seconds] \
                    autocrypt [::tacky::xmpp::chatmail::autocrypt header flood@example.com [dict get $k public]]]]
        }
        lappend out [lmap r [lrange [::cg::rows c [::mf::contact c flood@example.com]] end-3 end] { dict get $r unreadable }] \
            [dict get [lindex [::cg::rows c [::mf::contact c p1@example.com]] 0] unreadable]
    }
    ::cg::says {ann@example.net p1@example.com} [dict create text add member_added p1@example.com]
    lappend out [expr {"words 1" in [::cg::bodies c $::cg::Room]}]
} -result {{{} {} waiting waiting} waiting {{} {} {} waiting} waiting 1}

test chatmail-one-message-id-is-one-that-waits {
    five senders under one Message-ID, and one sender with one Message-ID for five mails: as many rows wait as are counted, so the bounds hold; the first still opens
} {*}$::cg::bounded -body {
    ::cg::hello
    ::cg::says {ann@example.net} [dict create text start date [expr {[clock seconds] - 100}]]
    set k [::tacky::openpgp keygen X same@example.com]
    for {set i 0} {$i < 5} {incr i} {
        foreach {from key id} [list p$i@example.com [::tacky::openpgp keygen X p$i@example.com] one@localhost same@example.com $k two@localhost] {
            ::cg::feed c [::cg::groupMail $from [dict get $key secret] {ann@example.net bob@example.org} \
                [dict create text "$from $i" date [clock seconds] msgid $id \
                    autocrypt [::tacky::xmpp::chatmail::autocrypt header $from [dict get $key public]]]]
        }
    }
    set wait [lmap r [c message messagestore waitingRows 100] { dict get $r chat_jid }]
    set out [list [llength $wait] [llength [c chatmail Keys held/*]] [llength [::cg::rows c [::mf::contact c same@example.com]]]]
    ::cg::says {ann@example.net p0@example.com} [dict create text add member_added p0@example.com]
    lappend out [expr {"p0@example.com 0" in [::cg::bodies c $::cg::Room]}] [llength [c message messagestore waitingRows 100]]
} -result {2 2 1 1 1}

# ---- contacts of our own domain ---------------------------------------------------

test chatmail-an-own-domain-address-is-a-contact-by-its-key {
    somebody who uses the Delta Chat app on our own server: known by a key they are a contact of the gateway like any other, and written to encrypted; without one the message is refused before it is written ({CHATMAIL NO_KEY}), and nothing goes out, least of all in the clear
} {*}$::mf::common -body {
    ::cg::hello
    set dave [::cg::known dave@example.net]
    set out {}
    foreach a {dave@example.net erin@example.net} {
        set n [llength [::cg::written]]
        set refused [list [catch {c message send -chat [::mf::contact c $a] -body "hello neighbour"}] [lrange $::errorCode 0 2]]
        ::mf::pump
        lappend out [lmap m [lrange [::cg::written] $n end] {
            list [xsearch $m mail to -gather body] [expr {[xsearch $m mail encrypted -get node] ne ""}]
        }]
    }
    lappend out $refused [llength [::cg::rows c [::mf::contact c erin@example.net]]]
    ::cg::feed c [::cg::mail dave@example.net [dict get $dave secret] {text "hello ann"}]
    lappend out [dict get [lindex [::cg::rows c [::mf::contact c dave@example.net]] end] body]
} -result {{{dave@example.net 1}} {} {1 {CHATMAIL NO_KEY erin@example.net}} 0 {hello ann}}

test chatmail-one-mail-does-not-grow-the-past-members-without-bound {
    one mail of a member that states five hundred past members with their times: the group keeps at most two hundred of them and no time of anybody else
} {*}$::mf::common -body {
    ::cg::hello
    set now [clock seconds]
    set pn 0
    set past [lmap n [lrepeat 500 x] { string cat p[incr pn]@example.com }]
    ::cg::says {ann@example.net} [dict create text hi date [expr {$now - 100}]] {} [list [expr {$now - 500}]]
    ::cg::says {ann@example.net} [dict create text "many gone" date [expr {$now - 50}]] $past \
        [list [expr {$now - 500}] {*}[lrepeat 500 [expr {$now - 200}]]]
    set g [c chatmail Group $::cg::Gid]
    list [expr {[dict size [dict getdef $g former {}]] <= 200}] \
        [expr {[dict size [dict getdef $g times {}]] <= 200 + [llength [dict get $g members]]}] \
        [lsort [dict get $g members]]
} -result {1 1 {ann@example.net bob@example.org}}

::tcltest::cleanupTests
