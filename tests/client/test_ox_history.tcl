# What becomes of OpenPGP messages (XEP-0374) a device read before it had the
# account's key, on the fixture of ox_fixture.tcl: ann's second device, client
# d (ann@example.net/tablet) with a store of its own, comes to the archive of
# her chat with bob with OpenPGP off, or on and without the key, and gets the
# key later. The archive is what the two wrote, served a page of <result/>s
# through message IngestMamBatch, and to d's own queries as a server serves it.
# protocols: openpgp
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::oxfixture

namespace eval ::oh {
    variable N 6
    variable BOB bob@example.org
}
proc ::oh::newD {} {
    catch {d destroy}
    catch {removeDirectory ox-d}
    set dir [makeDirectory ox-d]
    file mkdir [file join $dir data] [file join $dir cache]
    uplevel #0 [list tacky_client d -host example.net -port 5222 -username ann -password pass -resource tablet \
        -owner ::oxf::owner -data-dir [file join $dir data] -cache-dir [file join $dir cache]]
    dict set ::oxf::Dev d ann@example.net/tablet
    set ::oxf::Asked(d) {}
    d conn configure -bound-jid ann@example.net/tablet
    d setting set -key messages_from_strangers -value 1
}
set ::oh::common [::oxf::makeEnv {
    ::oh::newD
    set ::oh::Queries {}
    set ::oh::Cut 0
    set ::oh::Handed 0
    # The server's own limit to a page, and what its archive has no more.
    set ::oh::PageMax 100
    set ::oh::Gone {}
}]

# The fixture's pump, with d beside it.
proc ::oh::pump {} {
    for {set i 0} {$i < 400} {incr i} {
        ::oxf::pump
        set written [d conn get_written]
        d conn clear
        foreach s $written {
            switch -- [dict get $s tag] {
                iq { if {![::oh::mam $s]} { ::oxf::iq d $s } }
                message { lappend ::oxf::Dropped [list d $s] }
            }
        }
        update
        if {![llength $written] && ![llength [d conn get_written]]} { if {[incr quiet] > 3} break } else { set quiet 0 }
    }
}

