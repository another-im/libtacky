# The message store's reads, kept to the rows they answer with (the
# algorithm audit of 2026-11-22, Q01-Q08). Each test counts the SQLite
# virtual machine's instructions (the progress handler, every 100) a read
# costs beside a few rows and beside thousands: a statement that walked
# the chat or the account grew with it, one that takes its index does not.
# The answers are checked beside the counts.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::testhelpers

set q_common {
    -setup {
        tacky_store create q_store
        tacky_messagestore create store -store q_store \
            -account [q_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        q_store destroy
    }
}

proc q_msg {args} {
    dict merge {timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml ""} $args
}

# $n plain rows of $chat from $t0 on, a second apart, stored in one batch.
proc q_fill {chat n {t0 1000000000} args} {
    set batch {}
    for {set i 0} {$i < $n} {incr i} {
        lappend batch [q_msg chat_jid $chat timestamp [expr {$t0 + $i * 1000000}] \
            server_id $chat-s$i origin_id $chat-o$i body "filler $i" {*}$args]
    }
    if {[llength $batch]} { store store $batch }
}

# The progress handler's calls while $script runs on $db.
proc q_ops {db script} {
    set ::q_ops 0
    $db progress 100 {incr ::q_ops; expr 0}
    try {
        uplevel 1 $script
    } finally {
        $db progress 0 {}
    }
    return $::q_ops
}
proc q_db {} { set [store info vars db] }

# "flat" when the read cost about the same beside many rows as beside few.
proc q_flat {small big} {
    expr {$big <= 2 * $small + 10 ? "flat" : "grows $small -> $big"}
}

# Q01: threadRoot

test perf-q01-a-page-of-rootless-thread-rows-does-not-walk-the-chat \
    {a page whose every row is in a thread with no root here costs the same beside 3,000 older rows as beside 30} \
    {*}$q_common -body {
        set out {}
        foreach n {30 3000} {
            set chat c$n@example.com
            q_fill $chat $n
            set batch {}
            for {set i 0} {$i < 20} {incr i} {
                lappend batch [q_msg chat_jid $chat timestamp [expr {9000000000 + $i}] \
                    server_id $chat-t$i thread foreign-thread-id]
            }
            store store $batch
            set page {}
            set ops [q_ops [q_db] { set page [store get latest $chat 20] }]
            lappend out [llength [dict get $page messages]] \
                [dict exists [lindex [dict get $page messages] 0] thread_root_ts]
            lappend sizes $ops
        }
        list {*}$out [q_flat {*}$sizes]
    } -result {20 0 20 0 flat}

test perf-q01-the-root-is-the-oldest-row-any-of-the-three-ids-names \
    {threadRoot finds a thread's root by stanza-id, origin-id or own id, the oldest of them} \
    {*}$q_common -body {
        store store [list \
            [q_msg timestamp 100 server_id root-s body one] \
            [q_msg timestamp 200 origin_id root-o body two] \
            [q_msg timestamp 300 own_id root-w from_jid juliet@example.com body three] \
            [q_msg timestamp 400 own_id twice from_jid juliet@example.com body four] \
            [q_msg timestamp 500 server_id twice body five]]
        lmap t {root-s root-o root-w twice none ""} { store threadRoot alice@example.com $t }
    } -result {100 200 300 400 {} {}}

# Q02: threads

test perf-q02-threads-find-their-roots-by-the-indexes \
    {a chat's threads cost the same beside 3,000 rows as beside 30, roots found or not} \
    {*}$q_common -body {
        set sizes {}
        foreach n {30 3000} {
            set chat c$n@example.com
            q_fill $chat $n
            store store [list \
                [q_msg chat_jid $chat timestamp 8000000000 origin_id rooted-$n] \
                [q_msg chat_jid $chat timestamp 8000000001 server_id $chat-x1 thread rooted-$n] \
                [q_msg chat_jid $chat timestamp 8000000002 server_id $chat-x2 thread rootless-a] \
                [q_msg chat_jid $chat timestamp 8000000003 server_id $chat-x3 thread rootless-b] \
                [q_msg chat_jid $chat timestamp 8000000004 server_id $chat-x4 thread rootless-a]]
            set got {}
            lappend sizes [q_ops [q_db] { set got [store threads $chat] }]
        }
        list [lmap t $got { list [dict get $t thread] [dict get $t count] [dict get $t root_ts] }] \
            [q_flat {*}$sizes]
    } -result {{{rootless-a 2 {}} {rootless-b 1 {}} {rooted-3000 1 8000000000}} flat}

# Q03: search across the account

test perf-q03-account-search-starts-from-the-matches \
    {a search of every chat for a rare word costs the same beside 3,000 rows as beside 30, newest first, paged by {timestamp chat}} \
    {*}$q_common -body {
        set sizes {}
        foreach n {30 3000} {
            q_fill bulk$n@example.com $n
            store store [list [q_msg chat_jid a$n@example.com timestamp 7000 body "zzquokka one"]]
            store store [list [q_msg chat_jid b$n@example.com timestamp 7000 body "zzquokka two"]]
            store store [list [q_msg chat_jid b$n@example.com timestamp 6000 body "zzquokka three"]]
            set got {}
            lappend sizes [q_ops [q_db] { set got [store search "" zzquokka] }]
        }
        set all [lmap m $got { list [dict get $m timestamp] [dict get $m chat_jid] }]
        set page1 [lmap m [store search "" zzquokka -limit 3] { list [dict get $m timestamp] [dict get $m chat_jid] }]
        set page2 [lmap m [store search "" zzquokka -limit 3 -before [lindex $page1 end]] {
            list [dict get $m timestamp] [dict get $m chat_jid] }]
        list [q_flat {*}$sizes] $all [expr {[concat $page1 $page2] eq $all}]
    } -result {flat {{7000 b30@example.com} {7000 b3000@example.com} {7000 a30@example.com} {7000 a3000@example.com} {6000 b30@example.com} {6000 b3000@example.com}} 1}

# Q04: the call log

test perf-q04-the-call-log-reads-the-call-rows-alone \
    {a call log page and callLogged cost the same beside 3,000 other rows as beside 30} \
    {*}$q_common -body {
        set sizes {}
        set logged {}
        foreach n {30 3000} {
            set chat c$n@example.com
            q_fill $chat $n
            set batch {}
            foreach i {1 2 3 4 5} {
                lappend batch [q_msg chat_jid $chat timestamp [expr {8000000000 + $n * 10 + $i}] body "" \
                    server_id $chat-call$i call [dict create sid sid$n-$i state ended]]
            }
            store store $batch
            set first {}; set next {}
            lappend sizes [q_ops [q_db] {
                set first [store callRows 3]
                set next [store callRows 3 [dict get [lindex $first end] timestamp]]
                lappend logged [store callLogged $chat sid$n-1] [store callLogged $chat sid$n-9]
            }]
        }
        list [q_flat {*}$sizes] $logged \
            [lmap r [concat $first $next] { expr {[dict get $r timestamp] - 8000000000} }]
    } -result {flat {1 0 1 0} {30005 30004 30003 30002 30001 305}}

test perf-q04-an-older-store-gets-the-call-index \
    {a store file made without chat_message_call has it after the next open} -body {
        set dir [file join [temporaryDirectory] perf-q04-[pid]]
        file delete -force $dir
        file mkdir $dir
        set path [file join $dir m.db]
        tacky_store create q_file -path $path
        set had [[q_file db] exists {SELECT 1 FROM sqlite_master WHERE type='index' AND name='chat_message_call'}]
        catch {[q_file db] eval {DROP INDEX chat_message_call}}
        q_file destroy
        tacky_store create q_file -path $path
        set has [[q_file db] exists {SELECT 1 FROM sqlite_master WHERE type='index' AND name='chat_message_call'}]
        q_file destroy
        file delete -force $dir
        list $had $has
    } -result {1 1}

# Q05: get around

test perf-q05-get-around-probes-either-side-of-the-stamp \
    {get around costs the same in a chat of 3,000 rows as in one of 30} \
    {*}$q_common -body {
        set sizes {}
        foreach n {30 3000} {
            set chat c$n@example.com
            q_fill $chat $n
            set mid [expr {1000000000 + ($n / 2) * 1000000 + 300000}]
            set got {}
            lappend sizes [q_ops [q_db] { set got [store get around $chat $mid 4] }]
            lappend anchors [expr {[dict get $got anchor] - 1000000000}]
        }
        list $anchors [q_flat {*}$sizes]
    } -result {{15000000 1500000000} flat}

# What the one statement ordered by the distance answered, kept: the nearer
# row either side, the older of two as near (that statement walked the
# chat oldest first and its sort kept the first of equals), and the
# scope's rows alone (row 2000 is in the thread row 1000 opened).
test perf-q05-get-around-picks-as-it-did \
    {get around anchors on the nearer row, the older of two as near, an exact stamp itself, within the thread scope} \
    {*}$q_common -body {
        store store [list \
            [q_msg timestamp 1000 server_id a] \
            [q_msg timestamp 2000 server_id b thread a] \
            [q_msg timestamp 3000 server_id c] \
            [q_msg timestamp 5000 server_id d]]
        set out {}
        foreach ts {0 1400 1500 1600 2000 4000 4001 9999} {
            lappend out [dict get [store get around alice@example.com $ts 2] anchor]
        }
        foreach ts {2000 2400} {
            lappend out [dict get [store get around alice@example.com $ts 2 -thread ""] anchor]
        }
        lappend out [dict get [store get around alice@example.com 4500 2 -thread a] anchor]
        lappend out [dict get [store get around nobody@example.com 4500 2] anchor]
    } -result {1000 1000 1000 2000 2000 3000 5000 5000 1000 3000 2000 {}}

# Q07: authors when an occupant leaves

set q_author_common [tacky_env -mock conn -account user@test.example.com]

test perf-q07-a-lurker-leaving-does-not-read-the-room \
    {a presence-only occupant leaving costs the same in a room of 3,000 rows as in one of 30} \
    {*}$q_author_common -body {
        set acc user@test.example.com
        set db [[$::_client store] db]
        set sizes {}
        foreach n {30 3000} {
            set room room$n@muc.example.com
            set batch {}
            for {set i 0} {$i < $n} {incr i} {
                lappend batch [dict create timestamp [expr {1000000000 + $i * 1000}] \
                    chat_jid $room?join from_jid $room/talker[expr {$i % 7}] from_resource "" \
                    body "m$i" server_id s$i own_id "" raw_xml "" server_status ""]
            }
            $::_client message messagestore store $batch
            tacky author get -acc $acc -chat $room?join
            foreach k {lurker1 lurker2} {
                $::_client emit muc <Presence> -jid $room -nick $k -occupant {}
            }
            update
            set ops [q_ops $db {
                $::_client emit muc <Unavailable> -jid $room -nick lurker1 -reason "" -codes {} -occupant {}
                $::_client emit muc <Unavailable> -jid $room -nick lurker2 -reason "" -codes {} -occupant {}
            }]
            lappend sizes $ops
            lappend names [llength [dict keys [tacky author get -acc $acc -chat $room?join]]]
        }
        list $names [q_flat {*}$sizes]
    } -result {{7 7} flat}

# A row no <Inserted> told (a history transfer's) still keeps its sender
# when it goes; one the store dropped again lets it go.
test perf-q07-rows-stored-quietly-still-keep-their-sender \
    {an occupant leaving stays for rows a transfer stored, and goes when those rows went again} \
    {*}$q_author_common -body {
        set acc user@test.example.com
        set room room@muc.example.com
        set ms [list $::_client message messagestore]
        {*}$ms store [list [dict create timestamp 1000000 chat_jid $room?join \
            from_jid $room/talker from_resource "" body hi server_id s0 own_id "" raw_xml "" server_status ""]]
        tacky author get -acc $acc -chat $room?join
        foreach k {quiet gone other} {
            $::_client emit muc <Presence> -jid $room -nick $k -occupant {}
        }
        foreach {ts nick} {2000000 quiet 3000000 gone} {
            {*}$ms adoptAllTransferred [list [dict merge [::tacky_backup::EmptyRow] \
                [dict create timestamp $ts chat_jid $room?join from_jid $room/$nick \
                    body "from $nick" server_id s$ts origin_id o$ts encryption omemo]]] 777
        }
        # Another leave brings the set up to date first.
        $::_client emit muc <Unavailable> -jid $room -nick other -reason "" -codes {} -occupant {}
        [[$::_client store] db] eval {DELETE FROM chat_message WHERE server_id = 's3000000'}
        foreach k {quiet gone} {
            $::_client emit muc <Unavailable> -jid $room -nick $k -reason "" -codes {} -occupant {}
        }
        lsort [dict keys [tacky author get -acc $acc -chat $room?join]]
    } -result {room@muc.example.com/quiet room@muc.example.com/talker}

test perf-q07-many-rows-since-the-mark-read-the-chat-by-its-key \
    {authorsSince reads the rows since its mark while they are few, and the chat whole by its key (full 1) once more than AuthorsSinceMax rows of any chat came since; the senders are the same} \
    {*}$q_common -body {
        set room room@muc.example.com?join
        store store [list [q_msg chat_jid $room from_jid room@muc.example.com/a server_id a0 id a0]]
        set mark [dict get [store authorsSince $room ""] mark]
        set keep $::tacky_messagestore::AuthorsSinceMax
        set ::tacky_messagestore::AuthorsSinceMax 50
        try {
            store store [list [q_msg chat_jid $room from_jid room@muc.example.com/b \
                server_id b0 id b0 timestamp 2000000]]
            q_fill other@example.com 10
            set few [store authorsSince $room $mark]
            q_fill other@example.com 100 5000000000
            set many [store authorsSince $room $mark]
        } finally {
            set ::tacky_messagestore::AuthorsSinceMax $keep
        }
        list [dict get $few full] [lsort [dict get $few authors]] \
            [dict get $many full] [lsort [dict get $many authors]]
    } -result {0 room@muc.example.com/b 1 {room@muc.example.com/a room@muc.example.com/b}}

# The statements authorsSince runs, planned: no index (an id index would
# sort every row for the mark, the chat's key would read the chat) and no
# sort for an order, whatever statistics the store gathered (the
# DISTINCT over the new rows alone may sort them).
test perf-q07-the-incremental-read-walks-rowids-alone \
    {the mark and the rows since it are read by rowid, never through an index or a sort} \
    {*}$q_common -body {
        q_fill alice@example.com 50
        q_fill bob@example.com 50
        [q_db] eval ANALYZE
        set mark [dict get [store authorsSince alice@example.com ""] mark]
        foreach i {1 2 3} {
            store store [list [q_msg timestamp [expr {5000000000 + $i}] server_id new$i]]
        }
        [q_db] trace {apply {{sql} { lappend ::q_sqls $sql }}}
        set ::q_sqls {}
        try {
            set got [store authorsSince alice@example.com $mark]
        } finally {
            [q_db] trace {}
        }
        set plans {}
        foreach sql $::q_sqls {
            if {![string match -nocase "*SELECT*rowid*" $sql]} continue
            lappend plans [join [[q_db] eval "EXPLAIN QUERY PLAN $sql"] " "]
        }
        list [dict get $got full] [dict get $got authors] [llength $plans] \
            [lsearch -all -inline -regexp $plans {INDEX|TEMP B-TREE FOR ORDER}]
    } -result {0 alice@example.com/phone 3 {}}

# Leaving a room leaves no occupant to go: its kept senders go with our
# own leave and with the room's end, not with the involuntary <Left> muc
# tells every room on a fresh, non-resumed stream (each is joined again).
proc q07_written_after {how} {
    set acc user@test.example.com
    set room room@muc.example.com
    $::_client message messagestore store [list [dict create timestamp 1000000 chat_jid $room?join \
        from_jid $room/talker from_resource "" body hi server_id s0 own_id "" raw_xml "" server_status ""]]
    tacky author get -acc $acc -chat $room?join
    set v [$::_client author info vars Written]
    $::_client emit muc <Presence> -jid $room -nick lurker -occupant {}
    $::_client emit muc <Unavailable> -jid $room -nick lurker -reason "" -codes {} -occupant {}
    set kept [dict exists [set $v] $room?join]
    $::_client emit muc <Presence> -jid $room -nick lurker -occupant {}
    switch -- $how {
        involuntary { $::_client emit muc <Left> -jid $room -nick me -involuntary 1 -codes {} }
        own         { $::_client emit muc <Left> -jid $room -nick me -involuntary 0 -codes {} }
        destroyed   { $::_client emit muc <Destroyed> -jid $room -altRoom "" -reason "" }
    }
    set after [dict exists [set $v] $room?join]
    $::_client emit muc <Presence> -jid $room -nick lurker2 -occupant {}
    $::_client emit muc <Unavailable> -jid $room -nick lurker2 -reason "" -codes {} -occupant {}
    list $kept $after [dict exists [set $v] $room?join] \
        [lsort [dict keys [tacky author get -acc $acc -chat $room?join]]]
}

test perf-q07-an-involuntary-leave-keeps-the-kept-senders \
    {the senders kept for a room's leaves stay across an involuntary <Left> (a fresh stream's), so the rejoin's leaves read only the rows since} \
    {*}$q_author_common -body {
        q07_written_after involuntary
    } -result {1 1 1 room@muc.example.com/talker}

