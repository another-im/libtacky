# Tests for durable message send (store-before-send, confirmation, retry)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::xmpp::client

# -- messagestore: server_status -----------------------------------------------

set ds_ms_common {
    -setup {
        tacky_store create ds_store
        tacky_messagestore create store -store ds_store \
            -account [ds_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        ds_store destroy
    }
}

# Helper: server_status of every stored row of a chat, oldest first
proc ds_statuses {{jid alice@example.com} {ms store}} {
    lmap r [{*}$ms rows $jid] { dict get $r server_status }
}

proc ds_msg {args} {
    set defaults {
        timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml "" server_status ""
    }
    return [dict merge $defaults $args]
}

proc ds_batch {messages {jid alice@example.com}} {
    store store $messages
}

test ds-ms-store-server-status {server_status is stored and returned in get} \
    {*}$ds_ms_common \
    -body {
        ds_batch [list \
            [ds_msg timestamp 100 own_id oid1 body sent server_status pending]]
        set msgs [dict get [store get latest alice@example.com] messages]
        dict get [lindex $msgs 0] server_status
    } -result {pending}

test ds-ms-store-null-status {messages without server_status default to empty} \
    {*}$ds_ms_common \
    -body {
        ds_batch [list \
            [ds_msg timestamp 100 own_id oid1 body incoming]]
        set msgs [dict get [store get latest alice@example.com] messages]
        dict get [lindex $msgs 0] server_status
    } -result {}

test ds-ms-confirm-on-echo {duplicate with pending status is confirmed to ''} \
    {*}$ds_ms_common \
    -body {
        # Store outgoing message as pending
        ds_batch [list \
            [ds_msg timestamp 100 own_id oid1 body sent server_status pending]]
        # Incoming echo with same own_id — triggers confirmation
        set result [ds_batch [list \
            [ds_msg timestamp 200 own_id oid1 body sent]]]
        set confirmed [dict get $result confirmed]
        # Check DB status changed
        set status [dict get [store rowByOwnId alice@example.com oid1] server_status]
        list $status [llength $confirmed] \
             [dict get [lindex $confirmed 0] own_id] \
             [dict get [lindex $confirmed 0] timestamp]
    } -result {{} 1 oid1 100}

test ds-ms-no-confirm-non-pending {duplicate without pending status is not confirmed} \
    {*}$ds_ms_common \
    -body {
        # Store a received message (empty status)
        ds_batch [list \
            [ds_msg timestamp 100 own_id oid1 body hello]]
        # Feed same own_id again
        set result [ds_batch [list \
            [ds_msg timestamp 200 own_id oid1 body hello]]]
        llength [dict get $result confirmed]
    } -result {0}

test ds-ms-confirm-by-own-ids {confirmByOwnIds updates pending to ''} \
    {*}$ds_ms_common \
    -body {
        ds_batch [list \
            [ds_msg timestamp 100 own_id oid1 body msg1 server_status pending] \
            [ds_msg timestamp 200 own_id oid2 body msg2 server_status pending] \
            [ds_msg timestamp 300 own_id oid3 body msg3]]
        set confirmed [store confirmByOwnIds {oid1 oid2 oid3}]
        set statuses [ds_statuses]
        list [llength $confirmed] $statuses
    } -result {2 {{} {} {}}}

# -- message module: send method -----------------------------------------------

# Helper: build a MUC self-presence for joining
proc ds_muc_presence {args} {
    set defaults {
        from room@muc.example.com/me
        role participant affiliation member
    }
    set opts [dict merge $defaults $args]
    j presence -from [dict get $opts from] {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role [dict get $opts role] \
                -affiliation [dict get $opts affiliation]
            j status -code 110
        }
    }
}

# Helper: simulate a full MUC join
proc ds_muc_join {room nick} {
    # The room has said what it is here before, as any room joined once
    # has: one never heard takes nothing with content until it has
    # (test_room_unheard.tcl).
    c muc KeepFeatures $room {muc_open}
    c muc join -jid $room -nick $nick
    c.conn feed [ds_muc_presence from $room/$nick]
    room_asked_over c $room
}

