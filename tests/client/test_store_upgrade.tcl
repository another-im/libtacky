# An existing store opened at a newer schema builds the message indexes the
# release added (tacky::core::storage BuildMissingIndexes, since
# 1.3.0-rc1), one full read of chat_message each, and says so while it
# does: tacky_store's -onupgrade is told `indexes DONE TOTAL`, which an
# account's client turns into storage <Upgrading> and, once the store is
# open, <Upgraded>. Nothing is told for a new or empty store, nor for one
# that has every index.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

proc su_path {} { file join [::tcltest::temporaryDirectory] su-[pid].aps }
proc su_clean {} {
    set p [su_path]
    file delete -force $p $p-wal $p-shm
}

# The message indexes an older store lacks: those 1.3.0-rc1 added
# (chat_message_attach is made again by chat, so not here), then those
# added since.
set su_added {chat_message_call chat_message_self_challenge chat_message_eph_live
    message_alias_target}

# A store at [su_path] as 1.3.0-beta6 left it: made now, $n messages in it,
# then the indexes added since (su_added) dropped and chat_message_attach
# keyed by stamp alone again.
proc su_old_store {n} {
    su_clean
    tacky_store create ::su_s -path [su_path]
    set db [::su_s db]
    set a [::su_s account_id juliet@example.com]
    $db transaction {
        for {set i 0} {$i < $n} {incr i} {
            set chat peer[expr {$i % 7}]@example.com
            set ts [expr {1000000 + $i * 1000}]
            set id m$i
            $db eval {INSERT INTO chat_message (account_id, chat_jid, from_jid, timestamp, body, id)
                      VALUES ($a, $chat, $chat, $ts, 'hi', $id)}
        }
    }
    foreach name $::su_added { $db eval "DROP INDEX $name" }
    $db eval {
        DROP INDEX chat_message_attach;
        CREATE INDEX chat_message_attach ON chat_message (account_id, timestamp) WHERE attach != '';
    }
    ::su_s destroy
}

proc su_told {args} { lappend ::su_told $args }

# What an older store is told: `indexes DONE TOTAL` before the first build
# and after each, one build per index of su_added and the attach index.
proc su_steps {} {
    set total [expr {[llength $::su_added] + 1}]
    set out {}
    for {set i 0} {$i <= $total} {incr i} { lappend out [list indexes $i $total] }
    return $out
}

proc su_have {db} {
    set n 0
    foreach name $::su_added {
        if {[$db exists {SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = $name}]} { incr n }
    }
    return $n
}

# The store at [su_path] opened again with -onupgrade su_told: what it was
# told, how many of su_added are there, and whether the attach index is by
# chat.
proc su_reopen {} {
    set ::su_told {}
    tacky_store create ::su_s -path [su_path] -onupgrade su_told
    set db [::su_s db]
    set have [su_have $db]
    set byChat [$db onecolumn {SELECT sql LIKE '%chat_jid%' FROM sqlite_master
                               WHERE name = 'chat_message_attach'}]
    ::su_s destroy
    list $::su_told $have $byChat
}

test store-upgrade-an-older-store-is-told-each-index-it-builds \
    {a store with messages and without the indexes added since 1.3.0-beta6 is told indexes 0 N before the first build and after each, the last N N; the indexes are there after} \
    -setup { su_old_store 50 } -cleanup { su_clean } -body {
        su_reopen
    } -result [list [su_steps] [llength $su_added] 1]

test store-upgrade-a-store-with-every-index-is-told-nothing \
    {the same store opened once more, and a store made now, tell nothing} \
    -setup { su_old_store 50 } -cleanup { su_clean } -body {
        su_reopen
        set again [su_reopen]
        su_clean
        tacky_store create ::su_s -path [su_path] -onupgrade su_told
        ::su_s destroy
        set fresh [su_reopen]
        list $again $fresh
    } -result [list [list {} [llength $su_added] 1] [list {} [llength $su_added] 1]]

test store-upgrade-an-empty-older-store-is-told-nothing \
    {an older store with no messages builds its indexes at once and tells nothing} \
    -setup { su_old_store 0 } -cleanup { su_clean } -body {
        su_reopen
    } -result [list {} [llength $su_added] 1]

