# Findings of the audit of 2026-12-24 (notes/review-15-audit.md, M2 and M3)
# in the Delta Chat module, as cases: a SecureJoin step taken once is not
# taken again after a restart, and a change of ours that cannot be sent is
# refused, not shown as done.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture
namespace eval ::cs {}
set ::mf::common [::mf::makeEnv]
namespace eval ::cs {
    variable NS https://ns.another.im/mail/0
    proc bob {} { ::mf::contact c bob@example.org }
    proc ann {} { ::mf::contact e ann@example.net }
}
proc ::cs::written {cl} { lmap m $::mf::Mails { if {[lindex $m 0] ne $cl} continue; lindex $m 1 } }
proc ::cs::replay {} {
    foreach m [::cs::written e] {
        set mail [xsearch $m mail -get node]
        c conn feed [j message -type chat -from [::cs::bob] -to ann@example.net -id [xsearch $m -get @id] {
            j mail -ns $::cs::NS -id [xsearch $mail -get @id] -from bob@example.org {
                j header -name Autocrypt -body [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]
                foreach h [xsearch $mail header -gather node] { j #as-is $h }
                foreach h [xsearch $mail encrypted -gather node] { j #as-is $h }
            }
        }]
    }
    ::mf::pump
}

test audit-a-removed-joiner-does-not-come-back-by-a-replayed-step {
    bob joined ann's group by her invite and was removed; his steps handed to her client again, byte for byte, in the same session and after her client started anew (what remembers a mail read is memory): he is not a member again and no "member added" goes to the group; after the restart his first request is answered as any request of a live invite is (one mail, our key and nothing else), the step with the secret is not taken
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    c chatmail Put group/abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net}]
    set code [dict get [c chatmail invite -room abcdefghijk@delta.example.net] code]
    e chatmail join -code $code
    ::mf::pump
    set out [list [lsort [dict get [c chatmail Group abcdefghijk] members]]]
    c chatmail remove_member -room abcdefghijk@delta.example.net -jid [::cs::bob]
    ::mf::pump
    lappend out [lsort [dict get [c chatmail Group abcdefghijk] members]]
    # the same session: nothing
    set n [llength [::cs::written c]]
    ::cs::replay
    lappend out same-session [lsort [dict get [c chatmail Group abcdefghijk] members]] [expr {[llength [::cs::written c]] - $n}]
    # a new module object, as after a restart
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    c chatmail OnReady
    ::mf::pump
    set n [llength [::cs::written c]]
    ::cs::replay
    lappend out restarted [lsort [dict get [c chatmail Group abcdefghijk] members]] [expr {[llength [::cs::written c]] - $n}]
} -result {{ann@example.net bob@example.org} ann@example.net same-session ann@example.net 0 restarted ann@example.net 1}

test audit-a-finished-join-is-not-taken-again-after-a-restart {
    bob was verified by ann's invite; her client starts anew and his steps come again: his request is answered as any request of a live invite is, but no second confirm goes out and he is not told verified a second time
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    e chatmail join -code [dict get [c chatmail invite] code]
    ::mf::pump
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    c chatmail OnReady
    ::mf::pump
    set n [llength [::cs::written c]]
    set ev [llength [::mf::events chatmail <Verified>]]
    ::cs::replay
    list [expr {[llength [::cs::written c]] - $n}] [expr {[llength [::mf::events chatmail <Verified>]] - $ev}]
} -result {1 0}
# ---- from the run against chatmail core 2.73.0 (2026-12-24) -------------------------

# A mail from bob to ann as core writes it: OPTS for chatmail::compose.
proc ::cs::core {opts} {
    set o [dict merge [dict create from [dict create addr bob@example.org name Bob] to ann@example.net \
        msgid [binary encode hex [::tacky::crypto::random 16]]@localhost \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]] $opts]
    set id [dict get $o msgid]
    set ct [::tacky::openpgp encrypt [dict get [::tacky::xmpp::chatmail compose $o] message] \
        -to [list [c ox public]] -sign [e ox secret]]
    c conn feed [j message -type chat -from [::cs::bob] -to ann@example.net -id $id {
        j mail -ns $::cs::NS -id $id -from bob@example.org { j to -body ann@example.net; j encrypted -body [binary encode base64 $ct] }
        j body -body "Encrypted message from Delta Chat"
    }]
    ::mf::pump
    return $id
}
proc ::cs::row {cl chat id} { $cl message messagestore rowByTarget $chat $id }
proc ::cs::hello {} {
    ::mf::up
    ::mf::keys
    ::mf::firstWord e c "hello ann"
    c message send -chat [::cs::bob] -body "hi bob"
    ::mf::pump
}

