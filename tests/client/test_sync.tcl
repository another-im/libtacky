# Tests for the account's sync store (sync.tcl, docs/protocol/sync-0.md):
# entries kept here and published sealed to the account's own devices, one
# bucket item per hash bucket and a head naming them; a connect reading the
# head and only the buckets that changed; another device's bucket merged per
# key by the newer (ts, dev), tombstones included, and a bucket this device
# holds more of published back; the limits and the namespaces refused before
# anything changes; paging; a replay and a stranger's item changing nothing.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_SYNC https://ns.another.im/sync/0

set sync_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::sync_events {}
    set ::sync_savedPublish $::tacky_sync::PUBLISH_MS
    set ::sync_savedJitter $::tacky_sync::MERGE_JITTER_MS
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::sync_savedReseal $::xmpp::client::pte_seal::RESEAL_JITTER_MS
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    # The lists that move into the store (sync-0.md 7.4) moved already on
    # this device: their owners write nothing at a session here, not even
    # the moved/<type> marker, so the counts below are the suite's own.
    foreach t {mute chatpin unread folders channels sender omemo-chat omemo-trust
               matrix-verified matrix-secrets} {
        $::_client setting set -key sync_moved:$t -value 1
    }
    tacky listen sync <Changed> {apply {{ev} {
        lappend ::sync_events [list [dict get $ev -ns] [dict get $ev -key] [dict get $ev -value] \
            [dict get $ev -deleted] [dict get $ev -remote]]
    }}}
} -extra-cleanup {
    set ::tacky_sync::PUBLISH_MS $::sync_savedPublish
    set ::tacky_sync::MERGE_JITTER_MS $::sync_savedJitter
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS $::sync_savedReseal
    ::drafts_h::cleanup
    unset -nocomplain ::sync_events ::sync_savedPublish ::sync_savedJitter
}]

proc sync_up {} { ::drafts_h::up $::_client $::acc laptop }
proc sync_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}

proc sync_bid {ns key} { ::tacky_sync::BidOf $ns $key }

# The plaintext of item $id of the store as device $o opens it, "" for none.
proc sync_open {id o} {
    set item [::drafts_srv item $::acc $::NS_SYNC $id]
    if {$item eq ""} { return "" }
    ::xmpp::client::pte_seal::open [list $::NS_SYNC $id] [::drafts_h::stamp $item] \
        [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]
}

# {ns key value del} of every entry of a bucket's plaintext.
proc sync_entries {xml} {
    if {$xml eq ""} { return {} }
    set n [::tacky::core::xml::parse $xml]
    lmap e [xsearch $n e] {
        list [xsearch $e -get @space] [xsearch $e -get @k] [xsearch $e -get body] \
            [expr {[xsearch $e -get @del] eq "1"}]
    }
}

# A bucket of $entries {ns key value ts dev del} as device $o seals it.
proc sync_bucket_xml {bid entries {gc 0}} {
    set attrs [list -id $bid]
    if {$gc} { lappend attrs -gc $gc }
    ::tacky::core::xml::write [j bucket -ns $::NS_SYNC {*}$attrs {
        foreach e $entries {
            lassign $e ns key value ts dev del
            if {$del} {
                j e -space $ns -k $key -ts $ts -dev $dev -del 1
            } else {
                j e -space $ns -k $key -ts $ts -dev $dev -body $value
            }
        }
    }]
}
proc sync_from_other {o id ts xml} {
    ::drafts_h::pteFromOther $::_client $o $::NS_SYNC $id $ts $xml
}
proc sync_head_xml {lines} {
    ::tacky::core::xml::write [j head -ns $::NS_SYNC -buckets 64 {
        foreach l $lines {
            lassign $l bid ts dev sha size
            j b -id $bid -ts $ts -dev $dev -sha $sha -size $size
        }
    }]
}
proc sync_sha {xml} { ::tacky_sync::Sha $xml }
proc sync_event {id payload} { ::drafts_h::event $::_client $::acc $::NS_SYNC $id $payload }

proc sync_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

proc sync_fetches {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_SYNC} {
            lappend out [lsort [xsearch $st pubsub items item -get @id]]
        }
    }
    return $out
}

# -- writing -----------------------------------------------------------------

test sync-set-is-published-sealed {a write is kept, told, and goes up sealed to this device and a trusted own device, in its bucket, then the head naming it; never in clear} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        $::_client conn clear
        set r [$::_client sync set -ns shared -key draft/romeo@example.net -value {{"text":"See you at eight"}}]
        sync_settle
        set bid [sync_bid shared draft/romeo@example.net]
        set clear 0
        foreach st [$::_client conn get_written] {
            if {[string first "See you" [::tacky::core::xml::write $st]] >= 0} { set clear 1 }
        }
        set head [::tacky::core::xml::parse [sync_open head $o]]
        list [dict get $r exists] [sync_entries [sync_open $bid $o]] $clear \
            [xsearch $head b -get @id] \
            [expr {[xsearch $head b -get @sha] eq [sync_sha [sync_open $bid $o]]}] \
            $::sync_events
    } -match glob -result {1 {{shared draft/romeo@example.net {{"text":"See you at eight"}} 0}} 0 b* 1 {{shared draft/romeo@example.net {{"text":"See you at eight"}} 0 0}}}

test sync-get-and-delete {get answers what was written; delete leaves a tombstone that is published and told} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        $::_client sync set -ns org.example.app -key theme -value dark
        set g [dict get [$::_client sync get -ns org.example.app -key theme] value]
        set d [$::_client sync delete -ns org.example.app -key theme]
        sync_settle
        set after [$::_client sync get -ns org.example.app -key theme]
        list $g [dict get $d deleted] [dict get $after exists] \
            [sync_entries [sync_open [sync_bid org.example.app theme] $o]] [lindex $::sync_events end]
    } -result {dark 1 0 {{org.example.app theme {} 1}} {org.example.app theme {} 1 0}}

test sync-seen-writes-over-no-newer-entry {`-seen`: a write made from an entry that is not the newest any more writes nothing, publishes nothing and is answered with the newest, a deleted one too; made from that one, or without -seen, it is written; delete the same; one that is no stamp is refused} \
    {*}$sync_env -body {
        sync_up
        set w {{verb args} {
            set r [$::_client sync $verb -ns shared -key k {*}$args]
            set ::sync_ts [dict get $r ts]
            list [dict get $r written] [dict get $r exists] [dict get $r value]
        }}
        set out [list [apply $w set -value one -seen 0]]
        set first $::sync_ts
        lappend out [apply $w set -value two -seen $first]
        set second $::sync_ts
        sync_settle
        set n [llength [::drafts_srv publishes]]
        lappend out [apply $w set -value late -seen $first] [apply $w set -value late -seen 0] \
            [apply $w delete -seen $first] [expr {$::sync_ts == $second}]
        sync_settle
        lappend out [expr {[llength [::drafts_srv publishes]] - $n}]
        lappend out [apply $w delete -seen $second]
        set gone $::sync_ts
        lappend out [apply $w set -value back -seen $second] [apply $w set -value back -seen $gone] \
            [apply $w set -value any]
        lappend out [catch {$::_client sync set -ns shared -key k -value x -seen soon} m o] [dict get $o -errorcode]
    } -result {{1 1 one} {1 1 two} {0 1 two} {0 1 two} {0 1 two} 1 0 {1 0 {}} {0 0 {}} {1 1 back} {1 1 any} 1 {TACKY SYNC BAD_TS}}