test perf-q07-our-own-leave-drops-the-kept-senders \
    {the senders kept for a room's leaves are dropped when we leave it ourselves, and read again after a new join} \
    {*}$q_author_common -body {
        q07_written_after own
    } -result {1 0 1 room@muc.example.com/talker}

test perf-q07-a-destroyed-room-drops-the-kept-senders \
    {the senders kept for a room's leaves are dropped when the room is destroyed} \
    {*}$q_author_common -body {
        q07_written_after destroyed
    } -result {1 0 1 room@muc.example.com/talker}

# authorsSince reads a chat's rows above its mark: a row that entered the
# chat by an UPDATE (a chat_jid, from_jid or kind set on an older row)
# would never be read. None may once the store is open: every literal
# `UPDATE chat_message` in the sources, its SET list checked. The scan sees
# literal statements only; the one exception, the one-time JID migration
# (storage MigrateJids: MergeAccounts and RekeyColumn), re-keys account_id,
# chat_jid and from_jid through SQL it builds, and runs as the store opens,
# before any author has a mark.
test perf-q07-no-update-moves-a-row-into-a-chat \
    {no literal UPDATE of chat_message in the sources sets a row's chat, sender, kind or account (the JID migration at open, built SQL, is not scanned)} \
    -body {
        set root [file normalize [file join [file dirname [info script]] .. .. tacky]]
        set files [list]
        set dirs [list $root]
        while {[llength $dirs]} {
            set dirs [lassign $dirs d]
            lappend dirs {*}[glob -nocomplain -type d -directory $d *]
            lappend files {*}[glob -nocomplain -type f -directory $d *.tcl]
        }
        set bad {}
        set seen 0
        foreach f $files {
            set fd [open $f]
            set text [read $fd]
            close $fd
            set upper [string toupper $text]
            foreach at [regexp -all -indices -inline \
                    {UPDATE\s+(?:OR\s+[A-Z]+\s+)?CHAT_MESSAGE\M} $upper] {
                set from [expr {[lindex $at 1] + 1}]
                set to [string first WHERE $upper $from]
                if {$to < 0} { set to [string length $upper] }
                set set [string range $text $from [expr {$to - 1}]]
                incr seen
                if {[regexp -nocase {\m(chat_jid|from_jid|kind|account_id)\s*=} $set]} {
                    lappend bad [file tail $f] [string trim $set]
                }
            }
        }
        list [expr {$seen > 10}] $bad
    } -result {1 {}}

