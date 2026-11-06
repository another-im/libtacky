# A benchmark, not a suite: the first open of a store written before every
# JID was prepared (tacky::core::storage MigrateJids, FillMessageIds), over
# a store of a real size. Named bench_*, so `run.tcl` never picks it up by
# itself:
#
#   docker/run.sh bash -c 'cd /src && tclsh9.0 tests/run.tcl -v bench_jid_migrate.tcl'
#
# The store is one account added as Ivan@Example.com with BENCH_CHATS (200)
# chats and BENCH_HISTORY (60000) message rows over them, none with an id
# yet (a file from before Message.id), every other chat spelt in capitals;
# one capitalised chat in BENCH_TWIN (20) also has rows under its prepared
# spelling, some the same message (a later copy of an origin-id) and some a
# different one at the same instant. Every per-chat table the migration
# rekeys holds rows of each chat: read points, archive marks, mutes,
# reactions, corrections, aliases, revisions, readers, the roster, PEP
# items, unreadable stamps, cleared rows, scheduled messages, OTR
# fingerprints, drafts and OMEMO devices.
#
# The open is timed (wall and CPU), and the procedures of the migration
# within it; a second open, with nothing left to do, is the baseline.
# `bench: ...` lines go to stderr; nothing about time is asserted
# (ROBOTS.md). BENCH_DUMP names a file the migrated rows are written to,
# every table in a fixed order without the random message ids, so two
# builds' results can be compared byte for byte.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require sqlite3

namespace eval ::bench::jm {
    proc env {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }
    proc say {args} { puts stderr "bench: [join $args]" }
    proc cpu {} {
        set f [open /proc/self/stat]
        set s [read $f]
        close $f
        set s [string range $s [expr {[string last ")" $s] + 2}] end]
        expr {([lindex $s 11] + [lindex $s 12]) * 10}
    }
    variable spent {}
    # The time spent in each of these procedures, summed over its calls.
    proc wrap {names} {
        foreach p $names {
            set c ::tacky::core::storage::$p
            if {[info commands $c] eq ""} continue
            rename $c ${c}__bench
            proc $c args [string map [list @O@ ${c}__bench @L@ $p] {
                set t0 [clock microseconds]
                try { uplevel 1 [list @O@ {*}$args] } finally {
                    set l @L@
                    if {$l eq "RekeyColumn"} { append l " " [lrange $args 1 2] }
                    dict incr ::bench::jm::spent $l [expr {[clock microseconds] - $t0}]
                }
            }]
        }
    }

