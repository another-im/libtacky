# Tests for the sync store's tiers (sync.tcl, docs/protocol/sync-0.md
# sections 3, 6 and 7): the open, verified and secret tiers as nodes of
# their own (https://ns.another.im/sync/0, ...#verified, ...#secret) with
# one format; an item of one replayed into another refused; the verified
# signer rule (a bucket signed by an own device not verified here never
# merged, published over only at a session's read, read again when the user
# verifies it); the secret tier sealed to verified devices alone;
# libtacky's own entries (space `tacky`) through own_set/own_delete/
# own_get/own_list and watch, never told to a host; the limits per node;
# sync:<Settled> per tier; a store kept by 1.3.10 read as the open tier.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_SYNC https://ns.another.im/sync/0
set NODE_V https://ns.another.im/sync/0#verified
set NODE_S https://ns.another.im/sync/0#secret

set tiers_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::tiers_events {}
    set ::tiers_watch {}
    set ::tiers_settled {}
    set ::tiers_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    tacky listen sync <Changed> {apply {{ev} {
        lappend ::tiers_events [list [dict get $ev -ns] [dict get $ev -key]]
    }}}
} -extra-cleanup {
    lassign $::tiers_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::tiers_events ::tiers_watch ::tiers_settled ::tiers_saved
}]

proc tiers_up {} { ::drafts_h::up $::_client $::acc laptop }
proc tiers_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}
proc tier {name} { $::_client sync tier $name }
# A key $stem<n> of the verified tier whose bucket holds nothing of this
# device's own (privacy-device/<its random id>, say) and is none of $avoid's.
proc tiers_free {stem args} {
    set held [lmap k $args { tiers_bid $k }]
    lappend held {*}[lmap k [dict keys [[tier verified] own_list ""]] { tiers_bid $k }]
    for {set i 0} {[tiers_bid $stem$i] in $held} {incr i} {}
    return $stem$i
}
proc tiers_bid {key {ns tacky}} { ::tacky_sync::BidOf $ns $key }

# Keys $stem0 $stem1 ... of space $ns that fall in bucket $bid, $n of them.
proc tiers_keys_in {bid n stem {ns tacky}} {
    set keys {}
    for {set i 0} {[llength $keys] < $n} {incr i} {
        if {[tiers_bid $stem$i $ns] eq $bid} { lappend keys $stem$i }
    }
    return $keys
}

# The plaintext of item $id of $node as device $o opens it, "" for none.
proc tiers_open {node id o} {
    set item [::drafts_srv item $::acc $node $id]
    if {$item eq ""} { return "" }
    ::xmpp::client::pte_seal::open [list $node $id] [::drafts_h::stamp $item] \
        [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]
}

# {ns key value del} of every entry of a bucket's plaintext, but the
# entries libtacky itself puts in the verified tier at a first read
# (privacy.tcl's privacy/<key> and privacy-device/<dev>, the latter in a
# bucket chosen by the device's random id).
proc tiers_entries {xml} {
    if {$xml eq ""} { return {} }
    lmap e [xsearch [::tacky::core::xml::parse $xml] e] {
        if {[xsearch $e -get @space] eq "tacky" && [string match privacy* [xsearch $e -get @k]]} continue
        list [xsearch $e -get @space] [xsearch $e -get @k] [xsearch $e -get body] \
            [expr {[xsearch $e -get @del] eq "1"}]
    }
}

# A bucket of $entries {ns key value ts dev del}.
proc tiers_bucket_xml {bid entries} {
    ::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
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
proc tiers_head_xml {lines} {
    ::tacky::core::xml::write [j head -ns $::NS_SYNC -buckets 64 {
        foreach l $lines {
            lassign $l bid ts dev sha size
            j b -id $bid -ts $ts -dev $dev -sha $sha -size $size
        }
    }]
}

# Item $id of $node as the other device $o seals it (to this device and $o).
proc tiers_from {o node id ts xml} { ::drafts_h::pteFromOther $::_client $o $node $id $ts $xml }
proc tiers_event {node id payload} { ::drafts_h::event $::_client $::acc $node $id $payload }

proc tiers_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

proc tiers_publishes {node} {
    llength [lsearch -all -index 1 -exact [::drafts_srv publishes] $node]
}

proc tiers_watch {name prefix} {
    [tier $name] watch $prefix [list apply {{tier key entry remote} {
        lappend ::tiers_watch [list $tier $key [dict get $entry value] [dict get $entry del] $remote]
    }} $name]
}

# -- the tiers ---------------------------------------------------------------

test sync-tiers-are-nodes-of-their-own {each tier keeps its entries and publishes them to its own node: an entry of the verified tier is on its node alone, a host's entry on the open node alone, and caps name each node with +notify} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set r [[tier verified] own_set ex/a {{"on":true}}]
        $::_client sync set -ns shared -key ex/a -value host
        tiers_settle
        set vb [tiers_bid ex/a]
        set hb [tiers_bid ex/a shared]
        $::_client conn clear
        $::_client conn feed [j iq -type get -from $acc/phone -to $acc/laptop -id d1 {
            j query -ns http://jabber.org/protocol/disco#info
        }]
        set features [xsearch [lindex [$::_client conn get_written] end] query feature -gather @var]
        list $r [tiers_entries [tiers_open $NODE_V $vb $o]] \
            [expr {$vb eq $hb ? "same" : [tiers_open $NS_SYNC $vb $o]}] \
            [tiers_entries [tiers_open $NS_SYNC $hb $o]] \
            [expr {$hb eq $vb ? "same" : [tiers_open $NODE_V $hb $o]}] \
            [[tier open] own_get ex/a] [[tier secret] own_get ex/a] \
            [expr {[tier open] eq [$::_client sync tier open]}] \
            [lmap n [list $NS_SYNC $NODE_V $NODE_S] { expr {"$n+notify" in $features} }]
    } -match glob -result {1 {{tacky ex/a {{"on":true}} 0}} * {{shared ex/a host 0}} * {} {} 1 {1 1 1}}

test sync-tiers-an-item-replayed-into-another-tier-is-refused {a bucket another device of ours sealed for the open node, served on the verified node (or the other way), changes nothing: the seal binds the node} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        ::drafts_h::verify $::_client $acc $o
        tiers_settle
        set bid [tiers_bid ex/r]
        set ts [expr {[tacky::clock microseconds] + 10}]
        set xml [tiers_bucket_xml $bid [list [list tacky ex/r moved $ts 777 0]]]
        tiers_event $NODE_V $bid [tiers_from $o $NS_SYNC $bid [expr {$ts + 1}] $xml]
        tiers_event $NS_SYNC $bid [tiers_from $o $NODE_V $bid [expr {$ts + 1}] $xml]
        tiers_event $NODE_S $bid [tiers_from $o $NODE_V $bid [expr {$ts + 1}] $xml]
        list [[tier verified] own_get ex/r] [[tier open] own_get ex/r] [[tier secret] own_get ex/r]
    } -result {{} {} {}}