# Q08: the media browser

test perf-q08-one-chats-media-reads-that-chat-alone \
    {a chat's media page and counts cost the same beside 3,000 media rows of another chat as beside 30} \
    {*}$q_common -body {
        set sizes {}
        foreach n {30 3000} {
            set mine m$n@example.com
            q_fill $mine 10 1000000000 media image
            store store [list [q_msg chat_jid $mine timestamp 5000000000 server_id $mine-v media "video link"]]
            q_fill o$n@example.com $n 1000000000 media image
            set page {}; set counts {}
            lappend sizes [q_ops [q_db] {
                set page [store mediaRows $mine "" 3]
                set older [store mediaRows $mine media 3 [dict get [lindex $page end] timestamp]]
                set counts [store mediaCounts $mine]
            }]
        }
        list [q_flat {*}$sizes] \
            [lmap r [concat $page $older] { expr {([dict get $r timestamp] - 1000000000) / 1000000}}] \
            $counts [dict get [store mediaCounts ""] image]
    } -result {flat {4000 9 8 7 6 5} {image 10 video 1 audio 0 file 0 webxdc 0 link 1 media 11} 3050}

test perf-q08-a-chats-media-page-stops-at-its-end \
    {a chat's media page walks chat_message_media from the bound and stops at the page's end} \
    {*}$q_common -body {
        q_fill m@example.com 3000 1000000000 media image
        set out {}
        foreach before {"" 2500000000} {
            lappend out [q_flat 0 [q_ops [q_db] { store mediaRows m@example.com "" 3 $before }]]
        }
        set out
    } -result {flat flat}

