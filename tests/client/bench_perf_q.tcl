# Benchmarks of round Q of the performance audit (2026-11-22): the message
# store's reads (messagestore.tcl, author.tcl). tests/client/perfbench.tcl
# says how they run. Each case reads one account's store, a file on disk
# under a raw key (SQLCipher) as a real one is: a room of n rows (the
# chat read) among other chats' rows, filled in one statement. Sizes are
# the room's rows / the account's:
#
#   small 2,000 / 20,000   big 40,000 / 400,000   insane 400,000 / 1,000,000
#
# (the insane store takes some minutes to fill: 400,000 rows took 70-110 s)
#
# Every tenth row carries an image, every 4,001st is a call, ten rows of
# the account say `zebracorn`; the room's newest 50 rows are in a thread
# another client named (no root here), and 20 more threads are spread
# over it.
#
#   docker/run.sh bash -c 'cd /src/tests/client && PERF_SIZE=small tclsh9.0 bench_perf_q.tcl'
set here [file dirname [file normalize [info script]]]
if {[catch {package require tacky::xmpp::client}]} {
    set root [file dirname [file dirname $here]]
    lappend auto_path [file join $root tacky] \
        {*}[lsort [glob -nocomplain -type d [file join $root _build ext *]]] \
        [file join $root tests client] [file join $root tests driver]
    package require tacky::xmpp::client
}
source [file join $here perfbench.tcl]

namespace eval ::benchq {
    variable built ""
    variable path ""
    variable room room@muc.example.com
    variable chat room@muc.example.com?join
    variable accountOf {2000 20000 40000 400000 400000 1000000}

    proc say {args} { puts stderr "bench: [join $args]" }

    # The store for a room of $n rows (the account's size from accountOf),
    # built once per size in this interpreter.
    proc up {n} {
        variable built
        variable path
        variable chat
        variable room
        variable accountOf
        if {$built eq $n} return
        down
        # Bound as integers: a string binds as text, which every integer
        # compares below.
        set n [expr {int($n)}]
        set acct [expr {int([dict get $accountOf $n])}]
        set path /tmp/bench-perf-q-[pid]-[clock microseconds].aps
        tacky_store create ::benchq::st -path $path -rawkey [::tacky::crypto::random 32]
        set account [st account_id me@example.com]
        tacky_messagestore create ::benchq::qs -store ::benchq::st -account $account
        set db [st db]
        set rare [expr {max($acct / 10, 1)}]
        set t0 [clock milliseconds]
        $db transaction {
            $db eval {
                WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i + 1 < $acct)
                INSERT INTO chat_message (account_id, chat_jid, timestamp, from_jid, body,
                                          server_id, origin_id, id, thread, call, media)
                SELECT $account,
                       CASE WHEN i < $n THEN $chat ELSE 'c' || (i % 500) || '@example.com' END,
                       1000000000000 + i * 1000,
                       CASE WHEN i < $n THEN $room || '/nick' || (i % 50)
                            ELSE 'c' || (i % 500) || '@example.com' END,
                       'message ' || i || ' of the history'
                           || CASE WHEN i % $rare = 3 THEN ' zebracorn' ELSE '' END,
                       's' || i, 'o' || i, 'id' || i,
                       CASE WHEN i < $n AND i >= $n - 50 THEN 'foreign-thread'
                            WHEN i < $n AND i % 997 = 0 THEN 'tg' || (i % 20) ELSE '' END,
                       CASE WHEN i % 4001 = 5 THEN 'sid c' || i || ' state ended' ELSE '' END,
                       CASE WHEN i % 10 = 0 THEN 'image' ELSE '' END
                  FROM n
            }
        }
        say "store: room [$db onecolumn {SELECT COUNT(*) FROM chat_message
                WHERE account_id = $account AND chat_jid = $chat}] rows, account\
            [$db onecolumn {SELECT COUNT(*) FROM chat_message}] rows in\
            [expr {[clock milliseconds] - $t0}] ms"
        set built $n
    }
    proc down {} {
        variable built
        variable path
        catch {qs destroy}
        catch {st destroy}
        if {$path ne ""} { foreach f [glob -nocomplain $path*] { catch {file delete $f} } }
        set built ""
    }

    # The stamp of the room's row $i.
    proc ts {i} { expr {1000000000000 + $i * 1000} }

    # What tacky_author asks of its client, for one built over this store
    # outside a session: no occupants, no bus, no events.
    proc client {args} {
        switch -- [lindex $args 0] {
            message { return [qs {*}[lrange $args 2 end]] }
            muc - bus - emit { return {} }
            privateChat { return "" }
            cget { return me@example.com/res }
        }
        error "benchq client: $args"
    }
}