# Answer the room's archive walk the join started with an empty, complete
# page: the room holds nothing of ours.
proc ds_room_archive_empty {room} {
    foreach s [c.conn get_written] {
        if {[xsearch $s query -ns urn:xmpp:mam:2] ne "" && [xsearch $s -get @to] eq $room} {
            set iq $s
        }
    }
    c iq feed [j iq -type result -id [dict get $iq attrs id] -from $room {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm {}
        }
    }]
}

set ds_msg_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

test ds-send-stores-pending {send stores message with pending status before writing} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        c.conn clear
        c message send -chat room@muc.example.com?join \
            -body "hello"
        # Check DB
        set status [ds_statuses room@muc.example.com?join {c message messagestore}]
        # Check stanza was written
        set written [c.conn get_written]
        set m [lindex $written end]
        list $status \
             [xsearch $m -get @type] \
             [xsearch $m body -get body] \
             [expr {[xsearch $m -get @id] ne ""}]
    } -result {pending groupchat hello 1}

test ds-send-emits-sent {send emits message <New> event} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        set got {}
        tacky listen message <New> \
            -jid room@muc.example.com?join \
            {apply {{ev} { set ::got $ev }}}
        c message send -chat room@muc.example.com?join \
            -body "hi"
        list [dict get $got -jid] [dict get $got -message content body] \
             [dict get $got -message server_status]
    } -result {room@muc.example.com?join hi pending}

test ds-send-from-jid-muc {send sets correct from_jid for MUC} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        c message send -chat room@muc.example.com?join \
            -body "test"
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        dict get [lindex $msgs 0] from_jid
    } -result {room@muc.example.com/me}

test ds-send-id-on-stanza {send sets message @id matching DB own_id} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        c.conn clear
        c message send -chat room@muc.example.com?join \
            -body "test"
        set m [lindex [c.conn get_written] end]
        set stanzaId [xsearch $m -get @id]
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        set dbOid [dict get [lindex $msgs 0] own_id]
        expr {$stanzaId eq $dbOid && $stanzaId ne ""}
    } -result {1}

# -- echo confirmation ---------------------------------------------------------

test ds-echo-confirms-pending {MUC echo of sent message confirms pending to ''} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        # Send a message (stores as pending)
        c message send -chat room@muc.example.com?join \
            -body "echo me"
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        set oid [dict get [lindex $msgs 0] own_id]
        # Simulate server echo with same own_id
        set patches {}
        tacky listen message <Confirmed> \
            -jid room@muc.example.com?join \
            {apply {{ev} { lappend ::patches $ev }}}
        c.conn feed [j message -type groupchat -id $oid \
            -from room@muc.example.com/me {
            j body -body "echo me"
        }]
        # Check DB status updated
        set status [lindex [ds_statuses room@muc.example.com?join {c message messagestore}] 0]
        list $status [llength $patches] \
             [dict get [lindex $patches 0] -server_status]
    } -result {{} 1 {}}

test ds-echo-no-received {echo of own message does not emit <New>} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        c message send -chat room@muc.example.com?join \
            -body "echo me"
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        set oid [dict get [lindex $msgs 0] own_id]
        set received {}
        tacky listen message <New> \
            -jid room@muc.example.com?join \
            {apply {{ev} { lappend ::received $ev }}}
        c.conn feed [j message -type groupchat -id $oid \
            -from room@muc.example.com/me {
            j body -body "echo me"
        }]
        llength $received
    } -result {0}

test ds-echo-captures-server-id {echo updates server_id on confirmed message} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        c message send -chat room@muc.example.com?join \
            -body "echo me"
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        set oid [dict get [lindex $msgs 0] own_id]
        c.conn feed [j message -type groupchat -id $oid \
            -from room@muc.example.com/me {
            j body -body "echo me"
            j stanza-id -ns urn:xmpp:sid:0 -id srv99 -by room@muc.example.com
        }]
        set sid [dict get [lindex [c message messagestore rows room@muc.example.com?join] 0] server_id]
        set sid
    } -result {srv99}

# -- SM ack confirmation -------------------------------------------------------

