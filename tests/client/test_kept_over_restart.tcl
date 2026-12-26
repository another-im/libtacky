# What a module keeps in the account's store for the next start: written by
# the module's own writer, read back by its own reader with its memory
# emptied, as it was written -- with addresses and texts outside ASCII and
# with texts that look like numbers -- and gone from the store when done.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set kept_common [tacky_env -mock conn -account user@test.example.com -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    set ::c $::_client
}]

# The memory of $c's module $mod: its variable $name set to $value.
proc kept_forget {mod name value} { set [$::c.$mod info vars $name] $value }
proc kept_memory {mod name} { set [$::c.$mod info vars $name] }
# How many rows of $module the store holds under $prefix.
proc kept_count {module {prefix ""}} {
    expr {[llength [[$::c store] module_prefix [$::c account_id] $module $prefix]] / 2}
}

set ROOMCHAT "комната@muc.example.com?join"
set PEER "jürgen@bücher.example"

test kept-a-message-waiting-for-a-key \
    {omemo_wait: whose message waits, in which chat, under which id and since when} \
    {*}$kept_common -body {
        $c message KeepKeyWait $ROOMCHAT 007 [dict create jid "ромео@montague.lit" reads 0 how "1e3"]
        $c message KeepKeyWait $PEER "id é 1" [dict create jid $PEER reads 0]
        set was [kept_memory message KeyWaits]
        kept_forget message KeyWaits ""
        set out [list [kept_count omemo_wait] [expr {[lsort -stride 2 [$c message KeyWaitTable]] eq [lsort -stride 2 $was]}] \
            [dict get [$c message KeyWaitTable] [list $ROOMCHAT 007] jid]]
        foreach key [dict keys $was] { $c message DropKeyWait $key }
        kept_forget message KeyWaits ""
        lappend out [kept_count omemo_wait] [$c message KeyWaitTable]
    } -result {2 1 ромео@montague.lit 0 {}}

test kept-a-reaction-held-back \
    {reactions_held: a set held for keys and one held for a pending lobby's mode} \
    {*}$kept_common -body {
        set held [dict create emojis {👍 1 007 1e3} rid 0x10 sender "ромео" old {❤️ 1.0}]
        $c message HoldReactions [list $PEER 007] $held
        $c message HoldReactions [list $ROOMCHAT "цель"] [dict merge $held {rid 0x11 lobby 1}]
        set was [kept_memory message.changes Kept]
        kept_forget message.changes Kept {}
        $c message ReadHeldReactions
        set now [kept_memory message.changes Kept]
        set out [list [kept_count reactions_held] [expr {[lsort -stride 2 $now] eq [lsort -stride 2 $was]}] [dict size $now]]
        foreach id [dict keys $was] { $c message HoldReactions [list [dict get $was $id chat] [dict get $was $id target]] "" }
        kept_forget message.changes Kept {}
        $c message ReadHeldReactions
        lappend out [kept_count reactions_held] [kept_memory message.changes Kept]
    } -result {2 1 2 0 {}}

test kept-a-lobbys-mark \
    {message_lobby: from when a room's rows were stamped by a pending mode} \
    {*}$kept_common -body {
        $c message lobby mark $ROOMCHAT 1798115712609820
        $c message lobby mark 007@muc.example.com?join 12
        set was [$c message lobby marks]
        kept_forget message.lobby Marks {}
        kept_forget message.lobby MarksRead 0
        set out [list [kept_count message_lobby] [expr {[lsort -stride 2 [$c message lobby marks]] eq [lsort -stride 2 $was]}] \
            [dict get [$c message lobby marks] $ROOMCHAT]]
        foreach chat [dict keys $was] { $c message lobby mark $chat "" }
        kept_forget message.lobby Marks {}
        kept_forget message.lobby MarksRead 0
        lappend out [kept_count message_lobby] [$c message lobby marks]
    } -result {2 1 1798115712609820 0 {}}

