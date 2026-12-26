package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

# The store under test writes to an ephemeral tacky-storage store, as
# a client's would; assertions read back through the store's own methods.
set ms_common {
    -setup {
        tacky_store create ms_store
        tacky_messagestore create store -store ms_store \
            -account [ms_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        ms_store destroy
    }
}

# Helper: build a message dict with defaults
proc ms_msg {args} {
    set defaults {
        timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml ""
    }
    return [dict merge $defaults $args]
}

# Helper: store a batch of messages
proc ms_batch {messages {jid alice@example.com}} {
    store store $messages
}

# Helper: store a pending outgoing message
proc ms_pending {msg} {
    store store [list $msg]
}

# Helper: count stored rows of a given kind
proc ms_count {{kind message} {jid alice@example.com}} {
    store count $jid $kind
}

# Helpers: unwrap {messages ... bounded ...} dict from get
proc ms_msgs {result} { dict get $result messages }
proc ms_bounded {result} { dict get $result bounded }

# Helper: search and return just the matching timestamps
proc ms_search_ts {jid query args} {
    lmap m [store search $jid $query {*}$args] {dict get $m timestamp}
}

# Helper: search and return {timestamp chat_jid} pairs, for the unscoped
# search where a timestamp alone doesn't identify a hit
proc ms_search_pairs {query args} {
    lmap m [store search "" $query {*}$args] {
        list [dict get $m timestamp] [dict get $m chat_jid]
    }
}

# =============================================================================
# Store: basic
# =============================================================================

test messagestore-basic-store-and-get {store a batch, get it back in chronological order} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body first] \
            [ms_msg timestamp 200 body second] \
            [ms_msg timestamp 300 body third]]
        set msgs [ms_msgs [store get latest alice@example.com]]
        list [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body] \
             [dict get [lindex $msgs 2] content body]
    } -result {first second third}

test messagestore-numeric-body-reads-back {a row whose body or caption reads as a number reads back as its text (NaN threw)} \
    {*}$ms_common -body {
        set ts 1000000
        set bodies {0x10 1e5 0b101 0o7 007 NaN 1.50 { 42 } 0xb0fe05a77cd019554564bb6fff3b3c90d7370ea3}
        ms_batch [lmap b $bodies { ms_msg timestamp [incr ts] body $b }]
        set url https://files.example.com/cat.png
        ms_batch [list [ms_msg timestamp [incr ts] body NaN \
            attachments [list [dict create url $url type image name 007 size 12 mime image/png]]]]
        set rows [dict get [store get latest alice@example.com] messages]
        list [lmap m [lrange $rows 0 end-1] { dict get $m content body }] \
            [dict get [lindex $rows end] content caption]
    } -result {{0x10 1e5 0b101 0o7 007 NaN 1.50 { 42 } 0xb0fe05a77cd019554564bb6fff3b3c90d7370ea3} NaN}

test messagestore-basic-timestamp-bump {identical timestamps are bumped +1 preserving insertion order} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 100 body b] \
            [ms_msg timestamp 100 body c]]
        set msgs [ms_msgs [store get latest alice@example.com]]
        list [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body] \
             [dict get [lindex $msgs 2] content body]
    } -result {a b c}

test messagestore-batch-empty-noop {empty batch is a no-op} \
    {*}$ms_common \
    -body {
        store store {}
        store count
    } -result {0}

test messagestore-batch-out-of-order-timestamps {batch with non-chronological timestamps preserves caller order} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 300 body c] \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b]]
        set msgs [ms_msgs [store get latest alice@example.com]]
        list [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body] \
             [dict get [lindex $msgs 2] content body]
    } -result {c a b}

test messagestore-batch-bumped-ts-covered {bumped timestamps all retrievable} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 100 body b] \
            [ms_msg timestamp 100 body c]]
        set msgs [ms_msgs [store get after alice@example.com 100]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body]
    } -result {2 b c}

test messagestore-multi-chat-isolation {get only returns messages for requested chat} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 chat_jid alice@example.com body alice-msg]]
        ms_batch [list \
            [ms_msg timestamp 200 chat_jid bob@example.com body bob-msg]] bob@example.com
        llength [ms_msgs [store get latest alice@example.com]]
    } -result {1}

# =============================================================================
# Store: dedup
# =============================================================================

test messagestore-dedup-server-id {duplicate server_id is not inserted twice} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id sid1 body first]]
        ms_batch [list \
            [ms_msg timestamp 200 server_id sid1 body duplicate]]
        llength [ms_msgs [store get latest alice@example.com]]
    } -result {1}

test messagestore-dedup-own-id {duplicate own_id is not inserted twice} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 own_id oid1 body first]]
        ms_batch [list \
            [ms_msg timestamp 200 own_id oid1 body duplicate]]
        llength [ms_msgs [store get latest alice@example.com]]
    } -result {1}

test messagestore-dedup-both-ids-match-server {both IDs set, dedup fires on server_id match} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id sid1 own_id oid1 body first]]
        ms_batch [list \
            [ms_msg timestamp 200 server_id sid1 own_id oid_other body dup]]
        llength [ms_msgs [store get latest alice@example.com]]
    } -result {1}

test messagestore-dedup-both-ids-match-own {both IDs set, dedup fires on own_id match} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id sid1 own_id oid1 body first]]
        ms_batch [list \
            [ms_msg timestamp 200 server_id sid_other own_id oid1 body dup]]
        llength [ms_msgs [store get latest alice@example.com]]
    } -result {1}

# Both copies reach store as 'new': Classify reconciled them before either
# was written, so store's own check is the only thing between them.
test messagestore-dedup-server-id-same-batch {duplicate server_id within one batch is not inserted twice} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id sid1 body first] \
            [ms_msg timestamp 200 server_id sid1 body duplicate]]
        llength [ms_msgs [store get latest alice@example.com]]
    } -result {1}

test messagestore-dedup-content-same-batch {content dedup within batch when IDs empty} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id "" own_id "" body hello] \
            [ms_msg timestamp 100 server_id "" own_id "" body hello]]
        llength [ms_msgs [store get latest alice@example.com]]
    } -result {1}

test messagestore-dedup-content-across-batches {content dedup across batches when IDs empty} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body hello] \
            [ms_msg timestamp 200 body world]]
        ms_batch [list \
            [ms_msg timestamp 100 body hello] \
            [ms_msg timestamp 200 body world]]
        ms_count
    } -result {2}

test messagestore-dedup-content-different-body-not-deduped {same timestamp different body not falsely deduped} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body hello]]
        ms_batch [list \
            [ms_msg timestamp 100 body goodbye]]
        ms_count
    } -result {2}

test messagestore-dedup-content-different-from-not-deduped {same timestamp+body different sender not falsely deduped} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 from_jid alice@example.com/phone body hello]]
        ms_batch [list \
            [ms_msg timestamp 100 from_jid bob@example.com/phone body hello]]
        ms_count
    } -result {2}

# Interop C19: two direct MUC invitations with the same body in one second,
# each with its own @id and no stanza-id, are two messages. The content
# fallback is for a stanza without ids; two that name different ids are two.
test messagestore-dedup-content-different-ids-not-deduped {same second, sender and body but different origin-ids (or @ids) are two messages; an id-less copy of either is still the same} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 1000100 from_jid alice@example.com from_resource phone origin_id inv-a body "join us"]]
        ms_batch [list \
            [ms_msg timestamp 1000200 from_jid alice@example.com from_resource phone origin_id inv-b body "join us"]]
        set two [ms_count]
        ms_batch [list \
            [ms_msg timestamp 1000300 from_jid alice@example.com from_resource phone body "join us"]]
        list $two [ms_count]
    } -result {2 2}

# Interop #24 C19.1: two copies of one id-less stanza 15 ms apart, across a
# second's edge, are one row; the window is a second either side of the
# stamp, not the calendar second. A copy more than a second away is another.
test messagestore-dedup-content-across-a-second-edge {two id-less copies 15 ms apart across a second's edge are one row; one more than a second later is another} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 1999990 from_jid alice@example.com from_resource phone body "join us"]]
        ms_batch [list \
            [ms_msg timestamp 2000005 from_jid alice@example.com from_resource phone body "join us"]]
        set one [ms_count]
        ms_batch [list \
            [ms_msg timestamp 3100000 from_jid alice@example.com from_resource phone body "join us"]]
        list $one [ms_count]
    } -result {1 2}

test messagestore-dedup-content-same-id-other-field-is-deduped {a copy whose origin-id is the stored row's @id (wire_id) is the same message by content} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 1000100 from_jid alice@example.com from_resource phone origin_id o-1 wire_id w-1 body hi]]
        ms_batch [list \
            [ms_msg timestamp 1000200 from_jid alice@example.com from_resource laptop origin_id w-1 body hi]]
        ms_count
    } -result {1}

# XEP-0359 origin-id (or the stanza's @id) from the same full sender: a
# XEP-0198 replay from a server that adds no stanza-id arrives seconds later,
# past the content check's one second.
test messagestore-dedup-origin-id {same origin_id from the same sender, seconds apart, is stored once} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 1000000 from_jid alice@example.com from_resource phone origin_id o1 body hello]]
        ms_batch [list \
            [ms_msg timestamp 4000000 from_jid alice@example.com from_resource phone origin_id o1 body hello]]
        ms_count
    } -result {1}

test messagestore-dedup-origin-id-other-sender {the same origin_id from another resource with another body is another message} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 1000000 from_jid alice@example.com from_resource phone origin_id 1 body hello]]
        ms_batch [list \
            [ms_msg timestamp 4000000 from_jid alice@example.com from_resource laptop origin_id 1 body goodbye]]
        ms_count
    } -result {2}

# A send replayed on a fresh session comes from that session's resource,
# which a server may pick anew at every bind (MongooseIM's Bind 2).
test messagestore-dedup-origin-id-replay-from-a-new-resource {in a 1:1, the same origin_id and body from another resource of the sender is stored once} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 1000000 from_jid alice@example.com from_resource tacky/abc origin_id o9 body hello]]
        ms_batch [list \
            [ms_msg timestamp 4000000 from_jid alice@example.com from_resource tacky/def origin_id o9 body hello]]
        ms_count
    } -result {1}

test messagestore-dedup-origin-id-room-occupants {in a room, the same origin_id and body from two nicks is two messages} \
    {*}$ms_common \
    -body {
        set room room@conference.example.com?join
        ms_batch [list \
            [ms_msg timestamp 1000000 chat_jid $room from_jid room@conference.example.com from_resource nurse origin_id 1 body hello]]
        ms_batch [list \
            [ms_msg timestamp 4000000 chat_jid $room from_jid room@conference.example.com from_resource romeo origin_id 1 body hello]]
        ms_count message $room
    } -result {2}

test messagestore-dedup-origin-id-miss-keeps-content-check {an origin_id that matches nothing still gets the content check} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 1000000 from_jid alice@example.com body hello]]
        ms_batch [list \
            [ms_msg timestamp 1000005 from_jid alice@example.com origin_id o2 body hello]]
        ms_count
    } -result {1}

test messagestore-dedup-isolation-across-chats {same own_id in different chats stored independently} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 chat_jid alice@example.com own_id oid1 body hi]]
        ms_batch [list \
            [ms_msg timestamp 100 chat_jid bob@example.com own_id oid1 body hi]] bob@example.com
        set a [llength [ms_msgs [store get latest alice@example.com]]]
        set b [llength [ms_msgs [store get latest bob@example.com]]]
        list $a $b
    } -result {1 1}

# =============================================================================
# Get: basic
# =============================================================================

test messagestore-get-empty-chat {get on a jid with no messages returns empty list} \
    {*}$ms_common \
    -body {
        ms_msgs [store get latest nobody@example.com]
    } -result {}

test messagestore-get-before {get before returns messages older than cursor} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 300 body c]]
        set msgs [ms_msgs [store get before alice@example.com 300]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body]
    } -result {2 a b}

test messagestore-get-after {get after returns messages newer than cursor, ascending} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 300 body c]]
        set msgs [ms_msgs [store get after alice@example.com 100]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body]
    } -result {2 b c}

test messagestore-get-latest-multiple-batches {get latest spans multiple batches when no hole separates them} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b]]
        ms_batch [list \
            [ms_msg timestamp 500 body c] \
            [ms_msg timestamp 600 body d]]
        set msgs [ms_msgs [store get latest alice@example.com]]
        set bodies {}
        foreach m $msgs { lappend bodies [dict get $m content body] }
        list [llength $msgs] $bodies
    } -result {4 {a b c d}}

