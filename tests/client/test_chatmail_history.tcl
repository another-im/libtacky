# What becomes of encrypted history that exists already (Delta Chat mail
# through the gateway, on chatmail_fixture.tcl): messages lie sealed in the
# account's archive, and a second device of the account comes to them with
# the key, without it, or with the key later; and what a change of the
# account's key leaves readable where. The second device is a third client
# here, d (ann@example.net/tablet), with a store of its own; the archive is
# what the two accounts wrote, served as the archive serves it (a page of
# <result/>s through message IngestMamBatch).
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

namespace eval ::hs {
    variable N 12
}
set ::hs::common [::mf::makeEnv {
    # The fixture's cleanup knows c and e; d of the test before goes here.
    catch {d destroy}
    catch {removeDirectory chatmail-d}
    set ::hs::Queries {}
    set ::hs::Afters {}
    set ::hs::Extra {}
    set ::hs::ddir [makeDirectory chatmail-d]
    file mkdir [file join $::hs::ddir data] [file join $::hs::ddir cache]
    tacky_client d -host example.net -port 5222 -username ann -password pass -resource tablet \
        -owner ::mf::owner -data-dir [file join $::hs::ddir data] -cache-dir [file join $::hs::ddir cache]
    dict set ::mf::Dev d ann@example.net/tablet
    d conn configure -bound-jid ann@example.net/tablet
    d setting set -key chatmail_enabled -value 1
    d setting set -key messages_from_strangers -value 1
}]

proc ::hs::bob {} { ::mf::contact c bob@example.org }
proc ::hs::ann {} { ::mf::contact e ann@example.net }

# The fixture's pump, and d's stanzas beside it.
proc ::hs::pump {} {
    for {set i 0} {$i < 40} {incr i} {
        ::mf::pump
        set written [d conn get_written]
        d conn clear
        if {![llength $written]} break
        foreach s $written {
            switch -- [dict get $s tag] {
                iq { if {![::hs::mam $s]} { ::mf::iq d $s } }
                message { ::mf::message d $s }
            }
        }
    }
    ::mf::pump
}