# d's own query of the archive: the page a server gives (start, after, max).
proc ::oh::mam {s} {
    set q [lindex [xsearch $s query -ns urn:xmpp:mam:2] 0]
    if {$q eq "" || [xsearch $s -get @type] ne "set"} { return 0 }
    set opt {}
    foreach f [xsearch $q x -ns jabber:x:data field -gather node] {
        dict set opt [xsearch $f -get @var] [xsearch $f value -get body]
    }
    set set [lindex [xsearch $q set -ns http://jabber.org/protocol/rsm] 0]
    set max [xsearch $set max -get body]
    if {$max eq ""} { set max 50 }
    set max [expr {min($max, $::oh::PageMax)}]
    set after [xsearch $set after -get body]
    if {![dict exists $opt with]} {
        d conn feed [j iq -type result -id [xsearch $s -get @id] -to [::oxf::full d] { j fin -ns urn:xmpp:mam:2 -complete true }]
        return 1
    }
    lappend ::oh::Queries $opt
    if {$::oh::Cut} { return 1 }
    set all [lmap r [archive] { if {[xsearch $r -get @id] in $::oh::Gone} continue; set r }]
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
        d conn feed [j message -to [::oxf::full d] { j #as-is $r }]
    }
    set ids [lmap r $page { xsearch $r -get @id }]
    d conn feed [j iq -type result -id [xsearch $s -get @id] -to [::oxf::full d] {
        j fin -ns urn:xmpp:mam:2 {*}[if {$from + $max >= [llength $all]} {string cat {-complete true}}] {
            j set -ns http://jabber.org/protocol/rsm {
                if {[llength $ids]} { j first -body [lindex $ids 0]; j last -body [lindex $ids end] }
            }
        }
    }]
    return 1
}

proc ::oh::rowOf {cl chat body} {
    foreach r [dict get [$cl message messagestore get latest $chat 90] messages] {
        if {[dict get $r content type] eq "text" && [dict get $r content body] eq $body} { return $r }
    }
}
# ann (c) and bob (e) write to each other: N each, a reply, an edit, a
# reaction and a retraction; receipts go with them. What each wrote reaches
# the other.
proc ::oh::talk {} {
    variable N
    variable BOB
    set ann ann@example.net
    ::oxf::up
    ::oxf::keys
    c ox set_enabled -jid $BOB -value 1
    e ox set_enabled -jid $ann -value 1
    ::oxf::pump
    set ::oh::from [llength $::oxf::Dropped]
    for {set i 1} {$i <= $N} {incr i} {
        c message send -chat $BOB -body a$i
        deliver
        e message send -chat $ann -body b$i {*}[if {$i == 3} {list -reply_to_id [dict get [rowOf e $ann a3] id]}]
        deliver
    }
    c message edit -chat $BOB -id [dict get [rowOf c $BOB a2] id] -body "a2 edited"
    e message edit -chat $ann -id [dict get [rowOf e $ann b4] id] -body "b4 edited"
    deliver
    e message react -chat $ann -id [dict get [rowOf e $ann a1] id] -emoji 👍
    e message retract -chat $ann -id [dict get [rowOf e $ann b5] id]
    deliver
}
variable ::oh::Handed 0
proc ::oh::deliver {} {
    for {set k 0} {$k < 6} {incr k} {
        ::oxf::pump
        set at [expr {max($::oh::Handed, $::oh::from)}]
        set new [lrange $::oxf::Dropped $at end]
        set ::oh::Handed [llength $::oxf::Dropped]
        if {![llength $new]} return
        foreach d $new { lassign $d cl s; ::oxf::hand $cl [expr {$cl eq "c" ? "e" : "c"}] $s }
    }
}

# The archive of ann's chat with bob, a second apart, an hour ago.
proc ::oh::archive {} {
    set out {}
    set n 0
    foreach d [lrange $::oxf::Dropped $::oh::from $::oh::to] {
        lassign $d cl s
        if {$cl eq "d"} continue
        dict set s attrs from [::oxf::full $cl]
        dict set s attrs to [::oxf::bare [expr {$cl eq "c" ? "e" : "c"}]]
        lappend out [j result -ns urn:xmpp:mam:2 -id arch[format %05d [incr n]] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [expr {$::oh::t0 + $n}] -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC]
                j #as-is [dict replace $s ns jabber:client]
            }
        }]
    }
    return $out
}
proc ::oh::freeze {} {
    set ::oh::to [expr {[llength $::oxf::Dropped] - 1}]
    set ::oh::t0 [expr {[clock seconds] - 3600}]
}
proc ::oh::read {} {
    lassign [d message IngestMamBatch $::oh::BOB [dict create messages [archive]]] parsed toStore
    d message messagestore store $toStore
    pump
}
proc ::oh::dUp {} {
    d conn fire_ready 0
    pump
    d conn feed [j iq -type set -id [incr ::oxf::Push]push {
        j query -ns jabber:iq:roster { j item -jid $::oh::BOB -subscription both }
    }]
    pump
}
proc ::oh::on {} { d setting set -key openpgp_enabled -value 1; pump }
proc ::oh::restore {} {
    set ::oh::b ""
    c ox backup -command [list set ::oh::b]
    ::oxf::pump
    set ::oh::got ""
    d ox restore -code [dict get $::oh::b code] -command [list set ::oh::got] -onerror [list set ::oh::got]
    pump
    expr {$::oh::got eq [c ox fingerprint]}
}
# What a host reads of d's chat with bob. A message taken back in the clear
# beside its sealed retraction, before the key was here, is gone with nothing
# to open: how it was encrypted is all that differs then.
proc ::oh::state {} {
    set page [dict get [d message messagestore get latest $::oh::BOB 200] messages]
    set entry [d chatlist EntryFor $::oh::BOB]
    list [lmap r $page {
        list [if {[dict getdef $r retracted 0]} {string cat RETRACTED} else {dict getdef [dict get $r content] body ""}] \
            [if {![dict getdef $r retracted 0]} {dict getdef $r encryption ""}] [dict getdef $r is_outgoing 0] [dict getdef $r untrusted_sender 0] \
            [expr {[dict getdef $r edited_ts 0] ne "" && [dict getdef $r edited_ts 0] > 0}] [dict keys [dict getdef $r reactions {}]] \
            [expr {[dict getdef $r reply_id ""] ne ""}]
    }] [dict getdef $entry unread 0]
}
proc ::oh::bodies {} { lmap r [lindex [state] 0] { lindex $r 0 } }
proc ::oh::events {module event} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne $module || [lindex $e 1] ne $event || [dict getdef [lrange $e 2 end] -acc ""] ne "ann@example.net"} continue
        lrange $e 2 end
    }
}
# The alerts for d's rows: client c is the same account, and tells of bob's
# live messages on its own time; the archive's are an hour old.
proc ::oh::alerts {} {
    lmap e [events notify <Notify>] {
        if {[dict get $e -timestamp] / 1000000 > $::oh::t0 + 1800} continue
        set e
    }
}
# The state of a device that had the key before it read the archive.
proc ::oh::keyFirst {} {
    newD
    dUp
    on
    restore
    read
    set s [state]
    newD
    return $s
}
# The rows as a version before this filed them: nothing of the envelope kept.
proc ::oh::strip {{which ""}} {
    [[d store] db] eval "UPDATE chat_message SET raw_xml=
        substr(raw_xml, 1, instr(raw_xml, '<openpgp') - 1) || substr(raw_xml, instr(raw_xml, '</openpgp>') + 10)
        WHERE instr(raw_xml, '<openpgp') > 0 $which"
}

test oxh-the-key-after-the-archive-opens-the-messages-in-place {
    the archive read with OpenPGP off is one notice a stanza; turned on and the key restored, the rows become the messages where they stand: each once, in order, signed and trusted, the edits, the reaction, the retraction and the reply applied, the receipts gone, the unread count that of a device that had the key first; no notification for any, and one catch-up told for a batch, not one for each; no query of the archive
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    ::oh::dUp
    ::oh::read
    set out [list [expr {[llength [::oh::bodies]] > 15}] \
        [lsort -unique [lmap r [lindex [::oh::state] 0] { lindex $r 1 }]]]
    ::oh::on
    set ::_emitted {}
    lappend out [::oh::restore]
    lappend out [::oh::bodies] [expr {[::oh::state] eq $first}] [llength [::oh::alerts]] \
        [expr {[llength [::oh::events message <CatchupDone>]] < 6}] [llength $::oh::Queries]
    ::oh::read
    lappend out [expr {[::oh::state] eq $first}]
} -result {1 {{} unreadable:urn:xmpp:openpgp:0} 1 {a1 b1 {a2 edited} b2 a3 b3 a4 {b4 edited} a5 RETRACTED a6 b6} 1 0 1 0 1}