test messagestore-get-before-at-first-ts {get before at oldest timestamp returns empty} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 300 body c]]
        ms_msgs [store get before alice@example.com 100]
    } -result {}

test messagestore-get-after-at-last-ts {get after at newest timestamp returns empty} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 300 body c]]
        ms_msgs [store get after alice@example.com 300]
    } -result {}

# =============================================================================
# Get: limit
# =============================================================================

test messagestore-get-latest-with-limit {get latest caps result count at -limit} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 300 body c]]
        set msgs [ms_msgs [store get latest alice@example.com 2]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body]
    } -result {2 b c}

test messagestore-get-before-with-limit {get before with -limit returns correct slice} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 300 body c] \
            [ms_msg timestamp 400 body d]]
        set msgs [ms_msgs [store get before alice@example.com 400 2]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body]
    } -result {2 b c}

test messagestore-get-after-with-limit {get after with -limit returns correct slice} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 300 body c]]
        set msgs [ms_msgs [store get after alice@example.com 100 1]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body]
    } -result {1 b}

test messagestore-get-limit-exceeds-available {-limit larger than message count returns all} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 300 body c]]
        llength [ms_msgs [store get latest alice@example.com 1000]]
    } -result {3}

# =============================================================================
# Pending outgoings (server_id='', server_status='pending')
# =============================================================================

test messagestore-pending-stored {pending outgoing is stored and visible in get latest} \
    {*}$ms_common \
    -body {
        ms_pending [ms_msg timestamp 100 body sent own_id oid1 server_status pending]
        set msgs [ms_msgs [store get latest alice@example.com]]
        list [llength $msgs] [dict get [lindex $msgs 0] content body]
    } -result {1 sent}

test messagestore-pending-only {get latest returns pendings when only pendings exist} \
    {*}$ms_common \
    -body {
        ms_pending [ms_msg timestamp 100 body x own_id oid1 server_status pending]
        ms_pending [ms_msg timestamp 200 body y own_id oid2 server_status pending]
        set msgs [ms_msgs [store get latest alice@example.com]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body]
    } -result {2 x y}

test messagestore-pending-mixed-with-real {get latest returns pendings interleaved with real} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 300 server_id s3 body c]]
        ms_pending [ms_msg timestamp 200 body b own_id oid1 server_status pending]
        set msgs [ms_msgs [store get latest alice@example.com]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body] \
             [dict get [lindex $msgs 2] content body]
    } -result {3 a b c}

test messagestore-pending-visible-in-get {pending and real rows both appear} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body real]]
        ms_batch [list \
            [ms_msg timestamp 200 own_id oid1 body pending server_status pending]]
        set msgs [ms_msgs [store get latest alice@example.com]]
        set bodies {}
        foreach m $msgs { lappend bodies [dict get $m content body] }
        set bodies
    } -result {real pending}

test messagestore-get-before-includes-pending {get before includes pendings older than cursor} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 300 server_id s3 body c] \
            [ms_msg timestamp 500 server_id s5 body e]]
        ms_pending [ms_msg timestamp 200 body b own_id oid1 server_status pending]
        set msgs [ms_msgs [store get before alice@example.com 500]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body] \
             [dict get [lindex $msgs 2] content body]
    } -result {3 a b c}

test messagestore-get-after-includes-pending {get after includes pendings newer than cursor} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 300 server_id s3 body c] \
            [ms_msg timestamp 500 server_id s5 body e]]
        ms_pending [ms_msg timestamp 400 body d own_id oid1 server_status pending]
        set msgs [ms_msgs [store get after alice@example.com 100]]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body] \
             [dict get [lindex $msgs 2] content body]
    } -result {3 c d e}

test messagestore-get-around-includes-pending {get around includes nearby pendings} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 400 body d] \
            [ms_msg timestamp 500 body e]]
        ms_pending [ms_msg timestamp 300 body c own_id oid1 server_status pending]
        set result [store get around alice@example.com 300 10]
        set msgs [dict get $result messages]
        set bodies {}
        foreach m $msgs { lappend bodies [dict get $m content body] }
        set bodies
    } -result {a b c d e}

test messagestore-get-around-on-pending-target {get around snapping onto a pending works} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 500 body e]]
        ms_pending [ms_msg timestamp 300 body out own_id oid1 server_status pending]
        set result [store get around alice@example.com 300 10]
        set anchor [dict get $result anchor]
        set msgs [dict get $result messages]
        list $anchor [llength $msgs]
    } -result {300 3}

test messagestore-pending-confirm-same-ts {echo with same timestamp confirms in place} \
    {*}$ms_common \
    -body {
        ms_pending [ms_msg timestamp 100 body sent own_id oid1 server_status pending]
        set result [store store [list \
            [ms_msg timestamp 100 server_id srv1 own_id oid1 body sent]]]
        set c [lindex [dict get $result confirmed] 0]
        set msg [lindex [ms_msgs [store get latest alice@example.com]] 0]
        list [dict get $c timestamp] [dict get $c newtimestamp] \
             [dict get $msg server_id] [dict get $msg server_status]
    } -result {100 100 srv1 {}}

test messagestore-pending-confirm-ts-change {echo with different timestamp moves the row} \
    {*}$ms_common \
    -body {
        ms_pending [ms_msg timestamp 100 body sent own_id oid1 server_status pending]
        # Echo arrives with server timestamp 200
        set result [store store [list \
            [ms_msg timestamp 200 server_id srv1 own_id oid1 body sent]]]
        set c [lindex [dict get $result confirmed] 0]
        set oldExists [expr {[store rowAt alice@example.com 100] ne ""}]
        set newStatus [dict get [store rowAt alice@example.com 200] server_status]
        list [dict get $c timestamp] [dict get $c newtimestamp] \
             $oldExists $newStatus
    } -result {100 200 0 {}}

test messagestore-pending-confirm-no-bulk-update {confirming one pending does not move others} \
    {*}$ms_common \
    -body {
        ms_pending [ms_msg timestamp 100 body sent1 own_id oid1 server_status pending]
        ms_pending [ms_msg timestamp 200 body sent2 own_id oid2 server_status pending]
        store store [list \
            [ms_msg timestamp 100 server_id srv1 own_id oid1 body sent1]]
        # sent2 should still be pending (no server_id)
        set row2 [store rowAt alice@example.com 200]
        set sid2 [dict get $row2 server_id]
        set status2 [dict get $row2 server_status]
        list $sid2 $status2
    } -result {{} pending}

test messagestore-pending-confirm-reorders {confirmed pending moves to its new sorted slot} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 300 server_id s3 body b] \
            [ms_msg timestamp 500 server_id s5 body c]]
        ms_pending [ms_msg timestamp 200 body x own_id oid1 server_status pending]

        # Before confirmation: order is a, x, b, c
        set before [ms_msgs [store get latest alice@example.com]]
        set beforeBodies {}
        foreach m $before { lappend beforeBodies [dict get $m content body] }

        # Server confirms X at timestamp 400 (between B and C)
        store store [list \
            [ms_msg timestamp 400 server_id srv1 own_id oid1 body x]]

        # After confirmation: order should be a, b, x, c
        set after [ms_msgs [store get latest alice@example.com]]
        set afterBodies {}
        foreach m $after { lappend afterBodies [dict get $m content body] }

        list $beforeBodies $afterBodies
    } -result {{a x b c} {a b x c}}

test messagestore-pending-confirm-visible {confirmed pending (status='') still shows up in get} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body a]]
        ms_pending [ms_msg timestamp 200 body sent own_id oid1 \
            server_id srv1 server_status ""]
        set msgs [ms_msgs [store get latest alice@example.com]]
        list [llength $msgs] [dict get [lindex $msgs 1] content body]
    } -result {2 sent}

# =============================================================================
# Hole: add / remove API
# =============================================================================

test messagestore-hole-add-older {hole add older inserts a hole below the anchor} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a]]
        store hole add alice@example.com older 100
        list [llength [store hole list alice@example.com]] \
             [expr {[lindex [store hole list alice@example.com] 0] < 100}]
    } -result {1 1}

test messagestore-hole-add-newer {hole add newer inserts a hole above the anchor} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a]]
        store hole add alice@example.com newer 100
        list [llength [store hole list alice@example.com]] \
             [expr {[lindex [store hole list alice@example.com] 0] > 100}]
    } -result {1 1}

test messagestore-hole-add-dedup-per-gap {repeated adds to the same gap are no-ops} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a]]
        store hole add alice@example.com newer 100
        store hole add alice@example.com newer 100
        store hole add alice@example.com newer 100
        llength [store hole list alice@example.com]
    } -result {1}

test messagestore-hole-above-newest {hole above names the newest archived row only when a hole stands above it} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 300 body local] \
            [ms_msg timestamp 500 server_id s5 body e]]
        set none [store hole above alice@example.com]
        store hole add alice@example.com older 500
        set below [store hole above alice@example.com]
        store hole add alice@example.com newer 500
        set above [store hole above alice@example.com]
        list $none $below $above
    } -result {{} {} 500}

test messagestore-hole-add-different-gaps {holes in different gaps both stored} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 500 server_id s5 body e]]
        # Two distinct gaps: older of 100, and between 100 and 500
        store hole add alice@example.com older 100
        store hole add alice@example.com newer 100
        llength [store hole list alice@example.com]
    } -result {2}

test messagestore-hole-add-adjacent-citizens-no-room \
    {no hole is placed between citizens a microsecond apart} \
    {*}$ms_common \
    -body {
        # One store batch packs colliding stamps onto consecutive
        # microseconds, so 100 and 101 are contiguous by construction and the
        # gap below 101 has nowhere to put a marker.
        ms_batch [list \
            [ms_msg timestamp 50 server_id s0 body a] \
            [ms_msg timestamp 100 server_id s1 body b] \
            [ms_msg timestamp 101 server_id s2 body c]]
        store hole add alice@example.com older 101
        # Placing it anyway walks past 100 and lands at 99, bracketing the
        # run at 50 that the batch already proved contiguous.
        list holes [llength [store hole list alice@example.com]] \
            below [llength [dict get [store get before alice@example.com 101] \
                messages]]
    } -result {holes 0 below 2}

test messagestore-hole-add-skips-pending {pendings don't count as gap bounds; hole sits adjacent to citizen} \
    {*}$ms_common \
    -body {
        # Citizen at 100, pending at 1000. The gap "newer of 100" runs
        # from 100 to the next citizen (none) — extending past the
        # pending. Hole is placed adjacent to the citizen at 101.
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a]]
        ms_pending [ms_msg timestamp 1000 body p own_id oid1 server_status pending]
        store hole add alice@example.com newer 100
        set sList [store hole list alice@example.com]
        list [llength $sList] [lindex $sList 0]
    } -result {1 101}

test messagestore-hole-remove {hole remove clears the targeted gap} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a]]
        store hole add alice@example.com newer 100
        set before [llength [store hole list alice@example.com]]
        store hole remove alice@example.com newer 100
        set after [llength [store hole list alice@example.com]]
        list $before $after
    } -result {1 0}

test messagestore-hole-removeBetween {removeBetween deletes holes strictly within range} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 500 server_id s5 body e]]
        store hole add alice@example.com newer 100
        # Hole sits at 101 (BumpTs from 100); span (100, 500)
        store hole removeBetween alice@example.com 100 500
        llength [store hole list alice@example.com]
    } -result {0}

test messagestore-hole-chat-isolation {holes are scoped per chat} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id s1 body a]]
        ms_batch [list \
            [ms_msg timestamp 100 chat_jid bob@example.com server_id bs1 body b]] \
            bob@example.com
        store hole add alice@example.com newer 100
        list [llength [store hole list alice@example.com]] \
             [llength [store hole list bob@example.com]]
    } -result {1 0}

# =============================================================================
# Hole: store-time sweep
# =============================================================================

test messagestore-store-overlap-sweeps-hole {store with real overlap sweeps holes in the batch bracket} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a]]
        store hole add alice@example.com newer 100
        # A batch that overlaps the existing citizen via server_id
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body dup] \
            [ms_msg timestamp 500 server_id s5 body e]]
        llength [store hole list alice@example.com]
    } -result {0}

test messagestore-store-pending-confirm-does-not-sweep {pending->confirmed dedup does not sweep holes} \
    {*}$ms_common \
    -body {
        # Pre-existing citizen + hole
        ms_batch [list \
            [ms_msg timestamp 50 server_id s_old body anchor]]
        store hole add alice@example.com newer 50
        # Pending outgoing
        ms_batch [list \
            [ms_msg timestamp 100 own_id oid1 body sent server_status pending]]
        # Echo: dedup hits via own_id, but the matched row is pending —
        # this is confirmation, not server overlap. Hole must stay
        # (the gap between 50 and 100 is still uncertain).
        ms_batch [list \
            [ms_msg timestamp 100 server_id s_echo own_id oid1 body sent]]
        llength [store hole list alice@example.com]
    } -result {1}