# Q09: loose captions (a media row stored after its caption)

test perf-q09-loose-captions-read-the-attach-to-index-not-the-chat \
    {looseCaptions costs the same in a chat of 3,000 rows as in one of 30, and answers the caption} \
    {*}$q_common -body {
        set sizes {}
        set got {}
        foreach n {30 3000} {
            set chat c$n@example.com
            q_fill $chat $n 1000000000
            store store [list [q_msg chat_jid $chat timestamp 9000000000 server_id $chat-cap \
                origin_id $chat-cap-o body "the caption" attach_to $chat-media]]
            lappend sizes [q_ops [q_db] {
                set got [lmap r [store looseCaptions $chat [list $chat-media $chat-none]] { dict get $r body }]
            }]
        }
        list [q_flat {*}$sizes] $got
    } -result {flat {{the caption}}}

# Q10: the ids a shown row goes by (its reactions)

test perf-q10-a-page-does-not-walk-the-chats-aliases \
    {a page costs the same beside 3,000 correction aliases in the chat as beside 30, and a reaction filed under a correction's id still shows} \
    {*}$q_common -body {
        set out {}
        set sizes {}
        foreach n {30 3000} {
            set chat a$n@example.com
            q_fill $chat 20
            set account [set [store info vars account]]
            # Aliases of other messages (corrections of rows no page shows),
            # and one of the newest row, under which a reaction is filed.
            [q_db] eval {
                WITH RECURSIVE k(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM k WHERE i + 1 < $n)
                INSERT INTO message_alias (account_id, chat_jid, alias_id, target_id)
                SELECT $account, $chat, 'fix' || i, 'gone' || i FROM k
            }
            store addAlias $chat corr $chat-s19
            store applyReaction $chat corr bob@example.com Bob 0 {+1} 2000000000
            set page {}
            lappend sizes [q_ops [q_db] { set page [store get latest $chat 20] }]
            set newest [lindex [dict get $page messages] end]
            lappend out [llength [dict get $page messages]] [dict get $newest reactions]
        }
        list {*}$out [q_flat {*}$sizes]
    } -result {20 {+1 {reactors Bob mine 0}} 20 {+1 {reactors Bob mine 0}} flat}