test kept-a-timer-not-told-yet \
    {ephemeral held: a chat's timer waiting for keys, with the entry it goes back to} \
    {*}$kept_common -body {
        $c ephemeral Hold $ROOMCHAT [list eph-007 3600 {seconds 0 stamp 0 by "" own 0}]
        $c ephemeral Hold "комната@muc.example.com/Имя 1e3" [list 1e3 60 {seconds 0010 stamp 5 by "ромео@montague.lit" own 0}]
        set was [kept_memory ephemeral Held]
        kept_forget ephemeral Held {}
        $c ephemeral ReadHeld
        set out [list [kept_count ephemeral held:] \
            [expr {[lsort -stride 2 [kept_memory ephemeral Held]] eq [lsort -stride 2 $was]}]]
        foreach chat [dict keys $was] { $c ephemeral Hold $chat "" }
        kept_forget ephemeral Held {}
        $c ephemeral ReadHeld
        lappend out [kept_count ephemeral held:] [kept_memory ephemeral Held]
    } -result {2 1 0 {}}

test kept-who-carries-a-chat \
    {carried: the module a chat was ever sealed by; kept for good, one row a chat, the last word} \
    {*}$kept_common -body {
        $c message MarkCarried $ROOMCHAT matrix
        $c message MarkCarried $PEER 007
        $c message MarkCarried $PEER chatmail
        kept_forget message Carried ""
        list [kept_count carried] [$c message CarriedBy $ROOMCHAT] [$c message CarriedBy $PEER] \
            [$c message CarriedBy other@example.com]
    } -result {2 matrix chatmail {}}

test kept-an-opened-message-by-its-keys \
    {omemo_signal: the messages opened live, by archive id, by device and origin-id and by a room's; past the bound the oldest go from the store too} \
    {*}$kept_common -body {
        set max $::xmpp::client::omemo::SIGNAL_MAX
        set room $::xmpp::client::omemo::SIGNAL_ROOM_MAX
        try {
            $c omemo NoteOpened [list [list s 007] [list o $PEER "id é 1" 1111] [list r "комната@muc.example.com" 1e3 27]]
            set was [kept_memory omemo.signals SignalsSeen]
            kept_forget omemo.signals SignalsLoaded 0
            $c.omemo.signals LoadSignals
            set out [list [kept_count omemo_signal] \
                [expr {[lsort -stride 2 [kept_memory omemo.signals SignalsSeen]] eq [lsort -stride 2 $was]}]]
            set ::xmpp::client::omemo::SIGNAL_MAX 4
            set ::xmpp::client::omemo::SIGNAL_ROOM_MAX 4
            foreach n {1 2 3 4 5 6} { after 1; $c omemo NoteOpened [list [list s new-$n]] }
            set held [lsort [dict keys [kept_memory omemo.signals SignalsSeen]]]
            kept_forget omemo.signals SignalsLoaded 0
            $c.omemo.signals LoadSignals
            lappend out [expr {[kept_count omemo_signal] <= 5}] [dict exists [kept_memory omemo.signals SignalsSeen] {s 007}] \
                [dict exists [kept_memory omemo.signals SignalsSeen] {s new-6}] \
                [expr {[lsort [dict keys [kept_memory omemo.signals SignalsSeen]]] eq $held}]
        } finally {
            set ::xmpp::client::omemo::SIGNAL_MAX $max
            set ::xmpp::client::omemo::SIGNAL_ROOM_MAX $room
        }
    } -result {3 1 1 0 1 1}

test kept-who-holds-an-occupant-id-now \
    {muc_occupant_taken: a room's occupant id that changed hands, to whom and when} \
    {*}$kept_common -body {
        $c muc NoteTaken "комната@muc.example.com" 007 "ромео@montague.lit" $PEER
        set was [$c muc TakenOccupant "комната@muc.example.com" 007]
        array unset [$c.muc.occids info vars TakenOccupants]
        kept_forget muc.occids TakenRead 0
        list [kept_count muc_occupant_taken] [expr {[$c muc TakenOccupant "комната@muc.example.com" 007] eq $was}] \
            [lindex $was 1 1]
    } -result {1 1 jürgen@bücher.example}