# =============================================================================
# Hole: get truncation
# =============================================================================

test messagestore-get-before-truncates-at-hole {get before stops at hole and signals bounded} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        store hole add alice@example.com newer 200
        ms_batch [list \
            [ms_msg timestamp 500 server_id s5 body c] \
            [ms_msg timestamp 600 server_id s6 body d]]
        set r [store get before alice@example.com 600]
        list [llength [ms_msgs $r]] \
             [dict get [lindex [ms_msgs $r] 0] content body] \
             [ms_bounded $r]
    } -result {1 c 1}

test messagestore-get-after-truncates-at-hole {get after stops at hole and signals bounded} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        store hole add alice@example.com newer 200
        ms_batch [list \
            [ms_msg timestamp 500 server_id s5 body c]]
        set r [store get after alice@example.com 100]
        list [llength [ms_msgs $r]] \
             [dict get [lindex [ms_msgs $r] 0] content body] \
             [ms_bounded $r]
    } -result {1 b 1}

test messagestore-get-latest-truncates-at-hole {get latest returns only the newest cluster} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        store hole add alice@example.com newer 200
        ms_batch [list \
            [ms_msg timestamp 500 server_id s5 body c] \
            [ms_msg timestamp 600 server_id s6 body d]]
        set r [store get latest alice@example.com]
        set bodies {}
        foreach m [ms_msgs $r] { lappend bodies [dict get $m content body] }
        list $bodies [ms_bounded $r]
    } -result {{c d} 1}

test messagestore-get-before-ignores-newer-hole {hole on the newer side does not affect get before} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b] \
            [ms_msg timestamp 300 server_id s3 body c]]
        # Hole sits past the cursor — irrelevant to "older" walks.
        store hole add alice@example.com newer 300
        set r [store get before alice@example.com 300]
        set bodies {}
        foreach m [ms_msgs $r] { lappend bodies [dict get $m content body] }
        list $bodies [ms_bounded $r]
    } -result {{a b} 0}

test messagestore-get-after-ignores-older-hole {hole on the older side does not affect get after} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b] \
            [ms_msg timestamp 300 server_id s3 body c]]
        # Hole sits older than the cursor — irrelevant to "newer" walks.
        store hole add alice@example.com older 100
        set r [store get after alice@example.com 100]
        set bodies {}
        foreach m [ms_msgs $r] { lappend bodies [dict get $m content body] }
        list $bodies [ms_bounded $r]
    } -result {{b c} 0}

test messagestore-get-latest-with-future-hole {get latest returns citizens when hole sits newer than all of them (reconnect case)} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        # Reconnect-style hole placed after the newest citizen,
        # marking "more might exist newer than this." get latest must
        # still return the existing citizens.
        store hole add alice@example.com newer 200
        set r [store get latest alice@example.com]
        set bodies {}
        foreach m [ms_msgs $r] { lappend bodies [dict get $m content body] }
        list $bodies [ms_bounded $r]
    } -result {{a b} 1}

test messagestore-get-latest-newer-cluster-only {get latest with mid-timeline hole returns only the newest cluster} \
    {*}$ms_common \
    -body {
        # Old cluster + hole separating + new cluster + future
        # reconnect hole. Only the newest cluster should come back.
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        store hole add alice@example.com newer 200
        ms_batch [list \
            [ms_msg timestamp 500 server_id s5 body c] \
            [ms_msg timestamp 600 server_id s6 body d]]
        store hole add alice@example.com newer 600
        set r [store get latest alice@example.com]
        set bodies {}
        foreach m [ms_msgs $r] { lappend bodies [dict get $m content body] }
        list $bodies [ms_bounded $r]
    } -result {{c d} 1}

test messagestore-get-newest-spans-holes {get newest returns the newest rows across a mid-timeline hole, bounded while one lies below the newest row} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        store hole add alice@example.com newer 200
        ms_batch [list \
            [ms_msg timestamp 500 server_id s5 body c] \
            [ms_msg timestamp 600 server_id s6 body d]]
        set r [store get newest alice@example.com]
        set bodies {}
        foreach m [ms_msgs $r] { lappend bodies [dict get $m content body] }
        set r2 [store get newest alice@example.com 3]
        set three {}
        foreach m [ms_msgs $r2] { lappend three [dict get $m content body] }
        list $bodies [ms_bounded $r] $three [ms_bounded $r2]
    } -result {{a b c d} 1 {b c d} 1}

test messagestore-get-newest-without-a-hole-below {get newest is unbounded with no hole under its newest row, a hole above it included; nothing stored is nothing} \
    {*}$ms_common \
    -body {
        set none [store get newest alice@example.com]
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        store hole add alice@example.com newer 200
        set r [store get newest alice@example.com]
        set bodies {}
        foreach m [ms_msgs $r] { lappend bodies [dict get $m content body] }
        list [llength [ms_msgs $none]] [ms_bounded $none] $bodies [ms_bounded $r]
    } -result {0 0 {a b} 0}

# =============================================================================
# Hole: bounded flag
# =============================================================================

test messagestore-bounded-false-without-hole {no hole -> bounded=false even if result short} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        ms_bounded [store get latest alice@example.com 50]
    } -result {0}

test messagestore-bounded-false-when-limit-satisfied {hole exists but limit satisfied -> bounded=false} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b] \
            [ms_msg timestamp 300 server_id s3 body c]]
        store hole add alice@example.com older 100
        # limit=2 satisfied without touching the hole range
        set r [store get before alice@example.com 300 2]
        list [llength [ms_msgs $r]] [ms_bounded $r]
    } -result {2 0}

# =============================================================================
# Get around
# =============================================================================

test messagestore-get-around-nearest {get around finds nearest message and returns context} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 300 body c] \
            [ms_msg timestamp 400 body d] \
            [ms_msg timestamp 500 body e]]
        set result [store get around alice@example.com 300 4]
        set msgs [dict get $result messages]
        set anchor [dict get $result anchor]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 2] content body] \
             [dict get [lindex $msgs 4] content body] \
             $anchor
    } -result {5 a c e 300}

test messagestore-get-around-nearest-inexact {get around snaps to nearest message when target is between} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 200 body b] \
            [ms_msg timestamp 500 body c]]
        set result [store get around alice@example.com 190 4]
        set anchor [dict get $result anchor]
        set msgs [dict get $result messages]
        list $anchor [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 1] content body] \
             [dict get [lindex $msgs 2] content body]
    } -result {200 3 a b c}

test messagestore-get-around-anchor-value {get around anchor = nearest message's timestamp} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body a] \
            [ms_msg timestamp 300 body b] \
            [ms_msg timestamp 500 body c]]
        # Target 250 is closest to 300
        set result [store get around alice@example.com 250 4]
        dict get $result anchor
    } -result {300}

test messagestore-get-around-empty {get around on empty chat returns empty messages and empty anchor} \
    {*}$ms_common \
    -body {
        set result [store get around nobody@example.com 500 10]
        list [dict get $result messages] [dict get $result anchor]
    } -result {{} {}}

test messagestore-get-around-hole-bounds {get around truncates at holes on both sides} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        store hole add alice@example.com newer 200
        ms_batch [list \
            [ms_msg timestamp 500 server_id s5 body c] \
            [ms_msg timestamp 600 server_id s6 body d] \
            [ms_msg timestamp 700 server_id s7 body e]]
        store hole add alice@example.com newer 700
        set result [store get around alice@example.com 600 10]
        set msgs [dict get $result messages]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs end] content body] \
             [dict get $result anchor] \
             [dict get $result bounded_before] \
             [dict get $result bounded_after]
    } -result {3 c e 600 1 1}

test messagestore-get-around-hole-one-side-only {get around truncates asymmetrically when hole is one-sided} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id s1 body a] \
            [ms_msg timestamp 200 server_id s2 body b]]
        store hole add alice@example.com newer 200
        ms_batch [list \
            [ms_msg timestamp 500 server_id s5 body c] \
            [ms_msg timestamp 600 server_id s6 body d] \
            [ms_msg timestamp 700 server_id s7 body e]]
        # Hole only on the older side of the anchor; newer side
        # is open. get around should reach forward through e without
        # truncation, but stop on the older side at the hole.
        set result [store get around alice@example.com 600 10]
        set msgs [dict get $result messages]
        set bodies {}
        foreach m $msgs { lappend bodies [dict get $m content body] }
        list $bodies \
             [dict get $result anchor] \
             [dict get $result bounded_before] \
             [dict get $result bounded_after]
    } -result {{c d e} 600 1 0}

# =============================================================================
# Search
# =============================================================================

test messagestore-search-skips-holes {search results never include hole rows} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id s1 body needle]]
        store hole add alice@example.com newer 100
        ms_search_ts alice@example.com needle
    } -result {100}

test messagestore-search-returns-message-dicts {search returns full message dicts, not bare timestamps} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body needle]]
        set m [lindex [store search alice@example.com needle] 0]
        list [dict get $m timestamp] [dict get $m content body]
    } -result {100 needle}

test messagestore-search-skips-retracted {a retracted row is a tombstone and stops matching} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id sid1 body needle] \
            [ms_msg timestamp 200 server_id sid2 body needle]]
        store applyRetract alice@example.com sid1
        ms_search_ts alice@example.com needle
    } -result {200}

test messagestore-search-no-match {a query matching nothing returns empty} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body hello]]
        store search alice@example.com zzz
    } -result {}

test messagestore-search-limit-and-order {results are newest-first and capped at -limit} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body x1] \
            [ms_msg timestamp 200 body x2] \
            [ms_msg timestamp 300 body x3]]
        ms_search_ts alice@example.com x -limit 2
    } -result {300 200}

test messagestore-search-before-cursor {-before excludes rows at or newer than the cursor} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body x1] \
            [ms_msg timestamp 200 body x2] \
            [ms_msg timestamp 300 body x3]]
        ms_search_ts alice@example.com x -before 300
    } -result {200 100}

test messagestore-search-unscoped-spans-chats {an empty jid searches every chat, newest first} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg chat_jid alice@example.com timestamp 100 body needle]]
        ms_batch [list [ms_msg chat_jid bob@example.com   timestamp 300 body needle]]
        ms_batch [list [ms_msg chat_jid carol@example.com timestamp 200 body needle]]
        ms_search_pairs needle
    } -result {{300 bob@example.com} {200 carol@example.com} {100 alice@example.com}}

test messagestore-search-unscoped-keeps-equal-timestamps {the same stamp in two chats is two hits, ordered by chat} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg chat_jid alice@example.com timestamp 500 body needle]]
        ms_batch [list [ms_msg chat_jid carol@example.com timestamp 500 body needle]]
        ms_search_pairs needle
    } -result {{500 carol@example.com} {500 alice@example.com}}

test messagestore-search-unscoped-cursor-splits-a-tie {paging stops mid-tie and resumes without dropping the other hit} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg chat_jid alice@example.com timestamp 500 body needle]]
        ms_batch [list [ms_msg chat_jid carol@example.com timestamp 500 body needle]]
        ms_batch [list [ms_msg chat_jid bob@example.com   timestamp 100 body needle]]
        set first [ms_search_pairs needle -limit 1]
        set rest [ms_search_pairs needle -before [lindex $first 0]]
        list $first $rest
    } -result {{{500 carol@example.com}} {{500 alice@example.com} {100 bob@example.com}}}

test messagestore-search-scoped-ignores-other-chats {naming a chat still confines the search to it} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg chat_jid alice@example.com timestamp 100 body needle]]
        ms_batch [list [ms_msg chat_jid bob@example.com   timestamp 200 body needle]]
        ms_search_ts alice@example.com needle
    } -result {100}

test messagestore-search-matches-a-word-prefix {a query word matches from the start of a word, not inside one} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body {a needle here}] \
            [ms_msg timestamp 200 body {needlework}] \
            [ms_msg timestamp 300 body {a fine sewing-needle}]]
        list [ms_search_ts alice@example.com needle] \
             [ms_search_ts alice@example.com eedle]
    } -result {{300 200 100} {}}