test sync-seen-tells-two-devices-of-one-stamp-apart \
    {two devices gave two entries one `ts`: a write made from the one is refused over the other where `-seen_dev` names its device, set and delete alike, and made from the one that is here it is written; with -seen alone as ever; one that is no device is refused} \
    {*}$sync_env -body {
        sync_up
        set e [$::_client sync set -ns shared -key k -value one]
        set ts [dict get $e ts]
        set dev [dict get $e dev]
        set out {}
        foreach call [list [list set -value two -seen $ts -seen_dev [expr {$dev + 1}]] \
                [list delete -seen $ts -seen_dev [expr {$dev + 1}]] [list set -value three -seen $ts -seen_dev $dev]] {
            set r [$::_client sync [lindex $call 0] -ns shared -key k {*}[lrange $call 1 end]]
            lappend out [list [dict get $r written] [dict get $r value]]
        }
        set r [$::_client sync set -ns shared -key k -value four -seen [dict get $r ts]]
        lappend out [list [dict get $r written] [dict get $r value]]
        lappend out [catch {$::_client sync set -ns shared -key k -value x -seen 0 -seen_dev me} m o] [dict get $o -errorcode]
    } -result {{0 one} {0 one} {1 three} {1 four} 1 {TACKY SYNC BAD_TS}}

test sync-same-value-writes-nothing {writing the value a key holds publishes nothing and tells nothing} \
    {*}$sync_env -body {
        sync_up
        $::_client sync set -ns shared -key k -value v
        sync_settle
        set n [llength [::drafts_srv publishes]]
        set ::sync_events {}
        $::_client sync set -ns shared -key k -value v
        sync_settle
        list [expr {[llength [::drafts_srv publishes]] - $n}] $::sync_events
    } -result {0 {}}

test sync-refuses-bad-arguments {the reserved namespace, a malformed one, an empty or control-character key, a value too long or with a character XML cannot carry are refused, and nothing changes} \
    {*}$sync_env -body {
        sync_up
        set out {}
        foreach call [list {-ns tacky -key a -value b} {-ns Bad! -key a -value b} {-ns shared -key "" -value b} \
                [list -ns shared -key "a\nb" -value b] [list -ns shared -key a -value [string repeat x 16385]] \
                [list -ns shared -key a -value "x\x01y"]] {
            catch {$::_client sync set {*}$call} m o
            lappend out [lindex [dict get $o -errorcode] 2]
        }
        lappend out [dict get [$::_client sync status] entries]
    } -result {BAD_NS BAD_NS BAD_KEY BAD_KEY BAD_VALUE BAD_VALUE 0}

test sync-bucket-limit {a write that would take its bucket past 128 KiB (the open tier's, since 1.4.0) is refused and the bucket stays as it was} \
    {*}$sync_env -body {
        sync_up
        set bid [sync_bid shared a]
        # Keys in one bucket.
        set keys {}
        for {set i 0} {[llength $keys] < 9} {incr i} {
            if {[sync_bid shared k$i] eq $bid} { lappend keys k$i }
        }
        foreach k [lrange $keys 0 7] { $::_client sync set -ns shared -key $k -value [string repeat y 16000] }
        set code [catch {$::_client sync set -ns shared -key [lindex $keys 8] -value [string repeat y 16000]} m o]
        list $code [lindex [dict get $o -errorcode] 2] [dict get [$::_client sync get -ns shared -key [lindex $keys 8]] exists] \
            [dict get [$::_client sync status] entries]
    } -result {1 FULL 0 8}

test sync-open-tier-holds-four-mebibytes {the open tier takes more than the 1 MiB of 1.3.10: 80 values of 16000 bytes go in, and status names 4 MiB and 16384 entries} \
    {*}$sync_env -body {
        sync_up
        set n 0
        for {set i 0} {$i < 80} {incr i} {
            if {![catch {$::_client sync set -ns shared -key big$i -value [string repeat y 16000]}]} { incr n }
        }
        set st [$::_client sync status]
        list $n [expr {[dict get $st bytes] > 1048576}] [dict get $st max_bytes] [dict get $st max_entries]
    } -result {80 1 4194304 16384}

test sync-list-pages {list pages a namespace in key order, with a prefix, after a key, tombstones only when asked} \
    {*}$sync_env -body {
        sync_up
        foreach k {draft/c draft/a pins/x draft/b} { $::_client sync set -ns shared -key $k -value v$k }
        $::_client sync set -ns other.app -key draft/z -value z
        $::_client sync delete -ns shared -key draft/b
        set p1 [$::_client sync list -ns shared -prefix draft/ -max 1]
        set p2 [$::_client sync list -ns shared -prefix draft/ -after [dict get $p1 last]]
        set p3 [$::_client sync list -ns shared -prefix draft/ -deleted 1]
        list [lmap e [dict get $p1 entries] {dict get $e key}] [dict get $p1 more] \
            [lmap e [dict get $p2 entries] {dict get $e key}] [dict get $p2 more] \
            [lmap e [dict get $p3 entries] {list [dict get $e key] [dict get $e deleted]}]
    } -result {draft/a 1 draft/c 0 {{draft/a 0} {draft/b 1} {draft/c 0}}}

test sync-writes-kept-across-restart {entries and their unsent state survive a reload of the module} \
    {*}$sync_env -body {
        $::_client sync set -ns shared -key k -value v
        $::_client sync Load
        list [dict get [$::_client sync get -ns shared -key k] value] [dict get [$::_client sync status] pending]
    } -result {v 1}

test sync-offline-write-goes-up-at-ready {a write made before the session is up goes up once the read settles} \
    {*}$sync_env -body {
        set o [sync_other]
        $::_client sync set -ns shared -key early -value yes
        sync_up
        sync_settle
        sync_entries [sync_open [sync_bid shared early] $o]
    } -result {{shared early yes 0}}

# -- reading -----------------------------------------------------------------

test sync-connect-reads-head-then-changed-buckets {a connect asks for the head alone, then only the buckets whose digest differs from what this device read} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set b1 [sync_bid shared one]
        set x1 [sync_bucket_xml $b1 [list [list shared one 1 1000 777 0]]]
        ::drafts_srv put $acc $NS_SYNC $b1 [sync_from_other $o $b1 1001 $x1]
        ::drafts_srv put $acc $NS_SYNC head [sync_from_other $o head 1002 \
            [sync_head_xml [list [list $b1 1001 777 [sync_sha $x1] 10]]]]
        $::_client conn clear
        $::_client conn fire_ready 0
        sync_settle
        set first [sync_fetches]
        set v [dict get [$::_client sync get -ns shared -key one] value]
        # Reconnect: the head unchanged, no bucket asked again.
        $::_client conn clear
        $::_client conn fire_ready 0
        sync_settle
        list $first $v [sync_fetches]
    } -result [list [list head [sync_bid shared one]] 1 head]

test sync-remote-bucket-merges-per-key {another device's bucket event takes its newer entries, keeps ours that are newer, and the merged bucket goes up again} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared a]
        set keys {}
        for {set i 0} {[llength $keys] < 3} {incr i} {
            if {[sync_bid shared k$i] eq $bid} { lappend keys k$i }
        }
        lassign $keys ka kb kc
        $::_client sync set -ns shared -key $ka -value mine
        $::_client sync set -ns shared -key $kb -value old
        sync_settle
        set ::sync_events {}
        set now [tacky::clock microseconds]
        set xml [sync_bucket_xml $bid [list [list shared $kb new [expr {$now + 10}] 777 0] \
            [list shared $kc theirs [expr {$now + 11}] 777 0]]]
        sync_event $bid [sync_from_other $o $bid [expr {$now + 12}] $xml]
        sync_settle
        list [lmap k [list $ka $kb $kc] {dict get [$::_client sync get -ns shared -key $k] value}] \
            [lsort [lmap e [sync_entries [sync_open $bid $o]] {lindex $e 2}]] \
            [lmap e $::sync_events {lindex $e 4}]
    } -result {{mine new theirs} {mine new theirs} {1 1}}

test sync-tie-goes-to-higher-device {two writes with one stamp: the higher device id wins on every device} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set me [$::_client omemo device_id]
        set bid [sync_bid shared t]
        set ts [expr {[tacky::clock microseconds] + 1000000}]
        $::_client sync put shared t mine $ts $me
        set xml [sync_bucket_xml $bid [list [list shared t theirs $ts 777 0]]]
        sync_event $bid [sync_from_other $o $bid [expr {$ts + 1}] $xml]
        set want [expr {$me > 777 ? "mine" : "theirs"}]
        expr {[dict get [$::_client sync get -ns shared -key t] value] eq $want}
    } -result 1

