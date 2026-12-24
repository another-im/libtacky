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
                iq { ::mf::iq d $s }
                message { ::mf::message d $s }
            }
        }
    }
    ::mf::pump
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
    foreach m [lrange $::mf::Mails $::hs::from end] {
        lassign $m cl s
        set mail [xsearch $s mail -ns $::mf::NS -get node]
        set enc [xsearch $mail encrypted -get node]
        if {$enc eq ""} continue
        set id [xsearch $mail -get @id]
        if {$cl eq "c"} {
            set st [dict replace $s attrs [dict replace [dict get $s attrs] from ann@example.net/phone]]
        } else {
            set st [j message -type chat -from [bob] -to ann@example.net -id $id {
                j mail -ns $::mf::NS -id $id -from bob@example.org {
                    j to -body ann@example.net
                    j #as-is $enc
                }
                j body -body "Encrypted message from Delta Chat"
            }]
        }
        lappend out [j result -ns urn:xmpp:mam:2 -id arch[incr n] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [expr {[clock seconds] - 3600 + $n}] \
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

cleanupTests