# d's own query of the archive of a chat: the page a server gives (with,
# start, after, max). What it asked is kept.
set ::hs::Queries {}
set ::hs::Extra {}
# The server's own limit to a page.
set ::hs::PageMax 100
proc ::hs::mam {s} {
    set q [lindex [xsearch $s query -ns urn:xmpp:mam:2] 0]
    if {$q eq "" || [xsearch $s -get @type] ne "set"} { return 0 }
    set opt {}
    foreach f [xsearch $q x -ns jabber:x:data field -gather node] {
        dict set opt [xsearch $f -get @var] [xsearch $f value -get body]
    }
    if {![dict exists $opt with]} { return 0 }
    lappend ::hs::Queries $opt
    set set [lindex [xsearch $q set -ns http://jabber.org/protocol/rsm] 0]
    set max [xsearch $set max -get body]
    if {$max eq ""} { set max 50 }
    set max [expr {min($max, $::hs::PageMax)}]
    set after [xsearch $set after -get body]
    lappend ::hs::Afters $after
    set all [if {[dict get $opt with] eq [bob]} { archive }]
    set from 0
    if {[dict exists $opt start]} {
        set from [llength $all]
        for {set i 0} {$i < [llength $all]} {incr i} {
            set st [xsearch [lindex $all $i] forwarded -ns urn:xmpp:forward:0 delay -ns urn:xmpp:delay -get @stamp]
            if {[ParseTimestamp $st] >= [ParseTimestamp [dict get $opt start]]} { set from $i; break }
        }
    }
    if {$after ne ""} { set from [expr {[lsearch -exact [lmap r $all { xsearch $r -get @id }] $after] + 1}] }
    set page [lrange $all $from [expr {$from + $max - 1}]]
    foreach r $page {
        dict set r attrs queryid [xsearch $q -get @queryid]
        d conn feed [j message -to ann@example.net/tablet { j #as-is $r }]
    }
    set ids [lmap r $page { xsearch $r -get @id }]
    d conn feed [j iq -type result -id [xsearch $s -get @id] -to ann@example.net/tablet {
        j fin -ns urn:xmpp:mam:2 {*}[if {$from + $max >= [llength $all]} {string cat {-complete true}}] {
            j set -ns http://jabber.org/protocol/rsm {
                if {[llength $ids]} { j first -body [lindex $ids 0]; j last -body [lindex $ids end] }
            }
        }
    }]
    return 1
}

# A mail from bob to ann as the gateway hands it over, for the archive
# (Extra): OPTS are compose's, HEADERS further inner {Name value}s.
proc ::hs::bobMail {opts {headers {}}} {
    set id [binary encode hex [::tacky::crypto::random 16]]@localhost
    set opts [dict merge [dict create from [dict create addr bob@example.org name Bob] to ann@example.net \
        msgid $id date [clock seconds] \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]] $opts]
    if {[llength $headers]} { dict set opts extra $headers }
    set msg [dict get [::tacky::xmpp::chatmail compose $opts] message]
    set ct [::tacky::openpgp encrypt $msg -to [list [c ox public] [e ox public]] -sign [e ox secret]]
    set id [dict get $opts msgid]
    j message -type chat -from [bob] -to ann@example.net -id $id {
        j mail -ns $::mf::NS -id $id -from bob@example.org {
            j to -body ann@example.net
            j encrypted -body [binary encode base64 $ct]
        }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
        j body -body "Encrypted message from Delta Chat"
        j origin-id -ns urn:xmpp:sid:0 -id $id
    }
}

# Both accounts know each other's keys, then N messages each way: among ann's
# a file and an edit, among bob's a reply and a reaction.
proc ::hs::talk {} {
    ::mf::up
    ::mf::keys
    ::mf::firstWord e c "hello ann"
    c message send -chat [bob] -body "hi bob"
    ::mf::pump
    set ::hs::from [llength $::mf::Mails]
    # When the archive begins: one time for every query of it. (Taken at each
    # query, it moved by a second under a walk one run in twenty-five.)
    set ::hs::Base [expr {[clock seconds] - 3600}]
    for {set i 1} {$i <= $::hs::N} {incr i} {
        c message send -chat [bob] -body "a$i"
        ::mf::pump
        if {$i == 4} {
            set q [lindex [lmap r [e message messagestore rows [ann]] { if {[dict get $r body] ne "a4"} continue; set r }] end]
            e message send -chat [ann] -body "b$i" -reply_to_id [row_id_of e [ann] [dict get $q timestamp]]
        } else {
            e message send -chat [ann] -body "b$i"
        }
        ::mf::pump
    }
    set path [makeFile "" note.txt]
    set f [open $path wb]; puts -nonewline $f "the file's bytes"; close $f
    c message send_file -chat [bob] -path $path -name note.txt -mime text/plain -caption "a file"
    ::mf::pump
    set a3 [lindex [lmap r [c message messagestore rows [bob]] { if {[dict get $r body] ne "a3"} continue; set r }] end]
    c message edit -chat [bob] -id [row_id_of c [bob] [dict get $a3 timestamp]] -body "a3 edited"
    ::mf::pump
    set a2 [lindex [lmap r [e message messagestore rows [ann]] { if {[dict get $r body] ne "a2"} continue; set r }] end]
    e message react -chat [ann] -id [row_id_of e [ann] [dict get $a2 timestamp]] -emoji 👍
    ::mf::pump
}

# The archive of ann's chat with bob, in order: every mail of the two since
# `talk` began, as ann's server keeps it (hers as she wrote them, his as the
# gateway handed them to her).
proc ::hs::archive {} {
    set out {}
    set n 0
    foreach m [concat [lrange $::mf::Mails $::hs::from end] [lmap x $::hs::Extra { list x $x }]] {
        lassign $m cl s
        set mail [xsearch $s mail -ns $::mf::NS -get node]
        set enc [xsearch $mail encrypted -get node]
        if {$enc eq ""} continue
        set id [xsearch $mail -get @id]
        if {$cl eq "x"} {
            set st $s
        } elseif {$cl eq "c"} {
            set st [dict replace $s attrs [dict replace [dict get $s attrs] from ann@example.net/phone]]
        } else {
            set st [j message -type chat -from [bob] -to ann@example.net -id $id {
                j mail -ns $::mf::NS -id $id -from bob@example.org {
                    j to -body ann@example.net
                    j header -name Autocrypt -body [::tacky::xmpp::chatmail::autocrypt header bob@example.org [e ox public]]
                    j #as-is $enc
                }
                j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
                j body -body "Encrypted message from Delta Chat"
                j origin-id -ns urn:xmpp:sid:0 -id $id
            }]
        }
        lappend out [j result -ns urn:xmpp:mam:2 -id arch[incr n] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [expr {$::hs::Base + $n}] \
                    -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC]
                j #as-is [dict replace $st ns jabber:client]
            }
        }]
    }
    return $out
}

# The archive read by client CL, a page.
proc ::hs::read {cl} {
    lassign [$cl message IngestMamBatch [bob] [dict create messages [archive]]] parsed toStore
    $cl message messagestore store $toStore
    pump
    llength $parsed
}

# The chat's rows as a host has them: a row taken off the chat (a
# placeholder that opened to no message of its own: a receipt, an edit, a
# reaction; the store's attached_ts -1) is on no page, in no count and no
# preview, and is not among them.
proc ::hs::rows {cl} {
    lmap r [$cl message messagestore rows [bob]] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""
                || [dict getdef $r attached_ts 0] == -1} continue
        set r
    }
}
proc ::hs::page {cl} { llength [dict get [$cl message messagestore get latest [bob] 200] messages] }
proc ::hs::bodies {cl} { lmap r [rows $cl] { dict get $r body } }
proc ::hs::events {module event} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne $module || [lindex $e 1] ne $event || [dict getdef [lrange $e 2 end] -acc ""] ne "ann@example.net"} continue
        lrange $e 2 end
    }
}
# d is up, with or without the key.
proc ::hs::dUp {} {
    d conn fire_ready 0
    pump
}
proc ::hs::keyByCode {} {
    set ::hs::b ""
    c ox backup -acc ann@example.net -command [list set ::hs::b]
    pump
    set ::hs::got ""
    d ox restore -acc ann@example.net -code [dict get $::hs::b code] -command [list set ::hs::got] -onerror [list set ::hs::got]
    pump
    return $::hs::got
}
proc ::hs::keyBySibling {} {
    d ox TakeEntry [[c sync tier secret] own_get openpgp-secret]
    pump
    d ox fingerprint
}