test sync-tiers-a-verified-device-s-bucket-is-merged {on the verified tier a bucket signed by an own device the user verified is merged per key, and its watcher hears each change as remote} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        ::drafts_h::verify $::_client $acc $o
        tiers_settle
        tiers_watch verified ex/
        set bid [tiers_bid ex/v]
        set ts [expr {[tacky::clock microseconds] + 10}]
        set xml [tiers_bucket_xml $bid [list [list tacky ex/v theirs $ts 777 0]]]
        tiers_event $NODE_V $bid [tiers_from $o $NODE_V $bid [expr {$ts + 1}] $xml]
        list [dict get [[tier verified] own_get ex/v] value] $::tiers_watch $::tiers_events
    } -result {theirs {{verified ex/v theirs 0 1}} {}}

test sync-tiers-an-unverified-signer-is-not-merged-and-no-event-publishes {on the verified tier a bucket signed by an own device not verified here (blind trust alone) is not merged, and its event puts nothing up} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set bid [tiers_bid ex/k]
        [tier verified] own_set ex/k mine
        tiers_settle
        tiers_watch verified ex/
        set n [tiers_publishes $NODE_V]
        set ts [expr {[tacky::clock microseconds] + 10}]
        set xml [tiers_bucket_xml $bid [list [list tacky ex/k theirs $ts 777 0]]]
        tiers_event $NODE_V $bid [tiers_from $o $NODE_V $bid [expr {$ts + 1}] $xml]
        tiers_settle
        list [dict get [[tier verified] own_get ex/k] value] $::tiers_watch \
            [expr {[tiers_publishes $NODE_V] - $n}]
    } -result {mine {} 0}

test sync-tiers-an-unverified-bucket-is-published-over-at-a-session-s-read {at the read of a new session a bucket and head on the verified node signed by an own device not verified here are replaced by this device's own copy, its entries kept, the other's not taken} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set bid [tiers_bid ex/k]
        [tier verified] own_set ex/k mine
        tiers_settle
        set ts [expr {[tacky::clock microseconds] + 10}]
        set xml [tiers_bucket_xml $bid [list [list tacky ex/k theirs $ts 777 0] [list tacky ex/z only $ts 777 0]]]
        ::drafts_srv put $acc $NODE_V $bid [tiers_from $o $NODE_V $bid [expr {$ts + 1}] $xml]
        ::drafts_srv put $acc $NODE_V head [tiers_from $o $NODE_V head [expr {$ts + 2}] \
            [tiers_head_xml [list [list $bid [expr {$ts + 1}] 777 [::tacky_sync::Sha $xml] 10]]]]
        $::_client conn fire_ready 0
        tiers_settle
        set me [$::_client omemo device_id]
        # The head's line for that bucket (libtacky's own entries, the
        # privacy marker among them, may name other buckets beside it).
        set line {}
        foreach l [xsearch [::tacky::core::xml::parse [tiers_open $NODE_V head $o]] b] {
            if {[xsearch $l -get @id] eq $bid} { set line [list $bid [expr {[xsearch $l -get @dev] == $me}]] }
        }
        list [tiers_entries [tiers_open $NODE_V $bid $o]] [[tier verified] own_get ex/z] {*}$line
    } -result [list {{tacky ex/k mine 0}} {} [tiers_bid ex/k] 1]

test sync-tiers-an-unverified-bucket-is-read-again-once-verified {a bucket left out for its unverified signer is read again when the user verifies that device, and merged then} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set bid [tiers_bid ex/late]
        set ts [expr {[tacky::clock microseconds] + 10}]
        set xml [tiers_bucket_xml $bid [list [list tacky ex/late theirs $ts 777 0]]]
        set item [tiers_from $o $NODE_V $bid [expr {$ts + 1}] $xml]
        ::drafts_srv put $acc $NODE_V $bid $item
        # Its head as a writer puts it up after the bucket (over the one
        # this device wrote for its own entries, a move's marker say).
        ::drafts_srv put $acc $NODE_V head [tiers_from $o $NODE_V head [expr {$ts + 2}] \
            [tiers_head_xml [list [list $bid [expr {$ts + 1}] 777 [::tacky_sync::Sha $xml] 10]]]]
        tiers_event $NODE_V $bid $item
        tiers_settle
        set before [[tier verified] own_get ex/late]
        ::drafts_h::verify $::_client $acc $o
        tiers_settle
        list $before [dict get [[tier verified] own_get ex/late] value]
    } -result {{} theirs}

test sync-tiers-the-open-tier-takes-a-blindly-trusted-device-s-bucket {the open tier keeps its signer rule: a bucket of an own device OMEMO encrypts to under blind trust is merged there} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        tiers_watch open ex/
        set bid [tiers_bid ex/o]
        set ts [expr {[tacky::clock microseconds] + 10}]
        set xml [tiers_bucket_xml $bid [list [list tacky ex/o theirs $ts 777 0]]]
        tiers_event $NS_SYNC $bid [tiers_from $o $NS_SYNC $bid [expr {$ts + 1}] $xml]
        list [dict get [[tier open] own_get ex/o] value] $::tiers_watch $::tiers_events
    } -result {theirs {{open ex/o theirs 0 1}} {}}

test sync-tiers-the-secret-tier-is-sealed-to-verified-devices-alone {the secret tier's items are sealed to this device alone while the other own device is trusted blindly, the verified tier's to both; once the user verifies it the secret tier's are sealed to it too} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set me [$::_client omemo device_id]
        set bid [tiers_bid ex/s]
        lassign [tiers_keys_in $bid 1 s] second
        [tier secret] own_set ex/s seed
        [tier verified] own_set ex/s seed
        tiers_settle
        set before [list [::drafts_h::rids [::drafts_srv item $acc $NODE_S $bid]] \
            [::drafts_h::rids [::drafts_srv item $acc $NODE_V $bid]]]
        ::drafts_h::verify $::_client $acc $o
        tiers_settle
        [tier secret] own_set $second more
        tiers_settle
        set after [::drafts_h::rids [::drafts_srv item $acc $NODE_S $bid]]
        list [expr {$before eq [list [list $me] [lsort -integer [list $me 777]]]}] \
            [expr {$after eq [lsort -integer [list $me 777]]}]
    } -result {1 1}

