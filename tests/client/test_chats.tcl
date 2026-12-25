# Tests for top-chats ordering (last-message)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set chats_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# Helper: insert a message directly into the store
proc chats_insert {chat_jid args} {
    set defaults [dict create \
        timestamp [clock microseconds] \
        from_jid "$chat_jid/someone" \
        body "hello" \
        server_id "" \
        own_id "" \
        raw_xml "" \
        server_status ""]
    set msg [dict merge $defaults [dict create chat_jid $chat_jid] $args]
    c message messagestore store [list $msg]
}

test chats-latest-ordered {latest returns JIDs ordered by most recent message} \
    {*}$chats_common \
    -body {
        set ts [clock microseconds]
        chats_insert alice@example.com timestamp $ts
        chats_insert bob@example.com \
            timestamp [expr {$ts + 1}]
        chats_insert carol@example.com \
            timestamp [expr {$ts + 2}]
        c chats latest
    } -result {carol@example.com bob@example.com alice@example.com}

test chats-latest-keeps-join {latest passes group-chat JIDs through verbatim} \
    {*}$chats_common \
    -body {
        chats_insert room@muc.example.com?join
        c chats latest
    } -result {room@muc.example.com?join}

test chats-event-muc-jid-verbatim {<Updated> carries the chat JID with ?join} \
    {*}$chats_common \
    -body {
        set got {}
        tacky listen chats <Updated> \
            {apply {{ev} { set ::got $ev }}}
        chats_insert room@muc.example.com?join
        update idletasks
        dict get $got -jid
    } -result {room@muc.example.com?join}

test chats-event-new-message {<Updated> fires for new message} \
    {*}$chats_common \
    -body {
        set got {}
        tacky listen chats <Updated> \
            {apply {{ev} { set ::got $ev }}}
        chats_insert alice@example.com
        update idletasks
        dict get $got -jid
    } -result {alice@example.com}

test chats-event-skips-old {old message after new one does not fire event} \
    {*}$chats_common \
    -body {
        set events {}
        tacky listen chats <Updated> \
            -jid alice@example.com \
            {apply {{ev} { lappend ::events $ev }}}
        set now [clock microseconds]
        chats_insert alice@example.com timestamp $now
        update idletasks
        # Insert an older message (MAM backfill)
        set old [expr {$now - 1000000}]
        chats_insert alice@example.com timestamp $old
        update idletasks
        llength $events
    } -result {1}

test chats-dedup-no-event {duplicate message does not fire event} \
    {*}$chats_common \
    -body {
        set events {}
        tacky listen chats <Updated> \
            -jid alice@example.com \
            {apply {{ev} { lappend ::events $ev }}}
        set ts [clock microseconds]
        chats_insert alice@example.com timestamp $ts server_id sid-dup
        update idletasks
        # Duplicate (same server_id — dedup in messagestore skips INSERT)
        chats_insert alice@example.com \
            timestamp [expr {$ts + 1}] server_id sid-dup
        update idletasks
        llength $events
    } -result {1}

test chats-event-debounced {batch inserts produce one event per JID} \
    {*}$chats_common \
    -body {
        set events {}
        tacky listen chats <Updated> \
            -jid alice@example.com \
            {apply {{ev} { lappend ::events $ev }}}
        set ts [clock microseconds]
        set msgs {}
        for {set i 0} {$i < 5} {incr i} {
            lappend msgs [dict create \
                timestamp [expr {$ts + $i}] \
                chat_jid alice@example.com \
                from_jid alice@example.com/phone \
                body "msg $i" \
                server_id "" \
                own_id "" \
                raw_xml "" \
                server_status ""]
        }
        c message messagestore store $msgs
        update idletasks
        llength $events
    } -result {1}

# What the host shows: chats show/hide/view/looking. A view reads a chat up
# to the row on screen while the chat is looked at (shown, app active).
set acc user@test.example.com
set shown_common [tacky_env -mock conn -account $acc]

set shown_markable_xml {<message xmlns='jabber:client' from='alice@example.com/phone' type='chat'><body>hi</body><markable xmlns='urn:xmpp:chat-markers:0'/></message>}

# Helper: a message from alice, stored as if it had arrived.
proc shown_theirs {ts {oid ""}} {
    if {$oid eq ""} { set oid oid$ts }
    $::_client message messagestore store [list [dict create \
        timestamp $ts chat_jid alice@example.com \
        from_jid alice@example.com/phone body "hello $ts" \
        server_id "" own_id "" raw_xml $::shown_markable_xml origin_id $oid]]
}

proc shown_read_ts {{chat alice@example.com}} {
    dict get [tacky message own_read -acc $::acc -chat $chat] timestamp
}

proc shown_displayed_count {} {
    set n 0
    foreach s [$::_client conn get_written] {
        if {[llength [xsearch $s displayed -ns urn:xmpp:chat-markers:0]] > 0} {
            incr n
        }
    }
    return $n
}

