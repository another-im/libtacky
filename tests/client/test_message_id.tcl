# A message's own id (chat_message.id, Message.id): opaque, given when the
# row is written, kept for the row's life while its stamp moves, filled in
# once on a store from before it; and the API naming a message by it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set mi_common {
    -setup {
        tacky_store create mi_store
        tacky_messagestore create store -store mi_store \
            -account [mi_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        mi_store destroy
    }
}

proc mi_msg {args} {
    dict merge {
        timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml ""
    } $args
}

proc mi_id {ts {jid alice@example.com}} { dict get [store rowAt $jid $ts] id }

# =============================================================================
# The store
# =============================================================================

test message-id-given-at-insert {every message row gets an id of 22 base64url characters, each its own; a hole gets none} \
    {*}$mi_common -body {
        store store [list [mi_msg timestamp 100 server_id s1] [mi_msg timestamp 200 server_id s2] \
            [mi_msg timestamp 200 server_id s3]]
        store hole add alice@example.com older 100
        set ids [lmap m [dict get [store get latest alice@example.com] messages] { dict get $m id }]
        set hole [[mi_store db] onecolumn {SELECT id FROM chat_message WHERE kind = 'hole'}]
        list [llength $ids] [llength [lsort -unique $ids]] \
            [llength [lsearch -all -regexp $ids {^[A-Za-z0-9_-]{22}$}]] $hole
    } -result {3 3 3 {}}

test message-id-lookups {stampOf finds the row's stamp by its id, in its chat only; idAt the id at a stamp} \
    {*}$mi_common -body {
        store store [list [mi_msg timestamp 100 server_id s1]]
        set id [mi_id 100]
        list [store stampOf alice@example.com $id] [store stampOf bob@example.com $id] \
            [store stampOf alice@example.com nope] [store stampOf alice@example.com ""] \
            [expr {[store idAt alice@example.com 100] eq $id}] [store idAt alice@example.com 101] \
            [store idAt alice@example.com x]
    } -result {100 {} {} {} 1 {} {}}

test message-id-kept-when-a-pending-send-is-confirmed {a send of ours re-keyed to the server's stamp keeps its id} \
    {*}$mi_common -body {
        store store [list [mi_msg timestamp 5000 from_jid juliet@example.com own_id o1 \
            server_status pending]]
        set before [mi_id 5000]
        store store [list [mi_msg timestamp 4000]]
        set c [lindex [dict get [store store [list [mi_msg timestamp 4000 \
            from_jid juliet@example.com own_id o1 server_id s1]]] confirmed] 0]
        set newTs [dict get $c newtimestamp]
        list [expr {$newTs != 5000}] [expr {[mi_id $newTs] eq $before}] [store rowAt alice@example.com 5000]
    } -result {1 1 {}}

test message-id-kept-across-a-relocation {a row moved to the archive's stamp, bumped past a row there, keeps its id} \
    {*}$mi_common -body {
        store store [list [mi_msg timestamp 100 server_id s1] [mi_msg timestamp 900 server_id s9]]
        set id [mi_id 900]
        set at [store relocate alice@example.com 900 100]
        list $at [expr {[mi_id $at] eq $id}] [expr {[mi_id 100] ne $id}]
    } -result {101 1 1}

test message-id-kept-by-the-duplicate-dropped {an archive copy of a stored message adds no row, and the row keeps its id} \
    {*}$mi_common -body {
        store store [list [mi_msg timestamp 100 server_id s1 origin_id o1]]
        set id [mi_id 100]
        store store [list [mi_msg timestamp 150 server_id s1 origin_id o1]]
        list [store count alice@example.com message] [expr {[mi_id 100] eq $id}]
    } -result {1 1}

test message-id-kept-when-a-sealed-row-opens {a sealed placeholder opened in place keeps the id it had} \
    {*}$mi_common -body {
        store store [list [mi_msg timestamp 9000 server_id s9 body "" encryption omemo \
            unreadable sealed raw_xml "<message id='s9'><encrypted/></message>"]]
        set id [mi_id 9000]
        store sealedOpened alice@example.com 9000 [mi_msg server_id s9 body words encryption omemo]
        list [dict get [store rowAt alice@example.com 9000] body] [expr {[mi_id 9000] eq $id}]
    } -result {words 1}