# The query plans (EXPLAIN QUERY PLAN's detail column, joined by " | ") of
# the statements $script runs on $db that read $table, in order: the SQL
# the methods run, as test_perf_u.tcl's u_plans takes it.
proc q_plans {db table script} {
    set ::q_sql {}
    $db trace {apply {{sql} { lappend ::q_sql $sql }}}
    try {
        uplevel 1 $script
    } finally {
        $db trace {}
    }
    set out {}
    foreach sql $::q_sql {
        if {![regexp "FROM $table\\M" $sql]} continue
        set plan {}
        $db eval "EXPLAIN QUERY PLAN $sql" r { lappend plan $r(detail) }
        lappend out [join $plan " | "]
    }
    return $out
}

test perf-q10-the-aliases-are-read-by-their-target \
    {a page's and aliasesOf's reads of a row's aliases are probes of message_alias_target, made again on a file without it} -body {
        set dir [file join [temporaryDirectory] perf-q10-[pid]]
        file delete -force $dir
        file mkdir $dir
        set path [file join $dir m.db]
        tacky_store create q_file -path $path
        [q_file db] eval {DROP INDEX IF EXISTS message_alias_target}
        q_file destroy
        tacky_store create q_file -path $path
        tacky_messagestore create store -store q_file -account [q_file account_id juliet@example.com]
        try {
            q_fill c@example.com 3
            store addAlias c@example.com corr c@example.com-s2
            store applyReaction c@example.com corr bob@example.com Bob 0 {+1} 2000000000
            set plans [q_plans [q_db] message_alias {
                store get latest c@example.com 3
                store aliasesOf c@example.com c@example.com-s2
            }]
        } finally {
            store destroy
            q_file destroy
            file delete -force $dir
        }
        list [expr {[llength $plans] >= 2}] [lsearch -all -inline -not -glob $plans \
            "*USING INDEX message_alias_target (account_id=? AND chat_jid=? AND target_id=?)*"]
    } -result {1 {}}

cleanupTests