test sync-remote-delete-beats-older-write {a tombstone newer than the value here deletes it; an older one does not} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        $::_client sync set -ns shared -key gone -value x
        $::_client sync set -ns shared -key stays -value y
        set ts [dict get [$::_client sync get -ns shared -key stays] ts]
        foreach {key t} [list gone [expr {[tacky::clock microseconds] + 50}] stays [expr {$ts - 5}]] {
            set bid [sync_bid shared $key]
            set xml [sync_bucket_xml $bid [list [list shared $key "" $t 777 1]]]
            sync_event $bid [sync_from_other $o $bid [expr {$t + 1}] $xml]
        }
        list [dict get [$::_client sync get -ns shared -key gone] exists] \
            [dict get [$::_client sync get -ns shared -key stays] value]
    } -result {0 y}

test sync-gc-horizon-drops-forgotten-entries {an entry here older than a bucket's gc and absent from it is dropped, unless it never went up} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared a]
        set keys {}
        for {set i 0} {[llength $keys] < 2} {incr i} {
            if {[sync_bid shared g$i] eq $bid} { lappend keys g$i }
        }
        lassign $keys published unsent
        $::_client sync put shared $published old 1000
        sync_settle
        $::_client conn configure -bound-jid ""
        $::_client sync OnDown
        $::_client sync put shared $unsent old 1001
        set now [tacky::clock microseconds]
        set xml [sync_bucket_xml $bid [list [list shared other x $now 777 0]] 5000]
        $::_client sync Merge $bid [::tacky_sync::ParseBucket $xml $bid]
        list [dict get [$::_client sync get -ns shared -key $published] exists] \
            [dict get [$::_client sync get -ns shared -key $unsent] value]
    } -result {0 old}

test sync-replay-changes-nothing {an older bucket served again (a replay of our own past) changes nothing here} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared r]
        set t0 [tacky::clock microseconds]
        set old [sync_bucket_xml $bid [list [list shared r first $t0 777 0]]]
        set item [sync_from_other $o $bid [expr {$t0 + 1}] $old]
        sync_event $bid $item
        $::_client sync set -ns shared -key r -value second
        set ::sync_events {}
        sync_event $bid $item
        list [dict get [$::_client sync get -ns shared -key r] value] $::sync_events
    } -result {second {}}

test sync-refuses-foreign-and-unsealed-items {a bucket in clear, from another account, or signed by a device not ours changes nothing} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared f]
        set xml [sync_bucket_xml $bid [list [list shared f evil [expr {[tacky::clock microseconds] + 9}] 777 0]]]
        sync_event $bid [::tacky::core::xml::parse $xml]
        sync_event $bid [::drafts_h::pteFromOther $::_client $o $NS_SYNC $bid 5 $xml mallory@example.org]
        set stranger [::drafts_h::other mallory@example.org 999]
        sync_event $bid [::drafts_h::pteFromOther $::_client $stranger $NS_SYNC $bid 5 $xml $acc]
        dict get [$::_client sync get -ns shared -key f] exists
    } -result 0

test sync-misfiled-entry-is-ignored {an entry inside a bucket its hash does not name is left out} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared x]
        set other [expr {$bid eq "b00" ? "b01" : "b00"}]
        set xml [sync_bucket_xml $other [list [list shared x moved [expr {[tacky::clock microseconds] + 9}] 777 0]]]
        sync_event $other [sync_from_other $o $other 5 $xml]
        dict get [$::_client sync get -ns shared -key x] exists
    } -result 0

test sync-unreadable-bucket-holds-back-for-the-grace-only {a bucket on the node sealed to another device alone is not published over at once; past the grace this device's entries go up over it} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared held]
        set to777 [list [list 777 [dict get $o pub]]]
        set xml [sync_bucket_xml $bid [list [list shared other x 5 777 0]]]
        ::drafts_srv put $acc $NS_SYNC $bid [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $NS_SYNC $bid] 6 $xml $to777 [dict get $o h] https://ns.another.im/sealed/1]]
        set saved $::tacky_sync::UNREAD_GRACE_MS
        set ::tacky_sync::UNREAD_GRACE_MS 500
        $::_client conn fire_ready 0
        sync_settle
        $::_client sync set -ns shared -key held -value mine
        sync_settle
        set before [expr {"held" in [lmap e [sync_entries [sync_open $bid $o]] {lindex $e 1}]}]
        after 700
        sync_settle
        set ::tacky_sync::UNREAD_GRACE_MS $saved
        set after [lmap e [sync_entries [sync_open $bid $o]] {lindex $e 1}]
        list $before $after
    } -result {0 held}

test sync-no-identity-stays-local {without an OMEMO identity the store keeps its entries and publishes nothing} \
    {*}$sync_env -body {
        $::_client sync set -ns shared -key k -value v
        $::_client conn configure -bound-jid $acc/laptop
        $::_client sync OnReady
        update
        list [dict get [$::_client sync status] state] [sync_fetches]
    } -result {local {}}

# Keys {k0 k1 ...} of namespace shared that fall in bucket $bid, $n of them.
proc sync_keys_in {bid n {stem k}} {
    set keys {}
    for {set i 0} {[llength $keys] < $n} {incr i} {
        if {[sync_bid shared $stem$i] eq $bid} { lappend keys $stem$i }
    }
    return $keys
}

test sync-a-resume-during-the-first-read-reads-again {a stream that goes down while the connect's read of the store is on its way and is then resumed reads the store again: what another device wrote meanwhile is taken, not left unread for the session} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set b1 [sync_bid shared late]
        set x1 [sync_bucket_xml $b1 [list [list shared late theirs [expr {[tacky::clock microseconds] + 5}] 777 0]]]
        ::drafts_srv put $acc $NS_SYNC $b1 [sync_from_other $o $b1 1001 $x1]
        ::drafts_srv put $acc $NS_SYNC head [sync_from_other $o head 1002 \
            [sync_head_xml [list [list $b1 1001 777 [sync_sha $x1] 10]]]]
        $::_client conn clear
        $::_client conn fire_ready 0
        update
        set mid [dict get [$::_client sync status] state]
        $::_client OnInterrupted gone
        $::_client conn fire_ready 1
        sync_settle
        list $mid [dict get [$::_client sync get -ns shared -key late] value] \
            [dict get [$::_client sync status] state]
    } -result {reading theirs ready}

# #115: drafts stopped going up from one desktop until it was restarted,
# with nothing in its log: a change waits for the session's read, and a
# wait that cannot end by itself is ended.
test sync-a-stream-up-whose-ready-went-unheard-reads-and-publishes \
    {marked offline by an interruption, a stream the conn reports ready since (its ready never reached the store) is read when a change is made, and the change goes up} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        $::_client OnInterrupted gone
        after 2
        $::_client conn mark_ready_unheard
        $::_client sync set -ns shared -key late -value mine
        sync_settle
        list [dict get [$::_client sync status] state] \
            [sync_entries [sync_open [sync_bid shared late] $o]]
    } -result {ready {{shared late mine 0}}}

test sync-a-read-never-answered-is-made-again \
    {the session's read of the store gets no answer in READ_WAIT_MS: it is made again, and the store is ready once that one is answered} \
    {*}$sync_env -body {
        sync_other
        tacky::clock freeze
        sync_up
        $::_client conn clear
        $::_client conn fire_ready 0
        update
        set mid [dict get [$::_client sync status] state]
        tacky::clock advance $::tacky_sync::READ_WAIT_MS
        set heads [llength [lsearch -all -exact [sync_fetches] head]]
        sync_settle
        list $mid $heads [dict get [$::_client sync status] state]
    } -result {reading 2 ready}