test ds-sm-ack-confirms {OnSmAck confirms pending messages by own_id} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        # Send a message
        c message send -chat room@muc.example.com?join \
            -body "ack me"
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        set oid [dict get [lindex $msgs 0] own_id]
        # Simulate SM ack with the sent stanza
        set patches {}
        tacky listen message <Confirmed> \
            -jid room@muc.example.com?join \
            {apply {{ev} { lappend ::patches $ev }}}
        set stanza [j message -to room@muc.example.com -type groupchat -id $oid {
            j body -body "ack me"
        }]
        c message OnSmAck -stanzas [list $stanza]
        set status [lindex [ds_statuses room@muc.example.com?join {c message messagestore}] 0]
        list $status [llength $patches] \
             [dict get [lindex $patches 0] -server_status]
    } -result {{} 1 {}}

# -- retry on connect ----------------------------------------------------------

test ds-retry-pending-on-ready {RetryPending defers MUC until room joined} \
    {*}$ds_msg_common \
    -body {
        # Store a pending message directly in DB
        c message messagestore store [list [dict create \
            timestamp 100 chat_jid room@muc.example.com?join \
            from_jid room@muc.example.com/me body "retry me" \
            server_id "" own_id retry-oid1 raw_xml "" \
            server_status pending]]
        c.conn clear
        # Trigger retry — MUC message should NOT be sent yet
        c message RetryPending
        set beforeCount [llength [c.conn get_written]]
        # Now join the room: the pending retry goes out once the room's
        # own archive walk has settled without it.
        ds_muc_join room@muc.example.com me
        ds_room_archive_empty room@muc.example.com
        # Find the retried message among written stanzas
        set retried {}
        foreach s [c.conn get_written] {
            if {[xsearch $s -get @id] eq "retry-oid1"} {
                set retried $s
                break
            }
        }
        list $beforeCount [expr {$retried ne ""}] \
             [xsearch $retried -get @type] \
             [xsearch $retried -get @to] \
             [xsearch $retried body -get body]
    } -result {0 1 groupchat room@muc.example.com {retry me}}

test ds-retry-1to1-pending {RetryPending sends 1:1 pending as chat type} \
    {*}$ds_msg_common \
    -body {
        c message messagestore store [list [dict create \
            timestamp 100 chat_jid bob@example.com \
            from_jid user@test.example.com/res body "retry dm" \
            server_id "" own_id retry-oid2 raw_xml "" \
            server_status pending]]
        c.conn clear
        c message RetryPending
        set written [c.conn get_written]
        set m [lindex $written end]
        list [xsearch $m -get @type] \
             [xsearch $m -get @to] \
             [xsearch $m body -get body]
    } -result {chat bob@example.com {retry dm}}

# The SM component's own -ack-command tests went with sm.tcl (Phase 2, README.md
# §7.3): XEP-0198 lives in tacky/xmpp/session now, and the acked stanzas reach
# this module as the `sm <Ack>` on the client's bus (conn -onacked) that
# ds-sm-ack-confirms drives directly.

# -- incoming messages ---------------------------------------------------------

test ds-parse-message-has-server-status {ParseMessage includes server_status in dict} \
    {*}$ds_msg_common \
    -body {
        set got {}
        tacky listen message <New> \
            {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -from alice@example.com/phone {
            j body -body "incoming"
        }]
        dict get [dict get $got -message] server_status
    } -result {}

test ds-incoming-emits-received {incoming 1:1 message emits <New>} \
    {*}$ds_msg_common \
    -body {
        set got {}
        tacky listen message <New> \
            -jid alice@example.com \
            {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -from alice@example.com/phone {
            j body -body "hey"
        }]
        list [dict get $got -jid] [dict get $got -message content body] \
             [dict get $got -message server_status]
    } -result {alice@example.com hey {}}

test ds-incoming-stores-empty-status {incoming message stored with empty server_status} \
    {*}$ds_msg_common \
    -body {
        c.conn feed [j message -from alice@example.com/phone {
            j body -body "hey"
        }]
        set status [lindex [ds_statuses alice@example.com {c message messagestore}] 0]
        set status
    } -result {}

# -- idempotent confirmation ---------------------------------------------------