test message-id-on-a-run-row {the run row of a day's unreadable messages has an id, kept as the run grows} \
    {*}$mi_common -body {
        set first [store absorbUnreadable alice@example.com [mi_msg timestamp 1000 server_id u1] crypto]
        set id [mi_id [dict get $first timestamp]]
        set next [store absorbUnreadable alice@example.com [mi_msg timestamp 2000 server_id u2] crypto]
        list [regexp {^[A-Za-z0-9_-]{22}$} $id] [expr {[mi_id [dict get $next timestamp]] eq $id}]
    } -result {1 1}

set mi_dir [file join [::tcltest::temporaryDirectory] msgid-[pid]]
file mkdir $mi_dir

test message-id-kept-across-close-and-open {a store closed and opened again serves the ids it gave} \
    -setup { set path [file join $mi_dir reopen.db]; file delete -force $path } -body {
        tacky_store create mi_s -path $path
        tacky_messagestore create mi_m -store mi_s -account [mi_s account_id juliet@example.com]
        mi_m store [list [mi_msg timestamp 100 server_id s1] [mi_msg timestamp 200 server_id s2]]
        set before [lmap ts {100 200} { dict get [mi_m rowAt alice@example.com $ts] id }]
        mi_m destroy; mi_s destroy
        tacky_store create mi_s -path $path
        tacky_messagestore create mi_m -store mi_s -account [mi_s account_id juliet@example.com]
        set after [lmap ts {100 200} { dict get [mi_m rowAt alice@example.com $ts] id }]
        expr {$before eq $after}
    } -cleanup { catch {mi_m destroy}; catch {mi_s destroy} } -result 1

test message-id-filled-once-on-an-older-store {a store from before the column gets an id on every message row at its first open, and the same ids at the next; a row an older build wrote since is filled too} \
    -setup { set path [file join $mi_dir older.db]; file delete -force $path } -body {
        tacky_store create mi_s -path $path
        tacky_messagestore create mi_m -store mi_s -account [mi_s account_id juliet@example.com]
        mi_m store [list [mi_msg timestamp 100 server_id s1] [mi_msg timestamp 200 server_id s2]]
        mi_m hole add alice@example.com older 100
        mi_m destroy; mi_s destroy
        # The file as a build before the column left it.
        sqlite3 mi_raw $path
        mi_raw eval {DROP INDEX chat_message_id; DROP INDEX chat_message_id_missing;
                     ALTER TABLE chat_message DROP COLUMN id}
        mi_raw close
        tacky_store create mi_s -path $path
        set db [mi_s db]
        set first [$db eval {SELECT id FROM chat_message WHERE kind = 'message' ORDER BY timestamp}]
        set hole [$db eval {SELECT id FROM chat_message WHERE kind = 'hole'}]
        mi_s destroy
        # An older build's insert since: no id.
        sqlite3 mi_raw $path
        mi_raw eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body)
                     VALUES (1, 'alice@example.com', 300, 'late')}
        mi_raw close
        tacky_store create mi_s -path $path
        set db [mi_s db]
        set second [$db eval {SELECT id FROM chat_message WHERE kind = 'message' ORDER BY timestamp}]
        list [llength [lsearch -all -regexp $first {^[A-Za-z0-9_-]{22}$}]] $hole \
            [expr {[lrange $second 0 1] eq $first}] [regexp {^[A-Za-z0-9_-]{22}$} [lindex $second 2]] \
            [::tacky::core::storage::FillMessageIds $db]
    } -cleanup { catch {mi_s destroy} } -result {2 {{}} 1 1 0}

# =============================================================================
# Methods naming a message by its id
# =============================================================================

set acc user@test.example.com
set mx_common [tacky_env -mock conn -account $acc]

proc mx_latest {{jid alice@example.com}} {
    dict get [$::_client message messagestore get latest $jid] messages
}

# Our send of $body to alice, cleartext: its row.
proc mx_sent {body} {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    tacky message send -acc $::acc -chat alice@example.com -body $body
    lindex [mx_latest] end
}

test message-id-edit-by-id {edit takes the message's id, and corrects the row it names} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        tacky message edit -acc $acc -chat alice@example.com -id [dict get $row id] -body "hi there"
        set now [lindex [mx_latest] end]
        list [dict get $now content body] [dict get $now edited] \
            [expr {[dict get $now id] eq [dict get $row id]}]
    } -result {{hi there} 1 1}

