# Strangers at a mail gateway the account is registered with (since
# 1.5.0-rc2): anybody who can write a mail is its user, so the gateway in the
# roster vouches for nobody (message.tcl IsStranger, MailGateway); it says of
# each mail whether its sender is a contact (<mail contact='true'/>). On the
# two accounts of chatmail_fixture.tcl.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

set ::mf::common [::mf::makeEnv]

namespace eval ::st {}
# The account registered with its gateway, strangers shut out.
proc ::st::up {{strangers 0}} {
    ::mf::up
    ::mf::keys
    c roster StoreItem [j item -jid delta.example.net -subscription both]
    c setting set -key messages_from_strangers -value $strangers
    set ::st::Key [::tacky::openpgp keygen X carol@example.com]
}
proc ::st::carol {} { ::mf::contact c carol@example.com }
# A sealed mail of carol's as the gateway hands it to c; ATTRS go on <mail/>.
proc ::st::mail {text attrs {more {}}} {
    set id [binary encode hex [::tacky::crypto::random 12]]@example.com
    set msg [dict get [::tacky::xmpp::chatmail compose [dict merge [dict create from {addr carol@example.com name Carol} \
        to {ann@example.net} msgid $id text $text \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $::st::Key public]]] $more]] message]
    set ct [::tacky::openpgp encrypt $msg -to [list [c ox public]] -sign [dict get $::st::Key secret]]
    j message -type chat -from [carol] -to ann@example.net -id $id {
        j mail -ns $::mf::NS -id $id -from carol@example.com -chat true {*}$attrs {
            j to -body ann@example.net
            j encrypted -body [binary encode base64 $ct]
        }
        j body -body "Encrypted message from Delta Chat"
        j origin-id -ns urn:xmpp:sid:0 -id $id
    }
}
proc ::st::feed {st} { c conn feed $st; ::mf::pump }
proc ::st::bodies {{chat ""}} {
    if {$chat eq ""} { set chat [carol] }
    lmap r [c message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne "" || [dict get $r attached_ts] != 0} continue
        dict get $r body
    }
}
# FROM asks to be a contact: {-preauth -reason} of what the app is told.
proc ::st::asks {from} {
    set ::_emitted {}
    c conn feed [j presence -type subscribe -from $from]
    ::mf::pump
    set out {}
    foreach e $::_emitted {
        if {[dict getdef $e -jid ""] ne $from || [dict getdef $e -type ""] ne "subscribe"} continue
        lappend out [dict get $e -preauth] [dict get $e -reason]
    }
    return $out
}

# What the app is asked about, and the request notices of the chat.
proc ::st::asked {} {
    list [lmap e $::_emitted {
        if {[dict getdef $e -type ""] ne "subscribe" || ![dict exists $e -preauth]} continue
        list [dict get $e -jid] [dict get $e -preauth] [dict get $e -nick]
    }] [llength [lsearch -all [lmap r [c message messagestore rows [carol]] { dict getdef $r notice "" }] *subscription_request*]]
}

test chatmail-the-gateway-in-the-roster-lets-in-no-stranger {
    with strangers off and the gateway in the roster at both, a stranger's mail is dropped; one the gateway calls a contact's is shown, and the next without that word is not
} {*}$::mf::common -body {
    ::st::up
    set out {}
    foreach {text attrs} {one {} two {-contact true} three {-contact false} four {-contact true}} {
        ::st::feed [::st::mail $text $attrs]
        lappend out [::st::bodies]
    }
    set out
} -result {{} two two {two four}}

test chatmail-strangers-let-in-write-as-before {
    with strangers on a mail needs no word of the gateway's
} {*}$::mf::common -body {
    ::st::up 1
    ::st::feed [::st::mail one {}]
    ::st::bodies
} -result one

test chatmail-who-is-no-stranger-by-ourselves {
    the gateway saying nothing (an older one): a contact in the roster, somebody asked to be one and somebody written to first are let in
} {*}$::mf::common -body {
    set out {}
    ::st::up
    c roster StoreItem [j item -jid [::st::carol] -subscription none]
    ::st::feed [::st::mail none {}]
    lappend out [::st::bodies]
    c roster StoreItem [j item -jid [::st::carol] -subscription none -ask subscribe]
    ::st::feed [::st::mail asked {}]
    lappend out [::st::bodies]
    c roster StoreItem [j item -jid [::st::carol] -subscription from]
    ::st::feed [::st::mail from {}]
    lappend out [::st::bodies]
    c roster StoreItem [j item -jid [::st::carol] -subscription none]
    c message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid [::st::carol] \
        from_jid ann@example.net body "I wrote first" own_id o1 server_status ""]]
    ::st::feed [::st::mail answer {}]
    lappend out [expr {"answer" in [::st::bodies]}]
} -result {{} asked {asked from} 1}

