# Unit tests for faults (messagestore Fault): a stored row RowToDict cannot
# read is drawn as FaultRow has it, in its place, instead of failing every
# page it is on; an archive result CatchupPage cannot file takes back its own
# writes only. Either is recorded (tacky_messagestore TakeFaults), and
# tacky_env fails a test that leaves one in the record; the tests here meet
# faults on purpose, so each takes the record itself.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com

set fault_common [tacky_env -mock conn -account $acc]

proc fault_msg {args} {
    dict merge {timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello server_id "" own_id "" raw_xml ""} $args
}

proc fault_store {msgs} { $::_client message messagestore store $msgs }

proc fault_db {} { [$::_client message messagestore cget -store] db }

proc fault_page {jid} {
    dict get [$::_client message messagestore get latest $jid] messages
}

# The faults met so far, each {what error}, and forgotten.
proc fault_take {} {
    lmap f [tacky_messagestore TakeFaults] { list [dict get $f what] [dict get $f error] }
}

proc fault_result {id body} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:0[string index $id end]Z
            j message -type chat -from alice@example.com/phone -id o-$id {
                j body -body $body
            }
        }
    }
}

# A row's forward header that is no dict: RowToDictFull's forward_author
# raises on it, as a bug in the reading would.
test fault-text-row-reads-in-its-place-with-its-body \
    {a text row that cannot be read in full is read in its place, fault read, its body as stored; the rows beside it read in full} \
    {*}$fault_common \
    -body {
        fault_store [list \
            [fault_msg timestamp 100 server_id s1 body before] \
            [fault_msg timestamp 200 server_id s2 body broken forward "not a dict"] \
            [fault_msg timestamp 300 server_id s3 body after]]
        set page [lmap m [fault_page alice@example.com] {
            list [dict get $m timestamp] [dict getdef $m fault ""] \
                [dict get $m content type] [dict get $m content body]
        }]
        list $page [llength [fault_take]]
    } -result {{{100 {} text before} {200 read text broken} {300 {} text after}} 1}

test fault-row-has-the-messages-required-fields \
    {a fault row carries every field a Message requires, its id and sender as stored} \
    {*}$fault_common \
    -body {
        fault_store [list [fault_msg timestamp 200 server_id s2 body broken forward "x y z"]]
        set m [lindex [fault_page alice@example.com] 0]
        fault_take
        set out {}
        foreach k {edited edited_ts is_outgoing mentions_me retracted sticker timestamp} {
            lappend out $k [dict get $m $k]
        }
        list $out [expr {[dict get $m id] ne ""}] [dict get $m from_jid] \
            [dict exists $m forward_author] [dict exists $m styled]
    } -result {{edited 0 edited_ts 0 is_outgoing 0 mentions_me 0 retracted 0 sticker 0 timestamp 200} 1 alice@example.com/phone 0 0}

test fault-file-row-shows-no-url \
    {a file row that cannot be read shows tacky's line, never its body, which for an aesgcm:// share holds the key} \
    {*}$fault_common \
    -body {
        set url aesgcm://up.example.com/f.jpg#00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff
        fault_store [list [fault_msg timestamp 200 server_id s2 body $url \
            attachments [list "not a dict"]]]
        set m [lindex [fault_page alice@example.com] 0]
        fault_take
        list [dict get $m fault] [dict get $m content body] [string first aesgcm $m]
    } -result {read {This message could not be displayed.} -1}

test fault-tombstone-stays-one \
    {a retracted row that cannot be read is still a tombstone, with no content} \
    {*}$fault_common \
    -body {
        fault_store [list [fault_msg timestamp 200 server_id s2 body gone forward "x y z"]]
        [fault_db] eval {UPDATE chat_message SET retracted=1}
        set m [lindex [fault_page alice@example.com] 0]
        fault_take
        list [dict get $m fault] [dict get $m retracted] [dict exists $m content]
    } -result {read 1 0}

