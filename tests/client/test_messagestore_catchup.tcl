package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

# The store under a catch-up that peeks first: the newest page stored
# above the anchor, the walk coming to those rows again from below, the
# holes between them, and the placeholders the newest page could not open
# (unreadable `sealed`), opened in place when the walk reaches them.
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
    } -result {{timestamp 2000 sealed 0 origin_id {} from_jid alice@example.com/phone} {timestamp 9000 sealed 1 origin_id {} from_jid alice@example.com/phone} {} {} {}}

# A hole or a pending send has no archive id; neither is found.
test messagestore-catchup-known-archive-id-citizens-only \
    {knownArchiveId never answers a hole or a pending send} \
    {*}$mc_common \
    -body {
        store store [list [mc_msg timestamp 1000 own_id o1 server_status pending]]
        store hole add alice@example.com older 5000
        list [store knownArchiveId alice@example.com o1] [store hole list alice@example.com]
    } -result {{} 4999}

test messagestore-catchup-reconcile-sealed {reconcile's duplicate says whether the row is a sealed placeholder} \
    {*}$mc_common \
    -body {
        store store [mc_run 1 1]
        store store [list [mc_sealed 9000 s9]]
        list [dict get [store reconcile alice@example.com s1 "" "" 1000] sealed] \
            [dict get [store reconcile alice@example.com s9 "" "" 9000] sealed] \
            [dict get [store reconcile alice@example.com s9 "" "" 9000] stored_ts]
    } -result {0 1 9000}

# =============================================================================
# Sealed placeholders
# =============================================================================

# A placeholder is no unread message, no preview and no activity, and
# dates the chat as an unreadable row does.
test messagestore-catchup-sealed-is-a-placeholder \
    {a sealed row is served as a placeholder: not unread, not the preview, not a run} \
    {*}$mc_common \
    -body {
        store store [list [mc_msg timestamp 1000 server_id s1 own_id me1 body mine]]
        store store [list [mc_sealed 9000 s9]]
        list [dict get [store unreadTally alice@example.com] unread] \
            [dict get [store lastMessage alice@example.com] timestamp] \
            [store activity] [store lastUnreadable alice@example.com] \
            [store isAbsorbed alice@example.com s9] \
            [mc_ts [store get latest alice@example.com]]
    } -result {0 1000 {alice@example.com 1000} 9000 0 {1000 9000}}

# Opened in place: the row keeps its key and ids, takes what the message
# says, and is a message like any other from then on.
test messagestore-catchup-sealed-opened-in-place \
    {sealedOpened patches the placeholder in place, its stamp and ids kept} \
    {*}$mc_common \
    -body {
        store store [list [mc_sealed 9000 s9]]
        set first [store sealedOpened alice@example.com 9000 [mc_msg timestamp 1 \
            server_id s9 origin_id o9 body "the secret words" encryption omemo \
            sender_fp abcd raw_xml "<message id='s9'/>" reply_id r1 \
            reply_to alice@example.com/phone]]
        set again [store sealedOpened alice@example.com 9000 [mc_msg body other]]
        set row [store rowAt alice@example.com 9000]
        list $first $again [store count alice@example.com message] \
            [dict get $row body] [dict get $row server_id] [dict get $row origin_id] \
            [dict get $row sender_fp] [dict get $row reply_id] [dict get $row unreadable] \
            [dict get [store unreadTally alice@example.com] unread] \
            [dict get [store lastMessage alice@example.com] timestamp] \
            [store lastUnreadable alice@example.com] \
            [lmap m [store search alice@example.com secret] { dict get $m timestamp }] \
            [store knownArchiveId alice@example.com s9]
    } -result {9000 {} 1 {the secret words} s9 o9 abcd r1 {} 1 9000 {} 9000 {timestamp 9000 sealed 0 origin_id o9 from_jid alice@example.com/phone}}

test messagestore-catchup-sealed-opened-only-sealed \
    {sealedOpened leaves an open row and a missing one alone} \
    {*}$mc_common \
    -body {
        store store [mc_run 1 1]
        list [store sealedOpened alice@example.com 1000 [mc_msg body changed]] \
            [store sealedOpened alice@example.com 77 [mc_msg body changed]] \
            [dict get [store rowAt alice@example.com 1000] body]
    } -result {{} {} {line 1}}

# Opened to no row of its own: off the chat, still its copy's duplicate.
test messagestore-catchup-sealed-hide \
    {sealedHide takes the placeholder off every page and keeps it findable by its id} \
    {*}$mc_common \
    -body {
        store store [mc_run 1 1]
        store store [list [mc_sealed 9000 s9]]
        list [store sealedHide alice@example.com 9000] [store sealedHide alice@example.com 9000] \
            [mc_ts [store get latest alice@example.com]] \
            [store lastUnreadable alice@example.com] \
            [dict get [store knownArchiveId alice@example.com s9] timestamp] \
            [store sealedRows alice@example.com]
    } -result {9000 {} 1000 {} 9000 {}}

test messagestore-catchup-sealed-rows \
    {sealedRows lists what is still sealed, of one chat or of every chat, oldest first} \
    {*}$mc_common \
    -body {
        store store [list [mc_sealed 7000 s7] [mc_sealed 9000 s9]]
        store store [list [mc_sealed 8000 b8 bob@example.com]]
        store sealedOpened alice@example.com 7000 [mc_msg body opened]
        list [lmap r [store sealedRows alice@example.com] { dict get $r timestamp }] \
            [lmap r [store sealedRows] { list [dict get $r chat_jid] [dict get $r server_id] }] \
            [dict get [lindex [store sealedRows alice@example.com] 0] raw_xml]
    } -result {9000 {{bob@example.com b8} {alice@example.com s9}} {<message id='s9'><encrypted/></message>}}

