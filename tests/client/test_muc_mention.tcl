# XEP-0452 MUC Mention Notifications (since 1.2.0, muc.tcl's
# OnMentionNotification over mentionnotice.tcl): a room's forwarded mention,
# told as message <Mentioned> while we are not in the room.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set mmn_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set ROOM room@muc.example.com

proc notification {room innerFrom {id m1} {body "hey user"} {sid ""}} {
    set inner [j message -type groupchat -from $innerFrom -id $id {
        j body -body $body
        if {$sid ne ""} { j stanza-id -ns urn:xmpp:sid:0 -by $::ROOM -id $sid }
        j reference -ns urn:xmpp:reference:0 -type mention -uri xmpp:user@test.example.com
    }]
    ::tacky::mucmention::wrap $room user@test.example.com $inner 2026-11-01T10:00:00Z
}

proc told {script} {
    set ::told {}
    set tag [tacky listen message <Mentioned> [list apply {{a} { lappend ::told $a }}]]
    uplevel 1 $script
    tacky unlisten $tag
    lmap a $::told {
        list [dict get $a -jid] [dict get $a -id] [dict get $a -nick] [dict get $a -body] [dict get $a -timestamp]
    }
}

test mmn-a-known-rooms-notification-is-told \
    {a room we know but are not in forwards a mention: <Mentioned> with the room, its stanza-id, the nick, the text and the room's stamp} \
    {*}$mmn_env -body {
        c muc join -jid $ROOM -nick me
        told { c.conn feed [notification $ROOM $ROOM/alice m1 "hey user" sid-7] }
    } -result [list [list room@muc.example.com sid-7 alice {hey user} [expr {[clock scan 2026-11-01T10:00:00Z -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC] * 1000000}]]]

test mmn-the-rooms-stamp-is-told-on-our-clock \
    {with our clock two minutes fast (XEP-0202 offset -120 s), <Mentioned>'s timestamp is the room's stamp moved onto our clock (message.tcl "One clock")} \
    {*}$mmn_env -body {
        # As an earlier session measured it.
        tacky_kept_server_offset -120000000 c
        c muc join -jid $ROOM -nick me
        told { c.conn feed [notification $ROOM $ROOM/alice m1 "hey user" sid-8] }
    } -result [list [list room@muc.example.com sid-8 alice {hey user} [expr {([clock scan 2026-11-01T10:00:00Z -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC] + 120) * 1000000}]]]

test mmn-the-wrapped-message-is-jabber-client \
    {the builder gives the forwarded message jabber:client when it names none (XEP-0297 §3.2)} \
    {*}$mmn_env -body {
        set w [notification $ROOM $ROOM/alice]
        dict get [lindex [xsearch $w mentions forwarded message] 0] ns
    } -result jabber:client

test mmn-an-unknown-rooms-notification-is-dropped \
    {a notification from a room we do not know is a stranger's message, not told} \
    {*}$mmn_env -body {
        told { c.conn feed [notification other@muc.example.com other@muc.example.com/x] }
    } -result {}

test mmn-not-while-we-are-in-the-room \
    {in a room we are in the live message is enough: no <Mentioned>} \
    {*}$mmn_env -body {
        c muc join -jid $ROOM -nick me
        c.conn feed [j presence -from $ROOM/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        told { c.conn feed [notification $ROOM $ROOM/alice] }
    } -result {}

test mmn-a-forwarded-message-not-from-the-room-is-dropped \
    {a notification whose forwarded message is another room's occupant's is none} \
    {*}$mmn_env -body {
        c muc join -jid $ROOM -nick me
        told { c.conn feed [notification $ROOM evil@muc.example.com/alice] }
    } -result {}

test mmn-a-repeat-is-told-once \
    {the same notification twice is one <Mentioned>, its own id standing in without a stanza-id} \
    {*}$mmn_env -body {
        c muc join -jid $ROOM -nick me
        llength [told {
            c.conn feed [notification $ROOM $ROOM/alice m9]
            c.conn feed [notification $ROOM $ROOM/alice m9]
        }]
    } -result 1

test mmn-a-notification-from-an-occupant-is-no-notification \
    {from room/nick it is an occupant's word, not the room's: dropped} \
    {*}$mmn_env -body {
        c muc join -jid $ROOM -nick me
        set n [notification $ROOM $ROOM/alice]
        dict set n attrs from $ROOM/alice
        told { c.conn feed $n }
    } -result {}

# A forwarded message whose from is no JID: no notification, and no error
# out of the message handler (the audit of 2026-11-02, W2-5). Any sender
# at a bare JID (a server, a component) reaches the parser.
test mmn-a-forwarded-message-from-no-jid-is-dropped \
    {a notification whose forwarded message's from is not a JID is none, and raises nothing} \
    {*}$mmn_env -body {
        c muc join -jid $ROOM -nick me
        set ::e ""
        set r [told { set ::e [catch {c.conn feed [notification $ROOM a@b@c/x]}] }]
        list $::e $r
    } -result {0 {}}