test fault-row-reads-in-full-once-its-columns-do \
    {the row is kept as stored: once it reads (the fixed version), it reads in full, no fault} \
    {*}$fault_common \
    -body {
        fault_store [list [fault_msg timestamp 200 server_id s2 body hi forward "x y z"]]
        set before [dict getdef [lindex [fault_page alice@example.com] 0] fault ""]
        fault_take
        [fault_db] eval {UPDATE chat_message SET forward=''}
        set after [dict getdef [lindex [fault_page alice@example.com] 0] fault ""]
        list $before $after [fault_take]
    } -result {read {} {}}

test fault-is-recorded-once-per-row \
    {a fault is recorded with where it was met and its error, once per row however often the row is read} \
    {*}$fault_common \
    -body {
        fault_store [list [fault_msg timestamp 200 server_id s2 body hi forward "x y z"]]
        set id [[fault_db] onecolumn {SELECT id FROM chat_message}]
        fault_page alice@example.com
        fault_page alice@example.com
        set f [fault_take]
        list [llength $f] [expr {[lindex $f 0 0] eq "row $id of alice@example.com"}] [lindex $f 0 1]
    } -result {1 1 {missing value to go with key}}

test fault-left-in-the-record-fails-the-test \
    {tacky_env's cleanup fails a test that met a fault and did not take it, naming it} \
    -body {
        set fenv [tacky_env -mock conn -account $acc]
        uplevel #0 [dict get $fenv -setup]
        fault_store [list [fault_msg timestamp 200 server_id s2 body hi forward "x y z"]]
        fault_page alice@example.com
        list [catch {uplevel #0 [dict get $fenv -cleanup]} err] \
            [string match "tacky_env cleanup: fault at row * of alice@example.com: missing value to go with key*" $err]
    } -result {1 1}

# An archive result whose filing raises after it wrote: stands in for a bug
# in the filing, the store's own write made before it.
proc fault_poison_store {} {
    rename ::tacky_messagestore::Snit_methodstore ::tacky_messagestore::Snit_methodstore.real
    proc ::tacky_messagestore::Snit_methodstore {type selfns win self messages} {
        set r [::tacky_messagestore::Snit_methodstore.real $type $selfns $win $self $messages]
        foreach m $messages {
            if {[dict getdef $m body ""] eq "poison"} { error "filing failed" }
        }
        return $r
    }
}
proc fault_unpoison_store {} {
    rename ::tacky_messagestore::Snit_methodstore {}
    rename ::tacky_messagestore::Snit_methodstore.real ::tacky_messagestore::Snit_methodstore
}

test fault-archive-result-takes-back-only-its-own-writes \
    {a page result whose filing fails takes back its own writes only, recorded, and leaves a fault row (fault filed) in its place; the page's other results are stored} \
    {*}$fault_common \
    -body {
        fault_poison_store
        try {
            $::_client message CatchupPage [dict create complete 1 messages [list \
                [fault_result r1 one] [fault_result r2 poison] [fault_result r3 three]]] \
                alice@example.com
        } finally {
            fault_unpoison_store
        }
        list [lmap m [fault_page alice@example.com] {
            list [dict get $m content body] [dict getdef $m fault ""] [dict get $m server_id]
        }] [fault_take]
    } -result {{{one {} r1} {{This message could not be displayed.} filed r2} {three {} r3}} {{{archive result r2} {filing failed}}}}

# A result that faults bounds nothing (FL-REVIEW M3): the page's floor,
# top and the chat's span are the filed results' own, so the hole below a
# faulted oldest result stays for pagination; the page read again keeps
# its one fault row.
test fault-archive-result-bounds-nothing \
    {a faulted result does not move the page's floor, top or the chat's span; its fault row is kept once when the page is read again} \
    {*}$fault_common \
    -body {
        fault_poison_store
        try {
            set page [dict create complete 1 messages [list \
                [fault_result r1 poison] [fault_result r2 two] [fault_result r3 three] \
                [fault_result r4 poison]]]
            lassign [$::_client message CatchupPage $page alice@example.com] counts floor mins top
            $::_client message CatchupPage $page alice@example.com
        } finally {
            fault_unpoison_store
        }
        fault_take
        list $counts [expr {$floor - [ParseTimestamp 2024-01-01T00:00:02Z]}] \
            [expr {[dict get $mins alice@example.com] - [ParseTimestamp 2024-01-01T00:00:02Z]}] \
            [expr {$top - [ParseTimestamp 2024-01-01T00:00:03Z]}] \
            [lmap m [fault_page alice@example.com] { dict getdef $m fault "" }]
    } -result {{alice@example.com 2} 0 0 0 {filed {} {} filed}}

# A result the loop leaves by `continue` (a bodyless one, filed as no row)
# is no fault: the savepoint ends with it.
test fault-archive-result-skipped-is-no-fault \
    {a page result the filing skips is no fault, and the results around it are stored} \
    {*}$fault_common \
    -body {
        $::_client message CatchupPage [dict create complete 1 messages [list \
            [fault_result r1 one] \
            [j result -ns urn:xmpp:mam:2 -id r2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:02Z
                    j message -type chat -from alice@example.com/phone -id o-r2
                }
            }] \
            [fault_result r3 three]]] alice@example.com
        list [lmap m [fault_page alice@example.com] { dict get $m content body }] [fault_take]
    } -result {{one three} {}}