test message-id-timestamp-is-refused {-timestamp, deprecated since 1.2.0, is refused since 1.3.0, alone or beside -id, and nothing is sent or changed} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        $::_client conn clear
        set alone [catch {tacky message edit -acc $acc -chat alice@example.com \
            -timestamp [dict get $row timestamp] -body "hey"} e1]
        set both [catch {tacky message edit -acc $acc -chat alice@example.com -id [dict get $row id] \
            -timestamp [dict get $row timestamp] -body "both"} e2]
        list $alone $e1 $both $e2 [llength [$::_client conn get_written]] \
            [dict get [lindex [mx_latest] end] content body]
    } -result [list 1 {-timestamp was removed in 1.3.0: name the message by -id} \
        1 {-timestamp was removed in 1.3.0: name the message by -id} 0 hi]

test message-id-unknown {an id no row of the chat has is refused} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        list [catch {tacky message edit -acc $acc -chat alice@example.com -id nope -body x} e1] $e1 \
            [catch {tacky message edit -acc $acc -chat bob@example.com -id [dict get $row id] -body x} e2] \
            [string match "no message * in bob@example.com" $e2]
    } -result {1 {no message nope in alice@example.com} 1 1}

test message-id-neither {a method naming no message, neither by id nor by stamp, is refused} \
    {*}$mx_common -body {
        mx_sent hi
        list [catch {tacky message retract -acc $acc -chat alice@example.com} err] $err
    } -result {1 {no message named: -id is required}}

test message-id-react-and-retract-by-id {react and retract by id act on the row the id names} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        set id [dict get $row id]
        tacky message react -acc $acc -chat alice@example.com -id $id -emoji 👍
        set reactions [dict get [lindex [mx_latest] end] reactions]
        tacky message retract -acc $acc -chat alice@example.com -id $id
        list $reactions [dict get [lindex [mx_latest] end] retracted]
    } -result {{👍 {reactors user@test.example.com mine 1}} 1}

test message-id-reads-by-id {raw_xml, revisions, thread_id and readers take the id} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        set id [dict get $row id]
        tacky message edit -acc $acc -chat alice@example.com -id $id -body "hi again"
        list [expr {[tacky message raw_xml -acc $acc -chat alice@example.com -id $id] ne ""}] \
            [llength [tacky message revisions -acc $acc -chat alice@example.com -id $id]] \
            [dict get [tacky message thread_id -acc $acc -chat alice@example.com -id $id] parent] \
            [tacky message readers -acc $acc -chat alice@example.com -id $id] \
            [tacky message readers -acc $acc -chat alice@example.com]
    } -result {1 2 {} {} {}}

test message-id-mark-own-read-by-id {mark_own_read by id moves the read point to the row's stamp} \
    {*}$mx_common -body {
        $::_client message messagestore store [list [dict create timestamp 2000000 \
            chat_jid alice@example.com from_jid alice@example.com/phone body a server_id s1 own_id "" raw_xml ""]]
        set row [lindex [mx_latest] end]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [dict get $row id]
        dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp
    } -result 2000000

test message-id-retry-refuses-an-old-stamp-as-its-id {retry -id with the row's stamp, what the clients held before, is an unknown id since 1.3.0 and sends nothing; its id resends it} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        set ts [dict get $row timestamp]
        $::_client message messagestore markFailed alice@example.com [dict get $row own_id] delivery
        $::_client conn clear
        set refused [catch {tacky message retry -acc $acc -chat alice@example.com -id $ts}]
        set n1 [list $refused [llength [$::_client conn get_written]]]
        $::_client message messagestore markFailed alice@example.com [dict get $row own_id] delivery
        $::_client conn clear
        tacky message retry -acc $acc -chat alice@example.com -id [dict get $row id]
        list $n1 [llength [$::_client conn get_written]]
    } -result {{1 0} 1}

test message-id-reply-to-id {send -reply_to_id answers the row the id names} \
    {*}$mx_common -body {
        $::_client message messagestore store [list [dict create timestamp 2000000 \
            chat_jid alice@example.com from_jid alice@example.com/phone body question \
            server_id s1 origin_id o1 own_id "" raw_xml ""]]
        set q [lindex [mx_latest] end]
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body answer -reply_to_id [dict get $q id]
        set a [lindex [mx_latest] end]
        list [dict get $a reply_to_ts] [dict get $a reply_body]
    } -result {2000000 question}