# What a device's chat with bob says: the bodies in order, how many rows
# are placeholders, whom b4 answers, a3's edit, a2's reactions, the file.
proc ::hs::state {cl} {
    set rows [rows $cl]
    set by {}
    foreach r $rows { dict set by [dict get $r body] $r }
    set a2 [dict getdef $by a2 ""]
    list [bodies $cl] \
        [llength [lmap r $rows { if {[dict getdef $r unreadable ""] eq ""} continue; set r }]] \
        [expr {[dict exists $by b4] && [dict get [dict get $by b4] reply_id] ne ""}] \
        [expr {[dict exists $by "a3 edited"] && [dict get [dict get $by "a3 edited"] edited_ts] > 0}] \
        [if {$a2 ne ""} { dict keys [$cl message messagestore reactionsForMessage [bob] [dict get $a2 timestamp]] }] \
        [expr {[dict exists $by "a file"] && [llength [dict get [dict get $by "a file"] attachments]] == 1}]
}
set ::hs::ALL {a1 b1 a2 b2 {a3 edited} b3 a4 b4 a5 b5 a6 b6 a7 b7 a8 b8 a9 b9 a10 b10 a11 b11 a12 b12 {a file}}
proc ::hs::unread {cl} { dict getdef [$cl chatlist EntryFor [bob]] unread 0 }

test hist-a-second-device-with-the-backup-code-reads-the-whole-archive {
    twelve messages each way and a file lie sealed in the archive; a second device restores the key with the code of ox backup and reads the archive: every message once, in order, the reply an answer, the edit applied, the reaction on its message, the file an attachment, no placeholder left; the archive read a second time adds nothing
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::dUp
    set got [::hs::keyByCode]
    ::hs::read d
    set first [::hs::state d]
    ::hs::read d
    list [expr {$got eq [c ox fingerprint]}] [expr {[lindex $first 0] eq $::hs::ALL}] [lrange $first 1 end] \
        [expr {[::hs::state d] eq $first}]
} -result {1 1 {0 1 1 👍 1} 1}

test hist-a-second-device-with-a-siblings-key-reads-the-whole-archive {
    the same with the key from the account's sync store (the entry a verified sibling put there)
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::dUp
    set got [::hs::keyBySibling]
    ::hs::read d
    set st [::hs::state d]
    list [expr {$got eq [c ox fingerprint]}] [expr {[lindex $st 0] eq $::hs::ALL}] [lrange $st 1 end]
} -result {1 1 {0 1 1 👍 1}}

test hist-a-device-without-the-key-shows-every-message-as-a-placeholder {
    a device that has no key of the account reads the archive: it opens nothing and shows each mail as a placeholder with words and the mark that it waits, never an empty chat and never an empty bubble; it cannot tell a receipt from a message, so all fifty-one mails show (twenty-five are messages)
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::dUp
    ::hs::read d
    set rows [::hs::rows d]
    list [d ox fingerprint] [llength $rows] \
        [lsort -unique [lmap r $rows { dict get $r unreadable }]] \
        [lsort -unique [lmap r $rows { dict get $r body }]] \
        [llength [lmap r $rows { if {[string trim [dict get $r body]] ne ""} continue; set r }]]
} -result {{} 51 waiting {{Encrypted message (Delta Chat)}} 0}

test hist-the-key-after-the-archive-opens-the-placeholders-in-place {
    the archive is read before the key is here and the key comes later: the placeholders become the messages where they stand, in order and none twice, edit, reaction, reply and file as with the key first; no ordinary message is lost (all twenty-five are there); the mails that are no messages (receipts, the edit, the reaction) leave the chat, each told as <Removed>, so that the page a host reads has the messages alone; each opened one is told once as its chat's catch-up and none as a new message's alert
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::dUp
    ::hs::read d
    set before [list [llength [::hs::rows d]] [::hs::page d]]
    set ::_emitted {}
    ::hs::keyByCode
    ::hs::pump
    set st [::hs::state d]
    set done [::hs::events message <CatchupDone>]
    list $before [expr {[lindex $st 0] eq $::hs::ALL}] [::hs::page d] [lrange $st 1 end] \
        [llength [::hs::events message <Removed>]] \
        [expr {[llength $done] > 0}] [lsort -unique [lmap e $done { dict get $e -count }]] \
        [llength [::hs::events notify <Notify>]]
} -result {{51 51} 1 25 {0 1 1 👍 1} 26 1 1 0}

