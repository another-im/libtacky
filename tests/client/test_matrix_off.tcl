# A gateway's Matrix chats with Megolm off (olm_enabled 0, or no Olm in the
# build): which of them are encrypted is known all the same, and nothing goes
# there in the clear (megolm-0 §10.2). On matrix_fixture.tcl.
# protocols: olm omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture

set ::mxg::common [::mxg::makeEnv]
namespace eval ::mxo {}

proc ::mxo::set {to} {
    [c cget -owner] setting set -key olm_enabled -value $to
    c matrix OnSetting olm_enabled $to
}
# Megolm off from before the first connection; c connected.
proc ::mxo::up {} { ::mxo::set 0; ::mxg::up c }

# The words c sent through the gateway in the clear, and what went as an event.
proc ::mxo::clear {} {
    lmap e $::mxg::Events {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne "c" || [lindex $e 3] ne ""} continue
        lindex $e 5
    }
}
# What c sent JID and the gateway got: each one's body, "" for one of none.
proc ::mxo::wrote {jid} {
    lmap e $::mxg::Events {
        if {[lindex $e 0] ne "message" || [jid bare [lindex $e 2]] ne $jid} continue
        lindex $e 5
    }
}
# How the last row of CHAT stands: {status reason}.
proc ::mxo::last {chat} {
    ::set r [lindex [::mxg::rows c $chat] end]
    list [dict get $r server_status] [dict get $r fail_reason]
}
proc ::mxo::asked {} { llength [::mxg::sent c room-info] }
proc ::mxo::states {jid} {
    ::set out {}
    foreach a [::mxg::events matrix <State>] { if {[dict get $a -jid] eq $jid} { lappend out [dict get $a -encrypted] } }
    return $out
}
# What the gateway answers a plain message of c's: refused, the chat is encrypted.
proc ::mxo::refuse {from id type} {
    c conn feed [j message -type error -from $from -to [::mxg::full c] -id $id {
        j error -type modify {
            j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "the room is encrypted"
            j not-encrypted -ns $::mxg::NS
        }
    }]
    ::mxg::pump
}
proc ::mxo::plainDm {} { ::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join] }

test matrix-off-a-first-message-to-an-encrypted-chat-does-not-leave \
    {olm_enabled 0 on a store that never saw Matrix: bob's DM is encrypted and nothing of it is here. The first message waits for the gateway's word and fails, the host is told that the chat is encrypted, and the next send is refused {MESSAGE CARRIER_OFF matrix} at once; not a word reaches the gateway} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::mxg::dm
        c message send -chat $::mxg::BOBJID -body "secret"
        ::set out [list [::mxo::last $::mxg::BOBJID]]
        ::mxg::pump
        lappend out [::mxo::last $::mxg::BOBJID] [::mxo::states $::mxg::BOBJID] \
            [dict get [c matrix state -jid $::mxg::BOBJID] encrypted] \
            [::mxg::code {c message send -chat $::mxg::BOBJID -body "again"}]
        ::mxg::pump
        lappend out [::mxo::wrote $::mxg::BOBJID] [::mxo::asked]
    } -result {{pending {}} {failed matrix} 1 1 {MESSAGE CARRIER_OFF matrix} {} 1}

test matrix-off-an-unencrypted-chat-and-one-not-begun-go-as-ever \
    {olm_enabled 0: messages to an unencrypted DM and to a Matrix user with whom there is none leave, in their order, once the gateway said so; it is asked once a session} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::mxo::plainDm
        ::set carol carol%matrix.org@$::mxg::GW
        foreach b {one two} { c message send -chat $::mxg::BOBJID -body $b }
        c message send -chat $carol -body hello
        ::mxg::pump
        c message send -chat $::mxg::BOBJID -body three
        ::mxg::pump
        list [::mxo::wrote $::mxg::BOBJID] [::mxo::wrote $carol] [::mxo::asked] [::mxo::last $::mxg::BOBJID]
    } -result {{one two three} hello 2 {pending {}}}

