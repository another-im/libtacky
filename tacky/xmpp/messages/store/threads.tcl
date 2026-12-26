# XEP-0201 threads as they are kept: which a chat has, their roots, titles and
# unread, and how far each was read by itself.

tacky::type tacky_messagestore_threads {
    store_part

    # The days a thread's `recent` count looks back over.
    typevariable RecentDays 30
    # The longest title `threads` gives, in characters.
    typevariable TitleMax 80

    # Whether any message of $jid is in a thread.
    method hasThreads {jid} {
        $db exists {SELECT 1 FROM chat_message
            WHERE account_id = $account AND chat_jid = $jid AND thread != ''}
    }

    # The chat's XEP-0201 threads, newest activity first: dicts {thread parent
    # count first_ts last_ts root_ts recent unread title}, root_ts "" when the
    # thread id names no stored message of the chat (message.tcl `threads`
    # adds the root row and the newest). The root is the message of this
    # chat whose stanza-id, origin-id or own id *is* the thread id: that is
    # how a thread opened from a message names it, and a
    # thread another client started under an id of its own simply has none.
    # With $general 1 also the messages in no thread, as the row of thread
    # "" (since 1.4.0, a threaded view's General). `recent` counts the rows
    # of the last RecentDays days; `unread` what unreadTally counts, past the
    # thread's own read point too (markThreadRead); `title` threadTitles'.
    # Each a query over the chat, not one per thread: a forum's threads run
    # to thousands. With $light 1 the aggregate alone, as
    # ThreadEntry makes it (the caller leaves title and unread out).
    method threads {jid {general 0} {light 0}} {
        set out {}
        set since [expr {[tacky::clock microseconds] - $RecentDays * 86400 * 1000000}]
        # The threads on their partial index (thread != ''); the rows in no
        # thread, when asked for, in a second walk, placed by their activity.
        set sql {SELECT m.thread AS thread, MIN(m.thread_parent) AS parent, COUNT(*) AS count,
                    MIN(m.timestamp) AS first_ts, MAX(m.timestamp) AS last_ts,
                    SUM(m.timestamp > $since) AS recent
               FROM chat_message m
              WHERE m.account_id = $account AND m.chat_jid = $jid AND m.kind = 'message' AND m.attached_ts = 0
                AND SCOPE}
        $db eval [string map {SCOPE {m.thread != '' GROUP BY m.thread ORDER BY MAX(m.timestamp) DESC}} $sql] r {
            lappend out [ThreadEntry [array get r]]
        }
        if {$general} {
            $db eval [string map {SCOPE {m.thread = ''}} $sql] r {
                if {!$r(count)} break
                set g [ThreadEntry [array get r]]
                set at 0
                while {$at < [llength $out] && [dict get [lindex $out $at] last_ts] > $r(last_ts)} { incr at }
                set out [linsert $out $at $g]
            }
        }
        if {$light || ![llength $out]} { return $out }
        set unread [$self threadUnread $jid $general]
        set titles [$self threadTitles $jid]
        # Each thread's root by threadRoot's lookups, not a subquery OR-ing
        # the three ids: that one walked the chat for every thread, to its
        # end for a thread with no root here.
        lmap g $out {
            set t [dict get $g thread]
            if {$t ne ""} { dict set g root_ts [$self threadRoot $jid $t] }
            dict set g unread [dict getdef $unread $t 0]
            if {$t ne ""} {
                dict set g title [$self ThreadTitle $jid $g $titles]
            }
            set g
        }
    }

    # A `threads` row from one aggregate's columns.
    proc ThreadEntry {cols} {
        set recent [dict get $cols recent]
        dict create thread [dict get $cols thread] parent [dict get $cols parent] \
            count [dict get $cols count] first_ts [dict get $cols first_ts] \
            last_ts [dict get $cols last_ts] root_ts "" \
            recent [expr {$recent eq "" ? 0 : $recent}] unread 0 title ""
    }

    # thread -> its unread count, for the threads of $jid with any: unreadTally's
    # rows by thread, the threads' on their partial index (a room's
    # unread rows in no thread are not walked for them), and with $general
    # also "" for the rows in no thread.
    method threadUnread {jid {general 0}} {
        set out {}
        set mark [dict get [$ms ownRead $jid] read_ts]
        set sql [Sql {
            SELECT m.thread AS thread, COUNT(*) AS n FROM chat_message m HINT
            WHERE m.account_id=$account AND m.chat_jid=$jid AND UNREAD(m) AND m.timestamp > $mark
              AND THREAD_READ(m) AND SCOPE}]
        Hinted eval $db [string map {HINT {INDEXED BY chat_message_thread}
                SCOPE {m.thread != '' GROUP BY m.thread}} $sql] r {
            dict set out $r(thread) $r(n)
        }
        if {$general} {
            set n [lindex [$db eval [string map {HINT {} SCOPE {m.thread = ''}} $sql]] 1]
            if {$n ne "" && $n > 0} { dict set out "" $n }
        }
        return $out
    }

    # Since 1.4.0: the thread $thread of $jid ("" the rows in no thread)
    # read up to $ts, here only. Forward-only; 1 when it moved.
    method markThreadRead {jid thread ts} {
        if {![string is entier -strict $ts] || $ts <= 0} { return 0 }
        set ts [Int $ts]
        set key "$jid\n$thread"
        set prev [One $db {SELECT CAST(CAST(value AS TEXT) AS INTEGER) FROM module_state
            WHERE account_id=$account AND module='thread_read' AND key=$key}]
        if {$prev ne "" && $ts <= $prev} { return 0 }
        set value [encoding convertto utf-8 $ts]
        $db eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value)
            VALUES ($account, 'thread_read', $key, @value)}
        return 1
    }

    # The newest stamp up to which nothing of $jid is unread, every thread's
    # own read point taken into account: just below the oldest row still
    # unread past the chat's watermark, or the chat's newest row when none
    # is; "" when that is no further than the watermark. Where a thread's
    # read lets the chat's watermark go (message.tcl mark_own_read -thread).
    method threadSafeRead {jid} {
        set mark [dict get [$ms ownRead $jid] read_ts]
        set oldest [One $db {
            SELECT MIN(timestamp) FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND UNREAD
              AND timestamp > $mark AND THREAD_READ}]
        set safe [if {$oldest eq ""} {
            $ms maxTimestamp $jid
        } else {
            One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
                AND chat_jid=$jid AND kind='message' AND timestamp < $oldest}
        }]
        expr {$safe ne "" && $safe > $mark ? $safe : ""}
    }

    # Since 1.4.0: a <subject/> a message of the thread carried, at $ts:
    # the thread's title unless a newer one is kept. 1 when it changed.
    method setThreadTitle {jid thread ts title} {
        if {$thread eq ""} { return 0 }
        set title [string trim $title]
        set key "$jid\n$thread"
        set have [One $db {SELECT value FROM module_state
            WHERE account_id=$account AND module='thread_title' AND key=$key}]
        if {$have ne "" && ![catch {lassign [encoding convertfrom utf-8 $have] haveTs haveTitle}]
                && [string is entier -strict $haveTs]
                && ($haveTs > $ts || ($haveTs == $ts && $haveTitle eq $title))} {
            return 0
        }
        set value [encoding convertto utf-8 [list [Int $ts] $title]]
        $db eval {INSERT OR REPLACE INTO module_state(account_id, module, key, value)
            VALUES ($account, 'thread_title', $key, @value)}
        return 1
    }

    # thread -> {subject text, oldest text} of $jid's threads: the newest
    # <subject/> kept for each (setThreadTitle) and the body of each one's
    # oldest message with words (SQLite's bare column beside MIN: the
    # row of the minimum).
    method threadTitles {jid} {
        set out {}
        set lo "$jid\n"
        set hi "$jid\x0b"
        $db eval {SELECT key, value FROM module_state WHERE account_id=$account
                AND module='thread_title' AND key >= $lo AND key < $hi} {
            if {[catch {lindex [encoding convertfrom utf-8 $value] 1} title]} continue
            dict set out [string range $key [string length $lo] end] subject $title
        }
        $db eval {SELECT thread, MIN(timestamp) AS ts, body FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0
              AND thread != '' AND retracted=0 AND unreadable='' AND body != ''
            GROUP BY thread} {
            dict set out $thread first $body
        }
        return $out
    }

    # One thread's title: its subject, else its root's words, else its
    # oldest message's (threadTitles), one line of at most TitleMax.
    method ThreadTitle {jid row titles} {
        set t [dict get $row thread]
        set have [dict getdef $titles $t {}]
        if {[dict getdef $have subject ""] ne ""} {
            return [TitleLine [dict get $have subject]]
        }
        set rootTs [dict get $row root_ts]
        if {$rootTs ne ""} {
            set body [One $db {SELECT body FROM chat_message WHERE account_id=$account
                AND chat_jid=$jid AND timestamp=$rootTs AND retracted=0 AND unreadable=''}]
            if {[TitleLine $body] ne ""} { return [TitleLine $body] }
        }
        TitleLine [dict getdef $have first ""]
    }

    # The first line of $text with words that is no quote ("> "), its
    # spaces folded, cut to TitleMax characters with an ellipsis.
    proc TitleLine {text} {
        foreach line [split $text \n] {
            set line [string trim [regsub -all {\s+} $line " "]]
            if {$line eq "" || [string index $line 0] eq ">"} continue
            if {[string length $line] > $TitleMax} {
                set line "[string trimright [string range $line 0 [expr {$TitleMax - 2}]]]\u2026"
            }
            return $line
        }
        return ""
    }

    # The timestamp of the message the thread `thread` of the chat was
    # opened from (the root `threads` names), or "" when the chat holds none:
    # the oldest message carrying the id as its stanza-id, origin-id or own
    # id. Each id looked up by its partial index (DirectTargetTs says why;
    # +timestamp, else MIN walks the chat in stamp order), the oldest of
    # the three: a statement OR-ing them, ordered by the stamp, walked the
    # chat's rows until it met a root -- all of them for a thread with
    # none, which every thread a foreign client names by an id of its own
    # is, once per threaded row of every page read (RowToDictFull).
    method threadRoot {jid thread} {
        if {$thread eq ""} { return "" }
        One $db {SELECT MIN(t) FROM (
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id = $account AND chat_jid = $jid AND kind = 'message'
                  AND server_id != '' AND server_id = $thread
            UNION ALL
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id = $account AND chat_jid = $jid AND kind = 'message'
                  AND origin_id != '' AND origin_id = $thread
            UNION ALL
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id = $account AND chat_jid = $jid AND kind = 'message'
                  AND own_id != '' AND own_id=+$thread)}
    }
}
namespace eval ::tacky_messagestore_threads { namespace path [list ::tacky_messagestore {*}[namespace path]] }