test hist-unread-is-the-same-whenever-the-key-came {
    the unread count of the chat on a device that had the key before it read the archive, and on one that got it after: the same number
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::dUp
    ::hs::read d
    ::hs::keyByCode
    ::hs::pump
    set late [::hs::unread d]
    # The same device type with the key first: client c's own store has
    # read the same messages live; a fresh d is the fair comparison.
    d destroy
    removeDirectory chatmail-d
    set ::hs::ddir [makeDirectory chatmail-d]
    file mkdir [file join $::hs::ddir data] [file join $::hs::ddir cache]
    tacky_client d -host example.net -port 5222 -username ann -password pass -resource tablet \
        -owner ::mf::owner -data-dir [file join $::hs::ddir data] -cache-dir [file join $::hs::ddir cache]
    d conn configure -bound-jid ann@example.net/tablet
    d setting set -key chatmail_enabled -value 1
    d setting set -key messages_from_strangers -value 1
    ::hs::dUp
    d ox TakeEntry [[c sync tier secret] own_get openpgp-secret]
    ::hs::pump
    ::hs::read d
    list [expr {$late == [::hs::unread d]}] $late
} -match glob -result {1 *}

# ---- the account's key changed -------------------------------------------------------

test hist-a-changed-key-leaves-earlier-mail-to-the-device-that-had-the-key {
    the account's first key is lost to a new device, which makes a key of its own (ox ensure -new 1): mail sealed to the first key, read from the archive, is a line that says it cannot be read on the new device, each one with words; the device that holds the first key reads the same archive again and has every message once; and what the new device's sync entry carries is its own key alone (fpr, created, secret: no earlier key), so no later device of the account reads the earlier mail from it
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::dUp
    set ::hs::made ""
    d ox ensure -acc ann@example.net -new 1 -command [list set ::hs::made] -onerror [list set ::hs::made]
    ::hs::pump
    set two [expr {[d ox fingerprint] ne "" && [d ox fingerprint] ne [c ox fingerprint]}]
    ::hs::read d
    set rowsNew [::hs::rows d]
    # The device that had the first key reads the same archive again: all
    # there, nothing twice.
    ::hs::read c
    set entry [::tacky::core::json::parse [dict get [[d sync tier secret] own_get openpgp-secret] value]]
    set had [::hs::bodies c]
    list $two [llength $rowsNew] \
        [lsort -unique [lmap r $rowsNew { list [dict get $r body] [dict get $r encryption] }]] \
        [expr {[lsort $had] eq [lsort [list {hello ann} {hi bob} {*}$::hs::ALL]]}] \
        [expr {[dict get $entry fpr] eq [d ox fingerprint]}] [lsort [dict keys $entry]]
} -result {1 51 {{{Encrypted message (Delta Chat)} unreadable:urn:xmpp:openpgp:0}} 1 1 {created fpr secret}}

# ---- mail filed while the module was off ---------------------------------------------

# d reads the archive with Delta Chat off: what it filed, as a host has it.
proc ::hs::readOff {} {
    d setting set -key chatmail_enabled -value 0
    dUp
    read d
    set rows [rows d]
    list [llength $rows] [lsort -unique [lmap r $rows { list [dict get $r body] [dict get $r encryption] [dict get $r unreadable] }]]
}
proc ::hs::old {} { expr {[d chatmail Get old] eq "done"} }
set ::hs::NOTICE {[OpenPGP for XMPP] This message is encrypted in a way this client cannot read.}
set ::hs::FILED [list 25 [list [list $::hs::NOTICE unreadable:urn:xmpp:openpgp:0 {}]]]

test old-mail-filed-with-the-module-off-opens-once-it-is-on-and-the-key-is-here {
    a new device signs in with Delta Chat off and reads the archive: each mail of the contact is filed as the notice of an encryption it cannot read, and nothing of the account's own; then the module is turned on and the key restored: the messages stand where the notices stood, the account's own among them, as on a device that had both from the start; told as history, with no alert; and nothing is asked or changed a second time
} {*}$::hs::common -body {
    ::hs::talk
    set before [::hs::readOff]
    set ::_emitted {}
    d setting set -key chatmail_enabled -value 1
    ::hs::pump
    set still [list [llength [::hs::rows d]] [::hs::old]]
    ::hs::keyByCode
    ::hs::pump
    set st [::hs::state d]
    set done [::hs::events message <CatchupDone>]
    set asked [llength $::hs::Queries]
    d conn fire_ready 0
    ::hs::pump
    list [expr {$before eq $::hs::FILED}] $still [expr {[lindex $st 0] eq $::hs::ALL}] [::hs::page d] [lrange $st 1 end] \
        [expr {[llength $done] > 0}] [llength [::hs::events notify <Notify>]] \
        [::hs::old] [expr {$asked > 0 && [llength $::hs::Queries] == $asked}] [expr {[::hs::state d] eq $st}]
} -result {1 {25 0} 1 25 {0 1 1 👍 1} 1 0 1 1 1}

test old-mail-filed-with-the-module-off-opens-when-the-key-was-here-first {
    the same with the key restored while the module is still off and OpenPGP on: OpenPGP's own walk over what it could not read leaves each mail's notice as it is, its envelope in it, and turning Delta Chat on opens them
} {*}$::hs::common -body {
    ::hs::talk
    set before [::hs::readOff]
    d setting set -key openpgp_enabled -value 1
    ::hs::pump
    ::hs::keyByCode
    ::hs::pump
    set rows [::hs::rows d]
    set still [list [llength $rows] [expr {[lsort -unique [lmap r $rows { dict get $r body }]] eq [list $::hs::NOTICE]}] \
        [llength [lmap r $rows { if {![string match *<mail* [dict get $r raw_xml]]} continue; set r }]]]
    set ::_emitted {}
    d setting set -key chatmail_enabled -value 1
    ::hs::pump
    set st [::hs::state d]
    list [expr {$before eq $::hs::FILED}] $still [expr {[lindex $st 0] eq $::hs::ALL}] [lrange $st 1 end] \
        [llength [::hs::events notify <Notify>]] [::hs::old]
} -result {1 {25 1 25} 1 {0 1 1 👍 1} 0 1}

