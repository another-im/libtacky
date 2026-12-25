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

test chatmail-other-gateways-vouch-as-before {
    a gateway that is none of mail's (a Telegram one), before and after it said what it is, vouches for its users; so does one with a Matrix user's escaped address
} {*}$::mf::common -body {
    ::st::up
    foreach d {tg.example.net mx.example.net} { c roster StoreItem [j item -jid $d -subscription both] }
    set out {}
    foreach from [list 12345@tg.example.net {\40eve\3aexample.com@mx.example.net}] {
        foreach t {before after} {
            ::st::feed [j message -type chat -from $from -id $t { j body -body $t }]
        }
        lappend out [::st::bodies $from]
    }
    set out
} -result {{before after} {before after}}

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

::tcltest::cleanupTests