# The user trusted the own device $o before 1.4.0, by a tap as far as anybody
# knows: 1.3.10 kept it on its list (`listed`), an older version nowhere.
proc tiers_tapped {o how} {
    set dev [dict get $o dev]
    ::drafts_h::verify $::_client $::acc $o
    if {$how eq "listed"} {
        $::_client setting set -key omemo.trust_sync_ts \
            -value [dict get [$::_client omemo DecisionOf $::acc $dev] ts]
    } else {
        # None about the key it has.
        $::_client omemo PutDecision $::acc $dev \
            [dict replace [$::_client omemo DecisionOf $::acc $dev] fp [string repeat 0 64]]
    }
}

foreach how {listed unlisted} {
    test sync-tiers-the-secret-tier-asks-for-a-comparison-$how {an own device trusted before 1.4.0, maybe by a bare tap: what is written to the secret tier is sealed to this device alone, what that device writes there is not taken, and what is held here stays; the verified tier takes it as before; once its codes are compared both pass} \
        {*}$tiers_env -body {
            set o [tiers_other]
            tiers_up
            tiers_tapped $o $how
            set me [$::_client omemo device_id]
            lassign [tiers_keys_in [tiers_bid ex/s] 2 s] mine theirs
            [tier secret] own_set ex/s seed
            tiers_settle
            set bid [tiers_bid ex/s]
            set seen [list apply {{me node bid mine theirs} {
                list [expr {777 in [::drafts_h::rids [::drafts_srv item $::acc $node $bid]]}] \
                    [dict getdef [[tier secret] own_get ex/s] value ""] \
                    [dict getdef [[tier secret] own_get $theirs] value ""] \
                    [dict getdef [[tier verified] own_get $theirs] value ""]
            }} $me $NODE_S $bid $mine $theirs]
            set ts [expr {[tacky::clock microseconds] + 10}]
            set xml [tiers_bucket_xml $bid [list [list tacky $theirs other $ts 777 0]]]
            set out [list [{*}$seen]]
            foreach node [list $NODE_V $NODE_S] {
                set item [tiers_from $o $node $bid [expr {$ts + 1}] $xml]
                ::drafts_srv put $acc $node $bid $item
                tiers_event $node $bid $item
            }
            tiers_settle
            lappend out [{*}$seen]
            ::drafts_h::verify $::_client $acc $o
            tiers_settle
            lappend out [{*}$seen]
        } -result {{0 seed {} {}} {1 seed {} other} {1 seed other other}}
}

# -- libtacky's own entries ------------------------------------------------------

test sync-tiers-own-entries-set-get-delete-and-list {own_set says whether it changed something (the same value, an older stamp do not), own_get gives the entry, own_delete leaves a tombstone, own_list pages a prefix in key order with tombstones only when asked, and each local change is told to the watcher as not remote} \
    {*}$tiers_env -body {
        tiers_up
        set T [tier verified]
        tiers_watch verified ex/
        set out {}
        lappend out [$T own_set ex/b 2] [$T own_set ex/a 1] [$T own_set ex/b 2] [$T own_set other/x 9]
        set ts [dict get [$T own_get ex/a] ts]
        lappend out [$T own_set ex/a old [expr {$ts - 1}]] [dict get [$T own_get ex/a] value]
        lappend out [$T own_delete ex/b] [$T own_delete ex/b] [$T own_delete ex/none]
        lappend out [dict keys [$T own_list ex/]] [dict keys [$T own_list ex/ -deleted 1]] \
            [dict get [$T own_get ex/b] del] [dict get [$T own_get ex/a] dev] \
            [expr {[$T own_get ex/a] eq [dict get [$T own_list ex/] ex/a]}]
        lappend out [lmap w $::tiers_watch { lrange $w 1 end }]
        list $out [expr {[dict get [$T own_get ex/a] dev] == [$::_client omemo device_id]}]
    } -result {{1 1 0 1 0 1 1 0 0 ex/a {ex/a ex/b} 1 * 1 {{ex/b 2 0 0} {ex/a 1 0 0} {ex/b {} 1 0}}} 1} -match glob

test sync-tiers-own-entries-are-not-told-to-the-host {an entry in space tacky, written here or merged from the node, raises no sync <Changed>, and the host still cannot read or write the space} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        [tier open] own_set ex/h here
        set bid [tiers_bid ex/r]
        set ts [expr {[tacky::clock microseconds] + 10}]
        set xml [tiers_bucket_xml $bid [list [list tacky ex/r there $ts 777 0]]]
        tiers_event $NS_SYNC $bid [tiers_from $o $NS_SYNC $bid [expr {$ts + 1}] $xml]
        tiers_settle
        set codes {}
        foreach call {{get -ns tacky -key ex/h} {list -ns tacky}} {
            catch {$::_client sync {*}$call} m opts
            lappend codes [lindex [dict get $opts -errorcode] 2]
        }
        list $::tiers_events $codes [dict get [[tier open] own_get ex/r] value]
    } -result {{} {BAD_NS BAD_NS} there}

test sync-tiers-the-limits-are-per-node {a bucket full on the open node leaves the same bucket of the verified node free, which refuses past its own limit with TACKY SYNC FULL and keeps what it held} \
    {*}$tiers_env -body {
        tiers_up
        set bid [tiers_bid ex/0]
        foreach k [tiers_keys_in $bid 8 h shared] {
            $::_client sync set -ns shared -key $k -value [string repeat y 16000]
        }
        set T [tier verified]
        set keys [tiers_keys_in $bid 4 ex/]
        set ok [lmap k [lrange $keys 0 2] { $T own_set $k [string repeat z 16000] }]
        set code [catch {$T own_set [lindex $keys 3] [string repeat z 16000]} m opts]
        list $ok $code [dict get $opts -errorcode] [$T own_get [lindex $keys 3]] \
            [llength [dict keys [$T own_list ex/]]]
    } -result {{1 1 1} 1 {TACKY SYNC FULL} {} 3}