test chatmail-a-stranger-s-request-is-a-question {
    the contact request of a mail gateway's user: with strangers off asked of the user and shown in the chat, nothing sent; with strangers on, or of one the gateway calls a contact, approved unasked as any gateway's
} {*}$::mf::common -body {
    set out {}
    foreach {strangers known} {0 0 1 0 0 1} {
        if {[llength $out]} { c roster StoreItem [j item -jid [::st::carol] -subscription remove] }
        if {![llength $out]} { ::st::up $strangers } else { c setting set -key messages_from_strangers -value $strangers }
        if {$known} { ::st::feed [::st::mail hello {-contact true}] }
        lappend out [::st::asks [::st::carol]] \
            [llength [lsearch -all [lmap r [c message messagestore rows [::st::carol]] { dict getdef $r notice "" }] *subscription_request*]]
    }
    set out
} -result {{0 {}} 1 {1 transport} 1 {1 transport} 1}

test chatmail-a-contact-s-request-says-so-itself {
    just linked, the gateway not in the roster yet, strangers off: the request the gateway marks as a contact's is approved unasked and their mail is shown; one without the mark, or with it from a domain that is no mail gateway, is a question
} {*}$::mf::common -body {
    ::st::up
    c roster StoreItem [j item -jid delta.example.net -subscription remove]
    set out {}
    foreach {from mark} [list [::st::carol] {-contact true} {dave\40example.com@delta.example.net} {} {eve\40example.com@evil.example} {-contact true}] {
        set ::_emitted {}
        c conn feed [j presence -type subscribe -from $from { j mail -ns $::mf::NS {*}$mark }]
        ::mf::pump
        lappend out [lmap e $::_emitted {
            if {[dict getdef $e -jid ""] ne $from || [dict getdef $e -type ""] ne "subscribe"} continue
            dict get $e -preauth }]
    }
    ::st::feed [::st::mail hello {-contact true}]
    lappend out [::st::bodies]
} -result {1 0 0 hello}