# Shared by every case.
proc reps {n} { set ::perf::reps [expr {$n <= 2000 ? 10 : 1}] }

set sizes {small 2000 big 40000 insane 400000}

# Q01
perf::case Q01 {a page of 50 rows in a thread with no root here -- N = rows in the room (account: 20k/400k/1M rows)} $sizes {
    benchq::up $n; reps $n
} {
    benchq::qs get latest $benchq::chat 50
}

# Q02
perf::case Q02 {a room's thread list (21 threads, one with no root) -- N = rows in the room (account: 20k/400k/1M rows)} $sizes {
    benchq::up $n; reps $n
} {
    benchq::qs threads $benchq::chat
}

# Q03
perf::case Q03 {a search of every chat for a word ten rows hold -- N = rows in the room (account: 20k/400k/1M rows)} $sizes {
    benchq::up $n; reps $n
} {
    benchq::qs search "" zebracorn
}

# Q04
perf::case Q04 {two call log pages and a call looked up in the room -- N = rows in the room (account: 20k/400k/1M rows)} $sizes {
    benchq::up $n; reps $n
} {
    set page [benchq::qs callRows 20]
    benchq::qs callRows 20 [dict get [lindex $page end] timestamp]
    benchq::qs callLogged $benchq::chat nosuch
}

# Q05
perf::case Q05 {get around the room's middle row -- N = rows in the room (account: 20k/400k/1M rows)} $sizes {
    benchq::up $n; reps $n
    set mid [expr {[benchq::ts [expr {$n / 2}]] + 300}]
} {
    benchq::qs get around $benchq::chat $mid 50
}

# Q07
perf::case Q07 {20 occupants seen only by presence leave the room -- N = rows in the room (account: 20k/400k/1M rows)} $sizes {
    benchq::up $n; reps $n
    tacky_author create ::benchq::author -client ::benchq::client
    benchq::author get -chat $benchq::chat
    set ::benchq::round 0
} {
    set r [incr ::benchq::round]
    for {set i 0} {$i < 20} {incr i} {
        benchq::author OnMucPresence -jid $benchq::room -nick lurker$r-$i -occupant {}
    }
    for {set i 0} {$i < 20} {incr i} {
        benchq::author OnMucUnavailable -jid $benchq::room -nick lurker$r-$i
    }
} {
    benchq::author destroy
}

# Q08
perf::case Q08 {the room's media page and its counts -- N = rows in the room (account: 20k/400k/1M rows)} $sizes {
    benchq::up $n; reps $n
} {
    benchq::qs mediaRows $benchq::chat "" 50
    benchq::qs mediaCounts $benchq::chat
}

# Q10: a page's reactions, each shown row's ids looked up among the
# room's correction aliases (message_alias): one alias per 20 rows of
# the room, as many corrections as a busy room holds, added once. A page
# from the room's middle with no thread row in it (rows 997k+10 to
# 997k+59), so Q01's cost is not in it.
perf::case Q10 {a page of 50 rows from the room's middle with their reactions (an alias per 20 rows) -- N = rows in the room (account: 20k/400k/1M rows)} $sizes {
    benchq::up $n; reps $n
    set db [benchq::st db]
    set account [benchq::st account_id me@example.com]
    set chat $benchq::chat
    set n [expr {int($n)}]
    $db eval {
        WITH RECURSIVE k(i) AS (SELECT 0 UNION ALL SELECT i + 20 FROM k WHERE i + 20 < $n)
        INSERT OR IGNORE INTO message_alias (account_id, chat_jid, alias_id, target_id)
        SELECT $account, $chat, 'e' || i, 's' || i FROM k
    }
    set before [benchq::ts [expr {997 * ($n / 2000) + 60}]]
} {
    benchq::qs get before $benchq::chat $before 50
}

benchq::down