    proc fixture {path} {
        set chats [env BENCH_CHATS 200]
        set history [env BENCH_HISTORY 60000]
        set twins [env BENCH_TWIN 20]
        set per [expr {$history / $chats}]
        tacky_store create ::bench_s -path $path
        ::bench_s destroy
        sqlite3 fdb $path
        fdb transaction {
            fdb eval {DELETE FROM app_state WHERE module = 'storage' AND key = 'jids_prepared'}
            fdb eval {INSERT INTO accounts (id, bare_jid, created_at) VALUES (1, 'Ivan@Example.com', 1)}
            set base 1700000000000000
            set ntwin 0
            for {set i 0} {$i < $chats} {incr i} {
                set chat [expr {$i % 2 ? "Chat$i@Example.com" : "chat$i@example.com"}]
                set low [string tolower $chat]
                for {set k 0} {$k < $per} {incr k} {
                    # Every tenth row a microsecond after its neighbour, as
                    # second-precision delays are bumped.
                    set ts [expr {$base + $k * 1000000 + ($k % 10 == 1 ? -999999 : 0)}]
                    set out [expr {$k % 3 == 0}]
                    set from [expr {$out ? "Ivan@Example.com" : $chat}]
                    set oid o-$i-$k
                    set sid [expr {$out ? "" : "s-$i-$k"}]
                    set own [expr {$out ? "own-$i-$k" : ""}]
                    set body "message $k of $chat, some words to index"
                    fdb eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, origin_id, server_id, own_id, from_jid, id)
                              VALUES (1, $chat, $ts, $body, $oid, $sid, $own, $from, '')}
                }
                if {$i % 2 && $ntwin < $twins} {
                    incr ntwin
                    # The prepared spelling's rows: a later copy of two
                    # messages, a different one at an instant of each.
                    foreach k {0 3} {
                        set ts [expr {$base + $k * 1000000 + 500}]
                        fdb eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, origin_id, from_jid, id)
                                  VALUES (1, $low, $ts, 'copy', 'o-' || $i || '-' || $k, $low, '')}
                    }
                    foreach k {1 2 4} {
                        set ts [expr {$base + $k * 1000000 + ($k % 10 == 1 ? -999999 : 0)}]
                        fdb eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, body, origin_id, from_jid, id)
                                  VALUES (1, $low, $ts, 'clash', 'x-' || $i || '-' || $k, $low, '')}
                    }
                    fdb eval {INSERT INTO chat_own_read (account_id, chat_jid, read_ts) VALUES (1, $low, 5)}
                    fdb eval {INSERT INTO chat_notify (account_id, chat_jid, muted) VALUES (1, $low, 0)}
                }
                set last [expr {$base + ($per - 1) * 1000000}]
                fdb eval {INSERT INTO chat_own_read (account_id, chat_jid, read_ts) VALUES (1, $chat, $last)}
                fdb eval {INSERT INTO chat_archive_mark (account_id, chat_jid, ts) VALUES (1, $chat, $last)}
                fdb eval {INSERT INTO chat_notify (account_id, chat_jid, muted) VALUES (1, $chat, 1)}
                for {set k 0} {$k < 5} {incr k} {
                    fdb eval {INSERT INTO message_reaction (account_id, chat_jid, target_id, sender_id, emojis, ts)
                              VALUES (1, $chat, 'o-' || $i || '-' || $k, $chat, 'x', $base)}
                    set ts [expr {$base + $k * 1000000}]
                    fdb eval {INSERT INTO message_archive (account_id, chat_jid, timestamp, archived_at, row)
                              VALUES (1, $chat, $ts - 7, 1, 'row')}
                }
                for {set k 0} {$k < 3} {incr k} {
                    set ts [expr {$base + $k * 1000000}]
                    fdb eval {INSERT INTO message_patch (account_id, chat_jid, target_id, kind, ts, patch)
                              VALUES (1, $chat, 'o-' || $i || '-' || $k, 'edit', $ts + 1, 'p')}
                    fdb eval {INSERT INTO message_revision (account_id, chat_jid, target_ts, ts, kind, body)
                              VALUES (1, $chat, $ts, $ts + 1, 'edit', 'r')}
                    fdb eval {INSERT INTO chat_unreadable_msg (account_id, chat_jid, timestamp, from_jid)
                              VALUES (1, $chat, $ts + 3, $chat)}
                }
                for {set k 0} {$k < 2} {incr k} {
                    fdb eval {INSERT INTO message_alias (account_id, chat_jid, alias_id, target_id)
                              VALUES (1, $chat, 'a-' || $i || '-' || $k, 'o-' || $i || '-' || $k)}
                    fdb eval {INSERT INTO chat_reader (account_id, chat_jid, reader, real_jid, read_ts)
                              VALUES (1, $chat, 'jid:Reader' || $k || '@Example.com', 'Reader' || $k || '@Example.com', $base)}
                }
                fdb eval {INSERT INTO roster (account_id, bare_jid, name, subscription, groups)
                          VALUES (1, $chat, 'Chat ' || $i, 'both', '')}
                fdb eval {INSERT INTO pep_items (account_id, publisher, node, item_id, payload, at)
                          VALUES (1, $chat, 'urn:xmpp:avatar:metadata', 'h' || $i, CAST('<x/>' AS BLOB), 1)}
                fdb eval {INSERT INTO otr_fingerprint (account_id, peer_bare, fingerprint, trust, first_seen_ts, last_seen_ts)
                          VALUES (1, $chat, 'f' || $i, 'unverified', 1, 1)}
                fdb eval {INSERT INTO scheduled_message (account_id, chat_jid, origin_id, at_us, msg, created)
                          VALUES (1, $chat, 'sch-' || $i, $base, '<message/>', 1)}
                foreach {key value} [list draft:$chat "1 draft" omemo.enabled.$chat 1] {
                    set v [encoding convertto utf-8 $value]
                    fdb eval {INSERT INTO module_state (account_id, module, key, value) VALUES (1, 'setting', $key, @v)}
                }
                foreach dev {7 8} {
                    fdb eval {INSERT INTO module_state (account_id, module, key, value)
                              VALUES (1, 'omemo', 'device/' || $chat || '/' || $dev, CAST('t' AS BLOB))}
                }
            }
        }
        set n [fdb onecolumn {SELECT count(*) FROM chat_message}]
        fdb close
        return $n
    }

    # Every table's rows, in a fixed order, the random message ids left out.
    proc dump {path out} {
        sqlite3 ddb $path -readonly 1
        set f [open $out w]
        foreach t [ddb eval {SELECT name FROM sqlite_master WHERE type = 'table'
                              AND name NOT LIKE 'chat_fts%' AND sql NOT LIKE 'CREATE VIRTUAL%' ORDER BY name}] {
            set cols [lmap c [ddb eval {SELECT name FROM pragma_table_info($t)}] {
                expr {$t eq "chat_message" && $c eq "id" ? "(id != '')" : "\"$c\""}
            }]
            set sel [join $cols ,]
            puts $f "== $t"
            set i 0
            ddb eval "SELECT $sel FROM \"$t\" ORDER BY [join [lmap c $cols {incr i}] ,]" r {
                puts $f [lmap c $r(*) { set r($c) }]
            }
        }
        close $f
        ddb close
    }
}