test sync-tiers-a-watcher-error-is-logged-not-raised {a watcher that fails does not fail the write, nor keep the next watcher from hearing it} \
    {*}$tiers_env -body {
        tiers_up
        set T [tier verified]
        $T watch ex/ {error boom}
        tiers_watch verified ex/
        list [$T own_set ex/w 1] [llength $::tiers_watch]
    } -result {1 1}

# -- sessions and the old store ----------------------------------------------

test sync-tiers-each-tier-says-settled {each tier announces sync:<Settled> on the bus with its name and state once its read is in (local before the identity is made), and is ready then} \
    {*}$tiers_env -body {
        $::_client bus subscribe tiers_test sync:<Settled> {apply {{args} {
            lappend ::tiers_settled [list [dict get $args -tier] [dict get $args -state]]
        }}}
        set before [lmap t {open verified secret} { [tier $t] ready }]
        tiers_up
        tiers_settle
        $::_client bus unsubscribe tiers_test
        set ready [lsort -unique [lsearch -all -inline -index 1 -exact $::tiers_settled ready]]
        list $before $ready [lmap t {open verified secret} { [tier $t] ready }]
    } -result {{0 0 0} {{open ready} {secret ready} {verified ready}} {1 1 1}}

test sync-tiers-a-store-kept-by-1.3.10-is-the-open-tier {the open tier reads the module store 1.3.10 kept (module sync) as it was, the other tiers start empty in stores of their own, and an own entry of the verified tier never lands in module sync} \
    {*}$tiers_env -body {
        set accId [$::_client account_id]
        set bid [tiers_bid draft/x shared]
        set e [dict create value kept ts 1000 dev 5 del 0 u 0]
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text $accId sync b:$bid \
            [dict create entries [dict create "shared\x00draft/x" $e] gc 0 seen "" dirty 0]]]
        $::_client sync Load
        [tier verified] own_set ex/v 1
        set rows [lmap {k v} [[$::_client store] module_prefix $accId sync] { set k }]
        list [dict get [$::_client sync get -ns shared -key draft/x] value] \
            [dict get [$::_client sync status] entries] [[tier verified] own_list ""] \
            [lmap {k v} [[$::_client store] module_prefix $accId sync.v] { set k }] $rows
    } -result [list kept 1 [list ex/v [dict create value 1 ts * dev 0 del 0]] [list b:[tiers_bid ex/v] state] [list b:[tiers_bid draft/x shared]]] \
        -match glob

# -- what a read left unknown (blocked, failed) ---------------------------------

test sync-tiers-blocked-names-a-key-whose-bucket-did-not-open-here {a key whose bucket on the verified node was signed by an own device not verified here (it came as an event, after this device's own head went up without it) is blocked, a key of another bucket is not; once the user verifies that device the re-read fetches that bucket by its id though the head on the node does not name it, opens it, and the key is blocked no more} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set bid [tiers_bid ex/k]
        set other [lindex [lmap k {ex/a ex/b ex/c ex/d} { if {[tiers_bid $k] eq $bid} continue; set k }] 0]
        # This device's own head goes up, naming its bucket alone.
        [tier verified] own_set $other here
        tiers_settle
        set ts [expr {[tacky::clock microseconds] + 10}]
        set xml [tiers_bucket_xml $bid [list [list tacky ex/k theirs $ts 777 0]]]
        set item [tiers_from $o $NODE_V $bid [expr {$ts + 1}] $xml]
        ::drafts_srv put $acc $NODE_V $bid $item
        tiers_event $NODE_V $bid $item
        tiers_settle
        set out [list [[tier verified] blocked ex/k] [[tier verified] blocked $other] [[tier verified] failed]]
        ::drafts_h::verify $::_client $acc $o
        tiers_settle
        lappend out [[tier verified] blocked ex/k] [dict get [[tier verified] own_get ex/k] value]
    } -result {1 0 0 0 theirs}

test sync-tiers-a-failed-read-is-said-and-blocks-every-key {a read of the secret node the server answers with an error other than item-not-found leaves the tier ready (as an empty node) but says so: failed, and every key blocked; the next session's read that succeeds clears both} \
    {*}$tiers_env -body {
        tiers_up
        ::drafts_srv refuse_read $NODE_S remote-server-timeout
        $::_client conn fire_ready 0
        tiers_settle
        set out [list [[tier secret] ready] [[tier secret] failed] [[tier secret] blocked ex/k] [[tier verified] failed]]
        ::drafts_srv accept $NODE_S
        $::_client conn fire_ready 0
        tiers_settle
        lappend out [[tier secret] failed] [[tier secret] blocked ex/k]
    } -result {1 1 1 0 0 0}

test sync-tiers-a-bucket-named-with-no-digest-is-read {a head this device put up over an unverified one names the unverified bucket with no digest; once the user verifies its signer, the re-read fetches that bucket though this device never saw it, and merges it} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set k [tiers_free ex/late]
        set bid [tiers_bid $k]
        set ts [expr {[tacky::clock microseconds] + 10}]
        set xml [tiers_bucket_xml $bid [list [list tacky $k theirs $ts 777 0]]]
        ::drafts_srv put $acc $NODE_V $bid [tiers_from $o $NODE_V $bid [expr {$ts + 1}] $xml]
        ::drafts_srv put $acc $NODE_V head [tiers_from $o $NODE_V head [expr {$ts + 2}] \
            [tiers_head_xml [list [list $bid [expr {$ts + 1}] 777 [::tacky_sync::Sha $xml] 10]]]]
        $::_client conn fire_ready 0
        tiers_settle
        set head [::tacky::core::xml::parse [tiers_open $NODE_V head $o]]
        set line [lindex [lmap b [xsearch $head b] { if {[xsearch $b -get @id] ne $bid} continue; set b }] 0]
        set out [list [expr {[xsearch $line -get @id] eq $bid}] [xsearch $line -get @sha] [[tier verified] own_get $k]]
        ::drafts_h::verify $::_client $acc $o
        tiers_settle
        lappend out [dict get [[tier verified] own_get $k] value]
    } -result {1 {} {} theirs}

# -- a copy put up over a bucket this device could not read (no gc) ----------