test sync-a-later-read-has-its-own-tries \
    {reads made again later in a session, each answered, do not count against one that gets no answer: it is made again too, not taken as failed} \
    {*}$sync_env -body {
        sync_other
        sync_up
        for {set i 0} {$i < $::tacky_sync::READ_TRIES} {incr i} {
            $::_client sync StartRead 0
            sync_settle
        }
        tacky::clock freeze
        $::_client conn clear
        $::_client sync StartRead 0
        update
        tacky::clock advance $::tacky_sync::READ_WAIT_MS
        set mid [list [llength [lsearch -all -exact [sync_fetches] head]] \
            [dict get [$::_client sync status] state]]
        sync_settle
        list {*}$mid [dict get [$::_client sync status] state]
    } -result {2 reading ready}

test sync-an-entry-ahead-of-now-moves-no-horizon {an entry stamped a year ahead (a device whose clock is wrong) does not move the tombstone horizon past now: a tombstone of ten days ago stays in the bucket and no gc goes up} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 h] future tomb
        set now [tacky::clock microseconds]
        set day [expr {86400 * 1000000}]
        $::_client sync put shared $tomb "" [expr {$now - 10 * $day}] 777 1
        $::_client sync put shared $future x [expr {$now + 365 * $day}] 777
        sync_settle
        set xml [sync_open $bid $o]
        list [expr {[lsort [lmap e [sync_entries $xml] {lindex $e 1}]] eq [lsort [list $future $tomb]]}] \
            [xsearch [::tacky::core::xml::parse $xml] -get @gc]
    } -result {1 {}}

test sync-a-gc-ahead-of-now-drops-nothing-recent {a bucket whose gc a device with its clock ahead set months past now drops no entry of today that went up here and is missing from it: the entry stays and goes up again} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 1 m] mine
        $::_client sync set -ns shared -key $mine -value kept
        sync_settle
        set now [tacky::clock microseconds]
        set gc [expr {$now + 275 * 86400 * 1000000}]
        set xml [sync_bucket_xml $bid [list [list shared other x $now 777 0]] $gc]
        sync_event $bid [sync_from_other $o $bid [expr {$now + 1}] $xml]
        sync_settle
        set up [sync_open $bid $o]
        list [dict get [$::_client sync get -ns shared -key $mine] value] \
            [expr {$mine in [lmap e [sync_entries $up] {lindex $e 1}]}] \
            [expr {[xsearch [::tacky::core::xml::parse $up] -get @gc] < $gc}]
    } -result {kept 1 1}

test sync-an-entry-dropped-by-the-horizon-is-told-deleted {an entry gone from a bucket below its gc, dropped here, is told to the host as deleted (remote), so the host does not keep showing it or write it back} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 1 d] gone
        $::_client sync put shared $gone old 1000
        sync_settle
        set ::sync_events {}
        set now [tacky::clock microseconds]
        set xml [sync_bucket_xml $bid [list [list shared other x $now 777 0]] 5000]
        sync_event $bid [sync_from_other $o $bid [expr {$now + 1}] $xml]
        sync_settle
        list [dict get [$::_client sync get -ns shared -key $gone] exists] \
            [expr {[list shared $gone "" 1 1] in $::sync_events}]
    } -result {0 1}

test sync-a-publish-refused-for-now-is-tried-again {a bucket publish refused for a reason that may pass (resource-constraint) is tried again after a wait, and goes up once the server takes it; one refused for good (not-allowed) is not} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set saved $::tacky_sync::RETRY_FIRST_MS
        set ::tacky_sync::RETRY_FIRST_MS 400
        try {
            ::drafts_srv refuse $NS_SYNC resource-constraint
            $::_client sync set -ns shared -key r -value v
            sync_settle
            set before [sync_open [sync_bid shared r] $o]
            ::drafts_srv accept $NS_SYNC
            for {set i 0} {$i < 50 && [sync_open [sync_bid shared r] $o] eq ""} {incr i} {
                after 100
                sync_settle
            }
            set after [sync_entries [sync_open [sync_bid shared r] $o]]
            ::drafts_srv refuse $NS_SYNC not-allowed
            $::_client conn clear
            $::_client sync set -ns shared -key r -value w
            sync_settle
            ::drafts_srv accept $NS_SYNC
            set n1 [llength [::drafts_srv publishes]]
            after 600
            sync_settle
            set retried [expr {[llength [::drafts_srv publishes]] > $n1}]
        } finally {
            set ::tacky_sync::RETRY_FIRST_MS $saved
        }
        list $before $after $retried [dict get [$::_client sync status] pending]
    } -result {{} {{shared r v 0}} 0 1}

test sync-a-head-refused-for-now-is-tried-again {the bucket goes up and the head after it is refused for a reason that may pass (resource-constraint): the head is tried again after a wait and nothing waits any more; one refused for good (not-allowed) is not} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set saved $::tacky_sync::RETRY_FIRST_MS
        set ::tacky_sync::RETRY_FIRST_MS 300
        set out {}
        try {
            foreach {cond key} {resource-constraint r not-allowed s} {
                ::drafts_srv refuse $NS_SYNC $cond head
                $::_client sync set -ns shared -key $key -value v
                sync_settle
                lappend out [llength [sync_entries [sync_open [sync_bid shared $key] $o]]] [$::_client sync quiet]
                ::drafts_srv accept $NS_SYNC
                for {set i 0} {$i < 12 && ![$::_client sync quiet]} {incr i} {
                    after 100
                    sync_settle
                }
                lappend out [$::_client sync quiet]
            }
        } finally { set ::tacky_sync::RETRY_FIRST_MS $saved }
        set out
    } -result {1 0 1 1 0 0}

test sync-an-unreadable-head-holds-ours-back-for-the-grace-only {the head on the node is sealed to another device alone when a bucket of ours has gone up and nothing else waits: past the grace our head goes up over it with nothing more happening} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set saved $::tacky_sync::UNREAD_GRACE_MS
        set ::tacky_sync::UNREAD_GRACE_MS 500
        try {
            # The other's head comes while our bucket is on its way.
            $::_client sync set -ns shared -key k -value v
            for {set i 0} {$i < 200 && ![llength [lsearch -all -inline [$::_client conn get_written] *publish*[sync_bid shared k]*]]} {incr i} { after 2; update }
            set xml [sync_head_xml {}]
            set item [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
                [::xmpp::client::pte_seal::seal [list $NS_SYNC head] 6 $xml [list [list 777 [dict get $o pub]]] \
                    [dict get $o h] https://ns.another.im/sealed/1]]
            ::drafts_srv put $acc $NS_SYNC head $item
            sync_event head $item
            sync_settle
            set before [list [llength [sync_entries [sync_open [sync_bid shared k] $o]]] [$::_client sync quiet]]
            for {set i 0} {$i < 15 && ![$::_client sync quiet]} {incr i} { after 100; sync_settle }
            set head [::tacky::core::xml::parse [sync_open head $o]]
            list $before [$::_client sync quiet] [expr {[sync_bid shared k] in [xsearch $head b -get @id]}]
        } finally { set ::tacky_sync::UNREAD_GRACE_MS $saved }
    } -result {{1 0} 1 1}

# -- the unread grace across sessions ----------------------------------------

# Bucket $bid on the node as device $o seals it to itself alone (not to
# this device): $entries {ns key value ts dev del}.
proc sync_put_unreadable {o bid entries} {
    set to777 [list [list 777 [dict get $o pub]]]
    set xml [sync_bucket_xml $bid $entries]
    ::drafts_srv put $::acc $::NS_SYNC $bid [::xmpp::client::pte::wrap $::acc https://ns.another.im/sealed/1 \
        [::xmpp::client::pte_seal::seal [list $::NS_SYNC $bid] [tacky::clock microseconds] $xml $to777 \
            [dict get $o h] https://ns.another.im/sealed/1]]
}
# The stream goes down and a new session (not a resume) reads the store.
proc sync_session {} {
    $::_client sync OnDown
    $::_client conn fire_ready 0
    sync_settle
}
# Whether this device's copy holding $key is the node's bucket $bid.
proc sync_up_over {bid key o} {
    expr {$key in [lmap e [sync_entries [sync_open $bid $o]] {lindex $e 1}]}
}

test sync-the-unread-grace-counts-across-short-sessions {sessions of 50 s each over a bucket this device cannot open hold its change back only until two minutes after the first one found it unreadable: the third session puts the copy up over it, with no gc though this device holds one} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared held]
        lassign [sync_keys_in $bid 1 a] anchor
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] sync b:$bid \
            [dict create entries [dict create "shared\x00$anchor" [dict create value x ts [expr {$now - $day}] dev 0 del 0 u 0]] \
                gc [expr {$now - 100 * $day}] seen "" dirty 0]]]
        $::_client sync Load
        sync_put_unreadable $o $bid [list [list shared other x 5 777 0]]
        tacky::clock freeze
        sync_session
        $::_client sync set -ns shared -key held -value mine
        sync_settle
        set out {}
        foreach i {1 2 3} {
            tacky::clock advance 50000
            sync_settle
            lappend out [sync_up_over $bid held $o]
            if {$i < 3} { sync_session }
        }
        lappend out [xsearch [::tacky::core::xml::parse [sync_open $bid $o]] -get @gc]
    } -result {0 0 1 {}}