test matrix-off-a-joined-room-is-asked-and-closed \
    {olm_enabled 0: a Matrix room joined is asked what it is; an encrypted one takes no message, file, reaction, correction or retraction, all refused {MESSAGE CARRIER_OFF matrix}, and its row in the chat list says that it is encrypted; an unencrypted one is open} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::set enc !enc%matrix.org@mx.example
        ::set plain !plain%matrix.org@mx.example
        ::mxg::newRoom $enc 0 1 [dict create $::mxg::ME join $::mxg::BOB join]
        ::mxg::newRoom $plain 0 0 [dict create $::mxg::ME join $::mxg::BOB join]
        c message messagestore store [list [dict create timestamp [clock microseconds] chat_jid $enc?join \
            from_jid $enc/juliet from_resource x body before server_id s1 own_id o1 origin_id o1 \
            wire_id "" encryption "" server_status "" remote_status "" retracted 0 edited 0]]
        ::set id [row_id_of c $enc?join [dict get [lindex [::mxg::rows c $enc?join] 0] timestamp]]
        foreach r [list $enc $plain] { c emit muc <Joined> -jid $r -nick juliet }
        ::mxg::pump
        ::set path [::mxg::mkfile a.txt words]
        ::set out {}
        foreach call {
            {c message send -chat $enc?join -body words}
            {c message send_file -chat $enc?join -path $path -mime text/plain}
            {c message react -chat $enc?join -id $id -emoji x}
            {c message edit -chat $enc?join -id $id -body other}
            {c message retract -chat $enc?join -id $id}
        } { lappend out [::mxg::code $call] }
        ::mxg::pump
        list [lsort -unique $out] [::mxo::wrote $enc] [::mxg::code {c message writers carrier $plain?join}] \
            [c matrix AskRowFields [list $enc?join $plain?join] {}] [::mxo::states $enc]
    } -result {{{MESSAGE CARRIER_OFF matrix}} {} {no error: } {!enc%matrix.org@mx.example?join {matrix {encrypted 1 trust none gateway 1}}} 1}

test matrix-off-the-gateways-refusal-closes-the-chat-for-good \
    {olm_enabled 0: a chat the gateway said was open, encrypted since: a message comes back <not-encrypted/>. Its row fails with the gateway's word, the chat is encrypted from then on, on the next connection and for the next process too; sent again, by retry or in the clear, it does not leave} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::set room [::mxo::plainDm]
        c message send -chat $::mxg::BOBJID -body one
        ::mxg::pump
        ::set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        ::mxo::refuse $::mxg::BOBJID [dict get $row own_id] chat
        ::set out [list [::mxo::last $::mxg::BOBJID] [::mxo::states $::mxg::BOBJID] \
            [::mxg::code {c message send -chat $::mxg::BOBJID -body two}]]
        ::set id [row_id_of c $::mxg::BOBJID [dict get $row timestamp]]
        c message retry -chat $::mxg::BOBJID -id $id
        ::mxg::pump
        c message resend -chat $::mxg::BOBJID -id $id -plaintext 1
        ::mxg::pump
        lappend out [::mxo::last $::mxg::BOBJID]
        c conn fire_disconnect gone
        c conn fire_ready 0
        ::mxg::pump
        lappend out [::mxg::code {c message send -chat $::mxg::BOBJID -body three}] [::mxo::wrote $::mxg::BOBJID] \
            [[c store] module_get [c account_id] matrix sealed/$::mxg::BOBJID]
    } -result {{failed not-acceptable} 1 {MESSAGE CARRIER_OFF matrix} {failed matrix} {MESSAGE CARRIER_OFF matrix} one 1}

test matrix-off-a-refusal-is-the-gateways-alone \
    {<not-encrypted/> from an address that is not at the account's gateway closes no chat} \
    {*}$::mxg::common -body {
        ::mxo::up
        foreach from {nurse@capulet.lit bob%matrix.org@evil.example} { ::mxo::refuse $from x1 chat }
        list [::mxg::code {c message writers carrier nurse@capulet.lit}] \
            [::mxg::code {c message writers carrier bob%matrix.org@evil.example}]
    } -result {{no error: } {no error: }}

test matrix-off-a-refusal-before-the-gateway-is-known-is-of-a-line-of-ours \
    {no gateway is known to the account: <not-encrypted/> from addresses shaped as a gateway's, to nothing we sent, closes no chat and keeps no row; to a message of ours it closes that chat} \
    {*}$::mxg::common -body {
        ::mxo::up
        c matrixgateway SetPin ""
        ::set other carol%matrix.org@$::mxg::GW
        foreach from [list $other !room%matrix.org@evil.example] { ::mxo::refuse $from x1 chat }
        ::set out [list [[c store] module_prefix [c account_id] matrix sealed/]]
        c message send -chat $::mxg::BOBJID -body one
        ::mxg::pump
        ::mxo::refuse $other [dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] own_id] chat
        ::mxo::refuse $::mxg::BOBJID [dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] own_id] chat
        lappend out [[c store] module_prefix [c account_id] matrix sealed/] \
            [::mxg::code {c message send -chat $::mxg::BOBJID -body two}]
    } -result [list {} [list sealed/$::mxg::BOBJID 1] {MESSAGE CARRIER_OFF matrix}]