# Bucket $bid of the tier whose module store is $module as this device keeps
# it, from scratch: $entries {key value ts del} (space tacky, gone up
# already), horizon $gc; a fresh state row; read back as at a restart.
proc tiers_keep {tier module bid entries gc} {
    set accId [$::_client account_id]
    set me [$::_client omemo device_id]
    set es {}
    foreach e $entries {
        lassign $e key value ts del
        dict set es "tacky\x00$key" [dict create value $value ts $ts dev $me del $del u 0]
    }
    [$::_client store] commit [list \
        [::tacky::core::storage::op_module_put_text $accId $module b:$bid \
            [dict create entries $es gc $gc seen "" dirty 0]] \
        [::tacky::core::storage::op_module_put_text $accId $module state \
            [dict create head {} head_dirty 0 hlc [tacky::clock microseconds]]]]
    [tier $tier] Load
}

# {keys gc} of a bucket's plaintext: its entries' keys sorted, its gc ("" for none).
proc tiers_shape {xml} {
    list [lsort [lmap e [tiers_entries $xml] { lindex $e 1 }]] \
        [xsearch [::tacky::core::xml::parse $xml] -get @gc]
}

# This device (X) keeps $xkey in the verified tier's bucket $bid with a gc
# of 100 days ago (and $more entries); the node holds that bucket signed by
# $o (not verified here) with $okeys at stamps of 200 days ago. A session's
# read puts this device's copy up over it: -> that copy's plaintext.
proc tiers_over_unverified {o bid xkey okeys {more {}}} {
    set day [expr {86400 * 1000000}]
    set now [tacky::clock microseconds]
    tiers_keep verified sync.v $bid [concat [list [list $xkey xval [expr {$now - $day}] 0]] $more] \
        [expr {$now - 100 * $day}]
    set xml [tiers_bucket_xml $bid [lmap k $okeys { list tacky $k old [expr {$now - 200 * $day}] 777 0 }]]
    ::drafts_srv put $::acc $::NODE_V $bid [tiers_from $o $::NODE_V $bid [expr {$now + 1}] $xml]
    ::drafts_srv put $::acc $::NODE_V head [tiers_from $o $::NODE_V head [expr {$now + 2}] \
        [tiers_head_xml [list [list $bid [expr {$now + 1}] 777 [::tacky_sync::Sha $xml] 10]]]]
    $::_client conn fire_ready 0
    tiers_settle
    tiers_open $::NODE_V $bid $o
}

# The device that wrote $okeys (A) merges the copy $up of bucket $bid on
# $tier's node, as $o (verified here) signed it: -> {what A keeps of
# $okeys, the deletions its watcher heard, the keys of the copy A puts up}.
proc tiers_merge_as_a {tier module node o bid okeys up} {
    set day [expr {86400 * 1000000}]
    set old [expr {[tacky::clock microseconds] - 200 * $day}]
    tiers_keep $tier $module $bid [lmap k $okeys { list $k old $old 0 }] 0
    ::drafts_h::verify $::_client $::acc $o
    tiers_settle
    set ::tiers_watch {}
    tiers_watch $tier ex/
    set ts [expr {[tacky::clock microseconds] + 5}]
    tiers_event $node $bid [tiers_from $o $node $bid $ts $up]
    tiers_settle
    list [lmap k $okeys { set e [[tier $tier] own_get $k]; expr {$e eq "" ? "gone" : [dict get $e value]} }] \
        [lsearch -all -inline -index 3 $::tiers_watch 1] \
        [lindex [tiers_shape [tiers_open $node $bid $o]] 0]
}

# The keys of $keys named by their labels in $names {key label ...}.
proc tiers_named {names keys} { lsort [lmap k $keys { dict get $names $k }] }

test sync-tiers-a-copy-over-an-unverified-bucket-carries-no-gc {a session's read that puts this device's copy up over a verified-tier bucket signed by an own device not verified here sends no gc (this device's horizon says nothing of what that bucket held); the device that wrote the bucket's old entries merges the copy, keeps every entry, hears of no deletion, and puts the union up} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set bid [tiers_bid ex/0]
        lassign [tiers_keys_in $bid 3 ex/] xk a1 a2
        set names [list $xk X $a1 A1 $a2 A2]
        set up [tiers_over_unverified $o $bid $xk [list $a1 $a2]]
        lassign [tiers_shape $up] keys gc
        lassign [tiers_merge_as_a verified sync.v $NODE_V $o $bid [list $a1 $a2] $up] kept dels union
        list [tiers_named $names $keys] $gc $kept $dels [tiers_named $names $union]
    } -result {X {} {old old} {} {A1 A2 X}}

test sync-tiers-a-copy-over-an-unreadable-bucket-carries-no-gc {on the open tier a bucket on the node this device cannot open (sealed to another device alone) is put up over once the grace is past, with no gc though this device holds one; the device that wrote that bucket's old entries merges the copy and keeps them, hears of no deletion, and puts the union up} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [tiers_bid ex/0]
        lassign [tiers_keys_in $bid 4 ex/] xk a1 a2 late
        set names [list $xk X $a1 A1 $a2 A2 $late L]
        tiers_keep open sync $bid [list [list $xk xval [expr {$now - $day}] 0]] [expr {$now - 100 * $day}]
        set to777 [list [list 777 [dict get $o pub]]]
        set xml [tiers_bucket_xml $bid [lmap k [list $a1 $a2] { list tacky $k old [expr {$now - 200 * $day}] 777 0 }]]
        ::drafts_srv put $acc $NS_SYNC $bid [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $NS_SYNC $bid] [expr {$now + 1}] $xml $to777 [dict get $o h] \
                https://ns.another.im/sealed/1]]
        ::drafts_srv put $acc $NS_SYNC head [tiers_from $o $NS_SYNC head [expr {$now + 2}] \
            [tiers_head_xml [list [list $bid [expr {$now + 1}] 777 [::tacky_sync::Sha $xml] 10]]]]
        set saved $::tacky_sync::UNREAD_GRACE_MS
        set ::tacky_sync::UNREAD_GRACE_MS 300
        try {
            $::_client conn fire_ready 0
            tiers_settle
            [tier open] own_set $late mine
            tiers_settle
            set held [tiers_named $names [lindex [tiers_shape [tiers_open $NS_SYNC $bid $o]] 0]]
            after 500
            tiers_settle
        } finally {
            set ::tacky_sync::UNREAD_GRACE_MS $saved
        }
        set up [tiers_open $NS_SYNC $bid $o]
        lassign [tiers_shape $up] keys gc
        lassign [tiers_merge_as_a open sync $NS_SYNC $o $bid [list $a1 $a2] $up] kept dels union
        list $held [tiers_named $names $keys] $gc $kept $dels [tiers_named $names $union]
    } -result {{A1 A2} {L X} {} {old old} {} {A1 A2 L X}}

