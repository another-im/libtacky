# A destroyed room is not created again by our own autojoin (interop issue 1,
# comment 1015): the library's joins wait for the room's disco#info and skip a
# room that answers item-not-found or gone; a destroy, ours or another
# owner's, clears the room's bookmark autojoin.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set gone_common [tacky_env -mock conn -own-pep 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set ROOM room@muc.example.com

proc g_insert {jid args} {
    array set opts {autojoin 0 nick me}
    array set opts $args
    c bookmarks Put [dict create jid $jid name "" autojoin $opts(autojoin) \
        nick $opts(nick) password "" extensions_xml ""]
}

proc g_autojoin {jid} {
    foreach r [c bookmarks Rows] {
        if {[dict get $r jid] eq $jid} { return [dict get $r autojoin] }
    }
    return missing
}

# The sign-in's fetch: the <items/> result with $room bookmarked, autojoin.
proc g_fetch {room} {
    c bookmarks request
    set req [lindex [c.conn get_written] end]
    c.conn clear
    c.conn feed [j iq -type result -id [xsearch $req -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:bookmarks:1 {
                j item -id $room {
                    j conference -ns urn:xmpp:bookmarks:1 -autojoin true -name Room {
                        j nick -body me
                    }
                }
            }
        }
    }]
}

# Presences written to the room since the last clear.
proc g_presences {room} {
    set out {}
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "presence"
                && [jid bare [xsearch $st -get @to]] eq $room} {
            lappend out [xsearch $st -get @to]
        }
    }
    return $out
}

# The last disco#info query written to the room, or "".
proc g_info_query {room} {
    set found ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $st query -get @node] eq ""} {
            set found $st
        }
    }
    return $found
}

proc g_info_error {room condition} {
    set q [g_info_query $room]
    c.conn feed [j iq -type error -id [xsearch $q -get @id] -from $room {
        j error -type cancel {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }]
}

proc g_info_result {room} {
    set q [g_info_query $room]
    c.conn feed [j iq -type result -id [xsearch $q -get @id] -from $room {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            j feature -var http://jabber.org/protocol/muc
        }
    }]
}

# The bookmark publishes written since the last clear, as {room autojoin}.
proc g_publishes {} {
    set out {}
    foreach st [c.conn get_written] {
        foreach item [xsearch $st pubsub publish item] {
            lappend out [xsearch $item -get @id] \
                [xsearch $item conference -get @autojoin]
        }
    }
    return $out
}

proc g_events {module event} {
    set ::g_events {}
    tacky listen $module $event [list apply {{ev} {
        lappend ::g_events [dict remove $ev -acc]
    }}]
}