test sync-the-unread-grace-survives-a-restart {the moment a bucket was first found unreadable is kept across a restart: a session 100 s later, after a reload of the module, puts this device's change up over it 20 s on} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared held]
        sync_put_unreadable $o $bid [list [list shared other x 5 777 0]]
        tacky::clock freeze
        sync_session
        $::_client sync set -ns shared -key held -value mine
        sync_settle
        tacky::clock advance 100000
        $::_client sync OnDown
        $::_client sync Load
        sync_session
        set before [sync_up_over $bid held $o]
        tacky::clock advance 30000
        sync_settle
        list $before [sync_up_over $bid held $o]
    } -result {0 1}

test sync-an-opened-bucket-ends-its-unread-grace {a bucket found unreadable that opens in the next session is no longer waited on: found unreadable again much later, it gets a full new two minutes} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared held]
        lassign [sync_keys_in $bid 2 n] next theirs
        sync_put_unreadable $o $bid [list [list shared other x 5 777 0]]
        tacky::clock freeze
        sync_session
        tacky::clock advance 50000
        set xml [sync_bucket_xml $bid [list [list shared $theirs y [tacky::clock microseconds] 777 0]]]
        ::drafts_srv put $acc $NS_SYNC $bid [sync_from_other $o $bid [tacky::clock microseconds] $xml]
        sync_session
        set opened [dict get [$::_client sync get -ns shared -key $theirs] value]
        tacky::clock advance 150000
        sync_put_unreadable $o $bid [list [list shared other z [tacky::clock microseconds] 777 0]]
        sync_session
        $::_client sync set -ns shared -key $next -value mine
        sync_settle
        tacky::clock advance 60000
        sync_settle
        set mid [sync_up_over $bid $next $o]
        tacky::clock advance 70000
        sync_settle
        list $opened $mid [sync_up_over $bid $next $o]
    } -result {y 0 1}

test sync-a-failed-read-keeps-the-unread-grace {a session whose read of the store fails keeps the moment a bucket was first found unreadable: the session after it, 100 s after the first sight, puts this device's change up over the bucket 20 s on} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared held]
        sync_put_unreadable $o $bid [list [list shared other x 5 777 0]]
        tacky::clock freeze
        sync_session
        tacky::clock advance 50000
        ::drafts_srv refuse_read $NS_SYNC remote-server-timeout
        sync_session
        set failed [$::_client sync failed]
        ::drafts_srv accept $NS_SYNC
        tacky::clock advance 50000
        sync_session
        $::_client sync set -ns shared -key held -value mine
        sync_settle
        set before [sync_up_over $bid held $o]
        tacky::clock advance 30000
        sync_settle
        list $failed $before [sync_up_over $bid held $o]
    } -result {1 0 1}

# -- stamps far ahead (issue 86) ---------------------------------------------
#
# A stamp is believed up to a day (GC_SKEW_US) past now: an entry or head
# line stamped later is left out, an item's seal so stamped moves no clock,
# so one entry of another device of ours (blind trust is enough on the open
# tier) cannot move this device's clock past what a seal can carry, or
# years ahead, nor hold a key for good.

set sync_day [expr {86400 * 1000000}]

# 1 when every stamp of $args is at most now plus a day (and a minute).
proc sync_within_a_day {args} {
    set most [expr {[tacky::clock microseconds] + $::sync_day + 60 * 1000000}]
    foreach ts $args {
        if {![string is entier -strict $ts] || $ts > $most} { return 0 }
    }
    return 1
}

# Device $o puts up the bucket of $key holding its entry stamped $ts (the
# item sealed now) and its event comes; answers the item.
proc sync_far {o key ts {dev 777}} {
    set bid [sync_bid shared $key]
    set xml [sync_bucket_xml $bid [list [list shared $key theirs $ts $dev 0]]]
    set item [sync_from_other $o $bid [tacky::clock microseconds] $xml]
    ::drafts_srv put $::acc $::NS_SYNC $bid $item
    sync_event $bid $item
    sync_settle
    return $item
}

# This device writes $key; {ON STAMP}: 1 when device $o finds it on the
# node, and the stamp of the node's item holding it.
proc sync_mine {o key} {
    $::_client sync set -ns shared -key $key -value mine
    sync_settle
    set bid [sync_bid shared $key]
    set on [expr {[lsearch -exact -index 1 [sync_entries [sync_open $bid $o]] $key] >= 0}]
    list $on [::drafts_h::stamp [::drafts_srv item $::acc $::NS_SYNC $bid]]
}

proc sync_restart {} {
    $::_client sync OnDown
    $::_client sync Load
    $::_client conn fire_ready 0
    sync_settle
}

# Background errors from here on (a publish runs off a timer), first
# lines; sync_errors gives them.
proc sync_watch {} {
    set ::sync_bg {}
    set ::sync_bg_old [interp bgerror {}]
    interp bgerror {} [list apply {{msg opts} { lappend ::sync_bg [lindex [split $msg \n] 0] }}]
}
proc sync_errors {} {
    interp bgerror {} $::sync_bg_old
    lsort -unique $::sync_bg
}

# How many bucket publishes of the store this device wrote since the
# connection's log was cleared.
proc sync_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_SYNC
                && [xsearch $st pubsub publish item -get @id] ne "head"} { incr n }
    }
    return $n
}

test sync-an-entry-stamped-10e30-stops-no-publish {an entry of another device of ours stamped 10**30 is left out: this device's writes before it, after it and after a restart reach the node stamped within a day, and nothing raises an error} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        sync_watch
        lassign [sync_mine $o before] before
        sync_far $o theirs [expr {10 ** 30}]
        set held [$::_client sync raw shared theirs]
        lassign [sync_mine $o after] after t1
        sync_restart
        lassign [sync_mine $o later] later t2
        list $before $after $later $held [sync_within_a_day $t1 $t2] [sync_errors]
    } -result {1 1 1 {} 1 {}}

test sync-an-entry-stamped-in-the-year-10000-moves-no-clock {an entry stamped 10000-01-01 (which a seal formats without an error) is left out: the next write, and one after a restart, go up stamped within a day} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        sync_far $o theirs 253402300800000000
        lassign [sync_mine $o after] after t1
        sync_restart
        lassign [sync_mine $o later] later t2
        list $after $later [sync_within_a_day $t1 $t2]
    } -result {1 1 1}

test sync-an-item-sealed-in-the-year-9999-moves-no-clock {a bucket whose seal says 9999-12-31 (its entry of today) is merged, and this device's clock stays: its next write goes up stamped within a day} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared theirs]
        set xml [sync_bucket_xml $bid [list [list shared theirs x [tacky::clock microseconds] 777 0]]]
        sync_event $bid [sync_from_other $o $bid 253402300799000000 $xml]
        sync_settle
        lassign [sync_mine $o after] after t1
        list [dict get [$::_client sync get -ns shared -key theirs] value] $after [sync_within_a_day $t1]
    } -result {x 1 1}