test bench-jid-migrate {the first open of an unprepared store of a real size, timed} -setup {
    set dir [file tempdir benchjm]
    set path [file join $dir Ivan@Example.com.aps]
} -cleanup {
    file delete -force $dir
} -body {
    set t0 [clock microseconds]
    set rows [::bench::jm::fixture $path]
    ::bench::jm::say "fixture: $rows message rows over [::bench::jm::env BENCH_CHATS 200] chats in\
        [expr {([clock microseconds] - $t0) / 1000}] ms"
    ::bench::jm::wrap {MigrateJids FillMessageIds MergeAccounts RekeyColumn MigrateModuleState FtsSecureDelete}
    set c0 [::bench::jm::cpu]
    set t0 [clock microseconds]
    tacky_store create ::bench_s -path $path
    set t1 [clock microseconds]
    set c1 [::bench::jm::cpu]
    ::bench_s destroy
    ::bench::jm::say [format "first open (migration) wall %8.1f ms  cpu %6d ms" [expr {($t1 - $t0) / 1000.0}] [expr {$c1 - $c0}]]
    dict for {p us} $::bench::jm::spent {
        ::bench::jm::say [format "  %-36s %8.1f ms" $p [expr {$us / 1000.0}]]
    }
    set t0 [clock microseconds]
    tacky_store create ::bench_s -path $path
    set t1 [clock microseconds]
    ::bench_s destroy
    ::bench::jm::say [format "second open (nothing to do) wall %8.1f ms" [expr {($t1 - $t0) / 1000.0}]]
    sqlite3 db $path
    set check [db eval {
        SELECT (SELECT count(*) FROM chat_message),
               (SELECT count(*) FROM chat_message WHERE id = '' AND kind = 'message'),
               (SELECT count(DISTINCT chat_jid) FROM chat_message),
               (SELECT count(*) FROM chat_message WHERE chat_jid GLOB '*[A-Z]*' OR from_jid GLOB '*[A-Z]*'),
               (SELECT count(*) FROM app_state WHERE module = 'storage' AND key = 'jids_prepared')
    }]
    db close
    ::bench::jm::say "after: rows, without an id, chats, capitalised, marked: $check"
    if {[::bench::jm::env BENCH_DUMP ""] ne ""} {
        ::bench::jm::dump $path $::env(BENCH_DUMP)
        ::bench::jm::say "rows written to $::env(BENCH_DUMP)"
    }
    lrange $check 1 end
} -result {0 200 0 1}