test messagestore-catchup-sealed-classify \
    {sealedClassify settles a placeholder as one this device cannot read} \
    {*}$mc_common \
    -body {
        store store [list [mc_sealed 9000 s9] [mc_sealed 9500 s95]]
        list [store sealedClassify alice@example.com 9000 not_for_us "not for this device"] \
            [store sealedClassify alice@example.com 9000 crypto] \
            [store sealedClassify alice@example.com 9500 crypto] \
            [dict get [store rowAt alice@example.com 9000] unreadable] \
            [dict get [store rowAt alice@example.com 9000] body] \
            [dict get [store rowAt alice@example.com 9500] body] \
            [store sealedRows] \
            [catch {store sealedClassify alice@example.com 9000 bogus}]
    } -result {9000 {} 9500 not_for_us {not for this device} {} {} 1}

cleanupTests

test messagestore-catchup-older-row-goes-under-the-row-at-its-stamp \
    {a row stored with before_stored (older than the row at its stamp, the caller's archive order) goes under it, a millisecond's room below it kept for others of that stamp; without the word it is bumped above, as a newer one} \
    {*}$mc_common -body {
        store store [list [dict create chat_jid alice@example.com timestamp 500000 \
            from_jid alice@example.com/phone body newer server_id n1 own_id "" raw_xml ""]]
        store store [list [dict create chat_jid alice@example.com timestamp 500000 \
            from_jid alice@example.com/phone body older server_id o1 own_id "" raw_xml "" before_stored 1]]
        store store [list [dict create chat_jid alice@example.com timestamp 500000 \
            from_jid alice@example.com/phone body newest server_id n2 own_id "" raw_xml ""]]
        lmap m [dict get [store get latest alice@example.com 10] messages] {
            list [dict get $m content body] [dict get $m timestamp]
        }
    } -result {{older 499000} {newer 500000} {newest 500001}}

# Openfire stamps milliseconds: a burst the catch-up's newest page ends
# with shares one stamp with the rows the walk brings after it, oldest
# first, one store call each (message.tcl CatchupPage).
test messagestore-catchup-older-rows-at-one-stamp-keep-their-order \
    {rows stored one by one with before_stored and the same stamp read in the order they came, above the row before them and under the row at their stamp} \
    {*}$mc_common -body {
        store store [list [dict create chat_jid alice@example.com timestamp 499500 \
            from_jid alice@example.com/phone body before server_id b0 own_id "" raw_xml ""]]
        store store [list [dict create chat_jid alice@example.com timestamp 500000 \
            from_jid alice@example.com/phone body peek server_id p1 own_id "" raw_xml ""]]
        foreach i {1 2 3} {
            store store [list [dict create chat_jid alice@example.com timestamp 500000 \
                from_jid alice@example.com/phone body walk$i server_id w$i own_id "" raw_xml "" \
                before_stored 1]]
        }
        lmap m [dict get [store get latest alice@example.com 10] messages] {
            list [dict get $m content body] [dict get $m timestamp]
        }
    } -result {{before 499500} {walk1 499501} {walk2 499502} {walk3 499503} {peek 500000}}

test messagestore-catchup-older-rows-at-one-stamp-over-a-hole \
    {the hole the catch-up's newest page leaves a microsecond under its oldest row is no row: such rows still go above the row before them, in their order} \
    {*}$mc_common -body {
        store store [list [dict create chat_jid alice@example.com timestamp 499500 \
            from_jid alice@example.com/phone body before server_id b0 own_id "" raw_xml ""]]
        store store [list [dict create chat_jid alice@example.com timestamp 500000 \
            from_jid alice@example.com/phone body peek server_id p1 own_id "" raw_xml ""]]
        store hole add alice@example.com older 500000
        foreach i {1 2} {
            store store [list [dict create chat_jid alice@example.com timestamp 500000 \
                from_jid alice@example.com/phone body walk$i server_id w$i own_id "" raw_xml "" \
                before_stored 1]]
        }
        lmap r [store rows alice@example.com] {
            list [dict get $r kind] [dict get $r body] [dict get $r timestamp]
        }
    } -result {{message before 499500} {message walk1 499501} {message walk2 499502} {hole {} 499999} {message peek 500000}}

test messagestore-catchup-older-rows-at-one-stamp-from-afar \
    {with nothing stored within the millisecond under the stamp, such rows start a millisecond under it and still read in their order} \
    {*}$mc_common -body {
        store store [list [dict create chat_jid alice@example.com timestamp 100000 \
            from_jid alice@example.com/phone body long-ago server_id b0 own_id "" raw_xml ""]]
        store store [list [dict create chat_jid alice@example.com timestamp 500000 \
            from_jid alice@example.com/phone body peek server_id p1 own_id "" raw_xml ""]]
        foreach i {1 2} {
            store store [list [dict create chat_jid alice@example.com timestamp 500000 \
                from_jid alice@example.com/phone body walk$i server_id w$i own_id "" raw_xml "" \
                before_stored 1]]
        }
        lmap m [dict get [store get latest alice@example.com 10] messages] {
            list [dict get $m content body] [dict get $m timestamp]
        }
    } -result {{long-ago 100000} {walk1 499000} {walk2 499001} {peek 500000}}