test messagestore-search-folds-case-in-every-script {folding is the tokenizer's, so it reaches past ASCII} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body {Привет мир}] \
            [ms_msg timestamp 200 body {привет всем}]]
        list [ms_search_ts alice@example.com привет] \
             [ms_search_ts alice@example.com ПРИВЕТ]
    } -result {{200 100} {200 100}}

test messagestore-search-requires-every-word {a multi-word query ANDs, in any order} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body {the needle in the haystack}] \
            [ms_msg timestamp 200 body {just a needle}]]
        list [ms_search_ts alice@example.com {needle haystack}] \
             [ms_search_ts alice@example.com {haystack needle}]
    } -result {100 100}

test messagestore-search-query-syntax-is-not-operators {FTS operators and punctuation in a query are text, not syntax} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 body {foo AND bar}] \
            [ms_msg timestamp 200 body {50% off}] \
            [ms_msg timestamp 300 body {say "hi" now}]]
        list [ms_search_ts alice@example.com AND] \
             [ms_search_ts alice@example.com 50%] \
             [ms_search_ts alice@example.com {"hi"}] \
             [ms_search_ts alice@example.com {foo(bar}]
    } -result {100 200 300 {}}

test messagestore-search-wordless-query-matches-nothing {a query with nothing indexable matches nothing, not everything} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body {a needle here}]]
        list [ms_search_ts alice@example.com ---] \
             [ms_search_ts alice@example.com ""]
    } -result {{} {}}

test messagestore-search-follows-an-edit {a corrected message is findable by its new text, not its old} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body {the needle}]]
        store applyEdit alice@example.com sid1 {the pin} "<xml/>" 200 \
            {encryption {} sender_fp {}}
        list [ms_search_ts alice@example.com needle] \
             [ms_search_ts alice@example.com pin]
    } -result {{} 100}

# resolveReply (XEP-0461 target lookup)

test messagestore-resolvereply-stanza-id {server_id is authoritative; resolves with no author hint} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 500 server_id sid-x body target]]
        store resolveReply alice@example.com sid-x
    } -result {500}

test messagestore-resolvereply-origin-id-author {origin_id collision across senders disambiguated by room PM author} \
    -setup {
        tacky_store create ms_store
        tacky_messagestore create store -store ms_store \
            -account [ms_store account_id juliet@example.com]
    } -cleanup {store destroy; ms_store destroy} \
    -body {
        set jid room@conf.example.com/bob
        store store [list \
            [dict create timestamp 100 chat_jid $jid \
                from_jid room@conf.example.com/alice body hi \
                server_id sid1 own_id "" origin_id oxxx raw_xml ""] \
            [dict create timestamp 200 chat_jid $jid \
                from_jid room@conf.example.com/bob body yo \
                server_id sid2 own_id "" origin_id oxxx raw_xml ""]]
        store resolveReply $jid oxxx room@conf.example.com/bob
    } -result {200}

test messagestore-resolvereply-author-mismatch {origin_id match but wrong room PM author resolves to nothing} \
    -setup {
        tacky_store create ms_store
        tacky_messagestore create store -store ms_store \
            -account [ms_store account_id juliet@example.com]
    } -cleanup {store destroy; ms_store destroy} \
    -body {
        set jid room@conf.example.com/alice
        store store [list [dict create timestamp 100 chat_jid $jid \
            from_jid room@conf.example.com/alice body hi \
            server_id sid1 own_id "" origin_id oxxx raw_xml ""]]
        store resolveReply $jid oxxx room@conf.example.com/charlie
    } -result {}

# In a room an origin-id is whatever its sender chose, so it can name
# another message's stanza-id; only the room's stanza-id identifies.
test messagestore-resolvereply-room-stanza-id-only {in a room an origin-id resolves nothing, even with the right author} \
    {*}$ms_common \
    -body {
        set jid room@conf.example.com?join
        store store [list [dict create timestamp 100 chat_jid $jid \
            from_jid room@conf.example.com/alice body hi \
            server_id sid1 own_id "" origin_id oxxx raw_xml ""]]
        list [store resolveReply $jid oxxx room@conf.example.com/alice] \
             [store resolveReply $jid sid1]
    } -result {{} 100}

# A room that keeps no archive gives no stanza-id: there the reply names
# the message by its sender's id, and it resolves among that occupant's
# rows that have no stanza-id (since 1.2.23).
test messagestore-resolvereply-room-without-stanza-ids {in a room a row with no stanza-id resolves by its sender's id, from that occupant only} \
    {*}$ms_common \
    -body {
        set jid room@conf.example.com?join
        store store [list \
            [dict create timestamp 100 chat_jid $jid \
                from_jid room@conf.example.com/alice body hi \
                server_id "" own_id "" origin_id oxxx raw_xml ""] \
            [dict create timestamp 200 chat_jid $jid \
                from_jid room@conf.example.com/me body mine \
                server_id "" own_id oown origin_id oown raw_xml ""]]
        list [store resolveReply $jid oxxx room@conf.example.com/alice] \
             [store resolveReply $jid oxxx room@conf.example.com/bob] \
             [store resolveReply $jid oxxx] \
             [store resolveReply $jid oown room@conf.example.com/me]
    } -result {100 {} {} 200}

test messagestore-reaction-room-ignores-origin-id \
    {in a room a reaction attaches by stanza-id only, not to a row whose origin-id collides} \
    {*}$ms_common \
    -body {
        set out {}
        foreach jid {room@conf.example.com?join alice@example.com} {
            store store [list \
                [dict create timestamp 100 chat_jid $jid from_jid $jid/a \
                    body a server_id sidA own_id "" origin_id oa raw_xml ""] \
                [dict create timestamp 200 chat_jid $jid from_jid $jid/m \
                    body m server_id sidM own_id "" origin_id sidA raw_xml ""]]
            store applyReaction $jid sidA bob@x bob@x 0 {👍} 300
            set landed [store applyReaction $jid oa carol@x carol@x 0 {🎉} 400]
            lappend out [dict keys [store reactionsForMessage $jid 100]] \
                [dict size [store reactionsForMessage $jid 200]] $landed
        }
        set out
    } -result {👍 0 {} {👍 🎉} 1 100}

test messagestore-resolvereply-1to1-bare {1:1 author matched by bare JID when reply-to is a full JID, disambiguating a same-id collision} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 300 chat_jid bob@example.com \
                from_jid bob@example.com origin_id u1 body target] \
            [ms_msg timestamp 400 chat_jid bob@example.com \
                from_jid me@example.com origin_id u1 body other]]
        store resolveReply bob@example.com u1 bob@example.com/Phone.123
    } -result {300}

test messagestore-resolvereply-through-a-correction {a reply naming a correction's stanza-id resolves to the message it corrected} \
    -setup {
        tacky_store create ms_store
        tacky_messagestore create store -store ms_store \
            -account [ms_store account_id juliet@example.com]
    } -cleanup {store destroy; ms_store destroy} \
    -body {
        set jid room@conf.example.com?join
        store store [list [dict create timestamp 100 chat_jid $jid \
            from_jid room@conf.example.com/alice body helo \
            server_id sid1 own_id "" origin_id o1 raw_xml ""]]
        # The correction's own stanza-id and origin-id name the original.
        store addAlias $jid sid2 sid1
        store addAlias $jid o2 sid1
        list [store resolveReply $jid sid2] \
            [store resolveReply $jid o2 room@conf.example.com/alice]
    } -result {100 100}

test messagestore-resolvereply-notfound {unknown reply id resolves to nothing} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id s1 body x]]
        store resolveReply alice@example.com nope
    } -result {}

test messagestore-reply-body-enriched {a reply's enriched dict carries the target body snippet} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id tgt body "the original"] \
            [ms_msg timestamp 200 server_id rpl body "the reply" \
                reply_id tgt reply_to alice@example.com]]
        set reply [lindex [ms_msgs [store get latest alice@example.com]] end]
        dict get $reply reply_body
    } -result {the original}

test messagestore-reply-to-a-file {a reply to a file is quoted by its kind and caption, never its URL} \
    {*}$ms_common \
    -body {
        set url aesgcm://up.example/[string repeat a 60]/IMG_1.jpg#[string repeat f 88]
        ms_batch [list \
            [ms_msg timestamp 100 server_id pic body $url \
                attachments [list [dict create url $url type image mime image/jpeg name IMG_1.jpg]]] \
            [ms_msg timestamp 110 server_id cap body "the pond" \
                attachments [list [dict create url https://up.example/c.mp4 type file mime video/mp4 name c.mp4]]] \
            [ms_msg timestamp 120 server_id doc body https://up.example/n.pdf \
                attachments [list [dict create url https://up.example/n.pdf type file name n.pdf]]] \
            [ms_msg timestamp 130 server_id note body https://up.example/v.ogg \
                attachments [list [dict create url https://up.example/v.ogg type audio mime audio/ogg kind voice name v.ogg]]] \
            [ms_msg timestamp 200 server_id r1 body a reply_id pic reply_to alice@example.com] \
            [ms_msg timestamp 210 server_id r2 body b reply_id cap reply_to alice@example.com] \
            [ms_msg timestamp 220 server_id r3 body c reply_id doc reply_to alice@example.com] \
            [ms_msg timestamp 230 server_id r4 body d reply_id note reply_to alice@example.com] \
            [ms_msg timestamp 240 server_id r5 body e reply_id r1 reply_to alice@example.com]]
        lmap r [lrange [ms_msgs [store get latest alice@example.com]] 4 end] {
            list [dict getdef $r reply_kind -] [dict getdef $r reply_body -]
        }
    } -result {{image -} {video {the pond}} {file n.pdf} {voice -} {- a}}

test messagestore-reply-body-missing-target {a reply whose target is absent has no reply_body} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 200 server_id rpl body "the reply" \
            reply_id ghost reply_to alice@example.com]]
        set reply [lindex [ms_msgs [store get latest alice@example.com]] 0]
        dict exists $reply reply_body
    } -result {0}

# =============================================================================
# demote
# =============================================================================

test messagestore-demote-blanks-server-id \
    {demote blanks only the targeted server_id; the row still displays} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 server_id sid1 body a] \
            [ms_msg timestamp 200 server_id sid2 body b]]
        store demote alice@example.com sid1
        set msgs [ms_msgs [store get before alice@example.com 300]]
        set m1 [lindex $msgs 0]
        set m2 [lindex $msgs 1]
        list [dict get $m1 content body] [dict get $m1 server_id] \
             [dict get $m2 content body] [dict get $m2 server_id]
    } -result {a {} b sid2}

test messagestore-demote-empty-noop {demote with an empty server_id is a no-op} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body a]]
        store demote alice@example.com ""
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] server_id
    } -result {sid1}

# remote_status (XEP-0184/0333 markers).
proc ms_remote {jid {ts 100}} {
    dict get [lindex [ms_msgs [store get latest $jid]] 0] remote_status
}

test messagestore-remote-status-default-none {a fresh row has remote_status none} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id oid1 body a]]
        ms_remote alice@example.com
    } -result none

test messagestore-mark-remote-status-advances {markers advance none->delivered->read} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id oid1 body a]]
        set d [store markRemoteStatus alice@example.com oid1 delivered]
        set r [store markRemoteStatus alice@example.com oid1 read]
        list [dict get [lindex $d 0] remote_status] \
             [dict get [lindex $r 0] remote_status] \
             [ms_remote alice@example.com]
    } -result {delivered read read}

test messagestore-read-marker-walks-only-unread-sends \
    {a read marker moves every unread send of ours up to its target, through the index of sends not read yet, and leaves the later ones} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id o1 body a] [ms_msg timestamp 200 own_id o2 body b] \
            [ms_msg timestamp 300 body theirs] [ms_msg timestamp 400 own_id o4 body c] \
            [ms_msg timestamp 500 own_id o5 body d]]
        store markRemoteStatus alice@example.com o1 read
        set moved [lmap r [store markRemoteStatus alice@example.com o4 read] { dict get $r timestamp }]
        foreach v [store info vars db] { set db [set $v] }
        set plan [$db eval {EXPLAIN QUERY PLAN SELECT timestamp, remote_status FROM chat_message
            WHERE account_id=1 AND chat_jid='alice@example.com' AND kind='message' AND own_id != ''
              AND remote_status != 'read' AND timestamp BETWEEN 0 AND 400 ORDER BY timestamp}]
        list $moved [lmap m [ms_msgs [store get latest alice@example.com]] { dict get $m remote_status }] \
            [string match *chat_message_own_unread* $plan]
    } -result {{200 400} {read read none read none} 1}

