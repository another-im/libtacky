# A Delta Chat group's id has a case (chatmail.tcl GroupKey, RoomLocal):
# two ids that differ only in case are two groups, each with its record
# and its room, whose address carries the capitals as jid escape_exact
# writes them. A record of before 1.5.0-beta3, kept under the id's lower
# case, is still read, and its room keeps its address.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

namespace eval ::gc {}
set ::gc::common [::mf::makeEnv]

test groupcase-two-ids-that-differ-in-case-are-two-groups \
    {AbCdEfGhIjK and abcdefghijk have a record each and a room each; a room's address names its id exactly, with no capital in it, and reads back to the id} \
    {*}$::gc::common -body {
        ::mf::up c
        c chatmail PutGroup AbCdEfGhIjK {name Upper members {ann@example.net}}
        c chatmail PutGroup abcdefghijk {name Lower members {ann@example.net bob@example.org}}
        set up [c chatmail RoomJid AbCdEfGhIjK]
        set low [c chatmail RoomJid abcdefghijk]
        list [dict get [c chatmail Group AbCdEfGhIjK] name] [dict get [c chatmail Group abcdefghijk] name] \
            [c chatmail Group ABCDEFGHIJK] $low [expr {$up ne $low}] [regexp {[A-Z]} $up] \
            [expr {[jid norm $up] eq $up}] [c chatmail GidOf $up] [c chatmail GidOf $low] \
            [llength [c chatmail Keys group/*]]
    } -result {Upper Lower {} abcdefghijk@delta.example.net 1 0 1 AbCdEfGhIjK abcdefghijk 2}

test groupcase-a-group-we-make-has-an-exact-address \
    {create_group's room reads back to the id the mails carry, capitals and all, and is a mail chat} \
    {*}$::gc::common -body {
        ::mf::up c
        ::mf::keys
        set room [c chatmail create_group -name Team]
        ::mf::pump
        set gid [c chatmail GidOf $room]
        list [regexp {^[0-9A-Za-z_-]{11,32}$} $gid] [expr {[c chatmail RoomJid $gid] eq $room}] \
            [expr {[dict get [c chatmail Group $gid] id] eq $gid}] [c chatmail IsMailChat $room] \
            [expr {[jid escape_exact $gid] eq [lindex [split $room @] 0]}]
    } -result {1 1 1 1 1}

test groupcase-a-record-of-before-is-read-and-keeps-its-room \
    {a group recorded by 1.5.0-beta2 (under its id's lower case, its room the id in lower case) is found by its id, keeps that room and is written back where it lies; the id in another case is another group, and the lower-case id itself is not taken for it} \
    {*}$::gc::common -body {
        ::mf::up c
        c chatmail Put group/abcdefghijk {id AbCdEfGhIjK name Old members {ann@example.net}}
        set g [c chatmail Group AbCdEfGhIjK]
        dict set g name Renamed
        c chatmail PutGroup AbCdEfGhIjK $g
        list [dict get [c chatmail Group AbCdEfGhIjK] name] [c chatmail RoomJid AbCdEfGhIjK] \
            [c chatmail GidOf abcdefghijk@delta.example.net] [c chatmail Keys group/*] \
            [c chatmail Group abcdefghijk] [c chatmail Group aBcdefghijk] \
            [expr {[c chatmail RoomJid aBcdefghijk] ne [c chatmail RoomJid AbCdEfGhIjK]}]
    } -result {Renamed abcdefghijk@delta.example.net AbCdEfGhIjK group/abcdefghijk {} {} 1}

test groupcase-an-address-in-another-spelling-is-no-room \
    {a local part that is not the one spelling of an id (an escape that need not be one) names no group} \
    {*}$::gc::common -body {
        ::mf::up c
        list [c chatmail GidOf {\61bcdefghijk@delta.example.net}] [c chatmail GidOf {\41bcdefghijk@delta.example.net}] \
            [c chatmail GidOf short@delta.example.net]
    } -result {{} Abcdefghijk {}}

cleanupTests