test core-in-reply-to-alone-is-no-reply {
    core names the chat's last message in In-Reply-To of every mail: one without a quote is an ordinary message, a file too; one that quotes is a reply, to ourselves or to the contact, and its row names whom it answers; a quote of "..." (a picture answered) is one as well
} {*}$::mf::common -body {
    ::cs::hello
    set ours [dict get [lindex [lmap r [c message messagestore rows [::cs::bob]] { if {[dict get $r own_id] eq ""} continue; set r }] end] own_id]
    set plain [::cs::core [dict create text "just talking" in_reply_to $ours]]
    set file [::cs::core [dict create text "" in_reply_to $plain files [list [dict create name a.txt mime text/plain data abc]]]]
    set reply [::cs::core [dict create text "yes" quote "hi bob" in_reply_to $ours]]
    set self [::cs::core [dict create text "I mean it" quote "just talking" in_reply_to $plain]]
    set dots [::cs::core [dict create text "nice" quote "..." in_reply_to $file]]
    set out {}
    foreach id [list $plain $file $reply $self $dots] {
        set r [::cs::row c [::cs::bob] $id]
        lappend out [list [expr {[dict get $r reply_id] ne ""}] [dict get $r reply_to]]
    }
    list $out [dict get [::cs::row c [::cs::bob] $reply] body] [expr {[dict get [::cs::row c [::cs::bob] $reply] reply_id] eq $ours}]
} -result [list [list {0 {}} {0 {}} {1 ann@example.net} [list 1 [::mf::contact c bob@example.org]] [list 1 [::mf::contact c bob@example.org]]] yes 1]

test core-our-own-mail-says-a-reply-by-its-quote {
    our ordinary message names no other mail and quotes nothing; our reply names the message and quotes its words on top, "..." where it has none (a file without a caption), so that core shows it as a reply and nothing else as one
} {*}$::mf::common -body {
    ::cs::hello
    set in [::cs::core [dict create text "question"]]
    set file [::cs::core [dict create text "" files [list [dict create name a.txt mime text/plain data abc]]]]
    c message send -chat [::cs::bob] -body "plain"
    c message send -chat [::cs::bob] -body "answer" -reply_to_id [row_id_of c [::cs::bob] [dict get [::cs::row c [::cs::bob] $in] timestamp]]
    c message send -chat [::cs::bob] -body "nice file" -reply_to_id [row_id_of c [::cs::bob] [dict get [::cs::row c [::cs::bob] $file] timestamp]]
    ::mf::pump
    lmap m [lrange [::cs::written c] end-2 end] {
        set o [::tacky::xmpp::chatmail decrypt [binary decode base64 [xsearch $m mail encrypted -get body]] [e ox secret] \
            -self [c ox public] -own 1]
        set r [dict get $o read]
        list [expr {[dict get $r in_reply_to] ne ""}] [dict get $r quote] [dict get $r text]
    }
} -result {{0 {} plain} {1 question answer} {1 ... {nice file}}}

test core-a-reply-in-a-group-names-the-occupant {
    in a group bob answers ann's message: the row at ann's names whom it answers
} {*}$::mf::common -body {
    ::cs::hello
    set room [c chatmail create_group -name Team -members [list [::cs::bob]]]
    ::mf::pump
    c message send -chat $room?join -body "for the team"
    ::mf::pump
    set theirs [e chatmail RoomJid [c chatmail GidOf $room]]?join
    set q [lindex [lmap r [e message messagestore rows $theirs] { if {[dict get $r body] ne "for the team"} continue; set r }] end]
    e message send -chat $theirs -body "agreed" -reply_to_id [row_id_of e $theirs [dict get $q timestamp]]
    ::mf::pump
    set r [lindex [lmap r [c message messagestore rows $room?join] { if {[dict get $r body] ne "agreed"} continue; set r }] end]
    list [expr {[dict get $r reply_id] ne ""}] [dict get $r reply_to]
} -result {1 ann@example.net}