test messagestore-has-pending-in-probes-the-pending-index \
    {hasPendingIn answers for a chat through the index of pending sends, not by walking the chat} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body a] [ms_msg timestamp 200 own_id o2 body b server_status pending]]
        ms_batch [list [ms_msg chat_jid bob@example.com timestamp 300 body c]] bob@example.com
        foreach v [store info vars db] { set db [set $v] }
        set plan [$db eval {EXPLAIN QUERY PLAN SELECT 1 FROM chat_message WHERE account_id=1
            AND server_status='pending' AND +chat_jid='alice@example.com' LIMIT 1}]
        list [store hasPendingIn alice@example.com] [store hasPendingIn bob@example.com] \
            [string match *chat_message_server_pending* $plan]
    } -result {1 0 1}

test messagestore-mark-remote-status-forward-only {a lower-rank marker after a higher one is a no-op} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id oid1 body a]]
        store markRemoteStatus alice@example.com oid1 read
        set back [store markRemoteStatus alice@example.com oid1 delivered]
        list $back [ms_remote alice@example.com]
    } -result {{} read}

test messagestore-mark-remote-status-matches-origin-id {marker matches origin_id when own_id differs} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id oid1 origin_id orig1 body a]]
        store markRemoteStatus alice@example.com orig1 delivered
        ms_remote alice@example.com
    } -result delivered

test messagestore-mark-remote-status-follows-a-correction-of-ours \
    {a marker or a receipt naming the id of our correction moves the message it corrected, and a correction of a peer's message moves none of ours} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id o1 body a] [ms_msg timestamp 200 own_id o2 body b] \
            [ms_msg timestamp 300 origin_id p3 body theirs] [ms_msg timestamp 400 own_id o4 body c]]
        store addAlias alice@example.com c2 o2
        store addAlias alice@example.com pc3 p3
        set d [lmap r [store markRemoteStatus alice@example.com c2 delivered] { dict get $r timestamp }]
        set r [lmap r [store markRemoteStatus alice@example.com c2 read] { dict get $r timestamp }]
        set p [store markRemoteStatus alice@example.com pc3 read]
        list $d $r $p [lmap m [ms_msgs [store get latest alice@example.com]] { dict get $m remote_status }]
    } -result {200 {100 200} {} {read read none none}}

test messagestore-mark-remote-status-unknown-id-noop {an unmatched target id changes nothing} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id oid1 body a]]
        set r [store markRemoteStatus alice@example.com nosuch read]
        list $r [ms_remote alice@example.com]
    } -result {{} none}

test messagestore-mark-remote-status-incoming-ignored {an incoming row (own_id empty) is never marked} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id "" origin_id "" body a]]
        set r [store markRemoteStatus alice@example.com "" read]
        list $r [ms_remote alice@example.com]
    } -result {{} none}

test messagestore-mark-remote-status-wrong-chat-noop {a marker scoped to another chat changes nothing} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id oid1 body a]]
        set r [store markRemoteStatus bob@example.com oid1 read]
        list $r [ms_remote alice@example.com]
    } -result {{} none}

# XEP-0333 <displayed/> means "all messages up to this point", so a read
# marker also promotes the earlier outgoing rows it covers.
proc ms_remotes {{jid alice@example.com}} {
    lmap m [dict get [store get latest $jid 1000] messages] { dict get $m remote_status }
}

test messagestore-mark-remote-read-covers-earlier {a read marker promotes every earlier outgoing row} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 own_id oid1 body a] \
            [ms_msg timestamp 200 own_id oid2 body b] \
            [ms_msg timestamp 300 own_id oid3 body c]]
        store markRemoteStatus alice@example.com oid2 delivered
        store markRemoteStatus alice@example.com oid3 read
        ms_remotes
    } -result {read read read}

test messagestore-mark-remote-read-leaves-later-alone {a read marker does not touch rows after its target} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 own_id oid1 body a] \
            [ms_msg timestamp 200 own_id oid2 body b] \
            [ms_msg timestamp 300 own_id oid3 body c]]
        store markRemoteStatus alice@example.com oid2 read
        ms_remotes
    } -result {read read none}

test messagestore-mark-remote-read-reports-each-row {the returned list carries one entry per row moved, oldest first} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 own_id oid1 body a] \
            [ms_msg timestamp 200 own_id oid2 body b]]
        lmap r [store markRemoteStatus alice@example.com oid2 read] {
            dict get $r timestamp
        }
    } -result {100 200}

test messagestore-mark-remote-read-skips-already-read {a repeat read marker reports nothing} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 own_id oid1 body a] \
            [ms_msg timestamp 200 own_id oid2 body b]]
        store markRemoteStatus alice@example.com oid2 read
        list [store markRemoteStatus alice@example.com oid2 read] [ms_remotes]
    } -result {{} {read read}}

test messagestore-mark-remote-delivered-covers-one {an 0184 receipt marks only the row it names} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 own_id oid1 body a] \
            [ms_msg timestamp 200 own_id oid2 body b]]
        store markRemoteStatus alice@example.com oid2 delivered
        ms_remotes
    } -result {none delivered}

test messagestore-mark-remote-read-skips-incoming {incoming rows inside the covered range stay none} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 own_id oid1 body a] \
            [ms_msg timestamp 200 own_id "" origin_id "" body b] \
            [ms_msg timestamp 300 own_id oid3 body c]]
        store markRemoteStatus alice@example.com oid3 read
        ms_remotes
    } -result {read none read}

# --- Own read watermark ------------------------------------------------------

test messagestore-ownread-unset {a chat we have never read reads as zero} \
    {*}$ms_common \
    -body {
        dict get [store ownRead alice@example.com] read_ts
    } -result {0}

test messagestore-ownread-monotonic {an older stamp never rewinds the watermark} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body a] [ms_msg timestamp 200 body b]]
        set moved [store markOwnRead alice@example.com 200]
        set back [store markOwnRead alice@example.com 100]
        list $moved $back [dict get [store ownRead alice@example.com] read_ts]
    } -result {1 0 200}

test messagestore-ownread-records-reference-id \
    {the watermark keeps the read row's server id for a later publish} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 origin_id oid1]]
        store markOwnRead alice@example.com 100
        dict get [store ownRead alice@example.com] read_id
    } -result {sid1}

test messagestore-transferred-read-passes-rows-never-unread {the read mark after a handed-over history moves past a notice, a call log and a retracted message that reached this device itself, none of them ever unread, and stops below a live unread message (review r13p2 L4)} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 150 body "" notice [dict create type muc_membership jid bob@example.com]] \
            [ms_msg timestamp 160 body "" call [dict create state ended]] \
            [ms_msg timestamp 170 body gone server_id s170]]
        store applyRetract alice@example.com s170
        store adoptAllTransferred [lmap ts {100 200 300} {
            dict merge [::tacky_backup::EmptyRow] [ms_msg timestamp $ts body handed$ts \
                server_id s$ts origin_id o$ts encryption omemo]
        }] 777
        store markTransferredRead alice@example.com 300
        set past [list [dict get [store ownRead alice@example.com] read_ts] [store unreadCount alice@example.com]]
        ms_batch [list [ms_msg timestamp 400 body live server_id s400]]
        store adoptAllTransferred [list [dict merge [::tacky_backup::EmptyRow] [ms_msg timestamp 500 \
            body handed500 server_id s500 origin_id o500 encryption omemo]]] 777
        store markTransferredRead alice@example.com 500
        list {*}$past [dict get [store ownRead alice@example.com] read_ts]
    } -result {300 0 300}

test messagestore-unread-theirs-only {our own messages are never unread} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body a] \
                       [ms_msg timestamp 200 own_id o1 body b] \
                       [ms_msg timestamp 300 body c]]
        store unreadCount alice@example.com
    } -result {2}

test messagestore-unread-past-watermark {only messages newer than the watermark count} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body a] [ms_msg timestamp 200 body b] \
                       [ms_msg timestamp 300 body c]]
        store markOwnRead alice@example.com 200
        store unreadCount alice@example.com
    } -result {1}

test messagestore-unread-excludes-retracted {a tombstone doesn't hold a chat unread} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1]]
        store applyRetract alice@example.com sid1
        store unreadCount alice@example.com
    } -result {0}

test messagestore-unread-excludes-holes {a hole marker is not an unread message} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100]]
        store markOwnRead alice@example.com 100
        store hole add alice@example.com newer 100
        store unreadCount alice@example.com
    } -result {0}

test messagestore-unread-backfill-stays-read \
    {history paged in behind the watermark does not become unread} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 500 body a]]
        store markOwnRead alice@example.com 500
        ms_batch [list [ms_msg timestamp 100 body b] [ms_msg timestamp 200 body c]]
        store unreadCount alice@example.com
    } -result {0}

test messagestore-unreadcounts-bulk {unreadTallies covers every chat in one pass} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body a] [ms_msg timestamp 200 body b]]
        ms_batch [list [ms_msg timestamp 100 chat_jid bob@example.com body c]]
        store markOwnRead alice@example.com 100
        set tallies [store unreadTallies]
        list [dict get $tallies alice@example.com unread] \
             [dict get $tallies bob@example.com unread]
    } -result {1 1}

# --- Reactions (XEP-0444) ----------------------------------------------------

test messagestore-reaction-aggregate {reactions aggregate per emoji with reactor lists} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 5000 server_id sid1 body hi]]
        store applyReaction alice@example.com sid1 bob@x bob@x 0 {👍 ❤️} 100
        store applyReaction alice@example.com sid1 carol@x carol@x 0 {👍} 110
        set agg [store reactionsForMessage alice@example.com 5000]
        list [dict get $agg 👍 reactors] [dict get $agg 👍 mine] \
             [dict get $agg ❤️ reactors]
    } -result {{bob@x carol@x} 0 bob@x}

# S21 (the audit of 2026-10-08): reactions whose target is not stored are
# capped per reactor and per chat, the oldest going first; a reaction on a
# stored message is never counted.
test messagestore-orphan-reactions-are-capped {orphan reactions past the per-sender and per-chat caps go oldest first} \
    {*}$ms_common \
    -body {
        set saved [list $::tacky_messagestore::MaxOrphanReactionsPerSender $::tacky_messagestore::MaxOrphanReactions]
        set ::tacky_messagestore::MaxOrphanReactionsPerSender 3
        set ::tacky_messagestore::MaxOrphanReactions 5
        try {
            ms_batch [list [ms_msg timestamp 5000 server_id sid1]]
            store applyReaction alice@example.com sid1 mallory@x mallory@x 0 {👍} 1
            for {set i 1} {$i <= 5} {incr i} {
                store applyReaction alice@example.com o$i mallory@x mallory@x 0 {👍} [expr {100 + $i}]
            }
            for {set i 1} {$i <= 4} {incr i} {
                store applyReaction alice@example.com e$i eve@x eve@x 0 {👍} [expr {200 + $i}]
            }
            [ms_store db] eval {SELECT target_id FROM message_reaction ORDER BY ts}
        } finally {
            lassign $saved ::tacky_messagestore::MaxOrphanReactionsPerSender ::tacky_messagestore::MaxOrphanReactions
        }
    } -result {sid1 o4 o5 e2 e3 e4}

test messagestore-reaction-mine-flag {our own reaction marks the emoji as mine} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 5000 server_id sid1]]
        store applyReaction alice@example.com sid1 me@x me@x 1 {🎉} 100
        dict get [store reactionsForMessage alice@example.com 5000] 🎉 mine
    } -result 1

test messagestore-reaction-lww {an older reaction set does not overwrite a newer one} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 5000 server_id sid1]]
        store applyReaction alice@example.com sid1 bob@x bob@x 0 {👍} 200
        store applyReaction alice@example.com sid1 bob@x bob@x 0 {❤️} 150
        dict keys [store reactionsForMessage alice@example.com 5000]
    } -result 👍

test messagestore-reaction-sealed-before-clear {under two ids of a message not stored yet, a sealed set and a newer clear one of one reactor are the sealed one once it is; one another JID sealed does not replace it; ours made here replaces any, and gone in the clear it is told on an encrypted row alone} \
    {*}$ms_common \
    -body {
        set a alice@example.com
        store applyReaction $a sid1 bob@x bob@x 0 {👍} 100 server {} bob@x
        store applyReaction $a oid1 bob@x bob@x 0 {🙈} 900 server {} -
        ms_batch [list [ms_msg timestamp 5000 server_id sid1 origin_id oid1 encryption omemo] \
            [ms_msg timestamp 6000 server_id sid2]]
        set out [list [store reactionsForMessage $a 5000]]
        store applyReaction $a sid1 bob@x bob@x 0 {🙈} 950 server {} eve@x
        lappend out [dict keys [store reactionsForMessage $a 5000]]
        store applyReaction $a sid1 me@x me@x 1 {🎉} 100 server {} me@x
        foreach sid {sid1 sid2} {
            store applyReaction $a $sid me@x me@x 1 {❤️} 1000 local {} me@x 1
            lappend out [store ownReactionClear $a $sid]
        }
        lappend out [store ownReactionClear $a sid1] [dict get [store reactionsForMessage $a 5000] ❤️] \
            [dict get [store reactionsForMessage $a 6000] ❤️]
    } -result {{👍 {reactors bob@x mine 0}} 👍 5000 6000 {} {reactors me@x mine 1 unsealed me@x} {reactors me@x mine 1}}

