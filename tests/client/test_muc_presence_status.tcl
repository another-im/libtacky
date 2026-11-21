# Our presence in rooms (XEP-0045 §7.7) under the installation setting
# room_presence_status (RV26 M4): at 0 a room gets our show alone, no
# status text and no XEP-0319 idle time.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set mps_common [tacky_env -mock conn -account $acc -bound-jid $acc/res -extra-setup {
    $::_client conn fire_ready 0
}]

# Join $room as $nick: the join, the room's disco#info, our self-presence.
proc mps_join {room nick} {
    $::_client muc join -jid $room -nick $nick
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            j feature -var http://jabber.org/protocol/muc
        }
    }]
    mps_self $room $nick
}

proc mps_self {room nick} {
    $::_client conn feed [j presence -from $room/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

# Our available presences written to $room: {to show status idle?}.
proc mps_sent {room} {
    set out {}
    foreach st [$::_client conn get_written] {
        set to [xsearch $st -get @to]
        if {[dict get $st tag] ne "presence" || $to eq "" || [jid bare $to] ne $room
                || [xsearch $st -get @type] ne ""} continue
        lappend out [list $to [xsearch $st show -get body] [xsearch $st status -get body] \
            [expr {[xsearch $st idle -ns urn:xmpp:idle:1] ne ""}]]
    }
    return $out
}

proc mps_clear {} { $::_client conn clear }

test muc-room-presence-status-off-sends-rooms-our-show-alone \
    {with room_presence_status at 0 a room's join and our changes carry our show but no status text and no idle time, while a room's own `muc status` text still goes; set back, the rooms get both at once} \
    {*}$mps_common -body {
        [$::_client cget -owner] setting set -key room_presence_status -value 0
        try {
            $::_client presence set -show away -status gone
            $::_client presence set_idle -since [clock microseconds]
            mps_clear
            $::_client muc join -jid room@muc.example.com -nick me
            set out [mps_sent room@muc.example.com]
            mps_join own@muc.example.com me
            mps_self room@muc.example.com me
            $::_client muc status -jid own@muc.example.com -show chat -status "ask me"
            mps_clear
            $::_client presence set -show dnd -status busy
            update idletasks
            lappend out {*}[mps_sent room@muc.example.com] {*}[mps_sent own@muc.example.com]
            mps_clear
            [$::_client cget -owner] setting set -key room_presence_status -value 1
            update idletasks
            lappend out {*}[mps_sent room@muc.example.com] {*}[mps_sent own@muc.example.com]
        } finally {
            [$::_client cget -owner] setting set -key room_presence_status -value ""
        }
    } -result {{room@muc.example.com/me away {} 0} {room@muc.example.com/me dnd {} 0} {room@muc.example.com/me dnd busy 1} {own@muc.example.com/me chat {ask me} 1}}

test muc-room-presence-status-unset-sends-rooms-our-status-and-idle \
    {unset, room_presence_status is on: the join carries our status text and idle time} \
    {*}$mps_common -body {
        $::_client presence set -show away -status gone
        $::_client presence set_idle -since [clock microseconds]
        mps_clear
        $::_client muc join -jid room@muc.example.com -nick me
        mps_sent room@muc.example.com
    } -result {{room@muc.example.com/me away gone 1}}

cleanupTests