test sync-tiers-a-copy-over-a-bucket-whose-fetch-failed-carries-no-gc {a bucket the head names whose fetch the server answers with an error (not item-not-found) is one this device never read: a local write still puts its copy up over it, with no gc though this device holds one; the device that wrote that bucket's old entries merges the copy and keeps them, hears of no deletion, and puts the union up} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set bid [tiers_bid ex/0]
        lassign [tiers_keys_in $bid 4 ex/] xk a1 a2 late
        set names [list $xk X $a1 A1 $a2 A2 $late L]
        tiers_keep open sync $bid [list [list $xk xval [expr {$now - $day}] 0]] [expr {$now - 100 * $day}]
        set xml [tiers_bucket_xml $bid [lmap k [list $a1 $a2] { list tacky $k old [expr {$now - 200 * $day}] 777 0 }]]
        ::drafts_srv put $acc $NS_SYNC $bid [tiers_from $o $NS_SYNC $bid [expr {$now + 1}] $xml]
        ::drafts_srv put $acc $NS_SYNC head [tiers_from $o $NS_SYNC head [expr {$now + 2}] \
            [tiers_head_xml [list [list $bid [expr {$now + 1}] 777 [::tacky_sync::Sha $xml] 10]]]]
        $::_client conn clear
        $::_client conn fire_ready 0
        update
        # The head is answered; the buckets' fetch that follows is refused.
        ::drafts_srv answer ::drafts_probe_c $acc
        update
        ::drafts_srv refuse_read $NS_SYNC remote-server-timeout
        tiers_settle
        set read [list [[tier open] blocked $a1] [[tier open] failed]]
        [tier open] own_set $late mine
        tiers_settle
        ::drafts_srv accept $NS_SYNC
        set up [tiers_open $NS_SYNC $bid $o]
        lassign [tiers_shape $up] keys gc
        lassign [tiers_merge_as_a open sync $NS_SYNC $o $bid [list $a1 $a2] $up] kept dels union
        list $read [tiers_named $names $keys] $gc $kept $dels [tiers_named $names $union]
    } -result {{1 0} {L X} {} {old old} {} {A1 A2 L X}}

test sync-tiers-the-no-gc-mark-survives-a-restart-and-ages-out {the mark of a copy put up over a bucket this device could not read is kept across a restart: the bucket is not compacted and carries no gc; 90 days later compaction and the gc are back} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set day [expr {86400 * 1000000}]
        set bid [tiers_bid ex/0]
        lassign [tiers_keys_in $bid 3 ex/] xk a1 tomb
        set names [list $xk X $a1 A1 $tomb T]
        set tts [expr {[tacky::clock microseconds] - 95 * $day}]
        set up [tiers_over_unverified $o $bid $xk [list $a1] [list [list $tomb "" $tts 1]]]
        set T [tier verified]
        $T Load
        set out {}
        foreach xml [list $up [$T BucketXmlIfAny $bid]] {
            lassign [tiers_shape $xml] keys gc
            lappend out [tiers_named $names $keys] $gc
        }
        tacky::clock shift [expr {91 * 86400 * 1000}]
        lassign [tiers_shape [$T BucketXmlIfAny $bid]] keys gc
        lappend out [tiers_named $names $keys] [expr {$gc ne ""}]
    } -result {{T X} {} {T X} {} X 1}

# -- stamps far ahead (issue 86) ----------------------------------------------

proc tiers_within_a_day {args} {
    set most [expr {[tacky::clock microseconds] + 86400 * 1000000 + 60 * 1000000}]
    foreach ts $args {
        if {![string is entier -strict $ts] || $ts > $most} { return 0 }
    }
    return 1
}

# The stamp of the item of $node holding own key $key.
proc tiers_stamp {node key} { ::drafts_h::stamp [::drafts_srv item $::acc $node [tiers_bid $key]] }

test sync-tiers-an-unverified-device-s-far-seal-moves-no-clock {an own device not verified here (as a server may add one) puts a verified-tier bucket and head sealed in the year 9999: the head this device puts up over them names no such stamp, and after the next session's read this device's own writes still go up stamped within a day} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set bid [tiers_bid ex/far]
        set far 253402300799000000
        set xml [tiers_bucket_xml $bid [list [list tacky ex/far theirs [tacky::clock microseconds] 777 0]]]
        ::drafts_srv put $acc $NODE_V $bid [tiers_from $o $NODE_V $bid $far $xml]
        ::drafts_srv put $acc $NODE_V head [tiers_from $o $NODE_V head $far \
            [tiers_head_xml [list [list $bid $far 777 [::tacky_sync::Sha $xml] 10]]]]
        $::_client conn fire_ready 0
        tiers_settle
        set lines [lmap b [xsearch [::tacky::core::xml::parse [tiers_open $NODE_V head $o]] b] {xsearch $b -get @ts}]
        $::_client conn fire_ready 0
        tiers_settle
        [tier verified] own_set ex/after mine
        tiers_settle
        list [tiers_within_a_day {*}$lines] [tiers_within_a_day [tiers_stamp $NODE_V ex/after]]
    } -result {1 1}

test sync-tiers-an-entry-stamped-10e30-stops-no-publish {a verified own device puts entries stamped 10**30 on the verified and secret tiers: this device's writes on both go up after them and after a restart, and nothing raises an error} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        ::drafts_h::verify $::_client $acc $o
        tiers_settle
        set ::tiers_bg {}
        set old [interp bgerror {}]
        interp bgerror {} [list apply {{msg opts} { lappend ::tiers_bg [lindex [split $msg \n] 0] }}]
        set out {}
        foreach {name node} [list verified $NODE_V secret $NODE_S] {
            set bid [tiers_bid ex/bad]
            set xml [tiers_bucket_xml $bid [list [list tacky ex/bad theirs [expr {10 ** 30}] 777 0]]]
            set item [tiers_from $o $node $bid [tacky::clock microseconds] $xml]
            ::drafts_srv put $acc $node $bid $item
            tiers_event $node $bid $item
            tiers_settle
            [tier $name] own_set ex/after mine
            tiers_settle
            lappend out [lsearch -exact -index 1 [tiers_entries [tiers_open $node [tiers_bid ex/after] $o]] ex/after]
            [tier $name] OnDown
            [tier $name] Load
            $::_client conn fire_ready 0
            tiers_settle
            [tier $name] own_set ex/later mine
            tiers_settle
            lappend out [lsearch -exact -index 1 [tiers_entries [tiers_open $node [tiers_bid ex/later] $o]] ex/later]
        }
        interp bgerror {} $old
        list [lmap i $out {expr {$i >= 0}}] [lsort -unique $::tiers_bg]
    } -result {{1 1 1 1} {}}