test messagestore-reaction-retract {an empty set retracts a reactor's reactions} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 5000 server_id sid1]]
        store applyReaction alice@example.com sid1 bob@x bob@x 0 {👍} 100
        store applyReaction alice@example.com sid1 bob@x bob@x 0 {} 110
        dict size [store reactionsForMessage alice@example.com 5000]
    } -result 0

test messagestore-reaction-before-message {a reaction stored before its target surfaces once the message lands} \
    {*}$ms_common \
    -body {
        set early [store applyReaction alice@example.com sid1 bob@x bob@x 0 {👍} 100]
        ms_batch [list [ms_msg timestamp 5000 server_id sid1]]
        list $early [dict keys [store reactionsForMessage alice@example.com 5000]]
    } -result {{} 👍}

test messagestore-reaction-own-set {ownReactions returns our current set for toggling} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 5000 server_id sid1]]
        store applyReaction alice@example.com sid1 me@x me@x 1 {👍 🎉} 100
        store ownReactions alice@example.com sid1 me@x
    } -result {👍 🎉}

test messagestore-reaction-enriches-rowtodict {a message dict carries its reactions} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 5000 server_id sid1]]
        store applyReaction alice@example.com sid1 bob@x bob@x 0 {👍} 100
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] reactions
    } -result {👍 {reactors bob@x mine 0}}

test messagestore-occupant-id-roundtrips {occupant_id is stored and read back} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 occupant_id occ-abc]]
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] occupant_id
    } -result {occ-abc}

# Each getter carries its own copy of the SELECT column list.
test messagestore-sender-fp-on-every-read-path \
    {sender_fp reaches the message dict from every getter} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body needle sender_fp aabbcc]]
        set out {}
        foreach getter {
            {get latest alice@example.com}
            {get before alice@example.com 200}
            {get after  alice@example.com 50}
            {get around alice@example.com 100 4}
        } {
            lappend out [dict get \
                [lindex [ms_msgs [store {*}$getter]] 0] sender_fp]
        }
        foreach rows [list [store get ids alice@example.com 100] \
                           [store search alice@example.com needle]] {
            lappend out [dict get [lindex $rows 0] sender_fp]
        }
        lsort -unique $out
    } -result {aabbcc}

test messagestore-occupant-id-defaults-empty {a message dict without occupant_id stores empty} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100]]
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] occupant_id
    } -result {}

# --- Edits (XEP-0308) / retractions (XEP-0424) ------------------------------

test messagestore-edit-swaps-body {applyEdit replaces body and sets edited} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store applyEdit alice@example.com sid1 corrected "<xml/>" 200 \
            {encryption {} sender_fp {}}
        set m [lindex [ms_msgs [store get latest alice@example.com]] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {corrected 1}

# Audit S24: a peer that copies the origin-id of our message into one of its
# own does not have our edit or retraction land on its row.
test messagestore-own-target-wins-over-a-copied-origin-id {an id that is our send's own_id and a peer's copied origin-id resolves to our row} \
    {*}$ms_common \
    -body {
        ms_batch [list \
            [ms_msg timestamp 100 origin_id copied-x body "peer's copy" server_id s-peer] \
            [ms_msg timestamp 200 own_id copied-x origin_id copied-x from_jid juliet@example.com/pc \
                body mine server_id s-mine]]
        store applyRetract alice@example.com copied-x
        lmap ts {100 200} {
            set r [store rowAt alice@example.com $ts]
            list [dict get $r body] [dict get $r retracted]
        }
    } -result {{{peer's copy} 0} {{} 1}}

test messagestore-edit-stamps-encryption \
    {applyEdit rewrites the row's lock to the correction's} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store applyEdit alice@example.com sid1 corrected "<xml/>" 200 \
            {encryption omemo sender_fp aabb}
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] \
            encryption
    } -result {omemo}

test messagestore-edit-defaults-not-edited {an unedited message reports edited 0} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1]]
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] edited
    } -result {0}

test messagestore-edit-lww-rejects-older {an older edit does not overwrite a newer one} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store applyEdit alice@example.com sid1 newer "<xml/>" 300 \
            {encryption {} sender_fp {}}
        store applyEdit alice@example.com sid1 older "<xml/>" 200 \
            {encryption {} sender_fp {}}
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] content body
    } -result {newer}

# Times on two clocks: a local one is ours (our own action, or a live
# stanza with no stamp), a server one the archive's or a trusted <delay>;
# with our clock ahead of the server's, ours read later than they are.

test messagestore-edit-server-after-local \
    {an archived edit stamped past the chat's mark when ours was made beats ours} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store noteArchiveTs alice@example.com 1000
        store applyEdit alice@example.com sid1 mine "<xml/>" 5000 \
            {encryption {} sender_fp {}} local
        store applyEdit alice@example.com sid1 theirs "<xml/>" 2000 \
            {encryption {} sender_fp {}} server
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] content body
    } -result {theirs}

test messagestore-edit-server-before-local \
    {an archived edit from before the chat's mark when ours was made loses} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store noteArchiveTs alice@example.com 1000
        store applyEdit alice@example.com sid1 mine "<xml/>" 5000 \
            {encryption {} sender_fp {}} local
        store applyEdit alice@example.com sid1 old "<xml/>" 900 \
            {encryption {} sender_fp {}} server
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] content body
    } -result {mine}

test messagestore-edit-live-beats-server \
    {a live edit wins over a held archived one, whatever the numbers say} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store applyEdit alice@example.com sid1 archived "<xml/>" 5000 \
            {encryption {} sender_fp {}} server
        store applyEdit alice@example.com sid1 live "<xml/>" 4000 \
            {encryption {} sender_fp {}} local
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] content body
    } -result {live}

test messagestore-reaction-server-after-local \
    {an archived reaction set stamped past the mark replaces our later-stamped one} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 5000 server_id sid1]]
        store noteArchiveTs alice@example.com 1000
        store applyReaction alice@example.com sid1 me@x me@x 1 {👍} 9000 local
        store applyReaction alice@example.com sid1 me@x me@x 1 {} 2000 server
        dict size [store reactionsForMessage alice@example.com 5000]
    } -result 0

test messagestore-reaction-live-beats-server \
    {a live reaction set wins over a held archived one stamped later} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 5000 server_id sid1]]
        store applyReaction alice@example.com sid1 bob@x bob@x 0 {👍} 9000 server
        store applyReaction alice@example.com sid1 bob@x bob@x 0 {🎉} 8000 local
        dict keys [store reactionsForMessage alice@example.com 5000]
    } -result 🎉

test messagestore-archive-mark-forward-only \
    {the chat's mark only moves forward: an older stamp noted later does not pull it back} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store noteArchiveTs alice@example.com 1000
        store noteArchiveTs alice@example.com 500
        store applyEdit alice@example.com sid1 mine "<xml/>" 5000 \
            {encryption {} sender_fp {}} local
        store applyEdit alice@example.com sid1 old "<xml/>" 800 \
            {encryption {} sender_fp {}} server
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] content body
    } -result {mine}

test messagestore-archive-mark-kept-with-the-rows \
    {the chat's mark is stored with the next batch of rows and read back by a new handle} \
    {*}$ms_common \
    -body {
        store noteArchiveTs alice@example.com 1000
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store destroy
        tacky_messagestore create store -store ms_store \
            -account [ms_store account_id juliet@example.com]
        store applyEdit alice@example.com sid1 mine "<xml/>" 5000 \
            {encryption {} sender_fp {}} local
        store applyEdit alice@example.com sid1 old "<xml/>" 900 \
            {encryption {} sender_fp {}} server
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] content body
    } -result {mine}

test messagestore-edit-clock-kept-on-the-row \
    {an applied edit keeps its clock and, for a local one, the chat's mark beside its time} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store noteArchiveTs alice@example.com 1000
        store applyEdit alice@example.com sid1 mine "<xml/>" 5000 \
            {encryption {} sender_fp {}} local
        [ms_store db] eval {SELECT edited_ts, edited_clock, edited_after FROM chat_message
            WHERE chat_jid = 'alice@example.com'}
    } -result {5000 local 1000}

test messagestore-edit-target-not-found {applyEdit on an unknown target returns empty} \
    {*}$ms_common \
    -body {
        store applyEdit alice@example.com nope corrected "<xml/>" 200 \
            {encryption {} sender_fp {}}
    } -result {}

test messagestore-retract-tombstones {applyRetract sets retracted} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1]]
        store applyRetract alice@example.com sid1
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] retracted
    } -result {1}

test messagestore-retract-wipes-the-content \
    {a tombstone keeps no text, no stanza, no files and no mentions} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body secret raw_xml "<message><body>secret</body></message>" \
            attachments [list [dict create url https://x.example/a.png]] forward {name a from a@x date 1 peer "" id ""} \
            mentions [list [dict create begin 0 end 3 uri xmpp:a@x]]]]
        store applyRetract alice@example.com sid1
        set r [lindex [store rows alice@example.com] 0]
        list [dict get $r retracted] [dict get $r body] [dict get $r raw_xml] [dict get $r attachments] \
            [dict get $r media] [dict get $r forward] [dict get $r mentions] [store search alice@example.com secret]
    } -result {1 {} {} {} {} {} {} {}}

test messagestore-two-id-less-offers-in-one-second-are-two-rows \
    {two direct-file offers from one sender in one second, with no ids and no body, are two rows: their attachments differ} \
    {*}$ms_common \
    -body {
        set a1 [list [dict create url "" name a.txt p2p 1 p2p_sid s1]]
        set a2 [list [dict create url "" name b.txt p2p 1 p2p_sid s2]]
        set r1 [store store [list [ms_msg timestamp 5000100 body "" from_jid bob@example.com attachments $a1]]]
        set r2 [store store [list [ms_msg timestamp 5000200 body "" from_jid bob@example.com attachments $a2]]]
        # The same offer again, id-less, is still the one row.
        set r3 [store store [list [ms_msg timestamp 5000300 body "" from_jid bob@example.com attachments $a1]]]
        list [llength [dict get $r1 inserted]] [llength [dict get $r2 inserted]] \
            [llength [dict get $r3 inserted]] [store count alice@example.com message]
    } -result {1 1 0 2}

test messagestore-alias-resolves-to-the-original \
    {a correction's id resolves to the message it corrected, and an alias of an alias to the same one} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 origin_id m1 body helo]]
        store addAlias alice@example.com m2 m1
        store addAlias alice@example.com m3 m2
        list [store resolveTargetTs alice@example.com m2] [store resolveTargetTs alice@example.com m3] \
            [store resolveTargetTs alice@example.com nope]
    } -result {100 100 {}}

test messagestore-alias-never-shadows-a-stored-id \
    {an id a stored message carries is never made an alias of another} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 origin_id m1 body a] [ms_msg timestamp 200 origin_id m2 body b]]
        store addAlias alice@example.com m2 m1
        store resolveTargetTs alice@example.com m2
    } -result {200}

test messagestore-pending-patches-are-taken-once-in-order \
    {pending patches come back oldest first for any id they name, and are gone after} \
    {*}$ms_common \
    -body {
        store addPendingPatch alice@example.com m1 edit 300 {new_body b}
        store addPendingPatch alice@example.com m1 retract 400 {}
        store addPendingPatch alice@example.com s9 edit 500 {new_body c}
        set got [store takePendingPatches alice@example.com {m1 s9}]
        list [lmap p $got { lrange $p 0 1 }] [store pendingPatchCount alice@example.com]
    } -result {{{edit 300} {retract 400} {edit 500}} 0}