test old-a-notice-an-earlier-version-filed-without-its-envelope-opens-from-the-archive {
    the notices were filed by a version that kept nothing of the mail in the row: the envelope is the archive's, read once for the chat (and once by OpenPGP's own walk), and the messages stand as with the envelope kept
} {*}$::hs::common -body {
    ::hs::talk
    set before [::hs::readOff]
    [[d store] db] eval "UPDATE chat_message SET raw_xml=
        substr(raw_xml, 1, instr(raw_xml, '<mail') - 1) || substr(raw_xml, instr(raw_xml, '</mail>') + 7)
        WHERE instr(raw_xml, '<mail') > 0"
    set bare [llength [lmap r [::hs::rows d] { if {![string match *<mail* [dict get $r raw_xml]]} continue; set r }]]
    d setting set -key chatmail_enabled -value 1
    ::hs::pump
    ::hs::keyByCode
    ::hs::pump
    set st [::hs::state d]
    list $bare [expr {[lindex $st 0] eq $::hs::ALL}] [lrange $st 1 end] [expr {[llength $::hs::Queries] in {1 2}}] [::hs::old]
} -result {0 1 {0 1 1 👍 1} 1 1}

test old-a-group-and-a-call-among-the-mails-filed-with-the-module-off {
    among the mails filed with the module off are one to a group and the start of a call nobody answered: once the module is on and the key here the group's message stands in the group's chat and not in the contact's, and the call is a missed call in the chat that rings nothing and is told to nobody; no notice and no empty row is left of either
} {*}$::hs::common -body {
    ::hs::talk
    lappend ::hs::Extra [::hs::bobMail [dict create to {ann@example.net bob@example.org} text "to the team" \
        group [dict create id abcdefghijk name Team]]]
    lappend ::hs::Extra [::hs::bobMail [dict create text "\[call\]" date [expr {[clock seconds] - 3 * 86400}]] \
        [list [list Chat-Content call] [list Chat-Webrtc-Room "=?utf-8?B?[binary encode base64 "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=setup:actpass\r\na=mid:0\r\na=sendrecv\r\na=ice-ufrag:abc\r\na=ice-pwd:0123456789012345678901\r\na=fingerprint:sha-256 AA:BB:CC\r\n"]?="]]]
    set before [lindex [::hs::readOff] 0]
    set ::_emitted {}
    d setting set -key chatmail_enabled -value 1
    ::hs::pump
    ::hs::keyByCode
    ::hs::pump
    after 900 {set ::hs::waited 1}; vwait ::hs::waited
    ::hs::pump
    set room [d chatmail RoomJid abcdefghijk]?join
    set calls [lmap m [dict get [d message messagestore get latest [::hs::bob] 200] messages] {
        set ct [dict get $m content]
        if {[dict get $ct type] ne "call"} continue
        list [dict get $ct state] [dict get $ct direction]
    }]
    set shown [dict get [d message messagestore get latest [::hs::bob] 200] messages]
    list $before [list [expr {[llength $shown] == [llength $::hs::ALL] + 1}] \
            [lsort -unique [lmap m $shown { dict get $m content type }]]] \
        [expr {$room ne ""}] [if {$room ne ""} { lmap r [d message messagestore rows $room] { if {[dict get $r kind] ne "message"} continue; dict get $r body } }] \
        $calls [llength [::hs::events calls <Incoming>]] [llength [::hs::events notify <Notify>]] [::hs::old]
} -result {27 {1 {call media text}} 1 {{to the team}} {{missed in}} 0 0 1}

test old-mail-filed-after-the-module-was-turned-off-again-opens-too {
    the module was on, is turned off, a mail comes and is filed as a notice, the module is turned on again: the mail opens (what says that nothing is left to open goes with the module)
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::dUp
    ::hs::keyByCode
    ::hs::read d
    ::hs::pump
    set was [::hs::old]
    d setting set -key chatmail_enabled -value 0
    ::hs::pump
    lappend ::hs::Extra [::hs::bobMail [dict create text "while it was off"]]
    ::hs::read d
    set filed [lindex [::hs::bodies d] end]
    d setting set -key chatmail_enabled -value 1
    ::hs::pump
    list $was $filed [lindex [::hs::bodies d] end] [expr {[lrange [::hs::bodies d] 0 end-1] eq $::hs::ALL}] [::hs::old]
} -result [list 1 $::hs::NOTICE {while it was off} 1 1]