# ---- a contact's subscribe after a join (the rig's empty row) -------------------------

# The gateway asks on a contact's behalf, as it does a moment after a join.
proc ::cs::subscribe {jid} {
    c conn feed [j presence -from $jid -to ann@example.net/phone -type subscribe {
        j nick -ns http://jabber.org/protocol/nick -body [string map {\\40 @} [lindex [split $jid @] 0]]
    }]
    ::mf::pump
}
# The request notice the chat holds, and how the host was told of the
# subscribe: 1 approved unasked, 0 asked, "" not told (it waits).
proc ::cs::asked {jid} {
    set told ""
    foreach e [::mf::events roster <Subscribe>] {
        if {[dict get $e -jid] eq $jid && [dict get $e -type] eq "subscribe"} { set told [dict get $e -preauth] }
    }
    list [dict getdef [c message messagestore lastSubscriptionNotice $jid] type ""] $told
}

test subscribe-after-a-finished-join-is-approved-without-a-notice {
    bob's subscribe after his SecureJoin with us finished is approved with no request notice in the chat; one from a contact no join vouches for (a mere first mail, an invite of ours nobody answered) stays a request; so does one at a gateway that is not the account's own
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    e chatmail join -code [dict get [c chatmail invite] code]
    ::mf::pump
    c conn clear
    ::cs::subscribe [::cs::bob]
    set joined [::cs::asked [::cs::bob]]
    ::mf::firstWord e c "hello"
    set carol [::mf::contact c carol@example.org]
    c conn clear
    ::cs::subscribe $carol
    set stranger [::cs::asked $carol]
    c chatmail GatewaySaid other.example.net 1
    c conn clear
    ::cs::subscribe {bob\40example.org@other.example.net}
    list $joined $stranger [::cs::asked {bob\40example.org@other.example.net}]
} -result {{{} 1} {subscription_request 0} {subscription_request 0}}

test subscribe-during-a-join-waits-for-its-end {
    a subscribe that comes while our join with the contact still runs is neither asked nor approved; when the join ends it is approved without a notice; when the join fails it is an ordinary request
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set code [dict get [e chatmail invite] code]
    set ::mf::Deaf e
    c chatmail join -code $code
    ::mf::pump
    c conn clear
    ::cs::subscribe [::cs::bob]
    set during [::cs::asked [::cs::bob]]
    set ::mf::Deaf {}
    c chatmail join -code $code
    ::mf::pump
    set after [::cs::asked [::cs::bob]]
    # Another join, which runs out.
    set ::mf::Deaf e
    set dave [::mf::contact c dave@example.org]
    c chatmail Put join/dave@example.org [dict create fpr AA inv i auth a gid "" group "" addrs {} step requested at [clock seconds]]
    ::cs::subscribe $dave
    set held [::cs::asked $dave]
    c chatmail Put join/dave@example.org [dict replace [c chatmail Get join/dave@example.org] at [expr {[clock seconds] - 8 * 86400}]]
    c chatmail Prune
    ::mf::pump
    list $during $after $held [::cs::asked $dave]
} -result {{{} {}} {{} 1} {{} {}} {subscription_request 0}}

# ---- M3: a change of ours that cannot be sent -------------------------------------------