# A store from before 1.3.0 also lacks chat_message's transferred_from and
# reply_fallback. chat_message is STRICT, so each ADD COLUMN makes SQLite
# read the whole table (its quick_check): as long as an index build on a
# big store, and before 1.3.0-rc1's first <Upgrading>, so the host showed
# nothing for it. Each is told as a piece of the step `columns`, before
# the indexes.
proc su_pre13_store {n} {
    su_old_store $n
    tacky_store create ::su_s -path [su_path]
    [::su_s db] eval {
        DROP INDEX chat_message_unread;
        ALTER TABLE chat_message DROP COLUMN transferred_from;
        ALTER TABLE chat_message DROP COLUMN reply_fallback;
    }
    ::su_s destroy
}

test store-upgrade-the-columns-added-are-told-before-the-indexes \
    {a store with messages and without the columns 1.3.0 added is told columns 0 2, 1 2, 2 2 before the index it lacks, and has the columns after} \
    -setup { su_pre13_store 50 } -cleanup { su_clean } -body {
        set r [su_reopen]
        tacky_store create ::su_s -path [su_path]
        set cols [[::su_s db] eval {SELECT name FROM pragma_table_info('chat_message')
            WHERE name IN ('transferred_from', 'reply_fallback') ORDER BY name}]
        ::su_s destroy
        list {*}$r $cols
    } -result [list {{columns 0 2} {columns 1 2} {columns 2 2} {indexes 0 1} {indexes 1 1}} \
        [llength $su_added] 1 {reply_fallback transferred_from}]

test store-upgrade-columns-added-to-an-empty-store-are-told-nothing \
    {the same store without messages adds the columns and tells nothing} \
    -setup { su_pre13_store 0 } -cleanup { su_clean } -body {
        su_reopen
    } -result [list {} [llength $su_added] 1]

test store-upgrade-a-failing-callback-does-not-fail-the-open \
    {an -onupgrade callback that raises is logged; the store opens with its indexes} \
    -setup { su_old_store 20 } -cleanup { su_clean; rename su_raise {} } -body {
        proc su_raise {args} { error "host gone" }
        tacky_store create ::su_s -path [su_path] -onupgrade su_raise
        set n [su_have [::su_s db]]
        ::su_s destroy
        set n
    } -result [llength $su_added]

# The account's client: what reaches the host.
proc su_client {} {
    tacky_client ::su_c -host example.com -username juliet -password secret \
        -resource desk -store-path [su_path]
}

test store-upgrade-the-client-tells-the-host-upgrading-then-upgraded \
    {an account's client opening an older store emits storage <Upgrading> -acc -step indexes with done 0..N-1 of N, then <Upgraded> -acc -step indexes once the store is open} \
    -setup {
        su_old_store 50
        catch {rename ::tacky ::su_tacky_saved}
        proc ::tacky {args} {
            if {[lrange $args 0 1] eq {emit storage}} { lappend ::su_emitted [lrange $args 2 end] }
        }
        set ::su_emitted {}
    } -cleanup {
        catch {::su_c destroy}
        rename ::tacky {}
        catch {rename ::su_tacky_saved ::tacky}
        su_clean
    } -body {
        su_client
        set ::su_emitted
    } -result [concat [lmap step [lrange [su_steps] 0 end-1] {
        lassign $step - done total
        list <Upgrading> -acc juliet@example.com -step indexes -done $done -total $total
    }] [list {<Upgraded> -acc juliet@example.com -step indexes}]]

test store-upgrade-the-client-of-an-upgraded-store-tells-nothing \
    {the same account's client built again on the store it upgraded emits no storage event} \
    -setup {
        su_old_store 50
        catch {rename ::tacky ::su_tacky_saved}
        proc ::tacky {args} {
            if {[lrange $args 0 1] eq {emit storage}} { lappend ::su_emitted [lrange $args 2 end] }
        }
    } -cleanup {
        catch {::su_c destroy}
        rename ::tacky {}
        catch {rename ::su_tacky_saved ::tacky}
        su_clean
    } -body {
        su_client
        ::su_c destroy
        set ::su_emitted {}
        su_client
        set ::su_emitted
    } -result {}

cleanupTests