test ds-double-confirm-idempotent {echo + SM ack double confirm is harmless} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        c message send -chat room@muc.example.com?join \
            -body "double"
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        set oid [dict get [lindex $msgs 0] own_id]
        set patches {}
        tacky listen message <Confirmed> \
            -jid room@muc.example.com?join \
            {apply {{ev} { lappend ::patches $ev }}}
        # First: MUC echo confirms
        c.conn feed [j message -type groupchat -id $oid \
            -from room@muc.example.com/me {
            j body -body "double"
        }]
        # Second: SM ack also fires
        set stanza [j message -to room@muc.example.com -type groupchat -id $oid {
            j body -body "double"
        }]
        c message OnSmAck -stanzas [list $stanza]
        set status [lindex [ds_statuses room@muc.example.com?join {c message messagestore}] 0]
        # Only one confirmation event — SM ack finds no pending rows
        list $status [llength $patches]
    } -result {{} 1}

# -- disconnect clears retry state ---------------------------------------------

test ds-disconnect-clears-pending-retry {OnDisconnect clears PendingRetry} \
    {*}$ds_msg_common \
    -body {
        # Store a pending MUC message and trigger retry (stashes it)
        c message messagestore store [list [dict create \
            timestamp 100 chat_jid room@muc.example.com?join \
            from_jid room@muc.example.com/me body "stale" \
            server_id "" own_id stale-oid raw_xml "" \
            server_status pending]]
        c message RetryPending
        # Disconnect clears stashed retries
        c message OnDisconnect
        # Now join — should NOT flush any stale retries
        c.conn clear
        ds_muc_join room@muc.example.com me
        set retried {}
        foreach s [c.conn get_written] {
            if {[xsearch $s -get @id] eq "stale-oid"} {
                set retried $s
            }
        }
        expr {$retried eq ""}
    } -result {1}

# -- own_id matches timestamp -----------------------------------------------

test ds-own-id-is-a-uuid-not-the-timestamp {own_id is a random UUID, not the row's timestamp (XEP-0359: unpredictable, no information)} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        c message send -chat room@muc.example.com?join \
            -body "test"
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        set msg [lindex $msgs 0]
        list [regexp {^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$} [dict get $msg own_id]] \
            [expr {[dict get $msg own_id] ne [dict get $msg timestamp]}]
    } -result {1 1}

# -- a message past the server's stanza limit (XEP-0478) ------------------------
#
# The session refuses the write (TOO_LARGE); the send must end failed, not
# stay pending to be retried into the same refusal on every reconnect.
# Plaintext, so the stanza is built and written at once.

proc ds_status_events {{jid bob@example.com}} {
    set ::ds_statuses {}
    tacky listen message <Status> -jid $jid \
        {apply {{ev} { lappend ::ds_statuses \
            [list [dict get $ev -server_status] [dict get $ev -fail_reason]] }}}
}

test ds-send-too-large-fails {a message over the server's limit is marked failed with reason too-large} \
    {*}$ds_msg_common \
    -body {
        c omemo set_enabled -jid bob@example.com -value 0
        c.conn set_max_bytes 500
        c.conn clear
        ds_status_events
        c message send -chat bob@example.com -body [string repeat x 1000]
        set dsRow [lindex [c message messagestore rows bob@example.com] 0]
        list [dict get $dsRow server_status] [dict get $dsRow fail_reason] \
            $::ds_statuses [llength [c.conn get_written]]
    } -result {failed too-large {{failed too-large}} 0}

test ds-too-large-not-retried {a too-large failure is not retried on reconnect} \
    {*}$ds_msg_common \
    -body {
        c omemo set_enabled -jid bob@example.com -value 0
        c.conn set_max_bytes 500
        c message send -chat bob@example.com -body [string repeat x 1000]
        c.conn clear
        c message RetryPending
        llength [c.conn get_written]
    } -result 0

test ds-resend-too-large-fails-again {resending a too-large message fails it again rather than raising} \
    {*}$ds_msg_common \
    -body {
        c omemo set_enabled -jid bob@example.com -value 0
        c.conn set_max_bytes 500
        set ts [c message send -chat bob@example.com -body [string repeat x 1000]]
        ds_status_events
        c message resend -chat bob@example.com -id [row_id_of c bob@example.com $ts]
        list $::ds_statuses [llength [c.conn get_written]]
    } -result {{{pending {}} {failed too-large}} 0}