test sync-an-entry-an-hour-ahead-is-taken {control: an entry of a device whose clock is an hour ahead is taken with its stamp, and this device's next write of that key still beats it on the node} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set ahead [expr {[tacky::clock microseconds] + 3600 * 1000000}]
        sync_far $o theirs $ahead
        set held [dict get [$::_client sync raw shared theirs] ts]
        $::_client sync set -ns shared -key theirs -value mine
        sync_settle
        list [expr {$held == $ahead}] [expr {[dict get [$::_client sync raw shared theirs] ts] > $ahead}] \
            [lmap e [sync_entries [sync_open [sync_bid shared theirs] $o]] {lindex $e 2}]
    } -result {1 1 mine}

test sync-a-far-entry-does-not-hold-the-key {a key whose entry here another device then puts up stamped 10**30: the value here stays, and the next write of it here goes up and wins} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        $::_client sync set -ns shared -key k -value first
        sync_settle
        sync_far $o k [expr {10 ** 30}]
        set kept [dict get [$::_client sync get -ns shared -key k] value]
        $::_client sync set -ns shared -key k -value second
        sync_settle
        list $kept [lmap e [sync_entries [sync_open [sync_bid shared k] $o]] {lindex $e 2}]
    } -result {first second}

test sync-a-far-entry-goes-at-a-session-s-read-and-takes-no-turns {a bucket holding an entry stamped 10**30, put back by its device again and again: none of its events makes this device publish; the next session's read puts this device's copy up over it once, without the entry} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        $::_client sync set -ns shared -key mine -value m
        sync_settle
        set bid [sync_bid shared mine]
        lassign [sync_keys_in $bid 1 far] fk
        set m [$::_client sync raw shared mine]
        set xml [sync_bucket_xml $bid [list [list shared mine m [dict get $m ts] [dict get $m dev] 0] \
            [list shared $fk x [expr {10 ** 30}] 777 0]]]
        set item [sync_from_other $o $bid [tacky::clock microseconds] $xml]
        ::drafts_srv put $acc $NS_SYNC $bid $item
        $::_client conn clear
        for {set i 0} {$i < 5} {incr i} {
            sync_event $bid $item
            sync_settle
        }
        set onEvents [sync_publishes]
        $::_client conn clear
        $::_client conn fire_ready 0
        sync_settle
        list $onEvents [sync_publishes] [sync_entries [sync_open $bid $o]]
    } -result {0 1 {{shared mine m 0}}}

test sync-a-head-line-stamped-10e30-moves-no-clock {a head on the node whose line for a bucket is stamped 10**30: the bucket is still read, this device's next write goes up stamped within a day, and the head it puts up names that bucket stamped within a day} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared theirs]
        set xml [sync_bucket_xml $bid [list [list shared theirs x [tacky::clock microseconds] 777 0]]]
        ::drafts_srv put $acc $NS_SYNC $bid [sync_from_other $o $bid [tacky::clock microseconds] $xml]
        ::drafts_srv put $acc $NS_SYNC head [sync_from_other $o head [tacky::clock microseconds] \
            [sync_head_xml [list [list $bid [expr {10 ** 30}] 777 [sync_sha $xml] 10]]]]
        $::_client conn fire_ready 0
        sync_settle
        set found ""
        foreach l [xsearch [::tacky::core::xml::parse [sync_open head $o]] b] {
            if {[xsearch $l -get @id] eq $bid} { set found [xsearch $l -get @ts] }
        }
        lassign [sync_mine $o after] after t1
        list [dict get [$::_client sync get -ns shared -key theirs] value] [sync_within_a_day $found] \
            $after [sync_within_a_day $t1]
    } -result {x 1 1 1}

test sync-a-device-id-past-31-bits-counts-as-0 {an entry whose dev is 10**30 is taken with dev 0, and told to the host without an error} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        sync_watch
        sync_far $o theirs [tacky::clock microseconds] [expr {10 ** 30}]
        list [dict get [$::_client sync raw shared theirs] dev] [lindex $::sync_events end 2] [sync_errors]
    } -result {0 theirs {}}

test sync-a-seal-that-fails-stops-no-other-publish {a bucket whose seal raises an error stays waiting here; the other buckets still go up and the tier still says sync:<Settled>, with no background error} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bad [sync_bid shared bad]
        set g 0
        while {[sync_bid shared g$g] eq $bad} { incr g }
        sync_watch
        set ::sync_settled 0
        $::_client bus subscribe sync_test86 sync:<Settled> {apply {{args} { incr ::sync_settled }}}
        rename ::xmpp::client::pte_seal::seal ::xmpp::client::pte_seal::sync_real_seal
        proc ::xmpp::client::pte_seal::seal {context args} {
            if {[lindex $context 1] eq $::sync_bad} { error "seal refused" }
            sync_real_seal $context {*}$args
        }
        set ::sync_bad $bad
        try {
            $::_client sync set -ns shared -key bad -value b
            $::_client sync set -ns shared -key g$g -value ok
            $::_client conn fire_ready 0
            sync_settle
        } finally {
            rename ::xmpp::client::pte_seal::seal {}
            rename ::xmpp::client::pte_seal::sync_real_seal ::xmpp::client::pte_seal::seal
            $::_client bus unsubscribe sync_test86
        }
        list [lmap e [sync_entries [sync_open [sync_bid shared g$g] $o]] {lindex $e 2}] \
            [sync_open $bad $o] [expr {$::sync_settled > 0}] [dict get [$::_client sync status] pending] [sync_errors]
    } -result {ok {} 1 1 {}}

test sync-a-clock-kept-far-ahead-heals-at-the-next-start {a store that took an entry stamped 10**30 before 1.4.0 (its clock, the entry and a head line kept so): read again, the clock and head line count as now, the entry keeps its value stamped now and its bucket goes up within a day; all saved so} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        $::_client sync set -ns shared -key k -value v
        sync_settle
        set bid [sync_bid shared k]
        set accId [$::_client account_id]
        set store [$::_client store]
        set far [expr {10 ** 30}]
        set b [encoding convertfrom utf-8 [$store module_get_text $accId sync b:$bid]]
        set entries [dict map {key e} [dict get $b entries] { dict set e ts $far }]
        set st [encoding convertfrom utf-8 [$store module_get_text $accId sync state]]
        dict set st hlc $far
        dict set st head $bid ts $far
        $store commit [list [::tacky::core::storage::op_module_put_text $accId sync b:$bid \
                [dict replace $b entries $entries]] \
            [::tacky::core::storage::op_module_put_text $accId sync state $st]]
        $::_client sync OnDown
        $::_client sync Load
        set st [encoding convertfrom utf-8 [$store module_get_text $accId sync state]]
        set kept [$::_client sync raw shared k]
        $::_client conn fire_ready 0
        sync_settle
        set up [::tacky::core::xml::parse [sync_open $bid $o]]
        lassign [sync_mine $o after] after t1
        list [dict get $kept value] \
            [sync_within_a_day [dict get $st hlc] [dict get $st head $bid ts] [dict get $kept ts] \
                [xsearch $up e -get @ts] $t1] $after
    } -result {v 1 1}

# A bucket of $key kept here as a store of before 1.4.0 kept it: its entry
# {value ts dev}, gone up already; read back as at a restart, the clock
# kept 10**30 too.
proc sync_keep_far {key value ts dev} {
    set accId [$::_client account_id]
    set store [$::_client store]
    set bid [sync_bid shared $key]
    set b [dict create entries [dict create "shared\x00$key" \
        [dict create value $value ts $ts dev $dev del 0 u 0]] gc 0 seen "" dirty 0]
    set st [encoding convertfrom utf-8 [$store module_get_text $accId sync state]]
    dict set st hlc [expr {10 ** 30}]
    $store commit [list [::tacky::core::storage::op_module_put_text $accId sync b:$bid $b] \
        [::tacky::core::storage::op_module_put_text $accId sync state $st]]
    $::_client sync OnDown
    $::_client sync Load
}