# Romeo (a contact) with two OMEMO 2 devices, 4242 and 5151, ready to send
# us trust messages: {romeo r1 r2}.
proc tiers_romeo {} {
    set romeo romeo@example.net
    set r1 [omemo_peer $romeo 4242]
    set r2 [omemo_peer $romeo 5151]
    ::drafts_srv put $romeo [::xmpp::client::omemo::devicesNode v2] current \
        [::xmpp::client::omemo::deviceListToNode v2 {4242 5151}]
    foreach {p dev} [list $r1 4242 $r2 5151] {
        ::drafts_srv put $romeo [::xmpp::client::omemo::bundlesNode v2 $dev] $dev \
            [::xmpp::client::omemo::bundleToNode [$p bundle v2]]
        $::_client.omemo.bundling SetBundle $romeo $dev [$p bundle v2]
    }
    $::_client omemo FetchDevicelist $romeo v2 [list apply {args {}}]
    tiers_settle
    set own [$::_client omemo device_id]
    set ownBundle [::drafts_srv item $::acc [::xmpp::client::omemo::bundlesNode v2 $own] $own]
    foreach {p dev} [list $r1 4242 $r2 5151] {
        $p set_device_list $::acc v2 [list $own]
        $p set_device_list $romeo v2 [list $dev]
        $p set_bundle $::acc $own [::xmpp::client::omemo::bundleFromNode $ownBundle v2]
    }
    list $romeo $r1 $r2
}

# $peer ($from) sends us trust message $tm stamped $at (microseconds).
proc tiers_atm {peer from tm at} {
    set env [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list $tm] \
        -to $::acc -from [jid bare $from] -time ms -at $at]]
    set r [$peer encrypt v2 [list $::acc] $env]
    $::_client conn feed [j message -from $from -to $::acc/laptop -type chat -id atm[incr ::tiers_seq] {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j store -ns urn:xmpp:hints
    }]
    tiers_settle
}

proc tiers_trust_row {jid dev} {
    foreach r [$::_client omemo trust_list -jid $jid] {
        if {[dict get $r device] == $dev} { return [list [dict get $r trust] [dict getdef $r verified 0]] }
    }
}

test sync-tiers-an-entry-in-the-year-10000-holds-no-revocation-back {a verified own device puts an unrelated verified-tier entry stamped in the year 10000; the user then verifies romeo's 4242 and 5151, and romeo's 4242 distrusting 5151 a second later still applies} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        ::drafts_h::verify $::_client $acc $o
        tiers_settle
        lassign [tiers_romeo] romeo r1 r2
        try {
            set bid [tiers_bid ex/future]
            set xml [tiers_bucket_xml $bid [list [list tacky ex/future theirs 253402300800000000 777 0]]]
            set item [tiers_from $o $NODE_V $bid [tacky::clock microseconds] $xml]
            ::drafts_srv put $acc $NODE_V $bid $item
            tiers_event $NODE_V $bid $item
            tiers_settle
            $::_client omemo trust -jid $romeo -device 4242 -state trusted
            $::_client omemo trust -jid $romeo -device 5151 -state trusted
            tiers_settle
            set before [tiers_trust_row $romeo 5151]
            set dis [::tacky::atm::message [list [dict create jid $romeo trust {} distrust [list [$r2 identity v2]]]]]
            tiers_atm $r1 $romeo/phone $dis [expr {[tacky::clock microseconds] + 1000000}]
            list $before [tiers_trust_row $romeo 5151]
        } finally {
            catch {$r1 destroy}
            catch {$r2 destroy}
        }
    } -result {{trusted 1} {untrusted 0}}

test sync-tiers-an-older-copy-erases-no-moved-entry-of-any-type {a pin (open tier), an OMEMO choice, a trust decision and an auto-download sender (verified tier), each put at a stamp of 200 days ago as the 1.4.0 moves put them, survive an older copy of their bucket (sealed 30 days ago, a horizon of 120 days ago) served again; nobody is told they were deleted} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        ::drafts_h::verify $::_client $acc $o
        tiers_settle
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        set out {}
        foreach {name node key} [list open $NS_SYNC chatpin/bob@example.com \
                verified $NODE_V omemo-chat/bob@example.com \
                verified $NODE_V omemo-trust/bob@example.com/1234 \
                verified $NODE_V sender/bob@example.com] {
            set ::tiers_watch {}
            set prefix [lindex [split $key /] 0]/
            [tier $name] own_set $key {{}} [expr {$now - 200 * $day}]
            tiers_settle
            tiers_watch $name $prefix
            set bid [tiers_bid $key]
            lassign [tiers_keys_in $bid 1 ex/k] other
            set xml [::tacky::core::xml::write [j bucket -ns $NS_SYNC -id $bid -gc [expr {$now - 120 * $day}] {
                j e -space tacky -k $other -ts [expr {$now - 30 * $day}] -dev 777 -body x
            }]]
            tiers_event $node $bid [tiers_from $o $node $bid [expr {$now - 30 * $day}] $xml]
            tiers_settle
            set e [[tier $name] own_get $key]
            lappend out [expr {$e ne "" && ![dict get $e del]}] \
                [llength [lsearch -all -index 3 $::tiers_watch 1]]
        }
        set out
    } -result {1 0 1 0 1 0 1 0}