# A storage error met while a row is read (here: RowToDictFull raising
# SQLite's own words, as tclsqlite gives SQLITE_BUSY) says nothing of the
# row: the page raises, as it did before 1.2.14, so the host asks again,
# and nothing is recorded as a fault (FL-REVIEW H1).
test fault-storage-error-reading-a-row-raises \
    {a storage error (database is locked) while a row is read fails the page, not the row: no fault row, no fault recorded} \
    {*}$fault_common \
    -body {
        fault_store [list [fault_msg timestamp 200 server_id s2 body hi]]
        rename ::tacky_messagestore::Snit_methodRowToDictFull ::tacky_messagestore::Snit_methodRowToDictFull.real
        proc ::tacky_messagestore::Snit_methodRowToDictFull {type selfns win self row} {
            error "database is locked"
        }
        try {
            set r [list [catch {fault_page alice@example.com} err] $err]
        } finally {
            rename ::tacky_messagestore::Snit_methodRowToDictFull {}
            rename ::tacky_messagestore::Snit_methodRowToDictFull.real ::tacky_messagestore::Snit_methodRowToDictFull
        }
        lappend r [fault_take] [dict get [lindex [fault_page alice@example.com] 0] content body]
    } -result {1 {database is locked} {} hi}

test fault-storage-error-is-told-from-a-bug \
    {StorageError: SQLite's busy, full, I/O and corrupt words and a closed store are the storage's; any other error is a fault} \
    -body {
        lmap {m ec} {
            {database is locked} NONE
            {database or disk is full} NONE
            {disk I/O error} NONE
            {database disk image is malformed} NONE
            {store is closed} {TACKY tacky::core::storage 10 CLOSED}
            {missing value to go with key} NONE
            {can't read "x": no such variable} NONE
            {no such column: foo} NONE
        } { ::tacky_messagestore::StorageError $m [dict create -errorcode $ec] }
    } -result {1 1 1 1 1 0 0 0}

# A `return` met in a result's body (here: ParseResultNode returning from
# its caller) leaves CatchupPage with what was filed so far, as the body
# reads; the savepoint used to swallow it and go on (FL-REVIEW L5).
test fault-archive-result-return-leaves-the-page \
    {a return in a page result's body leaves CatchupPage there, the results before it stored, the ones after it not filed, no fault} \
    {*}$fault_common \
    -body {
        rename ::tacky_message::Snit_methodParseResultNode ::tacky_message::Snit_methodParseResultNode.real
        proc ::tacky_message::Snit_methodParseResultNode {type selfns win self resultNode args} {
            if {[xsearch $resultNode -get @id] eq "r2"} { return -level 2 left }
            ::tacky_message::Snit_methodParseResultNode.real $type $selfns $win $self $resultNode {*}$args
        }
        try {
            set r [$::_client message CatchupPage [dict create complete 1 messages [list \
                [fault_result r1 one] [fault_result r2 two] [fault_result r3 three]]] \
                alice@example.com]
        } finally {
            rename ::tacky_message::Snit_methodParseResultNode {}
            rename ::tacky_message::Snit_methodParseResultNode.real ::tacky_message::Snit_methodParseResultNode
        }
        list $r [lmap m [fault_page alice@example.com] { dict get $m content body }] [fault_take]
    } -result {left one {}}