test messagestore-one-sender-cannot-evict-everyones-pending-patches \
    {past 100 pending patches of one sender its oldest go, while another sender's and an unkeyed one stay} \
    {*}$ms_common \
    -body {
        store addPendingPatch room@muc.example.com?join a1 edit 1 {new_body a sender_key id:alice}
        store addPendingPatch room@muc.example.com?join r1 retract 2 {sender_key {}}
        for {set i 0} {$i < 150} {incr i} {
            store addPendingPatch room@muc.example.com?join m$i retract [expr {10 + $i}] {sender_key id:mallory}
        }
        list [store pendingPatchCount room@muc.example.com?join] \
            [llength [store takePendingPatches room@muc.example.com?join {a1 r1}]] \
            [llength [store takePendingPatches room@muc.example.com?join {m49 m50}]]
    } -result {102 2 1}

test messagestore-retract-is-sticky {a retracted message cannot be edited afterwards} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id sid1 body original]]
        store applyRetract alice@example.com sid1
        set skipped [store applyEdit alice@example.com sid1 sneaky "<xml/>" 500 \
            {encryption {} sender_fp {}}]
        set m [lindex [ms_msgs [store get latest alice@example.com]] 0]
        list $skipped [dict exists $m content] [dict get $m retracted]
    } -result {{} 0 1}

test messagestore-reconcile-backfills-occupant-id \
    {confirming a pending own send backfills its occupant_id from the echo} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 own_id o1 origin_id o1 \
            server_status pending occupant_id ""]]
        store reconcile alice@example.com sidA o1 o1 100 occ-me
        dict get [lindex [ms_msgs [store get latest alice@example.com]] 0] occupant_id
    } -result {occ-me}

# --- The newest message per chat (what a chat list previews) -----------------

test messagestore-lastmessage-is-the-newest {lastMessage is the chat's newest message, enriched} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body first] [ms_msg timestamp 200 body latest]]
        set m [store lastMessage alice@example.com]
        list [dict get $m timestamp] [dict get $m content] [dict get $m is_outgoing]
    } -result {200 {type text body latest} 0}

test messagestore-lastmessage-none {a chat with no history has no last message} \
    {*}$ms_common \
    -body {
        store lastMessage nobody@example.com
    } -result {}

test messagestore-lastmessage-skips-hole {a hole newer than every message is not the tail} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body real server_id s1]]
        store hole add alice@example.com newer 100
        list [store count alice@example.com hole] \
            [dict get [store lastMessage alice@example.com] timestamp]
    } -result {1 100}

test messagestore-lastmessages-one-per-chat {lastMessages picks each chat's own tail in one pass} \
    {*}$ms_common \
    -body {
        # Two batches: within one, store keeps the rows ascending, and the
        # point here is the newest stamp winning, not the last row stored.
        ms_batch [list [ms_msg timestamp 300 body a-new]]
        ms_batch [list [ms_msg timestamp 100 body a-old]]
        ms_batch [list [ms_msg timestamp 200 chat_jid bob@example.com body b-only]]
        set out {}
        dict for {jid m} [store lastMessages] {
            lappend out $jid [dict get $m content body]
        }
        lsort -stride 2 $out
    } -result {alice@example.com a-new bob@example.com b-only}

test messagestore-lastmessages-tombstone {a retracted tail is still the tail, as a tombstone} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 body gone server_id s1]]
        store applyRetract alice@example.com s1
        set m [dict get [store lastMessages] alice@example.com]
        list [dict get $m retracted] [dict exists $m content]
    } -result {1 0}

test messagestore-maxtimestamp-asks-for-one-chat \
    {maxTimestamp answers from the one chat, without the whole account's activity scan} \
    {*}$ms_common \
    -body {
        ms_batch [list [ms_msg timestamp 100 server_id s1] [ms_msg timestamp 300 server_id s3]]
        ms_batch [list [ms_msg chat_jid bob@example.com from_jid bob@example.com timestamp 500 server_id b5]] \
            bob@example.com
        store hole add alice@example.com newer 300
        set ::_ms_scans 0
        trace add execution store enter {apply {{cmd op} {
            if {[lindex $cmd 1] eq "activity"} { incr ::_ms_scans }
        }}}
        set out [list [store maxTimestamp alice@example.com] [store maxTimestamp bob@example.com] \
            [store maxTimestamp carol@example.com]]
        trace remove execution store enter {apply {{cmd op} {
            if {[lindex $cmd 1] eq "activity"} { incr ::_ms_scans }
        }}}
        lappend out $::_ms_scans
    } -result {300 500 {} 0}

# The id lookups a catch-up makes for every archived stanza (reconcile, the
# duplicate check of store, resolveTargetTs and rowsByTarget, a receipt's
# markRemoteStatus) go through the partial indexes on server_id, own_id and
# origin_id rather than the chat's rows: counted in the virtual machine's
# instructions (the progress handler, every 100), the five over a chat of
# 3,000 rows ran some 180,000 when they walked it (1,786 calls of the
# handler, 24 over 30 rows); by the indexes a few hundred, whatever the
# chat's length.
proc ms_vm_ops {script} {
    set db [set [store info vars db]]
    set ::ms_ops 0
    $db progress 100 {incr ::ms_ops; expr 0}
    try {
        uplevel 1 $script
    } finally {
        $db progress 0 {}
    }
    return $::ms_ops
}

test messagestore-id-lookups-take-the-indexes-not-the-chat \
    {reconcile, the duplicate check, resolveTargetTs, rowsByTarget and markRemoteStatus cost the same over a chat of 3,000 rows as over one of 30} \
    {*}$ms_common -body {
        set out {}
        foreach n {30 3000} {
            set chat c$n@example.com
            set batch {}
            for {set i 0} {$i < $n} {incr i} {
                lappend batch [ms_msg chat_jid $chat timestamp [expr {1000000 + $i * 1000}] \
                    server_id s$i origin_id o$i own_id [expr {$i % 2 ? "w$i" : ""}] \
                    from_jid me@example.com/x]
            }
            store store $batch
            set ops [ms_vm_ops {
                store reconcile $chat nosuch nosuchown nosuchorigin 9000000000
                store store [list [ms_msg chat_jid $chat timestamp 9000000000 \
                    server_id fresh origin_id freshorigin]]
                store resolveTargetTs $chat nosuch
                store rowsByTarget $chat nosuch
                store markRemoteStatus $chat nosuch delivered
            }]
            lappend out [expr {$ops < 20 ? "few" : $ops}]
        }
        set out
    } -result {few few}

test messagestore-pending-sends-read-the-pending-rows-not-the-account \
    {pendingSends, asked whenever an OMEMO session comes ready, costs the same beside 3,000 stored rows as beside 30} \
    {*}$ms_common -body {
        set out {}
        foreach n {30 3000} {
            set chat p$n@example.com
            set batch {}
            for {set i 0} {$i < $n} {incr i} {
                lappend batch [ms_msg chat_jid $chat timestamp [expr {1000000 + $i * 1000}] \
                    server_id s$i own_id w$i from_jid me@example.com/x]
            }
            store store $batch
            store store [list [ms_msg chat_jid $chat timestamp 9000000000 \
                own_id waiting from_jid me@example.com/x server_status pending]]
            set rows {}
            set ops [ms_vm_ops { set rows [store pendingSends] }]
            lappend out [lmap r $rows {dict get $r own_id}] [expr {$ops < 5 ? "few" : $ops}]
        }
        set out
    } -result {waiting few {waiting waiting} few}

# --- What a purge leaves in the files (audit 2026-10-27 core M1, L1) --------
#
# A store on a real, unkeyed file, so its bytes can be read for a word only
# one message said. preserve_history off (a stand-in client answers the
# setting), so clearChat deletes. Keyed, the same bytes would be under the
# key: what these pin is that the words are not there for the key to open.

proc ms_fake_client {args} {
    if {[lindex $args 0] eq "cget"} { return ::ms_fake_owner }
    return
}
# `setting get -key preserve_history` -> 0, as tacky_setting_get asks it.
proc ms_fake_owner {args} { return 0 }

proc ms_file_has {path token} {
    if {![file exists $path]} { return 0 }
    set fh [open $path rb]
    set data [read $fh]
    close $fh
    expr {[string first $token $data] >= 0}
}

proc ms_purge_dir {} {
    set dir [file join [::tcltest::temporaryDirectory] mspurge-[pid]-[incr ::ms_purge_n]]
    file delete -force $dir
    file mkdir $dir
    return $dir
}

test messagestore-cleared-words-leave-the-full-text-index \
    {a cleared chat's words are not left in the store file by the full-text index} -body {
    set path [file join [ms_purge_dir] m.db]
    tacky_store create ms_file -path $path
    tacky_messagestore create pstore -store ms_file \
        -account [ms_file account_id juliet@example.com] -client ms_fake_client
    pstore store [list [ms_msg timestamp 1000 server_id a body "meet at zzfuchsiaplacezz tonight"]]
    foreach i {1 2 3 4 5} {
        pstore store [list [ms_msg timestamp [expr {1000 + $i}] server_id b$i body "hello world $i"]]
    }
    set found [llength [pstore search alice@example.com zzfuchsiaplacezz]]
    pstore clearChat alice@example.com
    pstore destroy
    ms_file destroy
    list $found [ms_file_has $path zzfuchsiaplacezz] [ms_file_has $path-wal zzfuchsiaplacezz]
} -result {1 0 0}

test messagestore-an-older-store-is-optimised-once \
    {a store written before FTS5 secure-delete loses the words its index kept at the next open} -body {
    set path [file join [ms_purge_dir] m.db]
    tacky_store create ms_file -path $path
    set acct [ms_file account_id juliet@example.com]
    ms_file destroy
    # The file as an older build left it: no secure-delete option, and a
    # message deleted through the triggers.
    sqlite3 ms_raw $path
    ms_raw eval {PRAGMA secure_delete = ON}
    ms_raw eval {DELETE FROM chat_fts_config WHERE k = 'secure-delete'}
    ms_raw close
    sqlite3 ms_raw $path
    ms_raw eval {PRAGMA secure_delete = ON}
    ms_raw eval {INSERT INTO chat_message (account_id, timestamp, chat_jid, kind, body)
                 VALUES ($acct, 1000, 'alice@example.com', 'message', 'zzvermilionzz was here')}
    foreach i {1 2 3 4 5} {
        ms_raw eval {INSERT INTO chat_message (account_id, timestamp, chat_jid, kind, body)
                     VALUES ($acct, 1000 + $i, 'alice@example.com', 'message', 'hello ' || $i)}
    }
    ms_raw eval {DELETE FROM chat_message WHERE timestamp = 1000}
    ms_raw close
    set before [ms_file_has $path zzvermilionzz]
    tacky_store create ms_file -path $path
    set flag [ms_file db]
    set flag [$flag onecolumn {SELECT v FROM chat_fts_config WHERE k = 'secure-delete'}]
    tacky_messagestore create pstore -store ms_file -account $acct
    set still [llength [pstore search alice@example.com hello]]
    pstore destroy
    ms_file destroy
    list $before $flag $still [ms_file_has $path zzvermilionzz]
} -result {1 1 5 0}

test messagestore-a-purge-truncates-the-write-ahead-log \
    {after a clear with preserve_history off the -wal holds no frame of the deleted rows while the store stays open} -body {
    set path [file join [ms_purge_dir] m.db]
    tacky_store create ms_file -path $path
    tacky_messagestore create pstore -store ms_file \
        -account [ms_file account_id juliet@example.com] -client ms_fake_client
    pstore store [list [ms_msg timestamp 1000 server_id a body "zzcinnabarzz at noon"]]
    set logged [ms_file_has $path-wal zzcinnabarzz]
    pstore clearChat alice@example.com
    set after [list [ms_file_has $path-wal zzcinnabarzz] [file size $path-wal]]
    pstore destroy
    ms_file destroy
    list $logged {*}$after
} -result {1 0 0}

test messagestore-a-retraction-with-preserve-off-truncates-the-log \
    {a retraction with preserve_history off leaves its words in neither the -wal nor the file} -body {
    set path [file join [ms_purge_dir] m.db]
    tacky_store create ms_file -path $path
    tacky_messagestore create pstore -store ms_file \
        -account [ms_file account_id juliet@example.com] -client ms_fake_client
    pstore store [list [ms_msg timestamp 1000 server_id a body "zzcobaltzz is the word"]]
    pstore applyRetractAt alice@example.com 1000
    set open [list [ms_file_has $path-wal zzcobaltzz] [ms_file_has $path zzcobaltzz]]
    pstore destroy
    ms_file destroy
    set open
} -result {0 0}

test messagestore-scrub-waits-out-a-burst {the store does not checkpoint inside a burst} -body {
    tacky_store create ms_file
    ms_file hold
    set in [ms_file scrub]
    ms_file settle
    set out [ms_file scrub]
    ms_file destroy
    list $in $out
} -result {0 1}