test message-id-reply-to-a-numeric-id-keeps-it {a reply to a message whose id reads as a number (007, 0x10) names that id as sent, and so does its retry} \
    {*}$mx_common -body {
        set out {}
        foreach oid {007 0x10} {
            $::_client message messagestore store [list [dict create timestamp [clock microseconds] \
                chat_jid alice@example.com from_jid alice@example.com/phone body question \
                server_id "" origin_id $oid own_id "" raw_xml ""]]
            set q [lindex [mx_latest] end]
            $::_client omemo set_enabled -jid alice@example.com -value 0
            $::_client conn clear
            tacky message send -acc $acc -chat alice@example.com -body answer -reply_to_id [dict get $q id]
            set a [lindex [mx_latest] end]
            set sent [xsearch [lindex [$::_client conn get_written] end] reply -ns urn:xmpp:reply:0 -get @id]
            $::_client message messagestore markFailed alice@example.com [dict get $a own_id] delivery
            $::_client conn clear
            tacky message retry -acc $acc -chat alice@example.com -id [dict get $a id]
            lappend out $sent [xsearch [lindex [$::_client conn get_written] end] reply -ns urn:xmpp:reply:0 -get @id]
        }
        set out
    } -result {007 007 0x10 0x10}

test message-id-select-action-by-message-id {select_action names the message by -message_id, -id staying the action's} \
    {*}$mx_common -body {
        $::_client message messagestore store [list [dict create timestamp 2000000 \
            chat_jid alice@example.com from_jid alice@example.com/phone body pick \
            server_id s1 own_id "" raw_xml "" \
            quick [dict create actions [list [dict create id yes label Yes]] responses {} ts 0 clock ""]]]
        set row [lindex [mx_latest] end]
        $::_client conn clear
        tacky message select_action -acc $acc -chat alice@example.com \
            -message_id [dict get $row id] -id yes
        xsearch [lindex [$::_client conn get_written] end] action-selected \
            -ns urn:xmpp:tmp:quick-response -get @id
    } -result yes

# Every method that names a message goes through the id: one no row has is
# refused by each, in the words RowArgs uses.
foreach {mod meth extra} {
    message clear_reactions {}
    message edit {-body x}
    message forward {-to bob@example.com}
    message mark_displayed {}
    message mark_own_read {}
    message mark_p2p_received {-url https://x.example/f}
    message mark_p2p_state {-state failed}
    message moderate {}
    message raw_xml {}
    message react {-emoji 👍}
    message readers {}
    message resend {}
    message retract {}
    message retry_upload {}
    message revisions {}
    message set_caption {-caption x}
    message thread_id {}
    message uploaded {-url https://x.example/f}
    calls hide {}
    groupcall decline {}
    muc accept_invite {}
    muc decline_invite {}
    file request_direct {}
} {
    test message-id-refused-by-$mod-$meth "$mod $meth names its message by -id" \
        {*}$mx_common -body [list apply {{mod meth extra} {
            list [catch {tacky $mod $meth -acc $::acc -chat alice@example.com -id nope {*}$extra} err] $err
        }} $mod $meth $extra] -result {1 {no message nope in alice@example.com}}
}
# A view (the host's own word as its reader scrolls) of a row gone since
# the host drew it reads nothing and is no error (since 1.3.2); a removed
# -timestamp is still refused.
test message-id-chats-view-of-a-row-gone {chats view of an id no row has does nothing, quietly} \
    {*}$mx_common -body {
        $::_client conn clear
        list [catch {tacky chats view -acc $::acc -jid alice@example.com -id nope} err] $err \
            [llength [$::_client conn get_written]] \
            [catch {tacky chats view -acc $::acc -jid alice@example.com -timestamp 5} err2] $err2
    } -result {0 {} 0 1 {-timestamp was removed in 1.3.0: name the message by -id}}
foreach {mod meth} {message select_action groupcall join} {
    test message-id-refused-by-$mod-$meth "$mod $meth names its message by -message_id" \
        {*}$mx_common -body [list apply {{mod meth} {
            list [catch {tacky $mod $meth -acc $::acc -chat alice@example.com -message_id nope -id a} err] $err
        }} $mod $meth] -result {1 {no message nope in alice@example.com}}
}
foreach meth {send send_file send_album} {
    test message-id-refused-by-message-$meth-reply "message $meth names its reply's target by -reply_to_id" \
        {*}$mx_common -body [list apply {{meth} {
            list [catch {tacky message $meth -acc $::acc -chat alice@example.com -body x \
                -path /nonexistent -files {} -reply_to_id nope} err] $err
        }} $meth] -result {1 {no message nope in alice@example.com}}
}

# =============================================================================
# Events naming a message carry its id
# =============================================================================

# Record every $module $event while $script runs; their args dicts.
proc mx_heard {module event script} {
    set ::mx_heard {}
    set tag [tacky listen $module $event {apply {{ev} { lappend ::mx_heard $ev }}}]
    try { uplevel 1 $script } finally { tacky unlisten $tag }
    return $::mx_heard
}

test message-id-on-row-events {an event naming a row by its chat and stamp has the row's id added; one with no row there has none} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        set ev [mx_heard message <Status> {
            $::_client emit message <Status> -jid alice@example.com \
                -timestamp [dict get $row timestamp] -server_status ""
            $::_client emit message <Status> -jid alice@example.com -timestamp 1 -server_status ""
        }]
        list [expr {[dict get [lindex $ev 0] -id] eq [dict get $row id]}] [dict exists [lindex $ev 1] -id]
    } -result {1 0}