# The host's word for this account (the fan-out without -acc reaches the
# same client set_active).
proc shown_active {on} {
    tacky conn set_active -acc $::acc -active $on
}

test chats-show-is-membership {show and hide are membership, not a count} \
    {*}$shown_common \
    -body {
        set out [tacky chats looking -acc $acc -jid alice@example.com]
        tacky chats show -acc $acc -jid alice@example.com
        tacky chats show -acc $acc -jid alice@example.com
        lappend out [tacky chats looking -acc $acc -jid alice@example.com]
        tacky chats hide -acc $acc -jid alice@example.com
        lappend out [tacky chats looking -acc $acc -jid alice@example.com]
    } -result {0 1 0}

test chats-looking-needs-active-app {a shown chat is looked at only while the app is active} \
    {*}$shown_common \
    -body {
        tacky chats show -acc $acc -jid alice@example.com
        set out [tacky chats looking -acc $acc -jid alice@example.com]
        shown_active 0
        lappend out [tacky chats looking -acc $acc -jid alice@example.com]
        shown_active 1
        lappend out [tacky chats looking -acc $acc -jid alice@example.com]
    } -result {1 0 1}

test chats-view-reads-up-to-the-row {a view reads up to the row on screen, not past it} \
    {*}$shown_common \
    -body {
        shown_theirs 100
        shown_theirs 200
        tacky chats show -acc $acc -jid alice@example.com
        tacky chats view -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com 100]
        list [shown_read_ts] \
            [dict get [tacky message own_read -acc $acc -chat alice@example.com] unread]
    } -result {100 1}

test chats-view-forward-only {a view behind the watermark moves nothing} \
    {*}$shown_common \
    -body {
        shown_theirs 100
        shown_theirs 200
        tacky chats show -acc $acc -jid alice@example.com
        tacky chats view -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com 200]
        tacky chats view -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com 100]
        shown_read_ts
    } -result 200

test chats-view-of-a-hidden-chat-dropped {a view of a chat not shown reads nothing, then or later} \
    {*}$shown_common \
    -body {
        shown_theirs 100
        tacky chats view -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com 100]
        tacky chats show -acc $acc -jid alice@example.com
        shown_active 0
        shown_active 1
        shown_read_ts
    } -result 0

test chats-view-held-while-inactive {a view while the app is inactive lands when it comes back} \
    {*}$shown_common \
    -body {
        shown_theirs 100
        shown_theirs 200
        tacky chats show -acc $acc -jid alice@example.com
        shown_active 0
        tacky chats view -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com 200]
        set before [shown_read_ts]
        shown_active 1
        list $before [shown_read_ts]
    } -result {0 200}

test chats-view-held-dropped-on-hide {hiding a chat drops the view it held} \
    {*}$shown_common \
    -body {
        shown_theirs 100
        tacky chats show -acc $acc -jid alice@example.com
        shown_active 0
        tacky chats view -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com 100]
        tacky chats hide -acc $acc -jid alice@example.com
        shown_active 1
        shown_read_ts
    } -result 0

test chats-view-sends-displayed-once {a 1:1 view sends one displayed marker per move} \
    {*}$shown_common \
    -body {
        $::_client roster StoreItem [j item -jid alice@example.com -subscription both]
        shown_theirs 100 oid1
        tacky chats show -acc $acc -jid alice@example.com
        tacky chats view -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com 100]
        tacky chats view -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com 100]
        shown_displayed_count
    } -result 1

test chats-view-room-sends-no-displayed {a room view moves the watermark and sends no 1:1 marker} \
    {*}$shown_common \
    -body {
        set room room@conf.example.com?join
        $::_client message messagestore store [list [dict create \
            timestamp 100 chat_jid $room from_jid room@conf.example.com/bob \
            body hi server_id "" own_id "" raw_xml "" origin_id oid2]]
        tacky chats show -acc $acc -jid $room
        tacky chats view -acc $acc -jid $room -id [row_id $acc $room 100]
        list [shown_read_ts $room] [shown_displayed_count]
    } -result {100 0}

test chats-a-page-taken-back-and-read-again-is-told \
    {a row stored inside a transaction that is rolled back, then stored again as the next connect does: the chat list is told of it when it is there, not only when it was not} \
    {*}$chats_common \
    -body {
        set ::got {}
        tacky listen chats <Updated> {apply {{ev} { lappend ::got [dict get $ev -jid] }}}
        set ts [clock microseconds]
        catch {c message messagestore transaction {
            chats_insert alice@example.com timestamp $ts server_id s1
            error "the disk is full"
        }}
        update idletasks
        set out [list [c chats latest]]
        set ::got {}
        chats_insert alice@example.com timestamp $ts server_id s1
        update idletasks
        lappend out [c chats latest] $::got
    } -result {{} alice@example.com alice@example.com}