# =============================================================================
# Matrix placeholders taken off the chat (matrixHide, since 1.2.0)
# =============================================================================

test messagestore-matrix-hide-takes-a-placeholder-off-the-chat \
    {matrixHide takes an unreadable matrix_key placeholder (its late key showed a reaction) off pages, unread counts, the chat list's last row, its activity, lastUnreadable and search, keeps the row (rowAt, rowByTarget by its event id; a host's get ids draws it no more than a folded caption), answers its stamp once and "" after (one <Removed> for the caller), and touches no other row (audit F2 M-MX4)} \
    {*}$ms_common -body {
        ms_batch [list \
            [ms_msg timestamp 1000 body "first words" server_id s1] \
            [ms_msg timestamp 2000 body "Waiting for the key to this message." server_id ev2 \
                unreadable matrix_key encryption matrix]]
        set before [list [llength [ms_msgs [store get latest alice@example.com]]] \
            [store lastUnreadable alice@example.com]]
        set first [store matrixHide alice@example.com 2000]
        set again [store matrixHide alice@example.com 2000]
        set other [store matrixHide alice@example.com 1000]
        list $before $first $again $other \
            [lmap m [ms_msgs [store get latest alice@example.com]] { dict get $m timestamp }] \
            [lmap m [ms_msgs [store get before alice@example.com 3000]] { dict get $m timestamp }] \
            [dict get [store unreadTally alice@example.com] unread] \
            [dict get [store unreadTallies] alice@example.com unread] \
            [dict get [store tailRow alice@example.com] timestamp] \
            [dict get [store lastMessage alice@example.com] timestamp] \
            [store activity] [store lastUnreadable alice@example.com] \
            [ms_search_ts alice@example.com Waiting] [ms_search_ts alice@example.com first] \
            [llength [store get ids alice@example.com {2000}]] [dict get [store rowAt alice@example.com 2000] server_id] \
            [dict get [store rowByTarget alice@example.com ev2] timestamp]
    } -result {{2 2000} 2000 {} {} 1000 1000 1 1 1000 1000 {alice@example.com 1000} {} {} 1000 0 ev2 2000}

# --- branches no suite entered (the coverage of 2026-12-25) ----------------

test messagestore-older-row-with-no-room-below-it {a row older than the one at its stamp, with the millisecond under it full, takes the first free stamp below and stands before it} \
    {*}$ms_common -body {
        set batch {}
        foreach ts {5000000 4999999 4999998} {
            lappend batch [ms_msg timestamp $ts body b$ts server_id s$ts origin_id o$ts]
        }
        ms_batch [lreverse $batch]
        # Under a run bound of nothing the newest row below is no use to it.
        set saved $::tacky_messagestore::BelowRunUs
        set ::tacky_messagestore::BelowRunUs 1
        try {
            set r [ms_batch [list [ms_msg timestamp 5000000 body older server_id sx origin_id ox before_stored 1]]]
        } finally { set ::tacky_messagestore::BelowRunUs $saved }
        list [dict get $r inserted] [lmap m [ms_msgs [store get latest alice@example.com 10]] {
            dict get $m content body }]
    } -result {4999997 {older b4999998 b4999999 b5000000}}

test messagestore-copy-of-a-deleted-message-sweeps-the-hole {the archive's copy of a message deleted here is stored no more, and as a known message it proves the page meets the cache: the hole inside the page goes} \
    {*}$ms_common -body {
        ms_batch [list [ms_msg timestamp 1000000 server_id s1 origin_id o1] \
            [ms_msg timestamp 9000000 server_id s9 origin_id o9 body nine]]
        store hole add alice@example.com older 9000000
        store deleteRows alice@example.com [list [store idAt alice@example.com 1000000]]
        set before [ms_count hole]
        set r [ms_batch [list [ms_msg timestamp 1000000 server_id s1 origin_id o1] \
            [ms_msg timestamp 9500000 server_id s95 origin_id o95 body later]]]
        list $before [dict get $r inserted] [ms_count hole] [ms_count message]
    } -result {1 9500000 0 2}

test messagestore-search-names-a-captioned-file-once {a query that matches a file's caption and the file's own row finds the row once} \
    {*}$ms_common -body {
        ms_batch [list \
            [ms_msg timestamp 1000000 body "holiday https://h/a.jpg" server_id s1 origin_id o1 \
                attachments {{url https://h/a.jpg name a.jpg mime image/jpeg}}] \
            [ms_msg timestamp 2000000 body "holiday pictures" server_id s2 origin_id o2 attach_to o1]]
        store foldCaption alice@example.com 2000000 1000000
        list [ms_search_ts alice@example.com holiday] [ms_search_pairs holiday]
    } -result {1000000 {{1000000 alice@example.com}}}

test messagestore-a-reactor-with-sets-under-two-ids {a reactor whose sets came under two ids of a message before it did counts once, by the newer; one sealed goes before a newer clear one; ours are one whatever id of ours they went under} \
    {*}$ms_common -body {
        set jid alice@example.com
        store applyReaction $jid s1 bob Bob 0 A 100
        store applyReaction $jid o1 bob Bob 0 B 200
        store applyReaction $jid s1 eve Eve 0 C 100 server {} eve@example.com
        store applyReaction $jid o1 eve Eve 0 D 200 server {} -
        store applyReaction $jid s1 me1 me 1 E 300
        store applyReaction $jid o1 me2 me 1 F 250
        ms_batch [list [ms_msg timestamp 1000000 server_id s1 origin_id o1]]
        set out {}
        dict for {who set} [store reactionSets $jid 1000000] { lappend out $who [lindex $set 2] }
        lsort -stride 2 $out
    } -result {bob B eve C me1 E}

test messagestore-a-correction-brings-files-to-a-row-without {the files of a correction go onto a row that has none, its media kinds with them, and never replace those a row holds; a column that is no content is not taken} \
    {*}$ms_common -body {
        set jid alice@example.com
        ms_batch [list [ms_msg timestamp 1000000 server_id s1 origin_id o1 body "a file came"] \
            [ms_msg timestamp 2000000 server_id s2 origin_id o2 body x \
                attachments {{url https://h/old.png name old.png mime image/png}}]]
        set new {{url https://h/new.pdf name new.pdf mime application/pdf}}
        foreach {ts id} {1000000 s1 2000000 s2} {
            store applyEdit $jid $id https://h/new.pdf <m/> 5000000 \
                [dict create encryption "" sender_fp "" columns [dict create attachments $new from_jid mallory@example.com]]
        }
        lmap ts {1000000 2000000} {
            set r [store rowAt $jid $ts]
            list [dict get [lindex [dict get $r attachments] 0] name] [dict get $r media] [dict get $r from_jid]
        }
    } -match glob -result {{new.pdf * alice@example.com/phone} {old.png * alice@example.com/phone}}

test messagestore-what-a-message-said-at-a-time {bodyAsOf answers the newest form at or before the time asked, the first form before any correction, nothing for a message never corrected} \
    {*}$ms_common -body {
        set jid alice@example.com
        set stamp {encryption "" sender_fp ""}
        ms_batch [list [ms_msg timestamp 1000000 server_id s1 body one] [ms_msg timestamp 2000000 server_id s2 body other]]
        store applyEdit $jid s1 two <m/> 3000000 $stamp
        store applyEdit $jid s1 three <m/> 4000000 $stamp
        lmap at {500000 2999999 3000000 3999999 4000000} { lindex [store bodyAsOf $jid 1000000 $at] 0 }
    } -result {one one two two three}

test messagestore-a-message-never-corrected-has-no-forms {bodyAsOf of a message with no revision is empty} \
    {*}$ms_common -body {
        ms_batch [list [ms_msg timestamp 2000000 server_id s2 body other]]
        store bodyAsOf alice@example.com 2000000 9000000
    } -result {}

test messagestore-unshown-urls-of-an-unreadable-column {of many urls asked at once, one named in an attachments column that is no list of dicts still counts as shown} \
    {*}$ms_common -body {
        ms_batch [list [ms_msg timestamp 1000000 server_id s1 attachments {{url https://h/a.png} {oops https://h/odd.png x}}] \
            [ms_msg timestamp 2000000 server_id s2 origin_id o2 body b2 attachments {{url https://h/b.png}}]]
        store UnshownUrls {https://h/a.png https://h/b.png https://h/odd.png https://h/gone.png ""} 0
    } -result {https://h/gone.png}

test messagestore-an-alias-of-itself-is-none {an id is no alias of itself, by its own name nor through the alias it already has} \
    {*}$ms_common -body {
        set jid alice@example.com
        ms_batch [list [ms_msg timestamp 1000000 server_id s1 origin_id o1]]
        store addAlias $jid o1 o1
        store addAlias $jid e1 s1
        store addAlias $jid s9 e1
        # s9 stands for s1 now, so e1 named by s9 is s1's still, and s1 none.
        store addAlias $jid s1 s9
        list [store aliasOf $jid e1] [store aliasOf $jid s9] [store aliasOf $jid s1] [store aliasOf $jid o1] \
            [store aliasesRow $jid 1000000 {"" e1}] [store aliasesRow $jid 1000000 {"" zz}]
    } -result {s1 s1 {} {} 1 0}

test messagestore-an-ended-timer-ends-a-message-once {under preserve_history a message whose timer ended is retracted once, at its end; a second call, and one for a message gone, change nothing} \
    {*}$ms_common -body {
        set jid alice@example.com
        ms_batch [list [ms_msg timestamp 1000000 server_id s1 body secret eph_ttl 5]]
        set first [store expireRow $jid 1000000]
        set again [store expireRow $jid 1000000]
        set none [store expireRow $jid 7000000]
        set r [store rowAt $jid 1000000]
        list [dict get $first kept] $again $none [dict get $r retracted] [dict get $r body] \
            [lmap f [store revisions $jid 1000000] { dict get $f kind }]
    } -result {1 {} {} 1 {} {original retract}}

test messagestore-yes-or-no-of-a-chat {the store's yes-or-no questions of a chat with several rows that answer them} \
    {*}$ms_common -body {
        set jid room@muc.example.com
        set mk {{jid rows} {
            set i 0
            store store [lmap r $rows {
                incr i
                ms_msg chat_jid $jid from_jid $jid timestamp [expr {$i * 1000000}] body b$i server_id s$i origin_id o$i {*}$r
            }]
        }}
        set inv [list invite [dict create kind room room $jid]]
        apply $mk $jid [list $inv $inv [list from_jid me@x own_id w1]]
        apply $mk declined@x [list [list invite {kind room room r@x} invite_state declined] \
            [list invite {kind room room r@x} invite_state declined]]
        apply $mk plain@x {{} {} {own_id w2}}
        lmap c [list $jid declined@x plain@x none@x] {
            list [store hasArchived $c] [store ownBetween $c 0 9000000] [store onlySelfInvites $c] \
                [store onlyRoomChatRows $c] [store onlyDeclinedInvites $c]
        }
    } -result {{1 1 0 1 0} {1 0 0 0 1} {1 1 0 0 0} {0 0 0 0 0}}

test messagestore-a-file-less-offer-is-counted-for-a-pull {transferHeld counts the sealed messages up to a time, no others} \
    {*}$ms_common -body {
        ms_batch [list [ms_msg timestamp 1000000 server_id s1 body a encryption omemo] \
            [ms_msg timestamp 2000000 server_id s2 body b] \
            [ms_msg timestamp 3000000 server_id s3 body c encryption omemo]]
        list [store transferHeld alice@example.com ""] [store transferHeld alice@example.com 2500000]
    } -result {2 1}
test messagestore-a-page-of-deleted-copies-leaves-the-hole {the archive's page holds copies of messages deleted here alone: no row would say where it ended, so the hole inside it stands and what is below is asked for} \
    {*}$ms_common -body {
        ms_batch [list [ms_msg timestamp 1000000 server_id s1 origin_id o1] \
            [ms_msg timestamp 2000000 server_id s2 origin_id o2 body two] \
            [ms_msg timestamp 9000000 server_id s9 origin_id o9 body nine]]
        store hole add alice@example.com older 2000000
        store deleteRows alice@example.com [list [store idAt alice@example.com 1000000] [store idAt alice@example.com 2000000]]
        set r [ms_batch [list [ms_msg timestamp 1000000 server_id s1 origin_id o1] \
            [ms_msg timestamp 2000000 server_id s2 origin_id o2 body two]]]
        list [dict get $r inserted] [ms_count hole] [ms_count message]
    } -result {{} 1 1}

