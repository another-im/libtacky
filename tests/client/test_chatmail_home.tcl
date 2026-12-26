# The account's own mail gateway (deltachat.tcl Home): the one its own server
# lists with the mail feature. It alone is the home of the account's rooms,
# joins, invites and hints; any other domain that says the feature (a
# second name under the server's domain that a chat names, a second one the
# server lists) serves its own contacts and is given nothing. On
# chatmail_fixture.tcl, whose server lists delta.example.net; this file adds
# other domains that say the feature, and may have the server list them.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

namespace eval ::hm {
    # Domains that answer disco#info with the mail feature and take hints.
    variable also {}
    # Of those, the ones the server lists too.
    variable listed {}
}
set ::hm::common [::mf::makeEnv {
    set ::hm::also {}
    set ::hm::listed {}
}]

if {[info commands ::mf::iq0] eq ""} {
    rename ::mf::iq ::mf::iq0
    proc ::mf::iq {cl s} {
        set to [xsearch $s -get @to]
        set q [lindex [dict get $s children] 0]
        set ns [dict getdef $q ns ""]
        set domain [lindex [split [lindex [split $to /] 0] @] end]
        if {[xsearch $s -get @type] in {get set} && $domain in $::hm::also} {
            if {$ns eq "http://jabber.org/protocol/disco#info"} {
                ::mf::answer $cl $s result [j query -ns $ns {
                    j identity -category gateway -type smtp -name "Another"
                    j feature -var $::mf::NS
                }]
                return
            }
            if {$ns eq $::mf::NS} {
                lappend ::mf::Hints [list $cl $to $q]
                ::mf::answer $cl $s result
                return
            }
        }
        if {[xsearch $s -get @type] eq "get" && $ns eq "http://jabber.org/protocol/disco#items"
                && $to in [list "" [::mf::domainOf $cl]]} {
            ::mf::answer $cl $s result [j query -ns $ns {
                foreach d $::hm::listed { j item -jid $d }
                j item -jid [::mf::gwOf $cl]
                j item -jid upload.[::mf::domainOf $cl]
            }]
            return
        }
        ::mf::iq0 $cl $s
    }
}

# Where the hints of client c went, by element: {tag domain} ...
proc ::hm::hinted {} {
    lsort -unique [lmap h $::mf::Hints {
        if {[lindex $h 0] ne "c"} continue
        list [dict get [lindex $h 2] tag] [lindex [split [lindex [split [lindex $h 1] /] 0] @] end]
    }]
}

test home-a-domain-that-merely-says-the-feature-is-given-nothing \
    {a second name under our server's domain that a chat names is asked and says the mail feature before the server's own list is in: its contacts are mail chats, but the account's gateway is the one the server lists; rooms, invites, the key and name hints go there alone} \
    {*}$::hm::common -body {
        set ::hm::also {aaa.example.net}
        c conn fire_ready 0
        c chatmail IsMailChat {carol\40example.org@aaa.example.net}
        ::mf::pump
        ::mf::keys
        set room [c chatmail create_group -name Team]
        ::mf::pump
        c chatmail invite
        ::mf::pump
        list [c chatmail AddrOf {carol\40example.org@aaa.example.net}] [dict get [c chatmail status] gateway] \
            [jid domain $room] [jid domain [c chatmail ContactJid dave@example.org]] \
            [lsort -unique [lmap h [::hm::hinted] { lindex $h 1 }]] [dict get [c chatmail status] gateways]
    } -result {carol@example.org delta.example.net delta.example.net delta.example.net delta.example.net {delta.example.net aaa.example.net}}

test home-with-two-listed-the-choice-is-kept \
    {the server lists two gateways: one is the account's and stays so when the module is made anew and the list comes in another order or the other is learnt first; status names it first and the other after} \
    {*}$::hm::common -body {
        set ::hm::also {aaa.example.net}
        set ::hm::listed {aaa.example.net}
        ::mf::up c
        set first [dict get [c chatmail status] gateway]
        set stored [c chatmail Get home]
        c setting set -key chatmail_enabled -value 0
        c setting set -key chatmail_enabled -value 1
        c chatmail IsMailChat "x\\40example.org@[lindex [lsearch -all -inline -not -exact {aaa.example.net delta.example.net} $first] 0]"
        ::mf::pump
        c conn fire_ready 0
        ::mf::pump
        list [expr {$first in {aaa.example.net delta.example.net}}] [expr {$stored eq $first}] \
            [expr {[dict get [c chatmail status] gateway] eq $first}] \
            [expr {[lindex [dict get [c chatmail status] gateways] 0] eq $first}] [llength [dict get [c chatmail status] gateways]]
    } -result {1 1 1 1 2}

test home-a-stored-group-stays-where-it-is \
    {a group recorded at another gateway's domain keeps its room there; a room address at that domain which no record names is no group of ours; a group nobody recorded yet is at the account's gateway, whichever gateway's contact its mail came through} \
    {*}$::hm::common -body {
        set ::hm::also {aaa.example.net}
        ::mf::up c
        c chatmail IsMailChat {carol\40example.org@aaa.example.net}
        ::mf::pump
        c chatmail PutGroup abcdefghijk {name Old domain aaa.example.net members {ann@example.net}}
        list [c chatmail RoomJid abcdefghijk] [c chatmail GidOf abcdefghijk@aaa.example.net] \
            [c chatmail GidOf zyxwvutsrqp@aaa.example.net] [c chatmail GidOf zyxwvutsrqp@delta.example.net] \
            [c chatmail GroupDomain zyxwvutsrqp aaa.example.net] [c chatmail RoomJid zyxwvutsrqp]
    } -result {abcdefghijk@aaa.example.net abcdefghijk {} zyxwvutsrqp delta.example.net zyxwvutsrqp@delta.example.net}

test home-no-gateway-listed-is-no-gateway \
    {a server that lists no gateway gives the account none, though a name under its domain says the feature: create_group, invite and join fail {CHATMAIL NO_GATEWAY}} \
    {*}$::hm::common -body {
        set ::hm::also {aaa.example.net}
        set ::mf::Features 0
        ::mf::up c
        c chatmail IsMailChat {carol\40example.org@aaa.example.net}
        ::mf::pump
        ::mf::keys
        list [dict get [c chatmail status] gateway] [catch {c chatmail create_group -name T}] [lrange $::errorCode 0 1] \
            [lsort -unique [lmap h [::hm::hinted] { lindex $h 1 }]]
    } -result {{} 1 {CHATMAIL NO_GATEWAY} {}}

cleanupTests