# The same message held by the session while no stream was ready, checked
# then against the last stream's limit (or the 256 KiB fallback), and
# refused by the next stream's smaller one when it flushed: the session
# drops it and says so (refused -> sm <Refused>, connection.tcl). The row
# fails too-large as at the call, instead of staying pending with no ack
# ever coming (audit 2026-10-27 core M2).
test ds-a-held-message-the-next-stream-refuses-fails {a message the session refused at its flush is marked failed too-large and not retried} \
    {*}$ds_msg_common \
    -body {
        c omemo set_enabled -jid bob@example.com -value 0
        set ts [c message send -chat bob@example.com -body [string repeat x 1000]]
        set stanza [lindex [c.conn get_written] end]
        set before [dict get [c message messagestore rowAt bob@example.com $ts] server_status]
        ds_status_events
        c.conn clear
        c OnRefused $stanza 1 \
            "send: the element is 1100 bytes written, over the 500 this stream's server accepts in one element" ""
        set dsRow [c message messagestore rowAt bob@example.com $ts]
        c message RetryPending
        list $before [dict get $dsRow server_status] [dict get $dsRow fail_reason] \
            [string match "*over the 500*" [dict get $dsRow fail_text]] \
            $::ds_statuses [llength [c.conn get_written]]
    } -result {pending failed too-large 1 {{failed too-large}} 0}

test ds-a-refusal-not-over-the-limit-leaves-the-row-pending {a refusal at the flush for another reason leaves the row pending for the retry} \
    {*}$ds_msg_common \
    -body {
        c omemo set_enabled -jid bob@example.com -value 0
        set ts [c message send -chat bob@example.com -body hello]
        set stanza [lindex [c.conn get_written] end]
        c OnRefused $stanza 0 "not writable" ""
        dict get [c message messagestore rowAt bob@example.com $ts] server_status
    } -result pending

# A message the server ended the stream over (its stream error names what
# a stanza said: invalid-from, policy-violation): the session takes it off
# the replay and says so with the condition (session.tcl Offending). The
# row fails with the condition, as a bounce does with its stanza error's,
# and no retry writes it again into the same error.
test ds-a-message-a-stream-error-was-over-fails-with-its-condition {a message the server ended the stream over is marked failed with the stream error's condition and its text, and not retried} \
    {*}$ds_msg_common \
    -body {
        c omemo set_enabled -jid bob@example.com -value 0
        set ts [c message send -chat bob@example.com -body hello]
        set stanza [lindex [c.conn get_written] end]
        ds_status_events
        c.conn clear
        c OnRefused $stanza 0 \
            "stream error: invalid-from: Improper 'from' attribute" invalid-from
        set dsRow [c message messagestore rowAt bob@example.com $ts]
        c message RetryPending
        list [dict get $dsRow server_status] [dict get $dsRow fail_reason] [dict get $dsRow fail_text] \
            $::ds_statuses [llength [c.conn get_written]]
    } -result {failed invalid-from {stream error: invalid-from: Improper 'from' attribute} {{failed invalid-from}} 0}

test ds-send-under-limit-unaffected {a message under the limit is written and stays pending} \
    {*}$ds_msg_common \
    -body {
        c omemo set_enabled -jid bob@example.com -value 0
        c.conn set_max_bytes 500
        c.conn clear
        c message send -chat bob@example.com -body hello
        list [ds_statuses bob@example.com {c message messagestore}] \
            [llength [c.conn get_written]]
    } -result {pending 1}

test ds-room-send-too-large-fails {a room message over the server's limit fails with reason too-large and is not retried} \
    {*}$ds_msg_common \
    -body {
        ds_muc_join room@muc.example.com me
        c.conn set_max_bytes 500
        c.conn clear
        ds_status_events room@muc.example.com?join
        c message send -chat room@muc.example.com?join -body [string repeat x 1000]
        set dsRow [lindex [c message messagestore rows room@muc.example.com?join] 0]
        c message RetryPending
        list [dict get $dsRow server_status] [dict get $dsRow fail_reason] \
            $::ds_statuses [llength [c.conn get_written]]
    } -result {failed too-large {{failed too-large}} 0}
