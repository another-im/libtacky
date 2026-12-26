# No mail is composed in the clear (deltachat.tcl rule 2, since 1.5.0): on
# chatmail_fixture.tcl's two accounts. A message to a contact of the mail
# gateway whose key is not known is refused before anything is written, or,
# while a SecureJoin with them is under way, waits for the key and leaves in
# its order; the one cleartext mail left is the legacy SecureJoin request.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

namespace eval ::nk {}
set ::nk::common [::mf::makeEnv { set ::nk::base 0 }]

set ::nk::base 0
proc ::nk::bob {} { ::mf::contact c bob@example.org }
proc ::nk::rows {} {
    lmap r [c message messagestore rows [::nk::bob]] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        list [dict get $r body] [dict get $r server_status] [dict get $r fail_reason] [dict get $r encryption]
    }
}
# The mails c wrote: clear ones that are no SecureJoin request, encrypted ones.
proc ::nk::wrote {} {
    set clear 0
    set enc {}
    foreach m [lrange [::mf::mails c] $::nk::base end] {
        set mail [xsearch $m mail -ns $::mf::NS -get node]
        if {[xsearch $mail encrypted -get node] ne ""} { lappend enc [xsearch $m -get @id]; continue }
        if {![string match *-request [lindex [xsearch $mail header -gather body] 0]]} { incr clear }
    }
    list $clear [llength $enc]
}
# Ann scans bob's invite while bob's device hears nothing: the exchange is
# under way and his key not here.
proc ::nk::joining {} {
    ::mf::up
    ::mf::keys
    set ::nk::code [dict get [e chatmail invite] code]
    set ::mf::Deaf e
    c chatmail join -code $::nk::code
    ::mf::pump
    # What the join itself wrote (its request, encrypted under the code's
    # secret for a v3 code) is no message.
    set ::nk::base [llength [::mf::mails c]]
}
# Bob's device hears again and the request is sent anew: the exchange ends.
proc ::nk::joined {} {
    set ::mf::Deaf {}
    c chatmail join -code $::nk::code
    ::mf::pump
}

test nokey-an-address-without-a-key-is-refused-before-writing \
    {a message, a file or a sticker to a gateway's contact of whom no key is known and none is on its way is refused with {CHATMAIL NO_KEY address}: no row, nothing written, in the clear or otherwise} \
    {*}$::nk::common -body {
        ::mf::up
        ::mf::keys
        set out {}
        lappend out [catch {c message send -chat [::nk::bob] -body "hello"} err] [lrange $::errorCode 0 2]
        ::mf::pump
        lappend out [::nk::rows] [::nk::wrote]
    } -result {1 {CHATMAIL NO_KEY bob@example.org} {} {0 0}}

test nokey-a-gateway-not-known-yet-takes-nothing \
    {a moment after the first sign-in, before the domain said that it is a mail gateway, a message to what reads as its contact is refused, {CHATMAIL GATEWAY_UNKNOWN domain}, and nothing is written to it as an ordinary message; once it answered the rule is the key's} \
    {*}$::nk::common -body {
        c conn fire_ready 0
        set to {bob\40example.org@delta.example.net}
        set out [list [catch {c message send -chat $to -body "hello"} err] [lrange $::errorCode 0 2]]
        lappend out [llength [lmap w [c conn get_written] { if {[dict get $w tag] ne "message"} continue; set w }]]
        ::mf::pump
        ::mf::keys
        lappend out [catch {c message send -chat $to -body "hello"} err] [lrange $::errorCode 0 2] [::nk::wrote]
    } -result {1 {CHATMAIL GATEWAY_UNKNOWN delta.example.net} 0 1 {CHATMAIL NO_KEY bob@example.org} {0 0}}

test nokey-a-message-to-an-inviter-waits-for-the-key-and-leaves-in-order \
    {while the SecureJoin with bob is under way two messages to him are written as pending rows that say they wait for the key (fail_reason key) and nothing goes in the clear; when the exchange ends both leave encrypted, in the order written, and the rows say nothing more} \
    {*}$::nk::common -body {
        ::nk::joining
        c message send -chat [::nk::bob] -body "one"
        c message send -chat [::nk::bob] -body "two"
        ::mf::pump
        set before [list [::nk::rows] [::nk::wrote]]
        ::nk::joined
        set got [lmap r [e message messagestore rows [::mf::contact e ann@example.net]] {
            if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
            dict get $r body
        }]
        list $before [lmap r [::nk::rows] { lrange $r 0 3 }] [lindex [::nk::wrote] 0] $got
    } -match glob -result {{{{one pending key *} {two pending * *}} {0 0}} {{one * {} openpgp} {two * {} openpgp}} 0 {one two}}

test nokey-a-waiting-message-may-be-deleted \
    {a message deleted while it waits for the key is never sent; the one behind it leaves when the key is in} \
    {*}$::nk::common -body {
        ::nk::joining
        set ts [c message send -chat [::nk::bob] -body "one"]
        c message send -chat [::nk::bob] -body "two"
        ::mf::pump
        c message delete -chat [::nk::bob] -ids [list [row_id_of c [::nk::bob] $ts]]
        ::nk::joined
        lmap r [e message messagestore rows [::mf::contact e ann@example.net]] {
            if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
            dict get $r body
        }
    } -result two