test old-the-archives-bound-is-remembered {
    a chat with more in the archive than a session may ask for, and a second chat: each session opens what stands up to where it read, the second chat has its turn in the first, the next session goes on where the last stopped with no more queries than the bound, and it ends as if there were no bound, the reaction and the edit among them; then nothing is asked again
} {*}$::hs::common -body {
    ::hs::talk
    set carol [::tacky::openpgp keygen Carol carol@example.com]
    set cj [::mf::contact c carol@example.com]
    ::hs::readOff
    # One mail of carol's, older than all of bob's.
    set msg [dict get [::tacky::xmpp::chatmail compose [dict create from {addr carol@example.com name Carol} to ann@example.net \
        msgid c1@localhost date [clock seconds] text "from carol" \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header carol@example.com [dict get $carol public]]]] message]
    set ct [::tacky::openpgp encrypt $msg -to [list [c ox public]] -sign [dict get $carol secret]]
    lassign [d message IngestMamBatch $cj [dict create messages [list [j result -ns urn:xmpp:mam:2 -id carol1 {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [clock format [expr {[clock seconds] - 7200}] -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC]
            j message -ns jabber:client -type chat -from $cj -to ann@example.net -id c1@localhost {
                j mail -ns $::mf::NS -id c1@localhost -from carol@example.com { j to -body ann@example.net; j encrypted -body [binary encode base64 $ct] }
                j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
                j body -body "Encrypted message from Delta Chat"
            }
        }
    }]]]] parsed toStore
    d message messagestore store $toStore
    set was [list $::tacky::xmpp::client::chatmail::OLD_ASKS_MAX $::tacky::xmpp::client::chatmail::OLD_ASKS_CHAT]
    lassign {3 1} ::tacky::xmpp::client::chatmail::OLD_ASKS_MAX ::tacky::xmpp::client::chatmail::OLD_ASKS_CHAT
    set ::hs::PageMax 12
    set notices {{} { llength [lsearch -all -exact [::hs::bodies d] $::hs::NOTICE] }}
    try {
        d setting set -key chatmail_enabled -value 1
        ::hs::pump
        set ::hs::Queries {}
        ::hs::keyByCode
        ::hs::pump
        set left [apply $notices]
        set out [list [expr {$left > 0 && $left < 25}] [llength $::hs::Queries] [::hs::old] \
            [lmap r [d message messagestore rows $cj] { if {[dict get $r kind] ne "message"} continue; dict get $r body }]]
        set most 0
        for {set s 1} {$s <= 6 && ![::hs::old]} {incr s} {
            set ::hs::Queries {}
            d conn fire_ready 0
            ::hs::pump
            set most [expr {max($most, [llength $::hs::Queries])}]
        }
        lappend out [expr {$s <= 4}] $most [expr {[lindex [::hs::state d] 0] eq $::hs::ALL}] [lrange [::hs::state d] 1 end] [d chatmail Get oldpos]
        set ::hs::Queries {}
        d conn fire_ready 0
        ::hs::pump
        lappend out [llength $::hs::Queries]
    } finally {
        lassign $was ::tacky::xmpp::client::chatmail::OLD_ASKS_MAX ::tacky::xmpp::client::chatmail::OLD_ASKS_CHAT
        set ::hs::PageMax 100
    }
} -result {1 3 0 {{from carol}} 1 3 1 {0 1 1 👍 1} {} 0}

# The pages d asks for, held in ::hs::Held while BODY runs.
proc ::hs::holding {body} {
    set ::hs::Held {}
    rename ::hs::mam ::hs::mam__real
    proc ::hs::mam {s} {
        set q [lindex [xsearch $s query -ns urn:xmpp:mam:2] 0]
        if {$q eq "" || [xsearch $s -get @type] ne "set"} { return 0 }
        lappend ::hs::Held $s
        return 1
    }
    try { uplevel 1 $body } finally {
        rename ::hs::mam {}
        rename ::hs::mam__real ::hs::mam
    }
}

test old-a-walk-cut-off-goes-on {
    the archive is read to its end and some of the notices are opened when the stream is lost, or when the process ends: the next session opens the rest, those that kept their envelope and those the archive's page is needed for, as if nothing had been cut, and nothing twice
} {*}$::hs::common -body {
    ::hs::talk
    set was $::tacky::xmpp::client::chatmail::OLD_SLICE
    set ::tacky::xmpp::client::chatmail::OLD_SLICE 2
    set out {}
    set new {{} {
        uplevel #0 [list tacky_client d -host example.net -port 5222 -username ann -password pass -resource tablet \
            -owner ::mf::owner -data-dir [file join $::hs::ddir data] -cache-dir [file join $::hs::ddir cache] \
            -store-path [file join $::hs::ddir ann.db]]
        d conn configure -bound-jid ann@example.net/tablet
    }}
    try {
        foreach {cut strip} {stream 0 process 0 stream 1 process 1} {
            d destroy
            removeDirectory chatmail-d
            set ::hs::ddir [makeDirectory chatmail-d]
            file mkdir [file join $::hs::ddir data] [file join $::hs::ddir cache]
            apply $new
            d setting set -key messages_from_strangers -value 1
            ::hs::readOff
            if {$strip} {
                [[d store] db] eval {UPDATE chat_message SET raw_xml=
                    substr(raw_xml, 1, instr(raw_xml, '<mail') - 1) || substr(raw_xml, instr(raw_xml, '</mail>') + 7)
                    WHERE instr(raw_xml, '<mail') > 0}
            }
            ::hs::holding {
                d setting set -key chatmail_enabled -value 1
                ::hs::pump
                ::hs::keyByCode
                ::hs::pump
            }
            foreach s $::hs::Held { ::hs::mam $s }
            # One idle callback after another, a slice each.
            for {set i 0} {$i < 4} {incr i} { after idle {set ::hs::Turn 1}; vwait ::hs::Turn }
            set left [llength [lsearch -all -exact [::hs::bodies d] $::hs::NOTICE]]
            lappend out [expr {$left > 0 && $left < 25}]
            if {$cut eq "process"} {
                d destroy
                apply $new
            } else {
                d conn fire_disconnect gone
            }
            d conn clear
            d conn fire_ready 0
            ::hs::pump
            lappend out [expr {[lindex [::hs::state d] 0] eq $::hs::ALL}] [lrange [::hs::state d] 1 end] [::hs::old] [d chatmail Get oldpos]
        }
    } finally { set ::tacky::xmpp::client::chatmail::OLD_SLICE $was }
    set out
} -result [concat {*}[lrepeat 4 {1 1 {0 1 1 👍 1} 1 {}}]]