test message-id-on-reactions-retracted-tail {react and retract by id tell <Reactions>, <Retracted> and <Tail> with the row's id} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        set id [dict get $row id]
        set r [mx_heard message <Reactions> {
            tacky message react -acc $acc -chat alice@example.com -id $id -emoji 👍
        }]
        set t [mx_heard message <Retracted> {
            tacky message retract -acc $acc -chat alice@example.com -id $id
        }]
        set tail [mx_heard message <Tail> {
            tacky message pull -acc $acc -event <Tail> -jid alice@example.com
        }]
        list [expr {[dict get [lindex $r end] -id] eq $id}] [expr {[dict get [lindex $t end] -id] eq $id}] \
            [expr {[dict get [lindex $tail end] -id] eq $id}]
    } -result {1 1 1}

test message-id-on-confirmed {a confirmed send's <Confirmed> names the row by the id it had before the stamp moved} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        set res [$::_client message messagestore store [list [dict create timestamp [expr {[dict get $row timestamp] - 5000000}] \
            chat_jid alice@example.com from_jid $acc body hi server_id s1 \
            own_id [dict get $row own_id] raw_xml ""]]]
        set ev [mx_heard message <Confirmed> {
            $::_client message HandleConfirmation alice@example.com [dict get $res confirmed]
        }]
        set e [lindex $ev end]
        list [expr {[dict get $e -newtimestamp] != [dict get $e -timestamp]}] \
            [expr {[dict get $e -id] eq [dict get $row id]}]
    } -result {1 1}

test message-id-newtimestamp-is-documented-as-sent \
    {<Confirmed> still carries -newtimestamp in 1.3, and the schema says so: deprecated, still sent in 1.3, removed in 1.4 (FABLE-REVIEW L22), on the event's field and Message's} \
    {*}$mx_common -body {
        set row [mx_sent hi]
        set res [$::_client message messagestore store [list [dict create timestamp [expr {[dict get $row timestamp] - 5000000}] \
            chat_jid alice@example.com from_jid $acc body hi server_id s2 \
            own_id [dict get $row own_id] raw_xml ""]]]
        set ev [mx_heard message <Confirmed> {
            $::_client message HandleConfirmation alice@example.com [dict get $res confirmed]
        }]
        set f [open [file join [file dirname [file normalize [info script]]] .. .. schema tacky.schema.json]]
        fconfigure $f -encoding utf-8
        set schema [read $f]
        close $f
        set docs [regexp -all -inline {"newtimestamp": \{[^\}]*\}} $schema]
        list [dict exists [lindex $ev end] -newtimestamp] [llength $docs] \
            [llength [lsearch -all -regexp $docs {still sent in 1\.3, to be removed in 1\.4}]] \
            [regexp {removed in 1\.3\)} $schema]
    } -result {1 2 2 0}

