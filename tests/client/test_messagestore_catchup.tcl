package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

# The store under a catch-up that peeks first: the newest page stored
# above the anchor, the walk coming to those rows again from below, and
# the holes between them.
set mc_common {
    -setup {
        tacky_store create mc_store
        tacky_messagestore create store -store mc_store \
            -account [mc_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        mc_store destroy
    }
}

proc mc_msg {args} {
    dict merge {
        timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml ""
    } $args
}

# Rows $from..$to (stamps n*1000, ids s<n>) of alice's chat as one batch.
proc mc_run {from to} {
    set out {}
    for {set i $from} {$i <= $to} {incr i} {
        lappend out [mc_msg timestamp [expr {$i * 1000}] server_id s$i body "line $i"]
    }
    return $out
}

proc mc_ts {result} { lmap m [dict get $result messages] { dict get $m timestamp } }

# A sealed placeholder at $ts, id $sid, as the newest page stores one.
proc mc_sealed {ts sid {jid alice@example.com}} {
    mc_msg timestamp $ts chat_jid $jid server_id $sid body "" encryption omemo \
        unreadable sealed raw_xml "<message id='$sid'><encrypted/></message>"
}

# =============================================================================
# Holes under the newest page
# =============================================================================

# The anchor at 100000 and its reconnect hole above it; the newest page
# lands above that hole. The hole stays between them: the newest page is
# what `get latest` serves, bounded below by the hole, and paging back from
# it reaches the hole at once.
test messagestore-catchup-peek-above-newer-hole \
    {the newest page's rows above a reconnect hole: get latest serves them, get before is bounded at the hole} \
    {*}$mc_common \
    -body {
        store store [mc_run 100 100]
        store hole add alice@example.com newer 100000
        store store [mc_run 500 504]
        # The page's own `older` hole below its oldest: the gap has one
        # already, so no second.
        store hole add alice@example.com older 500000
        list holes [store hole list alice@example.com] \
            latest [mc_ts [store get latest alice@example.com]] \
            bounded [dict get [store get latest alice@example.com] bounded] \
            before [mc_ts [store get before alice@example.com 500000]] \
            [dict get [store get before alice@example.com 500000] bounded] \
            after [mc_ts [store get after alice@example.com 100000]] \
            [dict get [store get after alice@example.com 100000] bounded]
    } -result {holes 100001 latest {500000 501000 502000 503000 504000} bounded 1 before {} 1 after {} 1}

# A chat with no anchor in the gap: the newest page's `older` hole is its
# own, one below its oldest row.
test messagestore-catchup-peek-older-hole-own-chat \
    {a chat the newest page alone has rows in gets one older hole just below them} \
    {*}$mc_common \
    -body {
        store store [mc_run 500 502]
        store hole add alice@example.com older 500000
        store hole add alice@example.com older 500000
        list [store hole list alice@example.com] \
            [dict get [store get before alice@example.com 500000] bounded]
    } -result {499999 1}

# Paging back from the newest page (`history -before`) brings a page of the
# archive below it that reaches the anchor: its overlap with the stored
# anchor sweeps the hole, and the chat reads whole.
test messagestore-catchup-page-back-fills-the-hole \
    {a backward page reaching the anchor sweeps the hole under the newest page} \
    {*}$mc_common \
    -body {
        store store [mc_run 100 100]
        store hole add alice@example.com newer 100000
        store store [mc_run 500 504]
        store hole add alice@example.com older 500000
        # The archive's page before the newest page's oldest, down to and
        # including the anchor (a duplicate).
        store store [concat [mc_run 100 100] [mc_run 300 304]]
        list [store hole list alice@example.com] \
            [llength [dict get [store get latest alice@example.com] messages]] \
            [dict get [store get latest alice@example.com] bounded]
    } -result {{} 11 0}

# The walk from the anchor stores what lies between and comes to the newest
# page's rows again: they are duplicates, nothing is stored twice, and the
# walk's sweep from the anchor up removes the hole.
test messagestore-catchup-walk-meets-the-peek \
    {the walk's page, the newest page's rows among it, stores nothing twice and its sweep closes the hole} \
    {*}$mc_common \
    -body {
        store store [mc_run 100 100]
        store hole add alice@example.com newer 100000
        store store [mc_run 500 504]
        store hole add alice@example.com older 500000
        set r [store store [mc_run 101 504]]
        store hole removeBetween alice@example.com 100000 504000
        list inserted [llength [dict get $r inserted]] \
            rows [store count alice@example.com message] \
            holes [store hole list alice@example.com] \
            first [lindex [mc_ts [store get after alice@example.com 0 1000]] 0] \
            last [lindex [mc_ts [store get latest alice@example.com 1]] 0]
    } -result {inserted 399 rows 405 holes {} first 100000 last 504000}

# A walk cut short below the newest page leaves the hole between the two:
# the rows it stored are under the hole, the newest page above it.
test messagestore-catchup-short-walk-keeps-the-hole \
    {a walk that stops below the newest page leaves the hole above what it stored} \
    {*}$mc_common \
    -body {
        store store [mc_run 100 100]
        store hole add alice@example.com newer 100000
        store store [mc_run 500 504]
        store hole add alice@example.com older 500000
        store store [mc_run 101 200]
        store hole removeBetween alice@example.com 100000 200000
        # The reconnect hole above the walk's newest, as a short settle
        # places it.
        store hole add alice@example.com newer 200000
        list [store hole list alice@example.com] \
            [mc_ts [store get latest alice@example.com]] \
            [lindex [mc_ts [store get before alice@example.com 500000]] end] \
            [dict get [store get before alice@example.com 500000] bounded]
    } -result {200001 {500000 501000 502000 503000 504000} {} 1}

# =============================================================================
# The duplicate's fast path: a row by its archive id
# =============================================================================

test messagestore-catchup-known-archive-id \
    {knownArchiveId finds a stored row by its stanza-id in its own chat alone} \
    {*}$mc_common \
    -body {
        store store [mc_run 1 2]
        store store [list [mc_sealed 9000 s9]]
        store store [list [mc_msg chat_jid bob@example.com from_jid bob@example.com/x \
            timestamp 5000 server_id b5]]
        list [store knownArchiveId alice@example.com s2] \
            [store knownArchiveId alice@example.com s9] \
            [store knownArchiveId alice@example.com b5] \
            [store knownArchiveId alice@example.com nope] \
            [store knownArchiveId alice@example.com ""]
    } -result {{timestamp 2000 sealed 0} {timestamp 9000 sealed 1} {} {} {}}

# A hole or a pending send has no archive id; neither is found.
test messagestore-catchup-known-archive-id-citizens-only \
    {knownArchiveId never answers a hole or a pending send} \
    {*}$mc_common \
    -body {
        store store [list [mc_msg timestamp 1000 own_id o1 server_status pending]]
        store hole add alice@example.com older 5000
        list [store knownArchiveId alice@example.com o1] [store hole list alice@example.com]
    } -result {{} 4999}

cleanupTests