test sync-another-device-s-far-entry-kept-heals-without-winning {a store of before 1.4.0 kept another device's entry stamped 10**30 (this device was on rc4, the laptop fixed already wrote the key yesterday): read again it keeps its value stamped 1, goes nowhere, and the laptop's value from the node wins here and stays on the node} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared k]
        sync_keep_far k stale [expr {10 ** 30}] 888
        set kept [$::_client sync raw shared k]
        set yesterday [expr {[tacky::clock microseconds] - $::sync_day}]
        set xml [sync_bucket_xml $bid [list [list shared k fresh $yesterday 777 0]]]
        ::drafts_srv put $acc $NS_SYNC $bid [sync_from_other $o $bid [expr {$yesterday + 1}] $xml]
        $::_client conn fire_ready 0
        sync_settle
        list [dict get $kept value] [dict get $kept ts] [dict get $kept u] \
            [dict get [$::_client sync get -ns shared -key k] value] \
            [lmap e [sync_entries [sync_open $bid $o]] {lindex $e 2}]
    } -result {stale 1 0 fresh fresh}

test sync-another-device-s-far-entry-kept-is-not-spread {a store of before 1.4.0 kept another device's entry stamped 10**30 that the node no longer holds (two devices on rc4 took it; neither should spread it when it heals): after the read nothing goes up for its bucket, and a write of the key here wins} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared k]
        sync_keep_far k stale [expr {10 ** 30}] 888
        $::_client conn fire_ready 0
        sync_settle
        set up [::drafts_srv item $acc $NS_SYNC $bid]
        $::_client sync set -ns shared -key k -value mine
        sync_settle
        list [expr {$up eq ""}] [lmap e [sync_entries [sync_open $bid $o]] {lindex $e 2}]
    } -result {1 mine}

test sync-a-stamp-near-the-bound-does-not-pin-the-clock {an entry stamped twenty hours ahead (inside the day) is taken; this device's next write of another key goes up stamped at most twelve hours ahead, a sibling a little behind takes it; its write of that key still beats the entry} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set near [expr {[tacky::clock microseconds] + 20 * 3600 * 1000000}]
        sync_far $o theirs $near
        set held [dict get [$::_client sync raw shared theirs] ts]
        lassign [sync_mine $o other] on t1
        $::_client sync set -ns shared -key theirs -value mine
        sync_settle
        list [expr {$held == $near}] $on \
            [expr {$t1 <= [tacky::clock microseconds] + 12 * 3600 * 1000000 + 60 * 1000000}] \
            [expr {[dict get [$::_client sync raw shared theirs] ts] > $near}] \
            [lmap e [sync_entries [sync_open [sync_bid shared theirs] $o]] {lindex $e 2}]
    } -result {1 1 1 1 mine}

test sync-a-clock-set-right-stamps-from-now {this device's clock ran two days ahead for a write, then was set right: its next write goes up stamped within a day of now, with no restart} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        tacky::clock shift [expr {2 * 86400 * 1000}]
        try {
            $::_client sync set -ns shared -key early -value x
        } finally {
            tacky::clock shift [expr {-2 * 86400 * 1000}]
        }
        sync_settle
        lassign [sync_mine $o later] on t1
        list $on [sync_within_a_day $t1]
    } -result {1 1}

# -- a replay below the horizon (section 4, issue 87) ------------------------------

# Bucket $bid here as a device that dropped tombstones of 100 days ago
# yesterday left it: that horizon, moved yesterday, and one entry $anchor
# of yesterday that went up.
proc sync_held_horizon {bid anchor} {
    set day [expr {86400 * 1000000}]
    set now [tacky::clock microseconds]
    [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] sync b:$bid \
        [dict create entries [dict create "shared\x00$anchor" [dict create value x ts [expr {$now - $day}] dev 0 del 0 u 0]] \
            gc [expr {$now - 100 * $day}] gcat [expr {$now - $day}] seen "" dirty 0]]]
    $::_client sync Load
}

test sync-a-replay-brings-back-nothing-below-the-horizon {an older copy of a bucket (no gc) holding an entry of 150 days ago that this device dropped with its tombstone 100 days ago is served again: the entry is not taken nor told, and this device's copy, without it, goes up} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 z] anchor gone
        sync_held_horizon $bid $anchor
        set ::sync_events {}
        set xml [sync_bucket_xml $bid [list [list shared $gone back [expr {$now - 150 * $day}] 777 0]]]
        sync_event $bid [sync_from_other $o $bid [expr {$now - 140 * $day}] $xml]
        sync_settle
        list [dict get [$::_client sync get -ns shared -key $gone] exists] $::sync_events \
            [expr {[lmap e [sync_entries [sync_open $bid $o]] {lindex $e 1}] eq [list $anchor]}]
    } -result {0 {} 1}

test sync-an-entry-of-a-copy-as-far-as-our-horizon-is-taken {a copy whose gc is as far as this device's (a day further) holds an entry older than that horizon this device lacks: the copy's writer holds it live past the same horizon, so it is taken and told} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 z] anchor kept
        sync_held_horizon $bid $anchor
        set ::sync_events {}
        set xml [sync_bucket_xml $bid [list [list shared $anchor x [expr {$now - $day}] 0 0] \
            [list shared $kept old [expr {$now - 150 * $day}] 777 0]] [expr {$now - 99 * $day}]]
        sync_event $bid [sync_from_other $o $bid $now $xml]
        sync_settle
        list [dict get [$::_client sync get -ns shared -key $kept] value] [llength $::sync_events]
    } -result {old 1}

test sync-an-emptied-bucket-keeps-its-horizon {an entry of this device dropped by a copy's gc empties its bucket here; the horizon stays, so an older copy holding the entry, served again, does not bring it back} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 1 e] gone
        $::_client sync put shared $gone old 1000
        sync_settle
        set now [tacky::clock microseconds]
        $::_client sync Merge $bid [::tacky_sync::ParseBucket [sync_bucket_xml $bid {} 5000] $bid]
        set dropped [dict get [$::_client sync get -ns shared -key $gone] exists]
        set old [sync_bucket_xml $bid [list [list shared $gone old 1000 0 0]]]
        sync_event $bid [sync_from_other $o $bid 1001 $old]
        sync_settle
        list $dropped [dict get [$::_client sync get -ns shared -key $gone] exists]
    } -result {0 0}

test sync-an-older-copy-does-not-drop-what-went-up-after-it {an entry stamped 200 days ago (an old list's element moved in today) goes up; a copy sealed before that publish, lacking it, with a horizon of 120 days ago, is served again: the entry stays and goes up again} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 m] moved other
        $::_client sync put shared $moved old [expr {$now - 200 * $day}]
        sync_settle
        set xml [sync_bucket_xml $bid [list [list shared $other x [expr {$now - 30 * $day}] 777 0]] \
            [expr {$now - 120 * $day}]]
        sync_event $bid [sync_from_other $o $bid [expr {$now - 30 * $day}] $xml]
        sync_settle
        list [dict get [$::_client sync get -ns shared -key $moved] value] [sync_up_over $bid $moved $o]
    } -result {old 1}

test sync-an-entry-kept-before-the-update-is-not-dropped-by-an-older-copy {a store of 1.4.0's release candidates (entries kept with no record of the item that carried them): an entry stamped 200 days ago that went up is not dropped by an older copy served again, and is by a copy sealed after the update} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 m] moved other
        $::_client sync put shared $moved old [expr {$now - 200 * $day}]
        sync_settle
        set acc_id [$::_client account_id]
        set row [encoding convertfrom utf-8 [dict get [[$::_client store] module_prefix $acc_id sync] b:$bid]]
        set entries [dict get $row entries]
        dict for {k e} $entries { dict set entries $k [dict remove $e up] }
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text $acc_id sync b:$bid \
            [dict replace $row entries $entries]]]
        $::_client sync Load
        set xml [sync_bucket_xml $bid [list [list shared $other x [expr {$now - 30 * $day}] 777 0]] \
            [expr {$now - 120 * $day}]]
        sync_event $bid [sync_from_other $o $bid [expr {$now - 30 * $day}] $xml]
        sync_settle
        set kept [dict get [$::_client sync get -ns shared -key $moved] exists]
        set later [expr {[tacky::clock microseconds] + 1000000}]
        sync_event $bid [sync_from_other $o $bid $later $xml]
        sync_settle
        list $kept [dict get [$::_client sync get -ns shared -key $moved] exists]
    } -result {1 0}