test sync-tiers-own-lower-leaves-a-write-made-after-the-heal {an own entry kept stamped 10**30 is stamped now at the next start and own_lower may lower it; once this device writes the key again, own_lower leaves that write alone} \
    {*}$tiers_env -body {
        set o [tiers_other]
        tiers_up
        set T [tier verified]
        $T own_set ex/k first
        tiers_settle
        set accId [$::_client account_id]
        set store [$::_client store]
        set bid [tiers_bid ex/k]
        set b [encoding convertfrom utf-8 [$store module_get_text $accId sync.v b:$bid]]
        dict set b entries "tacky\x00ex/k" ts [expr {10 ** 30}]
        $store commit [list [::tacky::core::storage::op_module_put_text $accId sync.v b:$bid $b]]
        $T OnDown
        $T Load
        $T own_set ex/k second
        set lowered [$T own_lower ex/k 1]
        list $lowered [dict get [$T own_get ex/k] value] [expr {[dict get [$T own_get ex/k] ts] > 1}]
    } -result {0 second 1}

cleanupTests

# -- an item pte_seal refuses ------------------------------------------------
#
# Once the user verified one of our devices (778 here) OMEMO trusts no other
# blindly, and what 777 signs is refused, not merely unverified.

proc tiers_refused {} {
    set o [tiers_other]
    set v [::drafts_h::other $::acc 778]
    ::drafts_h::publishKey $::acc $v
    tiers_up
    ::drafts_h::verify $::_client $::acc $v
    tiers_settle
    list $o $v
}
proc tiers_node {tier} { dict get [list open $::NS_SYNC verified $::NODE_V secret $::NODE_S] $tier }
# 777's bucket with $key and its head on $tier's node; told as events with
# $event 1.
proc tiers_put_refused {tier o key {event 0}} {
    set node [tiers_node $tier]
    set bid [tiers_bid $key]
    set ts [expr {[tacky::clock microseconds] + 10}]
    set xml [tiers_bucket_xml $bid [list [list tacky $key theirs $ts 777 0]]]
    set item [tiers_from $o $node $bid [expr {$ts + 1}] $xml]
    set head [tiers_from $o $node head [expr {$ts + 2}] \
        [tiers_head_xml [list [list $bid [expr {$ts + 1}] 777 [::tacky_sync::Sha $xml] 10]]]]
    ::drafts_srv put $::acc $node $bid $item
    ::drafts_srv put $::acc $node head $head
    if {$event} {
        tiers_event $node $bid $item
        tiers_event $node head $head
    }
    tiers_settle
}

foreach tier {open verified secret} {
    test sync-tiers-a-refused-item-counts-as-an-unverified-one-$tier {a bucket and a head signed by an own device that is not trusted once the user verified another: at a session's read the key is blocked, the head is read past (another device's bucket it does not name comes in), and this device's entries go up over the bucket; when the user verifies its writer what is still there is merged and the key is blocked no more} \
        {*}$tiers_env -body {
            lassign [tiers_refused] o v
            set node [tiers_node $tier]
            lassign [tiers_keys_in [tiers_bid [tiers_free ex/]] 2 ex/] mine theirs
            set far [tiers_free far/ $mine]
            set alone [tiers_free alone/ $mine $far]
            [tier $tier] own_set $mine here
            tiers_settle
            # 778's bucket, which 777's head does not name.
            set ts [tacky::clock microseconds]
            ::drafts_srv put $::acc $node [tiers_bid $far] [tiers_from $v $node [tiers_bid $far] [expr {$ts + 1}] \
                [tiers_bucket_xml [tiers_bid $far] [list [list tacky $far ofv $ts 778 0]]]]
            tiers_put_refused $tier $o $alone
            tiers_put_refused $tier $o $theirs
            $::_client conn fire_ready 0
            tiers_settle
            set T [tier $tier]
            set out [list [$T ready] [$T failed] [$T blocked $mine] [$T blocked $alone] [$T blocked $far] [$T own_get $theirs] \
                [dict getdef [$T own_get $far] value -] \
                [expr {[lmap e [tiers_entries [tiers_open $node [tiers_bid $mine] $v]] { lindex $e 1 }] eq [list $mine]}]]
            ::drafts_h::verify $::_client $::acc $o
            tiers_settle
            lappend out [$T blocked $alone] [dict getdef [$T own_get $alone] value -]
        } -result {1 0 1 1 0 {} ofv 1 0 theirs}
}

test sync-tiers-a-write-over-a-refused-bucket-carries-no-gc {on the open tier a bucket signed by an own device that is not trusted came as an event; a change of this device's own that goes up over it, in no session's read, carries no gc though this device holds one} \
    {*}$tiers_env -body {
        lassign [tiers_refused] o v
        set day [expr {86400 * 1000000}]
        set now [tacky::clock microseconds]
        lassign [tiers_keys_in [tiers_bid ex/0] 3 ex/] x new theirs
        set bid [tiers_bid ex/0]
        tiers_keep open sync $bid [list [list $x xval [expr {$now - $day}] 0]] [expr {$now - 100 * $day}]
        [tier open] own_set $x again
        tiers_settle
        set out [list [expr {[lindex [tiers_shape [tiers_open $NS_SYNC $bid $v]] 1] ne ""}]]
        tiers_put_refused open $o $theirs 1
        [tier open] own_set $new mine
        tiers_settle
        lassign [tiers_shape [tiers_open $NS_SYNC $bid $v]] keys gc
        lappend out [expr {[lsort $keys] eq [lsort [list $x $new]]}] $gc
    } -result {1 1 {}}

test sync-tiers-a-refused-bucket-of-a-device-gone-blocks-nothing {a key whose bucket is refused is blocked while the device that signed it is on our device list, a bad signature under it too; one gone from the list blocks nothing, since nobody would ever put the bucket right} \
    {*}$tiers_env -body {
        lassign [tiers_refused] o v
        set out {}
        tiers_put_refused secret $o ex/k 1
        lappend out [[tier secret] blocked ex/k]
        # 777's name under a signature of another key.
        set bid [tiers_bid ex/k]
        set ts [tacky::clock microseconds]
        set forged [dict replace $o h [omemo_peer $acc 777]]
        tiers_event $NODE_S $bid [tiers_from $forged $NODE_S $bid $ts [tiers_bucket_xml $bid {}]]
        tiers_settle
        lappend out [[tier secret] blocked ex/k]
        set node [::xmpp::client::omemo::devicesNode legacy]
        set list [::xmpp::client::omemo::deviceListToNode legacy [list [$::_client omemo device_id] 778]]
        ::drafts_srv put $::acc $node current $list
        tiers_event $node current $list
        tiers_settle
        lappend out [[tier secret] blocked ex/k]
        $::_client conn fire_ready 0
        tiers_settle
        lappend out [[tier secret] blocked ex/k]
    } -result {1 1 0 0}
