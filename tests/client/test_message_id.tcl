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