test nokey-a-waiting-message-survives-a-restart \
    {the module made anew (a restart: the line is memory, the row is not) and the pending row offered again: it still waits, nothing in the clear, and leaves when the key is in} \
    {*}$::nk::common -body {
        ::nk::joining
        c message send -chat [::nk::bob] -body "one"
        ::mf::pump
        c setting set -key chatmail_enabled -value 0
        c setting set -key chatmail_enabled -value 1
        ::mf::pump
        set row [lindex [c message messagestore rows [::nk::bob]] end]
        c chatmail Resend $row
        ::mf::pump
        set mid [list [lrange [lindex [::nk::rows] 0] 0 2] [::nk::wrote]]
        ::nk::joined
        list $mid [lrange [lindex [::nk::rows] 0] 2 3] [lindex [::nk::wrote] 0]
    } -result {{{one pending key} {0 0}} {{} openpgp} 0}

test nokey-a-key-that-never-comes-fails-the-message-with-a-reason \
    {past the bound a waiting message fails, saying whose key did not come; nothing was written in the clear} \
    {*}$::nk::common -body {
        ::nk::joining
        c message send -chat [::nk::bob] -body "one"
        ::mf::pump
        set ::tacky::xmpp::client::chatmail::KEY_WAIT_S 0
        try {
            c message send -chat [::nk::bob] -body "two"
            ::mf::pump
        } finally { set ::tacky::xmpp::client::chatmail::KEY_WAIT_S 172800 }
        set r [lindex [c message messagestore rows [::nk::bob]] 0]
        list [lrange [lindex [::nk::rows] 0] 0 2] [dict getdef $r fail_text ""] [::nk::wrote]
    } -match glob -result {{one failed openpgp} {*no key came from bob@example.org*} {0 0}}

test nokey-with-the-module-off-nothing-is-written-either \
    {with Delta Chat off for the account a message into a chat that was encrypted is refused, not sent as an ordinary message} \
    {*}$::nk::common -body {
        ::nk::joining
        ::nk::joined
        c message send -chat [::nk::bob] -body "sealed"
        ::mf::pump
        c setting set -key chatmail_enabled -value 0
        set n [llength [c conn get_written]]
        list [catch {c message send -chat [::nk::bob] -body "after"} err] [lrange $::errorCode 0 1] \
            [expr {[llength [c conn get_written]] - $n}]
    } -result {1 {MESSAGE CARRIER_OFF} 0}

test nokey-a-waiting-message-leaves-with-the-joins-key-alone \
    {while the join with bob runs, another key turns up for his address (a header in the clear, which anybody on the way can write): the waiting message does not leave with it; when the join ends it leaves, encrypted to the key the code named; and where the join failed and its time has run out, with that other key in hand, the message fails, saying so} \
    {*}$::nk::common -body {
        ::nk::joining
        c message send -chat [::nk::bob] -body "one"
        ::mf::pump
        set other [::tacky::openpgp keygen Bob bob@example.org]
        c conn feed [j message -type chat -from [::nk::bob] -to ann@example.net -id planted1 {
            j mail -ns $::mf::NS -id planted1 -from bob@example.org -date 2030-01-01T00:00:00Z {
                j to -body ann@example.net
                j header -name Autocrypt -body [::tacky::xmpp::chatmail::autocrypt header bob@example.org [dict get $other public]]
                j auth -spf pass -dkim pass -domain example.org
            }
            j body -body "hello"
        }]
        ::mf::pump
        set planted [expr {[::tacky::xmpp::chatmail::autocrypt key [c chatmail Peer bob@example.org]] ne ""}]
        set held [list [lrange [lindex [::nk::rows] 0] 0 2] [::nk::wrote]]
        # The join fails: an answer signed by another key than the code's.
        c chatmail Put join/bob@example.org [dict replace [c chatmail Get join/bob@example.org] failed 1 \
            at [expr {[clock seconds] - 172801}]]
        c chatmail Pump [::nk::bob]
        ::mf::pump
        set r [lindex [c message messagestore rows [::nk::bob]] 0]
        list $planted $held [dict get $r server_status] [string match "*did not finish*" [dict getdef $r fail_text ""]] [::nk::wrote]
    } -result {1 {{one pending key} {0 0}} failed 1 {0 0}}

test nokey-a-wrong-answer-ends-no-join \
    {while the join with bob runs, an answer in his name by another key: the host is told of the mismatch, the message written before it and one written after it go on waiting; bob's own answer ends the join, both leave for his key; and a join is failed no more once the code's key answered} \
    {*}$::nk::common -body {
        ::nk::joining
        c message send -chat [::nk::bob] -body "one"
        ::mf::pump
        set other [::tacky::openpgp keygen Bob bob@example.org]
        set ::_emitted {}
        c chatmail InviterAnswered bob@example.org [c chatmail Get join/bob@example.org] [dict get $other fpr] [dict get $other public]
        c message send -chat [::nk::bob] -body "two"
        ::mf::pump
        set out [list [lmap e [::mf::events chatmail <SecureJoin>] { dict get $e -reason }] \
            [dict get [c chatmail contact -jid [::nk::bob]] joining] [lmap r [::nk::rows] { lrange $r 0 1 }]]
        ::nk::joined
        lappend out [lmap r [::nk::rows] { lindex $r 3 }] [lindex [::nk::wrote] 0]
        c chatmail Put join/x@example.org [dict create fpr AA inv i auth a gid "" group "" addrs {} step requested at [clock seconds] failed 1]
        c chatmail InviterAnswered x@example.org [c chatmail Get join/x@example.org] AA [dict get $other public]
        lappend out [dict get [c chatmail contact -jid [::mf::contact c x@example.org]] joining]
    } -result {key_mismatch failed {{one pending} {two pending}} {openpgp openpgp} 0 auth-sent}

cleanupTests