test message-id-on-expired {with preserve_history off <Expired> carries the deleted row's id as message_id, its wire id as id} \
    {*}$mx_common -body {
        tacky setting set -key preserve_history -value 0
        set row [mx_sent hi]
        set db [[$::_client store] db]
        set id [dict get $row id]
        $db eval {UPDATE chat_message SET eph_ttl = 60, eph_expires = 1 WHERE id = $id}
        set ev [mx_heard message <Expired> { $::_client ephemeral Sweep }]
        set e [lindex $ev end]
        list [expr {[dict get $e -message_id] eq $id}] [expr {[dict get $e -id] eq [dict get $row own_id]}] \
            [$::_client message messagestore stampOf alice@example.com $id]
    } -result {1 1 {}}

test message-id-on-a-direct-transfer {file <Update> of a direct transfer carries its row's id as message_id} \
    {*}$mx_common -body {
        $::_client message messagestore store [list [dict create timestamp 2000000 \
            chat_jid alice@example.com from_jid alice@example.com/phone body "" server_id s1 own_id "" raw_xml ""]]
        set row [lindex [mx_latest] end]
        set ev [mx_heard file <Update> {
            $::_client file p2p_open -direction download -peer alice@example.com/phone -total 4 \
                -sid sid1 -message 2000000 -chat alice@example.com
        }]
        expr {[dict get [lindex $ev end] -message_id] eq [dict get $row id]}
    } -result 1

# =============================================================================
# A Message's pointers at other rows carry their ids
# =============================================================================

test message-id-reply-thread-caption-pointers {a reply names its target's id, a threaded row its root's, a captioned media row its caption's} \
    {*}$mx_common -body {
        set ms [list $::_client message messagestore]
        {*}$ms store [list [dict create timestamp 2000000 chat_jid alice@example.com \
            from_jid alice@example.com/phone body root server_id s1 origin_id o1 own_id "" raw_xml ""]]
        set root [lindex [mx_latest] end]
        {*}$ms store [list [dict create timestamp 3000000 chat_jid alice@example.com \
            from_jid alice@example.com/phone body reply server_id s2 own_id "" raw_xml "" \
            reply_id o1 reply_to alice@example.com/phone thread o1]]
        set reply [lindex [mx_latest] end]
        {*}$ms store [list [dict create timestamp 4000000 chat_jid alice@example.com \
            from_jid alice@example.com/phone body https://x.example/p.png server_id s3 own_id "" raw_xml "" \
            attachments [list [dict create url https://x.example/p.png type image name p.png]]]]
        {*}$ms store [list [dict create timestamp 4000001 chat_jid alice@example.com \
            from_jid alice@example.com/phone body words server_id s4 own_id "" raw_xml "" attach_to s3]]
        set cap [{*}$ms rowAt alice@example.com 4000001]
        {*}$ms foldCaption alice@example.com 4000001 4000000
        set media [lindex [{*}$ms get ids alice@example.com {4000000}] 0]
        list [expr {[dict get $reply reply_to_id] eq [dict get $root id]}] \
            [expr {[dict get $reply thread_root_id] eq [dict get $root id]}] \
            [expr {[dict get $media caption_id] eq [dict get $cap id]}]
    } -result {1 1 1}

# Until the fix of RV26 L22 a build without the native CSPRNG made its
# stanza ids from rand() and said nothing of it.
test message-wire-ids-without-the-csprng-say-so-once \
    {without ::tacky::omemo::random new_wire_id still makes UUIDs, each its own, and the log says once that they can be guessed} \
    -setup {
        set ::_records {}
        set ::_saved [jlog cget -logproc]
        jlog configure -logproc {apply {{opts} { lappend ::_records $opts }}}
        unset -nocomplain ::tacky_message_weak_ids
        rename ::tacky::omemo::random ::_mi_random
    } -body {
        set ids [lmap i {1 2 3} { new_wire_id }]
        set warned [llength [lsearch -all $::_records *rand()*]]
        list [llength [lsort -unique $ids]] \
            [llength [lsearch -all -regexp $ids {^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$}]] $warned
    } -cleanup {
        rename ::_mi_random ::tacky::omemo::random
        jlog configure -logproc $::_saved
        unset -nocomplain ::tacky_message_weak_ids
    } -result {3 3 1}