test oxh-what-an-earlier-version-filed-comes-from-the-archive {
    the same with rows that keep nothing of their envelope, as versions before this filed them: their stanzas are asked for once more, by few queries, and open the same; what the archive has no more stays the notice and is not asked for again at the next session
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    ::oh::dUp
    ::oh::read
    ::oh::strip
    ::oh::on
    ::oh::restore
    set out [list [expr {[::oh::state] eq $first}] [expr {[llength $::oh::Queries] in {1 2}}]]
    ::oh::newD
    ::oh::dUp
    ::oh::read
    ::oh::strip
    set ::oh::to $::oh::from
    ::oh::on
    ::oh::restore
    lappend out [lindex [::oh::bodies] 0] [llength [lsearch -all [::oh::bodies] "Encrypted message (OpenPGP)"]]
    set ::oh::Queries {}
    d conn fire_ready 0
    ::oh::pump
    lappend out [llength $::oh::Queries]
} -match glob -result {1 1 a1 [1-9]* 0}

test oxh-a-siblings-key-and-a-switch-turned-on-open-them-too {
    the key from the sync store, and the module turned off while messages came and on again with the key there: opened in both cases
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    ::oh::dUp
    ::oh::on
    ::oh::read
    d ox TakeEntry [[c sync tier secret] own_get openpgp-secret]
    ::oh::pump
    set out [expr {[::oh::state] eq $first}]
    ::oh::newD
    ::oh::dUp
    ::oh::on
    ::oh::restore
    d setting set -key openpgp_enabled -value 0
    ::oh::pump
    ::oh::read
    lappend out [lsort -unique [lmap r [lindex [::oh::state] 0] { lindex $r 1 }]]
    ::oh::on
    lappend out [expr {[::oh::state] eq $first}]
} -result {1 {{} unreadable:urn:xmpp:openpgp:0} 1}

test oxh-the-key-in-the-sync-store-before-openpgp-is-turned-on-opens-them {
    the key's entry taken by the sync store while OpenPGP is off: turned on, the messages read before are opened, with nothing restored and no session begun anew
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    ::oh::dUp
    ::oh::read
    set e [[c sync tier secret] own_get openpgp-secret]
    set bid [::tacky_sync::BidOf tacky openpgp-secret]
    [d sync tier secret] Merge $bid [dict create gc 0 entries [dict create [::tacky_sync::EKey tacky openpgp-secret] \
        [dict create value [dict get $e value] ts [dict get $e ts] dev [dict get $e dev] del 0 u 0]]]
    ::oh::pump
    set out [lsort -unique [lmap r [lindex [::oh::state] 0] { lindex $r 1 }]]
    ::oh::on
    list $out [expr {[d ox fingerprint] eq [c ox fingerprint]}] [expr {[::oh::state] eq $first}]
} -result {{{} unreadable:urn:xmpp:openpgp:0} 1 1}

test oxh-a-server-that-does-not-answer-leaves-them-for-the-next-session {
    the archive, or bob's PEP, that does not answer: the rows stay notices, but for our own messages where bob's keys alone are missing, and open at the next session
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    set out {}
    foreach what {archive pep} {
        ::oh::newD
        ::oh::dUp
        ::oh::read
        if {$what eq "archive"} { ::oh::strip; set ::oh::Cut 1 } else { set ::oxf::Mute bob@example.org }
        tacky::clock freeze
        ::oh::on
        ::oh::restore
        tacky::clock advance 130000
        ::oh::pump
        tacky::clock thaw
        lappend out [lsort -unique [lmap r [lindex [::oh::state] 0] { lindex $r 1 }]]
        set ::oh::Cut 0
        set ::oxf::Mute {}
        d conn fire_ready 0
        ::oh::pump
        lappend out [expr {[::oh::state] eq $first}]
    }
    set out
} -result {{{} unreadable:urn:xmpp:openpgp:0} 1 {{} openpgp unreadable:urn:xmpp:openpgp:0} 1}