test matrix-off-an-encrypted-event-closes-the-chat \
    {olm_enabled 0: an m.room.encrypted event the gateway passes on, live or in the archive, and the room's m.room.encryption, say that the chat is encrypted, with no question asked} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::set out {}
        foreach {user type how} {ann m.room.encrypted live ben m.room.encryption live cat m.room.encrypted archive} {
            ::set jid $user%matrix.org@$::mxg::GW
            ::set s [j message -type chat -from $jid -to juliet@capulet.lit -id x$user {
                j body -body "Encrypted message (Matrix)"
                j event -ns $::mxg::NS -type $type -id \$$user -room !$user:matrix.org -sender @$user:matrix.org \
                    -body {{"algorithm":"m.megolm.v1.aes-sha2"}}
            }]
            if {$how eq "live"} { c conn feed $s } else { c matrix decryptForwarded $s [clock microseconds] }
            ::mxg::pump
            lappend out [::mxg::code {c message send -chat $jid -body words}] [::mxo::states $jid]
        }
        lappend out [::mxo::asked]
    } -result {{MESSAGE CARRIER_OFF matrix} 1 {MESSAGE CARRIER_OFF matrix} 1 {MESSAGE CARRIER_OFF matrix} 1 0}

test matrix-off-a-gateway-that-does-not-answer-lets-nothing-go \
    {olm_enabled 0: the gateway answers with an error: the message fails with its words, and is not sent; the user's retry asks again, and it goes once the chat is said to be open} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::mxo::plainDm
        dict set ::mxg::Refuse room-info internal-server-error
        c message send -chat $::mxg::BOBJID -body one
        ::mxg::pump
        ::set out [list [::mxo::last $::mxg::BOBJID] [::mxo::wrote $::mxg::BOBJID]]
        dict unset ::mxg::Refuse room-info
        c message retry -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID [dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] timestamp]]
        ::mxg::pump
        lappend out [::mxo::last $::mxg::BOBJID] [::mxo::wrote $::mxg::BOBJID]
    } -result {{failed matrix} {} {pending {}} one}

test matrix-off-a-lost-stream-loses-no-message \
    {olm_enabled 0: the stream goes while the gateway is asked: the message waits, and goes on the next one} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::mxo::plainDm
        ::set ::mxg::Silent room-info
        c message send -chat $::mxg::BOBJID -body one
        ::mxg::pump
        ::set ::mxg::Silent {}
        c conn fire_disconnect gone
        ::set out [list [::mxo::last $::mxg::BOBJID]]
        c conn fire_ready 0
        ::mxg::pump
        c message RetryPending "" 1
        ::mxg::pump
        lappend out [::mxo::wrote $::mxg::BOBJID]
    } -result {{pending {}} one}

test matrix-off-a-file-does-not-go-up-for-an-encrypted-chat \
    {olm_enabled 0: the first thing sent is a file: no slot is asked for it and no byte goes up while the gateway has not said; it fails where the chat is encrypted, and goes up where it is not} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::mxg::dm
        ::set carol carol%matrix.org@$::mxg::GW
        ::set path [::mxg::mkfile a.txt words]
        ::set out {}
        foreach jid [list $::mxg::BOBJID $carol] {
            c omemo set_enabled -jid $jid -value 0
            ::set n $::mxg::NextBlob
            c message send_file -chat $jid -path $path -mime text/plain
            ::mxg::pump
            lappend out [lindex [::mxo::last $jid] 0] [expr {$::mxg::NextBlob - $n}] [llength [::mxo::wrote $jid]]
        }
        ::set out
    } -result {failed 0 0 pending 1 1}

test matrix-off-a-change-waits-for-the-word-too \
    {olm_enabled 0, a new session, a DM with a line of ours from before it was encrypted: a correction, a reaction and a retraction wait for the gateway's word and are undone; nothing leaves} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::set out {}
        foreach verb {edit react retract} {
            ::set jid $verb%matrix.org@$::mxg::GW
            ::mxg::newRoom $jid 1 1 [dict create $::mxg::ME join $::mxg::BOB join]
            c message messagestore store [list [dict create timestamp [clock microseconds] chat_jid $jid \
                from_jid juliet@capulet.lit from_resource x body before server_id s$verb own_id o$verb origin_id o$verb \
                wire_id "" encryption "" server_status received remote_status "" retracted 0 edited 0]]
            ::set id [row_id_of c $jid [dict get [lindex [::mxg::rows c $jid] 0] timestamp]]
            switch $verb {
                edit { c message edit -chat $jid -id $id -body after }
                react { c message react -chat $jid -id $id -emoji \U1F600 }
                retract { c message retract -chat $jid -id $id }
            }
            ::mxg::pump
            ::set r [lindex [::mxg::rows c $jid] 0]
            lappend out [dict get $r body] [::mxo::wrote $jid] [llength [c message changes waiting $jid]]
        }
        lappend out [::mxo::asked]
    } -result {before {} 0 before {} 0 before {} 0 3}