test old-a-mail-that-raises-an-error-each-time-is-passed {
    one of the notices raises an error whenever it is opened: the others open in the first session, it is tried in three, then all is done; one that raises it once opens in the next
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::readOff
    set ts [lindex [lsort -integer [lmap r [::hs::rows d] { dict get $r timestamp }]] 3]
    rename ::d.message ::d.message__real
    set ::hs::Tried 0
    set ::hs::Raise 1
    proc ::d.message {args} [string map [list %TS $ts] {
        if {[lrange $args 0 1] eq {messagestore foreignWaits} && [lindex $args 3] == %TS && $::hs::Raise} { incr ::hs::Tried; error "boom" }
        tailcall ::d.message__real {*}$args
    }]
    try {
        d setting set -key chatmail_enabled -value 1
        ::hs::pump
        ::hs::keyByCode
        ::hs::pump
        set out [list $::hs::Tried [expr {"b12" in [::hs::bodies d]}] [::hs::old]]
        for {set s 1} {$s <= 6 && ![::hs::old]} {incr s} { d conn fire_ready 0; ::hs::pump }
        lappend out $s $::hs::Tried [d chatmail Get oldbad]
        # Once: turned off and on, it is gone through again.
        set ::hs::Tried 0
        d setting set -key chatmail_enabled -value 0
        ::hs::pump
        d setting set -key chatmail_enabled -value 1
        ::hs::pump
        set ::hs::Raise 0
        lappend out $::hs::Tried [::hs::old]
        d conn fire_ready 0
        ::hs::pump
        lappend out [expr {[lindex [::hs::state d] 0] eq $::hs::ALL}] [::hs::old]
    } finally {
        rename ::d.message {}
        rename ::d.message__real ::d.message
    }
    set out
} -result {1 1 0 3 3 {} 2 0 1 1}

test hist-a-waiting-mail-that-raises-an-error-stops-no-other {
    mails wait for the key, one of the oldest raises an error whenever it is opened: the key comes and all the others open; it opens once it raises none
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::dUp
    ::hs::read d
    set waiting {{} { llength [d message messagestore waitingRows 1000] }}
    set before [apply $waiting]
    set ts [lindex [lsort -integer [lmap r [d message messagestore waitingRows 1000] { dict get $r timestamp }]] 1]
    rename ::d.message ::d.message__real
    set ::hs::Tried 0
    set ::hs::Raise 1
    proc ::d.message {args} [string map [list %TS $ts] {
        if {[lindex $args 0] eq "OpenWaiting" && [lindex $args 2] == %TS && $::hs::Raise} { incr ::hs::Tried; error "boom" }
        tailcall ::d.message__real {*}$args
    }]
    try {
        ::hs::keyByCode
        ::hs::pump
        set out [list [expr {$before > 10}] [expr {$::hs::Tried > 0}] [apply $waiting]]
        set ::hs::Raise 0
        d conn fire_ready 0
        ::hs::pump
        lappend out [apply $waiting]
    } finally {
        rename ::d.message {}
        rename ::d.message__real ::d.message
    }
    set out
} -result {1 1 1 0}