test oxh-what-was-told-of-as-a-notice-is-not-told-of-again {
    messages that come live while OpenPGP is off are alerted for as notices; opened later they alert for nothing more, and a message after them does as ever
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    ::oh::dUp
    # Client c hears nothing from here on: once its own alerts are out
    # (the wait below), every one is d's.
    set feed {{body} {
        set el [::tacky::xmpp::ox signcrypt ann@example.net [list [j body -body $body]] [list [c ox public]] [e ox secret]]
        d conn feed [j message -type chat -id l$body -from bob@example.org/laptop -to ann@example.net { j #as-is $el; j body -body fallback; j origin-id -ns urn:xmpp:sid:0 -id l$body }]
        ::oh::pump
    }}
    set wait {{} { set ::oh::w 0; after 1500 {set ::oh::w 1}; vwait ::oh::w; ::oh::pump }}
    apply $wait
    set ::_emitted {}
    foreach b {one two} { apply $feed $b }
    apply $wait
    set out [list [expr {[llength [::oh::events notify <Notify>]] > 0}]]
    set ::_emitted {}
    ::oh::on
    ::oh::restore
    apply $wait
    lappend out [::oh::bodies] [llength [::oh::events notify <Notify>]]
    apply $feed three
    apply $wait
    lappend out [expr {[llength [::oh::events notify <Notify>]] > 0}]
} -result {1 {one two} 0 1}

test oxh-what-does-not-open-is-tried-once {
    a message sealed to another key among the ones that open: it says it is an OpenPGP message that cannot be read, the rest open, and a later session does not try it again
} {*}$::oh::common -body {
    ::oh::talk
    # One more, to a key nobody here has.
    set k [::tacky::openpgp keygen "" xmpp:eve@example.com]
    lappend ::oxf::Dropped [list e [j message -type chat -id alien -to ann@example.net {
        j openpgp -ns urn:xmpp:openpgp:0 -body [binary encode base64 [::tacky::openpgp encrypt x -to [list [dict get $k public]]]]
        j body -body fallback
    }]]
    ::oh::freeze
    ::oh::dUp
    ::oh::read
    ::oh::on
    ::oh::restore
    set out [list [lindex [::oh::bodies] 0] [lindex [::oh::bodies] end]]
    set ::_emitted {}
    d conn fire_ready 0
    ::oh::pump
    lappend out [llength [::oh::events message <Edited>]]
} -result {a1 {Encrypted message (OpenPGP)} 0}

test oxh-an-earlier-key-restored-beside-a-new-one-opens-what-was-sealed-to-it {
    a device that made a key of its own first (ox ensure -new 1), the archive read before that or after: nothing opens; the earlier key restored then is refused as ever and the device keeps its own, but what was sealed to the earlier one opens, as on a device that had it, our own messages ours and trusted, and the earlier key is in no store
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    set out {}
    foreach when {before after} {
        ::oh::newD
        ::oh::dUp
        if {$when eq "before"} { ::oh::read }
        ::oh::on
        d ox ensure -new 1 -command [list set ::oh::made] -onerror [list set ::oh::made]
        ::oh::pump
        if {$when eq "after"} { ::oh::read }
        # The next session goes over them with that key.
        d conn fire_ready 0
        ::oh::pump
        set mine [d ox fingerprint]
        lappend out [lsearch -all -inline -exact -not [lsort -unique [::oh::bodies]] RETRACTED]
        set ::oh::code ""
        c ox backup -command [list set ::oh::b]
        ::oxf::pump
        d ox restore -code [dict get $::oh::b code] -command [list set ::oh::got] -onerror [list set ::oh::got]
        ::oh::pump
        lappend out [string match "this device holds another OpenPGP key*" $::oh::got] [expr {[d ox fingerprint] eq $mine}] \
            [expr {[::oh::state] eq $first}]
        set kept 0
        foreach {k v} [[d store] module_prefix [d account_id] ox ""] {
            if {[string first [binary encode base64 [c ox secret]] $v] >= 0} { set kept 1 }
        }
        lappend out $kept
        # A session later nothing is gone through again.
        set ::_emitted {}
        d conn fire_ready 0
        ::oh::pump
        lappend out [llength [::oh::events message <Edited>]]
    }
    set out
} -result {{{Encrypted message (OpenPGP)}} 1 1 1 0 0 {{Encrypted message (OpenPGP)}} 1 1 1 0 0}

test oxh-another-key-of-the-account-goes-over-them-once-more {
    a device tried everything with a key of its own; that key gone from its store, the sync store's entry of it too, and the earlier one restored: the messages open
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    ::oh::dUp
    ::oh::read
    ::oh::on
    d ox ensure -new 1 -command [list set ::oh::made] -onerror [list set ::oh::made]
    ::oh::pump
    d conn fire_ready 0
    ::oh::pump
    set old [list [[d store] module_get_text [d account_id] ox old]]
    set out [expr {$old eq [d ox fingerprint]}]
    d setting set -key openpgp_enabled -value 0
    ::oh::pump
    [d store] commit [list [::tacky::core::storage::op_module_delete [d account_id] ox key]]
    [d sync tier secret] own_delete openpgp-secret
    ::oh::on
    ::oh::restore
    lappend out [expr {[::oh::state] eq $first}] [expr {[[d store] module_get_text [d account_id] ox old] eq [c ox fingerprint]}]
} -result {1 1 1}

test oxh-only-what-would-open-has-the-messages-read-again {
    with nothing left to open, a room's <openpgp/>, a hint with no envelope and a mail gateway's mail filed as notices ask for no reading of the store at the next session; a contact's message does
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    ::oh::dUp
    ::oh::on
    ::oh::restore
    d setting set -key openpgp_enabled -value 0
    ::oh::pump
    set out {}
    set ox [j openpgp -ns urn:xmpp:openpgp:0 -body aGVsbG8=]
    set eme [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0]
    foreach {type kids} [list groupchat [list $ox] chat [list $eme [j body -body x]] \
            chat [list $eme [j body -body x] [j mail -ns https://ns.another.im/mail/0 -id m1]] chat [list $ox]] {
        set s [j message -type $type -id f1 -from bob@example.org/x -to ann@example.net { foreach k $kids { j #as-is $k } }]
        set n [d omemo decryptForwarded $s]
        lappend out [dict getdef $n unreadable ""] [llength [[d store] module_get_text [d account_id] ox old]]
    }
    set out
} -result {unreadable:urn:xmpp:openpgp:0 1 unreadable:urn:xmpp:openpgp:0 1 unreadable:urn:xmpp:openpgp:0 1 unreadable:urn:xmpp:openpgp:0 2}

# d's stanzas answered with no turn of the event loop between, until COND:
# what comes while the pass's own turn waits. The answer to the restore is
# held in ::oh::Held.
proc ::oh::var {name} { set ns [info object namespace [lindex [info commands ::d.ox] 0]]; set ${ns}::$name }
proc ::oh::waits {} { expr {[var OldRuns] && [var OldNextTurn] in [after info]} }
proc ::oh::stepUntil {cond} {
    for {set i 0} {$i < 60 && ![uplevel 1 [list expr $cond]]} {incr i} {
        set written [d conn get_written]
        d conn clear
        foreach s $written {
            if {[dict get $s tag] ne "iq"} continue
            if {[xsearch $s pubsub items -get @node] eq "urn:xmpp:openpgp:0:secret-key"} { set ::oh::Held $s; continue }
            if {![mam $s]} { ::oxf::iq d $s }
        }
    }
    uplevel 1 [list expr $cond]
}
# The earlier key's restore, its answer held (::oh::Held).
proc ::oh::restoreHeld {} {
    set ::oh::Held ""
    d ox restore -code [dict get $::oh::b code] -command [list set ::oh::got] -onerror [list set ::oh::got]
    stepUntil {$::oh::Held ne ""}
}
# d with a key of its own and a pass gone through with it.
proc ::oh::ownKey {} {
    newD
    dUp
    read
    on
    d ox ensure -new 1 -command [list set ::oh::made] -onerror [list set ::oh::made]
    pump
    d conn fire_ready 0
    pump
}
proc ::oh::backup {} {
    set ::oh::b ""
    c ox backup -command [list set ::oh::b]
    ::oxf::pump
}

# The commands a step of a restore calls, each made to fail: CMD, the first
# word after it, and a match on what follows ("" for any).
proc ::oh::breakAt {cmd sub} {
    set ::oh::Broken 0
    rename $cmd ${cmd}__real
    proc $cmd {args} [string map [list %SUB $sub %REAL ${cmd}__real] {
        if {[lindex $args 0] eq "%SUB"} { incr ::oh::Broken; error "boom at %SUB" }
        tailcall %REAL {*}$args
    }]
}
proc ::oh::mend {cmd} { rename $cmd {}; rename ${cmd}__real $cmd }
test oxh-a-key-that-comes-between-two-turns-stops-no-pass {
    a pass is under way with its next turn waiting: the earlier key restored then, on a device with a key of its own, has its pass after it, and none of its bytes stays in memory; the key list read again then, on a device that had none, changes nothing either; and neither leaves a pass that never ends
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    # The key of its own, a pass under way with it.
    ::oh::dUp
    ::oh::read
    ::oh::on
    d ox ensure -new 1 -command [list set ::oh::made] -onerror [list set ::oh::made]
    ::oh::pump
    ::oh::backup
    set ::oh::Held ""
    d ox restore -code [dict get $::oh::b code] -command [list set ::oh::got] -onerror [list set ::oh::got]
    set out [::oh::stepUntil {$::oh::Held ne ""}]
    d ox OpenOld
    lappend out [::oh::stepUntil {[::oh::waits]}]
    ::oxf::iq d $::oh::Held
    ::oh::pump
    lappend out [expr {[::oh::state] eq $first}] [::oh::var OldRuns] [string length [::oh::var OldQueued][::oh::var OldSecret]]
    # No key of its own.
    ::oh::newD
    ::oh::dUp
    ::oh::read
    ::oh::on
    set ::oh::Held ""
    d ox restore -code [dict get $::oh::b code] -command [list set ::oh::got] -onerror [list set ::oh::got]
    ::oh::stepUntil {$::oh::Held ne ""}
    ::oxf::iq d $::oh::Held
    # The pass starts (its first turn), and asks for bob's keys.
    update idletasks
    lappend out [::oh::stepUntil {[::oh::waits]}]
    d ox AfterList
    ::oh::pump
    lappend out [expr {[::oh::state] eq $first}] [::oh::var OldRuns]
} -result {1 1 1 0 0 1 1 0}

test oxh-a-restored-key-outlives-an-interruption-and-an-error {
    the earlier key restored beside one of the device's own: the link lost while its pass is under way, and an error in the pass before it: it goes on at the resume, and after the error, with no second restore; the error leaves nothing of the pass that failed to go off later; and no key stays in memory once it is done
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    ::oh::backup
    ::oh::ownKey
    # A second chat, whose turn comes after bob's.
    set el [::tacky::xmpp::ox signcrypt ann@example.net [list [j body -body "from carol"]] [list [c ox public]] [e ox secret]]
    d conn feed [j message -type chat -id car1 -from carol@example.org/x -to ann@example.net {
        j #as-is $el
        j body -body fallback
        j origin-id -ns urn:xmpp:sid:0 -id car1
    }]
    ::oh::pump
    [[d store] db] eval {UPDATE chat_message SET timestamp=timestamp-86400000000 WHERE chat_jid='carol@example.org'}
    set carol {{} { lmap r [d message messagestore rows carol@example.org] { if {[dict get $r kind] ne "message"} continue; dict get $r body } }}
    ::oh::restoreHeld
    ::oxf::iq d $::oh::Held
    update idletasks
    set out [::oh::stepUntil {[::oh::waits]}]
    d bus publish <Interrupted>
    update
    lappend out [expr {"from carol" in [apply $carol]}]
    d bus publish <Resumed>
    ::oh::pump
    lappend out [expr {[::oh::state] eq $first && [apply $carol] eq {{from carol}}}] [string length [::oh::var OldQueued][::oh::var OldSecret]]
    # An error in the pass with its own key.
    ::oh::ownKey
    [d store] commit [list [::tacky::core::storage::op_module_delete [d account_id] ox old]]
    ::oh::restoreHeld
    d ox OpenOld
    lappend out [::oh::stepUntil {[::oh::waits]}]
    ::oxf::iq d $::oh::Held
    ::oh::breakAt ::d.message.messagestore rowAt
    set before [::oh::var OldGuard]
    catch {update idletasks}
    ::oh::mend ::d.message.messagestore
    lappend out [expr {$::oh::Broken > 0}] [expr {$before in [tacky::clock after info]}]
    ::oh::pump
    lappend out [expr {[::oh::state] eq $first}] [string length [::oh::var OldQueued][::oh::var OldSecret]]
    # One in the reading of bob's keys, waited for with a time to give up.
    ::oh::ownKey
    [d store] commit [list [::tacky::core::storage::op_module_delete [d account_id] ox old]]
    ::oh::breakAt ::d.iq request
    set threw [catch {d ox OldTurn OpenOld}]
    ::oh::mend ::d.iq
    lappend out $threw [::oh::var OldRuns] [expr {[::oh::var OldGuard] in [tacky::clock after info]}]
} -result {1 0 1 0 1 1 0 1 0 1 0 0}

test oxh-a-contact-whose-server-is-not-there {
    bob's server answers nothing, or his domain is not found, which our own server says of everybody while its resolver is down: our own messages open and his wait, for a day; it answers again and his open signed; past the day his open with no signer, and it ends
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    set first [::oh::keyFirst]
    ::oh::backup
    tacky::clock freeze
    # {some left, a1 (ours) open, b1 (his) open, all gone through}
    set look {{} { list [expr {[llength [lsearch -all [::oh::bodies] "*cannot read*"]] > 0}] [expr {"a1" in [::oh::bodies]}] [expr {"b1" in [::oh::bodies]}] \
        [expr {[llength [[d store] module_get_text [d account_id] ox old]] == 1}] }}
    set out {}
    foreach how {back found silent gone} {
        ::oh::newD
        ::oh::dUp
        ::oh::read
        ::oh::on
        if {$how in {found gone}} {
            rename ::oxf::iq ::oxf::iq__real
            proc ::oxf::iq {cl s} {
                if {$cl eq "d" && $::oh::NotFound && [string match bob@* [xsearch $s -get @to]]} { ::oxf::refuse $cl $s remote-server-not-found; return }
                ::oxf::iq__real $cl $s
            }
        } else { set ::oxf::Mute bob@example.org }
        set ::oh::NotFound 1
        try {
            d ox restore -code [dict get $::oh::b code] -command [list set ::oh::got] -onerror [list set ::oh::got]
            ::oh::pump
            tacky::clock advance 61000
            ::oh::pump
            lappend out $how [apply $look]
            if {$how in {back found}} { set ::oxf::Mute {}; set ::oh::NotFound 0 } else { tacky::clock advance 86400000 }
            d conn fire_ready 0
            ::oh::pump
            tacky::clock advance 61000
            ::oh::pump
            lappend out [apply $look]
            if {$how in {back found}} { lappend out [expr {[::oh::state] eq $first}] }
        } finally {
            set ::oxf::Mute {}
            if {$how in {found gone}} { rename ::oxf::iq {}; rename ::oxf::iq__real ::oxf::iq }
        }
        lappend out [[d store] module_get_text [d account_id] ox oldmute]
    }
    set out
} -result {back {1 1 0 0} {0 1 1 1} 1 {} found {1 1 0 0} {0 1 1 1} 1 {} silent {1 1 0 0} {0 1 1 1} {} gone {1 1 0 0} {0 1 1 1} {}}

test oxh-a-message-that-raises-an-error-each-time-is-passed {
    one of the old messages raises an error whenever it is opened: the others open in the first session, it is tried in three, then all is done and it is tried no more; one that raises it once opens in the next
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    ::oh::keyFirst
    set done {{} { expr {[llength [[d store] module_get_text [d account_id] ox old]] == 1} }}
    set out {}
    foreach times {always once} {
        ::oh::newD
        ::oh::dUp
        ::oh::read
        ::oh::on
        set ts [lindex [lsort -integer [lmap r [d message messagestore rows $::oh::BOB] { if {[dict get $r kind] ne "message"} continue; dict get $r timestamp }]] 0]
        rename ::d.message ::d.message__real
        set ::oh::Tried 0
        proc ::d.message {args} [string map [list %TS $ts %TIMES $times] {
            if {[lindex $args 0] eq "OpenWaiting" && [lindex $args 2] == %TS && ("%TIMES" eq "always" || !$::oh::Tried)} { incr ::oh::Tried; error "boom" }
            tailcall ::d.message__real {*}$args
        }]
        try {
            ::oh::restore
            lappend out $times [expr {"b6" in [::oh::bodies]}] [apply $done]
            for {set s 1} {$s <= 6 && ![apply $done]} {incr s} { d conn fire_ready 0; ::oh::pump }
            lappend out $s $::oh::Tried [expr {"a1" in [::oh::bodies]}]
            d conn fire_ready 0
            ::oh::pump
            lappend out $::oh::Tried [[d store] module_get_text [d account_id] ox oldbad]
        } finally {
            rename ::d.message {}
            rename ::d.message__real ::d.message
        }
    }
    set out
} -result {always 1 0 3 3 0 3 {} once 1 0 2 1 1 1 {}}

# Whether TEXT has some of the secret key SEC, as bytes, as a Tcl list prints
# them or in base64, or the code. (The public half it starts with counts too:
# where that is printed the rest is a length limit away.)
proc ::oh::tells {text sec code} {
    foreach c [list $code [string map {- ""} $code]] { if {[string first $c $text] >= 0} { return code } }
    set b64 [binary encode base64 $sec]
    for {set i 0} {$i < [string length $b64] - 16} {incr i 4} {
        if {[string first [string range $b64 $i $i+15] $text] >= 0} { return base64 }
    }
    foreach form [list $sec [list $sec]] {
        for {set i 0} {$i < [string length $form] - 8} {incr i} {
            set w [string range $form $i $i+7]
            # The user id in it is the account's address, in many a line.
            if {[string first $w xmpp:ann@example.net] >= 0} continue
            if {[string first $w $text] >= 0} { return bytes }
        }
    }
    return ""
}

proc ::oh::Background {message opts} {
    set info [dict get $opts -errorinfo]
    lappend ::oh::Said [::tacky_bg::redact $message $info] [::tacky_bg::redact $info $message]
    incr ::oh::Backgrounds
}

test oxh-no-error-tells-a-secret-key-or-a-code {
    an error forced at each step a secret key or a backup code goes through -- the store, the OpenPGP library, PEP, the sync store, the bus, the rows, the host's own callback -- by restore on a device with no key and on one that has another, by the sync store's entry and by backup: the log, the trace of the background error and its event carry nothing of either, and no key is left in the pass's hands
} {*}$::oh::common -body {
    ::oh::talk
    ::oh::freeze
    ::oh::backup
    set code [dict get $::oh::b code]
    set sec [c ox secret]
    set ::oh::Said {}
    set ::oh::Backgrounds 0
    # The log, and a background error as it comes and as it is told
    # (tacky_bg, `error <Background>`).
    set handler [interp bgerror {}]
    interp bgerror {} ::oh::Background
    rename ::jlog ::jlog__real
    proc ::jlog {args} { lappend ::oh::Said $args; tailcall ::jlog__real {*}$args }
    # The code a `backup` makes, whether it comes to be told or not.
    rename ::tacky_ox::Code ::tacky_ox::Code__real
    proc ::tacky_ox::Code {} { set ::oh::Made [::tacky_ox::Code__real] }
    set out {}
    set hit 0
    set made 0
    tacky::clock freeze
    try {
        foreach road {none other entry backup} {
            foreach {cmd sub} {
                ::tacky::openpgp fingerprint ::tacky::openpgp info ::tacky::openpgp minimal
                ::tacky::openpgp secret_decrypt ::tacky::openpgp secret_encrypt ::tacky::openpgp decrypt
                ::d.store commit ::d.message.messagestore foreignRows ::d.message.messagestore rowAt
                ::d.message.messagestore foreignWaits ::d.message OpenWaiting ::d.message OpenedSome
                ::d.pubsub publishItem ::d.pubsub publishPrivate ::d.bus publish ::d.mam query ::d.roster subscription
                host callback
            } {
                ::oh::newD
                ::oh::dUp
                ::oh::read
                ::oh::on
                if {$road in {other backup}} {
                    d ox ensure -new 1 -command [list set ::oh::made] -onerror [list set ::oh::made]
                    ::oh::pump
                }
                set needle [list $sec $code]
                set tell [list set ::oh::got]
                if {$cmd eq "host"} { set tell [list apply {{args} { error boom }}] } elseif {[info commands $cmd] eq ""} {
                    lappend out "no $cmd"
                    continue
                } else { ::oh::breakAt $cmd $sub }
                set ::oh::Said {}
                set ::oh::Made ""
                catch {
                    switch -- $road {
                        entry { d ox OnSecretEntry openpgp-secret [[c sync tier secret] own_get openpgp-secret] 1 }
                        backup {
                            set needle [list [d ox secret] $code]
                            d ox backup -command $tell -onerror [list set ::oh::got]
                        }
                        default { d ox restore -code $code -command $tell -onerror [list set ::oh::got] }
                    }
                } err opts
                lappend ::oh::Said [::tacky_bg::redact [dict getdef $opts -errorinfo ""] $err]
                for {set k 0} {$k < 4} {incr k} {
                    if {[catch {::oh::pump} err opts]} {
                        lappend ::oh::Said [::tacky_bg::redact [dict get $opts -errorinfo] $err]
                    }
                }
                if {$cmd ne "host"} { incr hit [expr {$::oh::Broken > 0}]; ::oh::mend $cmd }
                # What an error cut off, the pass gives up on.
                if {[string length [::oh::var OldQueued][::oh::var OldSecret]]} {
                    catch {tacky::clock advance 181000}
                    catch {::oh::pump}
                }
                if {[catch {string length [::oh::var OldQueued][::oh::var OldSecret][::oh::var OpenWith]} n] || $n} {
                    lappend out "$road $sub: left"
                }
                # Nor what an opened message says.
                foreach t $::oh::Said {
                    if {[string first "a2 edited" $t] >= 0} { lappend out "$road $sub: words"; break }
                }
                if {$road eq "backup" && $::oh::Made ne ""} { lset needle 1 $::oh::Made; incr made }
                foreach t $::oh::Said {
                    if {[set w [::oh::tells $t {*}$needle]] ne ""} { lappend out "$road $sub: $w"; break }
                }
            }
        }
    } finally {
        rename ::jlog {}
        rename ::jlog__real ::jlog
        interp bgerror {} $handler
        rename ::tacky_ox::Code {}
        rename ::tacky_ox::Code__real ::tacky_ox::Code
    }
    list $out [expr {$hit > 20}] [expr {$::oh::Backgrounds > 0}] [expr {$made > 10}]
} -result {{} 1 1 1}

test oxh-the-archives-bound-is-remembered {
    more old messages than a session may ask the archive for, every other one no longer there: what keeps its envelope opens in the first session all the same, in the chat that met the bound and in another; each session goes on where the last stopped, asks no more than its bound, and it ends, after which nothing is asked
} {*}$::oh::common -body {
    ::oxf::up
    ::oxf::keys
    set ::oh::from [llength $::oxf::Dropped]
    for {set i 1} {$i <= 300} {incr i} {
        set el [::tacky::xmpp::ox signcrypt ann@example.net [list [j body -body m$i]] [list [c ox public]] [e ox secret]]
        lappend ::oxf::Dropped [list e [j message -type chat -id m$i -to ann@example.net { j #as-is $el; j origin-id -ns urn:xmpp:sid:0 -id m$i }]]
        if {$i % 2 == 0} { lappend ::oh::Gone arch[format %05d $i] }
    }
    ::oh::freeze
    ::oh::dUp
    ::oh::read
    ::oh::strip "AND timestamp / 1000000 <= [expr {$::oh::t0 + 280}]"
    # Another chat, older than all of it.
    set el [::tacky::xmpp::ox signcrypt ann@example.net [list [j body -body "from carol"]] [list [c ox public]] [e ox secret]]
    lassign [d message IngestMamBatch carol@example.org [dict create messages [list [j result -ns urn:xmpp:mam:2 -id carol1 {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [clock format [expr {$::oh::t0 - 900}] -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC]
            j message -ns jabber:client -type chat -id c1 -from carol@example.org/x -to ann@example.net { j #as-is $el }
        }
    }]]]] parsed toStore
    d message messagestore store $toStore
    set was $::tacky::xmpp::client::ox::OLD_ASKS_MAX
    set ::tacky::xmpp::client::ox::OLD_ASKS_MAX 2
    set ::oh::PageMax 40
    set has {{body} { expr {[llength [lsearch -all -exact [lmap r [d message messagestore rows $::oh::BOB] { dict get $r body }] $body]]} }}
    try {
        ::oh::on
        ::oh::restore
        set out [list [apply $has m1] [apply $has m279] [apply $has m281] [apply $has m300] \
            [lmap r [d message messagestore rows carol@example.org] { if {[dict get $r kind] ne "message"} continue; dict get $r body }] \
            [llength $::oh::Queries] [expr {[[d store] module_get_text [d account_id] ox old] eq ""}]]
        set most 0
        for {set s 1} {$s <= 6 && [[d store] module_get_text [d account_id] ox old] eq ""} {incr s} {
            set ::oh::Queries {}
            d conn fire_ready 0
            ::oh::pump
            set most [expr {max($most, [llength $::oh::Queries])}]
        }
        lappend out [expr {$s <= 5}] $most [apply $has m279] [expr {[[d store] module_get_text [d account_id] ox oldpos] eq ""}]
        set open [llength [lsearch -all [lmap r [d message messagestore rows $::oh::BOB] { dict get $r encryption }] openpgp]]
        set ::oh::Queries {}
        d conn fire_ready 0
        ::oh::pump
        lappend out $open [llength $::oh::Queries]
    } finally { set ::tacky::xmpp::client::ox::OLD_ASKS_MAX $was }
} -result {1 0 1 1 {{from carol}} 2 1 1 2 1 1 160 0}

test oxh-a-long-history-opens-in-slices {
    six hundred messages of bob's, read without the key, every other one with nothing kept of its envelope: all of them opened, signed and in order, a few at a time, told a batch at a time, the archive read once through
} {*}$::oh::common -body {
    ::oxf::up
    ::oxf::keys
    set ::oh::from [llength $::oxf::Dropped]
    for {set i 1} {$i <= 600} {incr i} {
        set el [::tacky::xmpp::ox signcrypt ann@example.net [list [j body -body m$i]] [list [c ox public]] [e ox secret]]
        lappend ::oxf::Dropped [list e [j message -type chat -id m$i -to ann@example.net { j #as-is $el; j origin-id -ns urn:xmpp:sid:0 -id m$i }]]
    }
    ::oh::freeze
    ::oh::dUp
    ::oh::read
    ::oh::on
    ::oh::strip "AND timestamp / 1000000 % 2 = 0"
    set t [clock milliseconds]
    ::oh::restore
    puts "six hundred messages opened: [expr {[clock milliseconds] - $t}] ms"
    set rows [lmap r [d message messagestore rows $::oh::BOB] { if {[dict get $r kind] ne "message"} continue; set r }]
    list [llength $rows] [expr {[lmap r $rows { dict get $r body }] eq [lmap i [lseq 1 600] { string cat m$i }]}] \
        [lsort -unique [lmap r $rows { list [dict get $r encryption] [expr {[dict get $r sender_fp] eq "pgp:[e ox fingerprint]"}] }]] \
        [expr {[llength [::oh::events message <CatchupDone>]] <= 70}] [expr {[llength $::oh::Queries] <= 7}]
} -result {600 1 {{openpgp 1}} 1 1}

cleanupTests