test audit-a-change-that-cannot-go-is-refused-and-nothing-changes {
    ann's encrypted chat with bob, his key gone from this device: her edit, her retraction and her reaction are refused {CHATMAIL NO_KEY}, the rows stay as they were, nothing is told as edited or retracted and nothing is written
} {*}$::mf::common -body {
    ::cs::hello
    c message send -chat [::cs::bob] -body "two"
    ::mf::pump
    set saved [c chatmail Get peer/bob@example.org]
    c chatmail Del peer/bob@example.org
    set n [llength [::cs::written c]]
    set ::_emitted {}
    set rs [lmap r [c message messagestore rows [::cs::bob]] { if {[dict get $r own_id] eq ""} continue; set r }]
    set id1 [row_id_of c [::cs::bob] [dict get [lindex $rs 0] timestamp]]
    set id2 [row_id_of c [::cs::bob] [dict get [lindex $rs 1] timestamp]]
    set out {}
    lappend out [catch {c message edit -chat [::cs::bob] -id $id1 -body "edited"}] [lrange $::errorCode 0 1]
    lappend out [catch {c message retract -chat [::cs::bob] -id $id2}] [lrange $::errorCode 0 1]
    lappend out [catch {c message react -chat [::cs::bob] -id $id1 -emoji 👍}] [lrange $::errorCode 0 1]
    ::mf::pump
    lappend out [expr {[llength [::cs::written c]] - $n}] \
        [lmap r [c message messagestore rows [::cs::bob]] { if {[dict get $r own_id] eq ""} continue; list [dict get $r body] [dict get $r retracted] }] \
        [llength [lmap e $::_emitted { if {[lindex $e 1] ni {<Edited> <Retracted>}} continue; set e }]]
} -result {1 {CHATMAIL NO_KEY} 1 {CHATMAIL NO_KEY} 1 {CHATMAIL NO_KEY} 0 {{{hi bob} 0} {two 0}} 0}