test chatmail-kept-requests-come-before-the-gateway-has-spoken {
    at the sign-in the server hands over kept requests, and a first mail, before the domain has answered what it is: those the gateway marks as contacts' wait for that and are approved, the stranger's is a question, the marked mail is shown; where the domain never answers they are questions in the end
} {*}$::mf::common -body {
    c setting set -key messages_from_strangers -value 0
    set out {}
    set asks { lsort [lmap e $::_emitted { if {[dict getdef $e -type ""] ne "subscribe" || ![dict exists $e -preauth]} continue; list [string range [dict get $e -jid] 0 2] [dict get $e -preauth] }] }
    set kept {
        foreach {who mark} {ann1 {-contact true} bea1 {-contact true} str1 {}} {
            c conn feed [j presence -type subscribe -from [::mf::contact c $who@example.com] { j mail -ns $::mf::NS {*}$mark }]
        }
    }
    c roster StoreItem [j item -jid delta.example.net -subscription both]
    set ::_emitted {}
    c conn fire_ready 0
    eval $kept
    lappend out [eval $asks]
    ::mf::pump
    lappend out [eval $asks]
    # The same with no gateway that answers.
    foreach k [concat [c chatmail Keys gw/*] [c chatmail Keys contact/*] [c chatmail Keys home]] { c chatmail Del $k }
    set [info object namespace c.chatmail]::Gw {}
    set [info object namespace c.chatmail]::Served 0
    set ::_emitted {}
    foreach who {cat1 dan1} { c conn feed [j presence -type subscribe -from [::mf::contact c $who@example.com] { j mail -ns $::mf::NS -contact true }] }
    lappend out [eval $asks]
    c chatmail EarlyEnd
    lappend out [eval $asks]
} -result {{} {{ann 1} {bea 1} {str 0}} {} {{cat 0} {dan 0}}}

test chatmail-a-plain-message-with-the-mark-stays-plain {
    a message the gateway opened itself comes as an ordinary one with an empty <mail contact='true'/>: shown with strangers off, its correction and reaction taken, its sender a contact; the same without the mark is a stranger's
} {*}$::mf::common -body {
    ::st::up
    set send [list apply {{id mark kids} {
        ::st::feed [j message -type chat -from [::st::carol] -to ann@example.net -id $id {
            foreach k $kids { j #as-is $k }
            j origin-id -ns urn:xmpp:sid:0 -id $id
            if {$mark} { j mail -ns $::mf::NS -contact true }
        }]
    }}]
    {*}$send p0 0 [list [j body -body "not marked"]]
    set out [list [::st::bodies] [lindex [::st::asked] 0]]
    # A stranger's, with the element and no word: asked about, not shown.
    set ::_emitted {}
    ::st::feed [j message -type chat -from [::st::carol] -to ann@example.net -id q0 { j body -body "a stranger's"; j mail -ns $::mf::NS }]
    lappend out [::st::bodies] [llength [lindex [::st::asked] 0]] [c chatmail Get peer/carol@example.com]
    {*}$send p1 1 [list [j body -body "helo"]]
    {*}$send p2 1 [list [j body -body "hello"] [j replace -ns urn:xmpp:message-correct:0 -id p1]]
    {*}$send p3 1 [list [j reactions -ns urn:xmpp:reactions:0 -id p1 { j reaction -body \U1F44D }]]
    set row [lindex [c message messagestore rows [::st::carol]] end]
    lappend out [::st::bodies] [llength [dict get [lindex [c message messagestore get ids [::st::carol] [list [dict get $row timestamp]]] 0] reactions]] \
        [c chatmail KeptOut carol@example.com]
} -result {{} {} {} 1 {} hello 2 0}

test chatmail-a-domain-we-write-mails-through-is-a-mail-gateway {
    a gateway that chatmail knows for one is a mail gateway to the stranger rule though neither a contact request nor our server's list said so; another domain is not
} {*}$::mf::common -body {
    ::st::up
    array unset [c roster info vars MailSaid]
    set [c search info vars Services] {}
    lmap d {delta.example.net tg.example.net} { c message MailGateway x@$d }
} -result {1 0}

test chatmail-other-gateways-vouch-as-before {
    a gateway that is none of mail's (a Telegram one), before and after it said what it is, vouches for its users; so does one with a Matrix user's escaped address
} {*}$::mf::common -body {
    ::st::up
    foreach d {tg.example.net mx.example.net} { c roster StoreItem [j item -jid $d -subscription both] }
    set out {}
    foreach from [list 12345@tg.example.net {\40eve\3aexample.com@mx.example.net} {bob\40host@tg.example.net}] {
        foreach t {before after} {
            ::st::feed [j message -type chat -from $from -id $t { j body -body $t }]
        }
        lappend out [::st::bodies $from]
    }
    set out
} -result {{before after} {before after} {before after}}

test chatmail-strangers-in-the-archive-by-each-mail-s-word {
    archived mails are judged each by the gateway's word on it
} {*}$::mf::common -body {
    ::st::up
    set out {}
    foreach {t attrs} {old {} known {-contact true}} {
        lappend out [c message ArchiveStrangerBlocked [::st::carol] [::st::carol] [::st::mail $t $attrs]]
    }
    set out
} -result {1 0}

test chatmail-the-chat-of-a-stranger-opened-reads-nothing {
    a page of the archive asked for one chat: all of it held back while each mail is a stranger's, read where one is a contact's
} {*}$::mf::common -body {
    ::st::up
    set out {}
    foreach attrs {{} {-contact true}} {
        set page [dict create complete 1 messages [lmap t {one two} {
            set m [::st::mail $t [if {$t eq "two"} {set attrs}]]
            j result -ns urn:xmpp:mam:2 -id a$t { j forwarded -ns urn:xmpp:forward:0 { j delay -ns urn:xmpp:delay -stamp 2026-12-01T10:00:00Z; j #as-is $m } }
        }]]
        lappend out [c message PageWithheld [::st::carol] $page]
    }
    set out
} -result {1 0}

foreach {how yes} {
    asked {c roster OnPush [j iq -type set -id p1 { j query -ns jabber:iq:roster { j item -jid [::st::carol] -subscription none -ask subscribe } }]}
    contact {c chatmail ContactIs [::st::carol] carol@example.com 1}
} {
    foreach opened {0 1} {
        test chatmail-a-yes-brings-what-was-held-back-$how-$opened "
            mails dropped live[if {$opened} {string cat {, the chat opened between them}}]: after the yes ($how) all are there, opened, each once, in order
        " {*}$::mf::common -body [string map [list @YES@ $yes @OPENED@ $opened] {
            ::st::up
            set arch {}
            foreach t {one two three four} {
                set us [tacky::clock microseconds]
                set m [::st::mail $t {}]
                lappend arch a$t $us $m
                if {@OPENED@ && $t in {two four}} {
                    ::mf::pump
                    c message history -chat [::st::carol] -before "" -limit 50 -command list
                    tacky_mam_serve $arch 100 c
                }
                ::st::feed [dict replace $m children [concat [dict get $m children] \
                    [list [j stanza-id -ns urn:xmpp:sid:0 -id a$t -by ann@example.net]]]]
                after 2
            }
            set before [::st::bodies]
            c conn clear
            @YES@
            tacky_mam_serve $arch 100 c
            ::mf::pump
            list $before [::st::bodies] [c message StrangerDropped list]
        }] -result {{} {one two three four} {}}
    }
}

test chatmail-one-verified-meanwhile-is-asked-for-at-the-walk-s-end {
    a stranger whose mails were dropped, whose key is verified then without a word of the roster's or the gateway's: the end of the account's next walk asks for all of them
} {*}$::mf::common -body {
    ::st::up
    set arch {}
    foreach t {one two} {
        set us [tacky::clock microseconds]
        set m [::st::mail $t {}]
        lappend arch a$t $us $m
        ::st::feed [dict replace $m children [concat [dict get $m children] \
            [list [j stanza-id -ns urn:xmpp:sid:0 -id a$t -by ann@example.net]]]]
        after 2
    }
    set out [list [::st::bodies] [llength [c message StrangerDropped list]]]
    c chatmail Put peer/carol@example.com [dict replace [c chatmail Get peer/carol@example.com] verified_key ABCD]
    c conn clear
    c message AskAdmitted
    tacky_mam_serve $arch 100 c
    ::mf::pump
    lappend out [llength [::st::bodies]] [c message StrangerDropped list]
} -result {{} 1 2 {}}

test chatmail-a-kept-out-stranger-gets-nothing-and-a-contact-does {
    who is kept out is told nothing of us (KeptOut); one the gateway calls a contact is no stranger to a receipt or a call either
} {*}$::mf::common -body {
    ::st::up
    set call [j message -type chat -from [::st::carol]]
    set out [list [c chatmail KeptOut carol@example.com] [c message CallStrangerBlocked [::st::carol] $call]]
    ::st::feed [::st::mail hi {-contact true}]
    lappend out [c chatmail KeptOut carol@example.com] [c message CallStrangerBlocked [::st::carol] $call]
    ::st::feed [::st::mail bye {}]
    lappend out [c chatmail KeptOut carol@example.com]
} -result {1 1 0 0 1}

test chatmail-the-locked-tier-has-the-same-rule {
    the hints a full client leaves: a mail gateway's stranger is not told of, one it calls a contact is, by the mail's word or as kept; another gateway's user is
} {*}$::mf::common -body {
    ::st::up
    c chatmail NoteContact [::st::mail x {-contact true}] [xsearch [::st::mail x {-contact true}] mail -get node]
    set hints [::tacky::callinbox::make_hints 0 [c chatmail Familiar] {delta.example.net tg.example.net} 0 {} 0 "" 0 {} 0 {delta.example.net}]
    set told [list apply {{hints from attrs} {
        set st [j message -type chat -from $from -to ann@example.net -id x {
            j mail -ns $::mf::NS -from a@b.example {*}$attrs { j encrypted -body AAAA }
            j body -body "Encrypted message"
        }]
        expr {[::tacky::callinbox::tell $st ann@example.net/phone "" $hints] ne ""}
    }} $hints]
    list [c chatmail Familiar] [{*}$told [::st::carol] {}] [{*}$told {dave\40example.com@delta.example.net} {}] \
        [{*}$told {dave\40example.com@delta.example.net} {-contact true}] [{*}$told 1@tg.example.net {}] \
        [{*}$told {dave\40example.com@tg.example.net} {}]
} -result {{{carol\40example.com@delta.example.net}} 1 0 1 1 1}

proc ::st::nick {st} { dict set st children [linsert [dict get $st children] end [j nick -ns http://jabber.org/protocol/nick -body Carol]]; return $st }

test chatmail-a-stranger-s-first-mail-asks-once {
    the gateway asks nothing for a stranger, so the first mail of theirs that is dropped does: one request, with their name, however many mails; told again while nobody answered at the first sign-in of a new start of the app, and where that runs on once a day, at a sign-in or with the next mail, not at every one; never after a refusal; nothing goes to them
} {*}$::mf::common -body {
    ::st::up
    array unset ::tacky::xmpp::client::chatmail::AskTold
    set ::_emitted {}
    foreach t {one two three} { ::st::feed [::st::nick [::st::mail $t {}]] }
    set out [list [::st::asked] [::st::bodies]]
    # A sign-in again; one a day later; a mail then, and one a day later; a
    # sign-in of a new start and the next one.
    set told ::tacky::xmpp::client::chatmail::AskTold
    foreach {what how} {same ready  day ready  same mail  day mail  new ready  same ready} {
        switch $what {
            day { foreach k [array names $told] { incr ${told}($k) -86400 } }
            new { array unset $told }
        }
        set ::_emitted {}
        # (The roster tells the same question once a minute.)
        set ::tacky_roster::SubscribeRepeatMs 0
        if {$how eq "ready"} { c conn fire_ready 0 } else { ::st::feed [::st::mail again$what {}] }
        ::mf::pump
        lappend out [llength [lindex [::st::asked] 0]]
    }
    set ::tacky_roster::SubscribeRepeatMs 60000
    lappend out [lindex [::st::asked] 1]
    set mails [llength [::mf::mails c]]
    c roster deny -jid [::st::carol]
    set ::_emitted {}
    ::st::feed [::st::mail four {}]
    c conn fire_ready 0
    ::mf::pump
    lappend out [::st::asked] [::st::bodies] [expr {[llength [::mf::mails c]] - $mails}]
} -result {{{{{carol\40example.com@delta.example.net} 0 Carol}} 1} {} 0 1 0 1 1 0 1 {{} 1} {} 0}

test chatmail-a-refused-stranger-is-not-asked-about-again {
    the user says no to the question of a stranger's first mail: their next mails ask nothing, a day later and at a sign-in neither
} {*}$::mf::common -body {
    ::st::up
    array unset ::tacky::xmpp::client::chatmail::AskTold
    set ::_emitted {}
    ::st::feed [::st::mail one {}]
    set out [llength [lindex [::st::asked] 0]]
    c roster deny -jid [::st::carol]
    set told ::tacky::xmpp::client::chatmail::AskTold
    set was $::tacky_roster::SubscribeRepeatMs
    set ::tacky_roster::SubscribeRepeatMs 0
    try {
        foreach how {mail ready} {
            foreach k [array names $told] { incr ${told}($k) -86401 }
            set ::_emitted {}
            if {$how eq "ready"} { c conn fire_ready 0 } else { ::st::feed [::st::mail two {}] }
            ::mf::pump
            lappend out [llength [lindex [::st::asked] 0]]
        }
    } finally { set ::tacky_roster::SubscribeRepeatMs $was }
    set out
} -result {1 0 0}

test chatmail-a-flood-of-strangers-is-a-handful-of-questions {
    forty strangers in one day are twenty questions; a day later one of those left out asks with their next mail; of those asked about no more than ASKED_MAX are remembered, the oldest forgotten first, and a full list keeps nobody new out
} {*}$::mf::common -body {
    ::st::up
    set ask [list apply {{who} {
        c chatmail AskAbout [j message -type chat -from [::mf::contact c $who@example.com] { j mail -ns $::mf::NS -from $who@example.com }]
        ::mf::pump
    }}]
    set count { llength [lsearch -all [lmap e $::_emitted { dict getdef $e -type "" }] subscribe] }
    set ::_emitted {}
    for {set i 0} {$i < 40} {incr i} { {*}$ask s$i }
    set out [list [eval $count] [llength [c chatmail Keys ask/*]]]
    foreach k [c chatmail Keys ask/*] { c chatmail Put $k [dict replace [c chatmail Get $k] at [expr {[clock seconds] - 90000}]] }
    set ::_emitted {}
    {*}$ask s39
    lappend out [eval $count]
    for {set i 0} {$i < 500} {incr i} { c chatmail Put ask/old$i@example.com [dict create state done at [expr {1000 + $i}] nick ""] }
    set ::_emitted {}
    {*}$ask late
    lappend out [eval $count] [llength [c chatmail Keys ask/*]] [llength [c chatmail Keys ask/late@example.com]] [llength [c chatmail Keys ask/old0@example.com]]
} -result {20 20 1 1 500 1 0}

test chatmail-a-yes-to-a-stranger-lets-them-in {
    the user accepts: subscribed and a subscribe of ours go out, their next mail is shown, no second question
} {*}$::mf::common -body {
    ::st::up
    ::st::feed [::st::mail one {}]
    c conn clear
    c roster approve -jid [::st::carol]
    set sent [lmap s [c conn get_written] { if {[dict get $s tag] ne "presence"} continue; list [xsearch $s -get @type] [xsearch $s -get @to] }]
    c roster StoreItem [j item -jid [::st::carol] -subscription none -ask subscribe]
    set ::_emitted {}
    ::st::feed [::st::mail two {}]
    list $sent [::st::bodies] [lindex [::st::asked] 0]
} -result {{{subscribed {carol\40example.com@delta.example.net}} {subscribe {carol\40example.com@delta.example.net}}} two {}}

# Bob makes a group of ann, carol and himself, their keys named.
proc ::st::bobStarts {} {
    set id start1@example.org
    set msg [dict get [::tacky::xmpp::chatmail compose [dict create from {addr bob@example.org} \
        to {ann@example.net carol@example.com} msgid $id text start group [dict create id abcdefghijk name Team]]] message]
    set msg "Chat-Group-Member-Fpr: [c ox fingerprint] [dict get $::st::Key fpr]\r\n$msg"
    set ct [::tacky::openpgp encrypt $msg -to [list [c ox public]] -sign [e ox secret]]
    feed [j message -type chat -from [::mf::contact c bob@example.org] -to ann@example.net -id $id {
        j mail -ns $::mf::NS -id $id -from bob@example.org -chat true -contact true {
            j to -body ann@example.net
            j encrypted -body [binary encode base64 $ct]
        }
        j body -body "Encrypted message from Delta Chat"
    }]
}

test chatmail-a-member-s-group-mail-asks-nothing {
    carol, a member of a group of ours but nobody's contact, writes in it: shown there and no question; her first mail to us alone is one, and so is one that starts a group of her own
} {*}$::mf::common -body {
    ::st::up 1
    set g [list group [dict create id abcdefghijk name Team] to {ann@example.net bob@example.org}]
    ::mf::firstWord e c "hello"
    c message send -chat [::mf::contact c bob@example.org] -body "hi bob"
    ::mf::pump
    ::st::bobStarts
    c setting set -key messages_from_strangers -value 0
    set ::_emitted {}
    ::st::feed [::st::mail "in the group" {} $g]
    set out [list [lindex [::st::asked] 0] [expr {"in the group" in [::st::bodies abcdefghijk@delta.example.net?join]}]]
    ::st::feed [::st::mail "to ann" {}]
    lappend out [llength [lindex [::st::asked] 0]]
    c chatmail Del ask/carol@example.com
    set ::_emitted {}
    # (With a name: the roster tells the same question once a minute.)
    ::st::feed [::st::nick [::st::mail "a new group" {} {group {id zyxwvutsrqp name Other}}]]
    lappend out [llength [lindex [::st::asked] 0]]
} -result {{} 1 1 1}

test chatmail-archived-strangers-are-asked-about-after-the-sync {
    a stranger's mails of the last 30 days from the archive: one question once the sync is over, none for an older one, none where the sync showed we wrote to them
} {*}$::mf::common -body {
    ::st::up
    set now [tacky::clock microseconds]
    set out {}
    foreach {days wrote} {40 0 2 1 2 0} {
        catch {c chatmail Del ask/carol@example.com}
        set ::_emitted {}
        set ::st::Busy 1
        oo::objdefine c.message { method Quiet {jid} { set ::st::Busy }; export Quiet }
        c chatmail Admitted [::st::mail x {}] [expr {$now - $days * 86400 * 1000000}] [list [::st::carol] {a "" b} server]
        ::mf::pump
        set during [llength [lindex [::st::asked] 0]]
        set ::st::Busy 0
        if {$wrote} { c roster StoreItem [j item -jid [::st::carol] -subscription none -ask subscribe] }
        c bus publish message:<Settled>
        ::mf::pump
        lappend out $during [llength [lindex [::st::asked] 0]]
        if {$wrote} { c roster StoreItem [j item -jid [::st::carol] -subscription none] }
    }
    set out
} -result {0 0 0 0 0 1}

::tcltest::cleanupTests