test bookmarks-gone-autojoin-skips-a-room-that-does-not-exist \
    {sign-in autojoin asks the room first; disco#info item-not-found sends no join presence, tells <Gone> and <Error>, and keeps the bookmark as it is} \
    {*}$gone_common \
    -body {
        g_events muc <Gone>
        set errors {}
        tacky listen muc <Error> {apply {{ev} { lappend ::errors [dict get $ev -error] }}}
        g_fetch $ROOM
        set before [g_presences $ROOM]
        set asked [expr {[g_info_query $ROOM] ne ""}]
        g_info_error $ROOM item-not-found
        list $asked $before [g_presences $ROOM] $::g_events $errors \
            [g_autojoin $ROOM] [c muc IsJoining $ROOM] \
            [lindex [lmap r [c bookmarks get] {dict get $r room_state}] 0]
    } -result [list 1 {} {} [list [list -jid $ROOM -error item-not-found]] \
        item-not-found 1 0 error]

test bookmarks-gone-autojoin-skips-a-gone-room \
    {disco#info gone is a room not there either: no join} \
    {*}$gone_common \
    -body {
        g_events muc <Gone>
        g_fetch $ROOM
        g_info_error $ROOM gone
        list [g_presences $ROOM] [llength $::g_events]
    } -result {{} 1}

test bookmarks-gone-autojoin-joins-a-room-that-answers \
    {a room whose disco#info answers is joined as before, once the answer is in} \
    {*}$gone_common \
    -body {
        g_events muc <Gone>
        g_fetch $ROOM
        set before [g_presences $ROOM]
        g_info_result $ROOM
        list $before [g_presences $ROOM] $::g_events [c muc IsJoining $ROOM]
    } -result [list {} [list $ROOM/me] {} 1]

test bookmarks-gone-autojoin-joins-on-any-other-error \
    {an answer that says nothing of the room (a timeout, no disco#info) joins as before} \
    {*}$gone_common \
    -body {
        g_fetch $ROOM
        g_info_error $ROOM remote-server-timeout
        g_presences $ROOM
    } -result [list $ROOM/me]

# mux-0 §4.3 (since 1.5.0-beta2): a service may make a room of any join.
proc g_self {room args} {
    c.conn feed [j presence -from $room/me {*}$args {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation owner -role moderator
            foreach code {110 201} { j status -code $code }
        }
    }]
}

test bookmarks-gone-autojoin-never-makes-a-room \
    {an autojoin whose disco#info said nothing of the room (a service still starting) joins, and the room it made (201) is given up at once: its configuration cancelled, we out of it, <Gone> told and no <Joined> or <RoomCreated>, the bookmark as it was} \
    {*}$gone_common \
    -body {
        set ::got {}
        foreach e {<Joined> <RoomCreated> <Gone> <Left>} {
            tacky listen muc $e [list apply {{e ev} { lappend ::got $e }} $e]
        }
        g_fetch $ROOM
        g_info_error $ROOM resource-constraint
        c.conn clear
        g_self $ROOM
        update
        set out {}
        foreach st [c.conn get_written] {
            if {[jid bare [xsearch $st -get @to]] ne $ROOM} continue
            lappend out [xsearch $st -get {@to @type}] [xsearch $st query x -get @type]
        }
        g_self $ROOM -type unavailable
        update
        list $out $::got [c muc IsKnown $ROOM] [g_autojoin $ROOM] [g_presences $ROOM]
    } -result [list [list [list $ROOM set] cancel [list $ROOM/me unavailable] {}] <Gone> 0 1 [list $ROOM/me]]

test bookmarks-gone-a-locked-room-left-is-not-made-again \
    {a room our join made and we left before configuring it, gone with that, is not made again by its autojoin bookmark at the next sign-in} \
    {*}$gone_common \
    -body {
        g_insert $ROOM autojoin 1
        c muc join -jid $ROOM -nick me
        g_info_error $ROOM item-not-found
        g_self $ROOM
        set made [c muc is_joined -jid $ROOM]
        c muc leave -jid $ROOM
        g_self $ROOM -type unavailable
        g_fetch $ROOM
        g_info_error $ROOM item-not-found
        list $made [c muc IsKnown $ROOM] [g_presences $ROOM]
    } -result {1 0 {}}

test bookmarks-gone-rejoin-after-removal-is-gated \
    {an involuntary <Left> of an autojoin room rejoins through the same check} \
    {*}$gone_common \
    -body {
        g_insert $ROOM autojoin 1
        c.conn clear
        c bus publish muc:<Left> -jid $ROOM -involuntary 1 -codes {}
        set before [g_presences $ROOM]
        g_info_error $ROOM item-not-found
        list $before [g_presences $ROOM] [g_autojoin $ROOM]
    } -result {{} {} 1}

test bookmarks-gone-explicit-join-still-creates \
    {the user's muc join of a room that is not there sends the presence at once (rooms are made so)} \
    {*}$gone_common \
    -body {
        c.conn clear
        c muc join -jid new@muc.example.com -nick me
        g_presences new@muc.example.com
    } -result {new@muc.example.com/me}

test bookmarks-gone-item-autojoin-on-joins-at-once \
    {the host's bookmarks item turning autojoin on (a room it is making) joins at once, unchecked} \
    {*}$gone_common \
    -body {
        c.conn clear
        c bookmarks item -jid new@muc.example.com -autojoin 1 -nick me
        g_presences new@muc.example.com
    } -result {new@muc.example.com/me}

test bookmarks-gone-destroy-room-clears-autojoin \
    {our destroy_room of a room we are not in: the room's answer tells <Destroyed> once and clears the bookmark's autojoin, keeping the bookmark} \
    {*}$gone_common \
    -body {
        g_insert $ROOM autojoin 1
        g_events muc <Destroyed>
        set got none
        c muc destroy_room -jid $ROOM -reason bye \
            -command [list apply {{r} { set ::got ok }}]
        set q [lindex [c.conn get_written] end]
        c.conn clear
        c.conn feed [j iq -type result -id [xsearch $q -get @id] -from $ROOM]
        list $got $::g_events [g_autojoin $ROOM] [g_publishes]
    } -result [list ok [list [list -jid $ROOM -altRoom "" -reason bye]] 0 [list $ROOM false]]

test bookmarks-gone-destroy-room-refused-keeps-autojoin \
    {a destroy the room refuses changes nothing} \
    {*}$gone_common \
    -body {
        g_insert $ROOM autojoin 1
        g_events muc <Destroyed>
        set got ""
        c muc destroy_room -jid $ROOM -onerror [list apply {{t} { set ::got $t }}]
        set q [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $q -get @id] -from $ROOM {
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        list [expr {$got ne ""}] $::g_events [g_autojoin $ROOM]
    } -result {1 {} 1}

# Joined to $ROOM as me, its bookmark autojoin.
proc g_joined {} {
    g_insert $::ROOM autojoin 1
    c muc join -jid $::ROOM -nick me
    g_info_result $::ROOM
    c.conn feed [j presence -from $::ROOM/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation owner -role moderator
            j status -code 110
        }
    }]
}

proc g_destroy_presence {altRoom} {
    c.conn feed [j presence -from $::ROOM/me -type unavailable {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation none -role none
            j destroy -jid $altRoom {
                j reason -body moved
            }
        }
    }]
}

test bookmarks-gone-own-destroy-in-the-room-told-once \
    {our destroy of a room we are in: its <destroy/> presence, then the answer: <Destroyed> once, out of the room, autojoin cleared} \
    {*}$gone_common \
    -body {
        g_joined
        g_events muc <Destroyed>
        c muc destroy_room -jid $ROOM
        set q [lindex [c.conn get_written] end]
        g_destroy_presence ""
        c.conn feed [j iq -type result -id [xsearch $q -get @id] -from $ROOM]
        list [llength $::g_events] [c muc is_joined -jid $ROOM] [g_autojoin $ROOM]
    } -result {1 0 0}

test bookmarks-gone-received-destroy-clears-autojoin \
    {another owner destroys a room we are in: <Destroyed> with altRoom, and the bookmark kept with autojoin cleared} \
    {*}$gone_common \
    -body {
        g_joined
        g_events muc <Destroyed>
        c.conn clear
        g_destroy_presence alt@muc.example.com
        list $::g_events [g_autojoin $ROOM] [g_publishes] [g_presences $ROOM]
    } -result [list [list [list -jid $ROOM -altRoom alt@muc.example.com -reason moved]] \
        0 [list $ROOM false] {}]

# Every event of $module $event with its -acc, as the wire tells the host.
proc g_events_acc {module event} {
    set ::g_acc_events {}
    tacky listen $module $event [list apply {{ev} {
        lappend ::g_acc_events $ev
    }}]
}

# ejabberd's order for our destroy of a room we are in: the room's bare
# unavailable presence, our own unavailable presence carrying <destroy/>,
# then the answer to the destroy.
proc g_ejabberd_destroy {q} {
    c.conn feed [j presence -from $::ROOM -type unavailable]
    c.conn feed [j presence -from $::ROOM/me -type unavailable {
        j x -ns http://jabber.org/protocol/muc#user {
            j destroy
            j item -affiliation none -role none
        }
    }]
    c.conn feed [j iq -type result -id [xsearch $q -get @id] -from $::ROOM]
}

proc g_room_state {} {
    foreach r [c bookmarks get] {
        if {[dict get $r jid] eq $::ROOM} { return [dict get $r room_state] }
    }
    return missing
}

test bookmarks-gone-own-destroy-ejabberd-order-told-once-with-acc \
    {anotherim-js#95: our destroy of a room we are in, in ejabberd's order (bare unavailable, self <destroy/>, result): one <Destroyed> carrying -acc, and the room's state no longer joined, told as <RoomState> (since 1.2.7)} \
    {*}$gone_common \
    -body {
        g_joined
        set before [g_room_state]
        g_events_acc muc <Destroyed>
        set ::g_states {}
        tacky listen bookmarks <RoomState> {apply {{ev} {
            lappend ::g_states [dict get $ev -state]
        }}}
        c muc destroy_room -jid $ROOM
        g_ejabberd_destroy [lindex [c.conn get_written] end]
        list $before [llength $::g_acc_events] \
            [dict get [lindex $::g_acc_events 0] -acc] \
            [dict get [lindex $::g_acc_events 0] -jid] \
            [expr {[llength $::g_states] > 0 && "joined" ni [lrange $::g_states end end]}] \
            [g_room_state] [c muc is_joined -jid $ROOM]
    } -result [list joined 1 user@test.example.com $ROOM 1 idle 0]

test bookmarks-gone-received-destroy-leaves-room-state \
    {anotherim-js#95: another owner destroys a room we are in: <Destroyed> with -acc, and the room's state is no longer joined (since 1.2.7)} \
    {*}$gone_common \
    -body {
        g_joined
        g_events_acc muc <Destroyed>
        g_destroy_presence alt@muc.example.com
        list [llength $::g_acc_events] [dict get [lindex $::g_acc_events 0] -acc] \
            [g_room_state]
    } -result [list 1 user@test.example.com idle]

test bookmarks-gone-chatlist-row-not-joined-after-destroy \
    {anotherim-js#95: the chat list's row of a destroyed room is told again, no longer joined (since 1.2.7)} \
    {*}$gone_common \
    -body {
        g_joined
        set ::g_items {}
        tacky listen chatlist <Item> {apply {{ev} {
            set it [dict get $ev -item]
            if {[dict getdef $it jid ""] eq "$::ROOM?join"} {
                lappend ::g_items [dict getdef $it room_state ""]
            }
        }}}
        c muc destroy_room -jid $ROOM
        g_ejabberd_destroy [lindex [c.conn get_written] end]
        list [expr {[llength $::g_items] > 0}] [lindex $::g_items end]
    } -result {1 idle}

cleanupTests
