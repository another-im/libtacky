# A page of a chat: before, after or around a stamp, the latest, the newest,
# or by stamps; as {messages bounded}, `bounded` 1 where a hole cut it short.

tacky::type tacky_messagestore_paging {
    store_part

    # The page of $limit messages next below the cursor (above it, After),
    # cut at the nearest hole on that side: {rows bounded}, bounded 1 when
    # there is such a hole and the page is short of its limit.
    proc PageBefore {db account jid cursor limit scope} {
        if {[llength $scope]} { set thread [lindex $scope 0] }
        set hole [One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' AND timestamp < $cursor}]
        set from [if {$hole eq ""} {string cat $::tacky_messagestore::MIN_TS} else {string cat $hole}]
        set rows [lreverse [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0
              AND timestamp < $cursor AND timestamp > $from AND IN_SCOPE
            ORDER BY timestamp DESC LIMIT $limit}]]
        list $rows [expr {$hole ne "" && [llength $rows] < $limit}]
    }
    proc PageAfter {db account jid cursor limit scope} {
        if {[llength $scope]} { set thread [lindex $scope 0] }
        set hole [One $db {SELECT MIN(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' AND timestamp > $cursor}]
        set to [if {$hole eq ""} {string cat $::tacky_messagestore::MAX_TS} else {string cat $hole}]
        set rows [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0
              AND timestamp > $cursor AND timestamp < $to AND IN_SCOPE
            ORDER BY timestamp ASC LIMIT $limit}]
        list $rows [expr {$hole ne "" && [llength $rows] < $limit}]
    }

    # Messages older than cursor, truncated at the nearest older hole.
    # {messages $list bounded $b}: bounded=1 iff a hole exists older than the
    # cursor and the limit was not satisfied (fall through to MAM).
    method "get before" {jid cursor {limit 50} args} {
        $self Page [PageBefore $db $account $jid [Int $cursor] [Int $limit] [ThreadScope {*}$args]]
    }

    # Symmetric to `get before`.
    method "get after" {jid cursor {limit 50} args} {
        $self Page [PageAfter $db $account $jid [Int $cursor] [Int $limit] [ThreadScope {*}$args]]
    }

    # Most recent messages, never spanning a hole between clusters. A hole newer
    # than every message does not truncate but flips bounded=1.
    method "get latest" {jid {limit 50} args} {
        set limit [Int $limit]
        set scope [ThreadScope {*}$args]
        if {[llength $scope]} { set thread [lindex $scope 0] }
        set latest [One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND IN_SCOPE}]
        if {$latest eq ""} { return [dict create messages {} bounded 0] }
        # The truncating hole is the newest one strictly older than the newest
        # message; a hole newer than every message separates no clusters.
        set trunc [One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' AND timestamp < $latest}]
        set anyHole [Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole'}]
        if {$trunc eq ""} { set trunc $::tacky_messagestore::MIN_TS }
        set rows [lreverse [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND timestamp > $trunc
              AND IN_SCOPE
            ORDER BY timestamp DESC LIMIT $limit}]]
        $self Page [list $rows [expr {$anyHole && [llength $rows] < $limit ? 1 : 0}]]
    }

    # The newest $limit messages whatever holes lie among or below them:
    # the page a chat draws while a catch-up covers it, whose run reads the
    # archive behind every hole it placed and sweeps them in order (the
    # host hears <CatchupDone> and reads the page again). bounded=1 iff a
    # hole stands below the newest row: a gap may sit among the rows or
    # under them. Not for a chat no run covers: there `get latest` ends the
    # page at the hole, and the page back fills it from the archive.
    method "get newest" {jid {limit 50} args} {
        set limit [Int $limit]
        set scope [ThreadScope {*}$args]
        if {[llength $scope]} { set thread [lindex $scope 0] }
        set rows [lreverse [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$jid AND kind='message' AND attached_ts=0
              AND IN_SCOPE
            ORDER BY timestamp DESC LIMIT $limit}]]
        if {![llength $rows]} { return [dict create messages {} bounded 0] }
        set latest [dict get [lindex $rows end] timestamp]
        set holed [Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='hole' AND timestamp < $latest LIMIT 1}]
        $self Page [list $rows [expr {$holed ? 1 : 0}]]
    }

    # {rows bounded} -> {messages $dicts bounded $b}.
    method Page {page} {
        lassign $page rows bounded
        dict create messages [$ms Dressed $rows] \
            bounded [expr {$bounded ? 1 : 0}]
    }

    # Context around the message nearest to timestamp: limit/2 either side,
    # each side truncated at the nearest hole.
    method "get around" {jid timestamp limit args} {
        set ts [Int $timestamp]
        set scope [ThreadScope {*}$args]
        if {[llength $scope]} { set thread [lindex $scope 0] }
        # The nearest is the newest row at or below the stamp or the oldest
        # above it: two probes down and up the chat's key from there. Asked
        # in one statement ordered by the distance, every row of the chat
        # was read and sorted. Of two equally near the older wins, as it
        # did there (the sort kept the first it read, the chat's oldest).
        set below [One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND IN_SCOPE
            AND timestamp <= $ts ORDER BY timestamp DESC LIMIT 1}]
        set above [One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND IN_SCOPE
            AND timestamp > $ts ORDER BY timestamp ASC LIMIT 1}]
        if {$below eq "" || ($above ne "" && $above - $ts < $ts - $below)} {
            set anchor $above
        } else {
            set anchor $below
        }
        if {$anchor eq ""} {
            return [dict create messages {} anchor "" bounded_before 0 bounded_after 0]
        }
        set half [expr {[Int $limit] / 2}]
        lassign [PageBefore $db $account $jid $anchor $half $scope] before boundedBefore
        lassign [PageAfter $db $account $jid $anchor $half $scope] after boundedAfter
        set target [Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
            AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND timestamp=$anchor}]
        dict create \
            messages [$ms Dressed [list {*}$before {*}$target {*}$after]] \
            anchor $anchor \
            bounded_before [expr {$boundedBefore ? 1 : 0}] \
            bounded_after  [expr {$boundedAfter ? 1 : 0}]
    }

    # Fetch rows by exact timestamps.
    method "get ids" {jid timestamps} {
        if {![llength $timestamps]} { return {} }
        set rows {}
        foreach t $timestamps {
            set ts [Int $t]
            lappend rows {*}[Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
                    AND chat_jid=$jid AND kind='message' AND attached_ts=0 AND timestamp=$ts}]
        }
        $ms Dressed $rows
    }
}
namespace eval ::tacky_messagestore_paging { namespace path [list ::tacky_messagestore {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_messagestore {
    # Every page call takes `?-thread $scope?`, the XEP-0201 scope: absent
    # pages every row of the chat, threads inline; "" the chat's timeline
    # alone; an id one thread. Holes bound a page whatever the scope. The
    # page procs take the scope as a variable name: unset is no scope (the
    # statement's `$thread IS NULL`), set is the timeline or one thread.
    proc ThreadScope {args} {
        if {[dict exists $args -thread]} {list [dict get $args -thread]}
    }
}