test sync-replays-cost-a-publish-each-at-most {an older copy holding an entry this device dropped below its horizon, served again five times: the entry never comes back, and this device puts its copy up at most once a replay} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 z] anchor gone
        sync_held_horizon $bid $anchor
        set item [sync_from_other $o $bid [expr {$now - 140 * $day}] \
            [sync_bucket_xml $bid [list [list shared $gone back [expr {$now - 150 * $day}] 777 0]]]]
        ::drafts_srv clear_publishes
        for {set i 0} {$i < 5} {incr i} {
            sync_event $bid $item
            sync_settle
        }
        set n [llength [lsearch -all -exact [::drafts_srv publishes] [list $acc $NS_SYNC $bid]]]
        list [dict get [$::_client sync get -ns shared -key $gone] exists] [expr {$n >= 1 && $n <= 5}]
    } -result {0 1}

test sync-a-copy-with-no-gc-sealed-since-our-horizon-is-taken {a copy sealed after this device's horizon moved, with no gc (put up over an item its device could not read), holds an entry of 150 days ago, below that horizon, which this device lacks: an old list's element moved in at its old stamp there, so it is taken and told} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 z] anchor moved
        sync_held_horizon $bid $anchor
        set ::sync_events {}
        set xml [sync_bucket_xml $bid [list [list shared $moved old [expr {$now - 150 * $day}] 777 0]]]
        sync_event $bid [sync_from_other $o $bid [expr {[tacky::clock microseconds] + 1000000}] $xml]
        sync_settle
        list [dict get [$::_client sync get -ns shared -key $moved] value] [llength $::sync_events]
    } -result {old 1}

test sync-a-copy-sealed-after-ours-drops-an-old-entry-below-its-gc {an entry of 200 days ago went up from here; a copy sealed after that publish, lacking it, with a horizon of 120 days ago, drops it and tells it deleted: how two fixed devices converge in one round after one ignored the entry as forgotten, and the window section 4 leaves (a device compacting past an old list's element while another moves it in)} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 m] moved other
        $::_client sync put shared $moved old [expr {$now - 200 * $day}]
        sync_settle
        set ::sync_events {}
        ::drafts_srv clear_publishes
        set xml [sync_bucket_xml $bid [list [list shared $other x [expr {$now - 30 * $day}] 777 0]] \
            [expr {$now - 120 * $day}]]
        sync_event $bid [sync_from_other $o $bid [expr {[tacky::clock microseconds] + 1000000}] $xml]
        sync_settle
        list [dict get [$::_client sync get -ns shared -key $moved] exists] \
            [lsearch -inline -index 1 $::sync_events $moved] \
            [llength [lsearch -all -exact [::drafts_srv publishes] [list $acc $NS_SYNC $bid]]]
    } -result [list 0 {shared m* {} 1 1} 0] -match glob

test sync-a-copy-sealed-far-ahead-forgets-nothing {a copy of a bucket sealed two years ahead (a device whose clock is wrong), lacking an entry of 200 days ago that went up from here, with a horizon of 120 days ago: the entry stays; what the copy brings counts as carried now, so a copy sealed half a day on can still drop it} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 f] moved brought
        $::_client sync put shared $moved old [expr {$now - 200 * $day}]
        sync_settle
        set xml [sync_bucket_xml $bid [list [list shared $brought x [expr {$now - 150 * $day}] 777 0]] \
            [expr {$now - 120 * $day}]]
        sync_event $bid [sync_from_other $o $bid [expr {$now + 730 * $day}] $xml]
        sync_settle
        set kept [dict get [$::_client sync get -ns shared -key $moved] exists]
        set up [dict get [$::_client sync raw shared $brought] up]
        set near [expr {$up <= [tacky::clock microseconds] && $up >= $now}]
        set later [sync_bucket_xml $bid [list [list shared $moved old [expr {$now - 200 * $day}] 0 0]] \
            [expr {$now - 120 * $day}]]
        sync_event $bid [sync_from_other $o $bid [expr {[tacky::clock microseconds] + $day / 2}] $later]
        sync_settle
        list $kept $near [dict get [$::_client sync get -ns shared -key $brought] exists]
    } -result {1 1 0}

test sync-a-far-carried-stamp-kept-before-heals-at-load {a store that kept an entry's up and a bucket's gcat two years ahead (an item sealed so, before 1.4.0 bounded it) has both counted as now at the next load, so a copy sealed half a day on lacking the entry drops it} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set far [expr {$now + 730 * $day}]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 h] gone other
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] sync b:$bid \
            [dict create entries [dict create "shared\x00$gone" [dict create value x ts [expr {$now - 200 * $day}] \
                dev 777 del 0 u 0 up $far]] gc [expr {$now - 150 * $day}] gcat $far seen "" dirty 0]]]
        $::_client sync Load
        set up [dict get [$::_client sync raw shared $gone] up]
        set healed [expr {$up <= [tacky::clock microseconds]}]
        set xml [sync_bucket_xml $bid [list [list shared $other x [expr {$now - 30 * $day}] 777 0]] \
            [expr {$now - 120 * $day}]]
        sync_event $bid [sync_from_other $o $bid [expr {[tacky::clock microseconds] + $day / 2}] $xml]
        sync_settle
        list $healed [dict get [$::_client sync get -ns shared -key $gone] exists]
    } -result {1 0}

test sync-a-copy-sealed-past-what-the-clock-follows-forgets-nothing {a copy sealed 18 hours ahead (past the half day the clock follows, inside the day an entry may be), lacking an entry of 200 days ago that went up from here, with a horizon of 120 days ago: the entry stays} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 q] moved other
        $::_client sync put shared $moved old [expr {$now - 200 * $day}]
        sync_settle
        set xml [sync_bucket_xml $bid [list [list shared $other x [expr {$now - 30 * $day}] 777 0]] \
            [expr {$now - 120 * $day}]]
        sync_event $bid [sync_from_other $o $bid [expr {$now + 18 * 3600 * 1000000}] $xml]
        sync_settle
        dict get [$::_client sync get -ns shared -key $moved] exists
    } -result 1

test sync-a-far-copy-refused-goes-up-over-only-at-a-read {a copy sealed two years ahead with no gc (put up over an item its device could not read) holds an entry of 150 days ago below this device's horizon: refused, and served five times as events it costs no publish; the next session's read puts this device's copy up once} \
    {*}$sync_env -body {
        set o [sync_other]
        sync_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [sync_bid shared a]
        lassign [sync_keys_in $bid 2 z] anchor old
        sync_held_horizon $bid $anchor
        set item [sync_from_other $o $bid [expr {$now + 730 * $day}] \
            [sync_bucket_xml $bid [list [list shared $anchor x [expr {$now - $day}] 0 0] \
                [list shared $old back [expr {$now - 150 * $day}] 777 0]]]]
        ::drafts_srv put $acc $NS_SYNC $bid $item
        ::drafts_srv clear_publishes
        for {set i 0} {$i < 5} {incr i} {
            sync_event $bid $item
            sync_settle
        }
        set onEvents [llength [lsearch -all -exact [::drafts_srv publishes] [list $acc $NS_SYNC $bid]]]
        sync_session
        list [dict get [$::_client sync get -ns shared -key $old] exists] $onEvents \
            [llength [lsearch -all -exact [::drafts_srv publishes] [list $acc $NS_SYNC $bid]]]
    } -result {0 0 1}

cleanupTests