test old-a-mail-of-a-long-chat-that-raises-an-error-once-is-tried-again {
    a chat of more pages than one turn has, a notice of the first turn, its envelope in the archive alone, raises an error: the later ones open in that session, each page read once by this walk and once by the OpenPGP module's, and that one opens in the next
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::readOff
    [[d store] db] eval {UPDATE chat_message SET raw_xml=
        substr(raw_xml, 1, instr(raw_xml, '<mail') - 1) || substr(raw_xml, instr(raw_xml, '</mail>') + 7)
        WHERE instr(raw_xml, '<mail') > 0}
    set ts [lindex [lsort -integer [lmap r [::hs::rows d] { dict get $r timestamp }]] 3]
    rename ::d.message ::d.message__real
    set ::hs::Tried 0
    proc ::d.message {args} [string map [list %TS $ts] {
        if {[lrange $args 0 1] eq {messagestore foreignWaits} && [lindex $args 3] == %TS && !$::hs::Tried} { incr ::hs::Tried; error "boom" }
        tailcall ::d.message__real {*}$args
    }]
    set max $::hs::PageMax
    set ::hs::PageMax 1
    try {
        d setting set -key chatmail_enabled -value 1
        ::hs::pump
        set ::hs::Afters {}
        d ox TakeEntry [[c sync tier secret] own_get openpgp-secret]
        for {set i 0} {$i < 4} {incr i} { ::hs::pump }
        set once {{} {
            set after $::hs::Afters
            set ::hs::Afters {}
            set n {}
            foreach a $after { dict incr n $a }
            list [expr {[dict size $n] > 20}] [lsort -unique [dict values $n]]
        }}
        set out [apply $once]
        lappend out $::hs::Tried [llength [lsearch -all -exact [::hs::bodies d] $::hs::NOTICE]] [::hs::old]
        d conn fire_ready 0
        for {set i 0} {$i < 4} {incr i} { ::hs::pump }
        lappend out [expr {[lindex [::hs::state d] 0] eq $::hs::ALL}] [::hs::old]
        lappend out {*}[apply $once]
    } finally {
        set ::hs::PageMax $max
        rename ::d.message {}
        rename ::d.message__real ::d.message
    }
    set out
} -result {1 2 1 1 0 1 1 1 1}

test old-the-module-turned-off-while-a-page-is-out-hears-no-late-answer {
    the module turned off while the archive is asked, the answer coming after: no error, and on again everything opens
} {*}$::hs::common -body {
    ::hs::talk
    ::hs::readOff
    d setting set -key chatmail_enabled -value 1
    ::hs::pump
    set ::hs::Held {}
    rename ::hs::mam ::hs::mam__real
    proc ::hs::mam {s} {
        set q [lindex [xsearch $s query -ns urn:xmpp:mam:2] 0]
        if {$q eq "" || [xsearch $s -get @type] ne "set"} { return 0 }
        lappend ::hs::Held $s
        return 1
    }
    try {
        ::hs::keyByCode
        ::hs::pump
        set out [llength $::hs::Held]
        d setting set -key chatmail_enabled -value 0
        ::hs::pump
        lappend out [catch { foreach s $::hs::Held { ::hs::mam__real $s }; ::hs::pump } err] $err
    } finally {
        rename ::hs::mam {}
        rename ::hs::mam__real ::hs::mam
    }
    d setting set -key chatmail_enabled -value 1
    ::hs::pump
    lappend out [expr {[lindex [::hs::state d] 0] eq $::hs::ALL}] [::hs::old]
} -result {1 0 {} 1 1}

test old-a-call-that-is-still-ringing-rings {
    the start of a call of a minute ago among the mails filed with the module off: it is going on, so it rings once the module is on and the key here, as from a catch-up
} {*}$::hs::common -body {
    ::hs::talk
    set at [expr {[clock seconds] - 60}]
    lappend ::hs::Extra [::hs::bobMail [dict create text "\[call\]" date $at] \
        [list [list Chat-Content call] [list Chat-Webrtc-Room "=?utf-8?B?[binary encode base64 "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=setup:actpass\r\na=mid:0\r\na=sendrecv\r\na=ice-ufrag:abc\r\na=ice-pwd:0123456789012345678901\r\na=fingerprint:sha-256 AA:BB:CC\r\n"]?="]]]
    # The archive has it at its time, a minute ago.
    rename ::hs::archive ::hs::archive__real
    proc ::hs::archive {} [string map [list %AT $at] {
        set out [::hs::archive__real]
        set r [lindex $out end]
        set fwd [lindex [dict get $r children] 0]
        set kids [dict get $fwd children]
        set d [lindex $kids 0]
        dict set d attrs stamp [clock format %AT -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC]
        lset kids 0 $d
        dict set fwd children $kids
        dict set r children [list $fwd]
        lset out end $r
        return $out
    }]
    try {
        ::hs::readOff
        set ::_emitted {}
        d setting set -key chatmail_enabled -value 1
        ::hs::pump
        ::hs::keyByCode
        ::hs::pump
        after 1500 {set ::hs::waited 1}; vwait ::hs::waited
        ::hs::pump
    } finally {
        rename ::hs::archive {}
        rename ::hs::archive__real ::hs::archive
    }
    list [llength [::hs::events calls <Incoming>]] [::hs::old]
} -result {1 1}

test old-a-mail-shaped-message-of-a-contact-elsewhere-stays-what-it-was {
    a message with a <mail/> in it and the notice of OpenPGP from a contact who is at no gateway, filed while the module was off: nothing opens it, it stays the notice it was, and the archive is not asked for its chat
} {*}$::hs::common -body {
    ::hs::talk
    d setting set -key chatmail_enabled -value 0
    ::hs::dUp
    set m [::hs::bobMail [dict create text "not a mail"]]
    dict set m attrs from mallory@example.net/x
    d conn feed $m
    ::hs::pump
    d setting set -key chatmail_enabled -value 1
    ::hs::pump
    ::hs::keyByCode
    ::hs::pump
    list [expr {[lmap r [d message messagestore rows mallory@example.net] { dict get $r body }] eq [list $::hs::NOTICE]}] \
        [lsearch -all -inline -index 1 $::hs::Queries mallory@example.net] [::hs::old]
} -result {1 {} 1}

cleanupTests