test matrix-off-a-line-that-waits-for-omemo-fails-with-the-chat \
    {olm_enabled 0: a message held under OMEMO for keys that never come, its chat found encrypted by the gateway meanwhile: tried again it fails, it does not wait for ever} \
    {*}$::mxg::common -body {
        ::mxo::up
        c message messagestore store [list [dict create timestamp [clock microseconds] chat_jid $::mxg::BOBJID \
            from_jid juliet@capulet.lit from_resource x body words server_id "" own_id o1 origin_id o1 \
            wire_id "" encryption omemo server_status pending remote_status "" retracted 0 edited 0]]
        c matrix ChatEncrypts $::mxg::BOBJID
        c message RetryPending "" 1
        ::mxg::pump
        list [::mxo::last $::mxg::BOBJID] [::mxo::wrote $::mxg::BOBJID]
    } -result {{failed matrix} {}}

test matrix-off-a-build-without-olm-knows-it-too \
    {no Olm in the build, olm_enabled 1: the first message to bob's encrypted DM waits for the gateway's word and fails; the next is refused {TACKY NOT_BUILT olm}, and none leaves} \
    {*}$::mxg::common -body {
        rename ::tacky::core::build::has ::mxo::realHas
        proc ::tacky::core::build::has {p} { expr {$p in {olm matrixrtc} ? 0 : [::mxo::realHas $p]} }
        ::set crypto [lindex [c matrix info vars Crypto] 0]
        ::set was [::set $crypto]
        ::set $crypto 0
        try {
            ::mxg::up c
            ::mxg::dm
            c message send -chat $::mxg::BOBJID -body secret
            ::mxg::pump
            list [::mxo::last $::mxg::BOBJID] [::mxg::code {c message send -chat $::mxg::BOBJID -body again}] \
                [::mxo::wrote $::mxg::BOBJID]
        } finally {
            ::set $crypto $was
            rename ::tacky::core::build::has {}
            rename ::mxo::realHas ::tacky::core::build::has
        }
    } -result {{failed matrix} {TACKY NOT_BUILT olm} {}}

test matrix-off-asks-for-no-key-and-says-nothing-of-megolm \
    {olm_enabled 0: the gateway is found and kept, and asked nothing but whether a chat is encrypted: no node of keys, no claim, no backup, no to-device message; set_encrypted is refused; the features are not in our caps} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::mxg::dm
        c message send -chat $::mxg::BOBJID -body one
        ::mxg::pump
        ::set tags {}
        foreach g $::mxg::Got {
            # (OMEMO's own reading of a contact's device lists apart.)
            ::set q [lindex [dict get [lindex $g 1] children] 0]
            if {[dict get $q tag] eq "pubsub" && [string match *omemo* [xsearch $q items -get @node]]
                    || [string match *axolotl* [xsearch $q items -get @node]]} continue
            lappend tags [dict get $q tag]
        }
        list [c matrix A gw] [lsort -unique $tags] [::mxg::code {c matrix set_encrypted -jid $::mxg::BOBJID}] \
            [expr {$::mxg::NS in [::set [lindex [c.caps info vars features] 0]]}] [dict exists $::mxg::Pep $::mxg::NS]
    } -result {mx.example {query room-info} {MATRIX NOT_READY} 0 0}

test matrix-off-switched-on-the-chat-is-written-sealed \
    {Megolm switched on after a message was refused: the gateway's chat takes the next message as Megolm, and what went before the gateway was used is put right (the account's row holds the mark no more)} \
    {*}$::mxg::common -body {
        ::mxo::up
        ::mxg::dm
        c message send -chat $::mxg::BOBJID -body one
        ::mxg::pump
        ::set out [list [c matrix A gw_off]]
        ::mxo::set 1
        ::mxg::pump
        c message send -chat $::mxg::BOBJID -body two
        ::mxg::pump
        lappend out [c matrix A gw_off] [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }] [::mxo::clear] \
            [dict get [c matrix entryOf $::mxg::BOBJID] encrypted]
    } -result {1 {} two {} 1}

cleanupTests