test audit-a-change-waits-over-a-restart-and-a-failed-one-is-told {
    an edit taken while its mail has not gone yet is kept in the store: the module made anew sends it at the next sign-in; one whose mail cannot be made after all is told as <ChangeFailed>
} {*}$::mf::common -body {
    ::cs::hello
    set r [lindex [lmap r [c message messagestore rows [::cs::bob]] { if {[dict get $r own_id] eq ""} continue; set r }] 0]
    set id [row_id_of c [::cs::bob] [dict get $r timestamp]]
    c message edit -chat [::cs::bob] -id $id -body "hi bob!"
    set kept [llength [c chatmail Keys out/*]]
    # The process ends before the mail's turn.
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    c chatmail OnReady
    ::mf::pump
    set got [dict get [lindex [lmap x [e message messagestore rows [::cs::ann]] { if {[dict get $x own_id] ne ""} continue; set x }] end] body]
    set after [llength [c chatmail Keys out/*]]
    c message edit -chat [::cs::bob] -id $id -body "hi bob!!"
    c chatmail Del peer/bob@example.org
    set ::_emitted {}
    ::mf::pump
    set ev [lindex [::mf::events chatmail <ChangeFailed>] end]
    list $kept $got $after [dict getdef $ev -kind ""] [llength [c chatmail Keys out/*]]
} -result {1 {hi bob!} 0 edit 0}

test join-a-code-for-a-chat-that-exists-without-a-key-asks {
    a code naming an address we have a chat with but no key of: join answers {CHATMAIL CHAT_EXISTS address} and starts nothing; with the user's consent (-replace_key 1) it goes on; a code for an address with no chat asks nothing
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set carol [::mf::contact c carol@example.org]
    c conn feed [j message -type chat -from $carol -to ann@example.net -id plain1 { j body -body "an old line" }]
    ::mf::pump
    set k [::tacky::openpgp keygen Carol carol@example.org]
    set f [string toupper [::tacky::openpgp fingerprint [dict get $k public]]]
    set code [::tacky::xmpp::chatmail::securejoin code -fpr $f -addr carol@example.org -name Carol -inv inv0000000000000000000001 -auth auth000000000000000000001]
    set other [::tacky::xmpp::chatmail::securejoin code -fpr $f -addr dave@example.org -name Dave -inv inv0000000000000000000002 -auth auth000000000000000000002]
    set out [list [catch {c chatmail join -code $code}] [lrange $::errorCode 0 2] [c chatmail Get join/carol@example.org]]
    lappend out [catch {c chatmail join -code $code -replace_key 1}] [expr {[c chatmail Get join/carol@example.org] ne ""}]
    lappend out [catch {c chatmail join -code $other}]
} -result {1 {CHATMAIL CHAT_EXISTS carol@example.org} {} 0 1 0}

# ---- the code words a host reads beside an error's text ---------------------------------

test codes-are-fixed-words-without-an-address-or-a-fingerprint {
    what the error reply's fourth element says for this module's refusals: the family and the word, never the address or the fingerprint the errorcode carries for a Tcl caller; a carrier's refusal names the module
} -body {
    lmap code [list {CHATMAIL NO_KEY bob@example.org} {CHATMAIL GATEWAY_UNKNOWN delta.example.net} {CHATMAIL NO_GATEWAY} \
            {CHATMAIL KEY_DIFFERS 0123456789ABCDEF0123456789ABCDEF01234567} {CHATMAIL KEY_DIFFERS ABCDEF0123456789ABCDEF0123456789ABCDEF01} \
            {CHATMAIL CHAT_EXISTS carol@example.org} {MESSAGE CARRIER_OFF chatmail} {MESSAGE CARRIER_REFUSED chatmail} \
            {TACKY MODULE_OFF chatmail} {OX NO_BACKUP} {OX BAD_CODE}] { ::tacky::xmpp::refusal::code $code }
} -result {{CHATMAIL NO_KEY} {CHATMAIL GATEWAY_UNKNOWN} {CHATMAIL NO_GATEWAY} {CHATMAIL KEY_DIFFERS} {CHATMAIL KEY_DIFFERS} {CHATMAIL CHAT_EXISTS} {MESSAGE CARRIER_OFF chatmail} {MESSAGE CARRIER_REFUSED chatmail} {TACKY MODULE_OFF chatmail} {OX NO_BACKUP} {OX BAD_CODE}}

test codes-a-refused-send-says-its-code {
    a message to an address without a key is refused with an errorcode that names the address; handed to an error callback as the backend hands it (tacky_call), the callback runs under the code CHATMAIL NO_KEY alone
} {*}$::mf::common -body {
    ::mf::up
    ::mf::keys
    set ::cs::seen ""
    catch {c message send -chat [::cs::bob] -body "hello"} text opts
    ::tacky::xmpp::refusal::thrown $opts apply {{text} {
        set ::cs::seen [list [::tacky::xmpp::refusal::current] [string match "no Delta Chat key*" $text]]
    }} $text
    list [lrange [dict get $opts -errorcode] 0 2] $::cs::seen
} -result {{CHATMAIL NO_KEY bob@example.org} {{code {CHATMAIL NO_KEY}} 1}}

# ---- no upload slot for a chat a module carries -------------------------------------------

test slot-no-upload-slot-is-given-for-a-delta-chat-chat {
    a host that uploads its own bytes asks for a slot for a chat with a Delta Chat contact: it gets none, with a CHATMAIL code word and words that say to send by path; nothing is asked of any upload service; the same with the module turned off (the chat was encrypted); an ordinary chat still gets its slot
} {*}$::mf::common -body {
    ::cs::hello
    set ::cs::slot {}
    set asked [list apply {{} { llength [lmap h $::mf::Handled { set h }] }}]
    set n [::tacky::xmpp::refusal::code {X Y}]
    set before $::mf::NextBlob
    c message upload_slot -chat [::cs::bob] -name a.txt -size 10 -command [list lappend ::cs::slot ok] \
        -onerror {apply {{text} { lappend ::cs::slot [::tacky::xmpp::refusal::current] [string match "*send_file*" $text] }}}
    ::mf::pump
    c setting set -key chatmail_enabled -value 0
    c message upload_slot -chat [::cs::bob] -name a.txt -size 10 -command [list lappend ::cs::slot ok] \
        -onerror {apply {{text} { lappend ::cs::slot [::tacky::xmpp::refusal::current] [string match "*send_file*" $text] }}}
    ::mf::pump
    set refused [list $::cs::slot [expr {$::mf::NextBlob - $before}]]
    set ::cs::slot {}
    c message upload_slot -chat juliet@example.net -name a.txt -size 10 -command [list lappend ::cs::slot] \
        -onerror [list lappend ::cs::slot failed]
    ::mf::pump
    list $refused [expr {[llength $::cs::slot] == 1 && [lindex $::cs::slot 0] ne "failed"}] [expr {$::mf::NextBlob - $before}]
} -result {{{{code {CHATMAIL REFUSED}} 1 {code {MESSAGE CARRIER_OFF chatmail}} 1} 0} 1 1}

cleanupTests
