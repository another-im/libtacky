# Tests for chatsync.tcl over the sync store with an OMEMO identity: a
# mute goes into the open tier (https://ns.another.im/sync/0) sealed, as
# entry mute/<chat> in space `tacky`; another device's entry, merged from
# the node, is applied and told; a tombstone; two devices muting different
# chats at once keep both; and the move of the old node
# https://ns.another.im/mute/0 (docs/protocol/sync-0.md section 7.5): read
# once under its old rules, its chats put at the list's stamp, a newer
# entry of the store winning, never read again, never published, no
# +notify, not read at all by a fresh device on an account already moved.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_MUTE https://ns.another.im/mute/0
set NS_SYNC https://ns.another.im/sync/0

proc csp_log {record} {
    lappend ::csp_log [dict get $record -text]
}

set csp_env [tacky_env -mock conn -own-pep 1 -account $acc -bound-jid $acc/res -extra-setup {
    set ::csp_log {}
    set ::csp_settings {}
    set ::csp_savedLogproc [jlog cget -logproc]
    set ::csp_savedLevel [jlog cget -defaultlevel]
    set ::csp_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    jlog configure -logproc csp_log -defaultlevel debug
    tacky listen notify <Settings> {apply {{ev} {
        lappend ::csp_settings [list [dict get $ev -jid] [dict get $ev -muted]]
    }}}
} -extra-cleanup {
    jlog configure -logproc $::csp_savedLogproc -defaultlevel $::csp_savedLevel
    lassign $::csp_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::csp_log ::csp_savedLogproc ::csp_savedLevel ::csp_saved ::csp_settings
}]

proc csp_logged {pattern} {
    llength [lsearch -all -glob $::csp_log $pattern]
}

proc csp_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}

# A session of this client: bound, <Ready>, the fake server answering.
proc csp_up {} {
    ::drafts_h::up $::_client $::acc laptop
    csp_settle
}

proc csp_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

proc csp_bid {chat} { ::tacky_sync::BidOf tacky mute/$chat }

# A bucket of the store as device $o seals it: $entries {key value ts del}
# in space tacky, written by $o.
proc csp_bucket {o bid entries} {
    set xml [::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
        foreach e $entries {
            lassign $e key value ts del
            if {$del} {
                j e -space tacky -k $key -ts $ts -dev 777 -del 1
            } else {
                j e -space tacky -k $key -ts $ts -dev 777 -body $value
            }
        }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_SYNC $bid [tacky::clock microseconds] $xml
}

proc csp_event {bid payload} {
    ::drafts_h::event $::_client $::acc $::NS_SYNC $bid $payload
    csp_settle
}

# {key value del} of the tacky entries of bucket $bid on the server, as
# device $o opens it.
proc csp_server {bid o} {
    set item [::drafts_srv item $::acc $::NS_SYNC $bid]
    if {$item eq ""} { return {} }
    set xml [::xmpp::client::pte_seal::open [list $::NS_SYNC $bid] [::drafts_h::stamp $item] \
        [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]]
    set out {}
    foreach e [xsearch [::tacky::core::xml::parse $xml] e] {
        if {[xsearch $e -get @space] ne "tacky"} continue
        lappend out [list [xsearch $e -get @k] [xsearch $e -get body] [expr {[xsearch $e -get @del] eq "1"}]]
    }
    lsort $out
}

proc csp_muted {jid} { dict get [$::_client notify get -chat $jid] muted }

proc csp_later {{s 60}} { expr {([clock seconds] + $s) * 1000000} }

# What this client sent to the old node: publishes and reads.
proc csp_old_publishes {} { llength [lsearch -all -index 1 -exact [::drafts_srv publishes] $::NS_MUTE] }
proc csp_old_reads {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_MUTE} { incr n }
    }
    return $n
}

# The old list's XML for {jid muted} pairs, as 1.3.10 sealed it.
proc csp_mutes_xml {pairs} {
    ::tacky::core::xml::write [j chats -ns $::NS_MUTE {
        foreach {jid muted} $pairs { j chat -jid $jid -muted $muted -mentions 1 -until never }
    }]
}

# This device as a 1.3.10 one at its first session after the update: not
# moved, and holding a list (its stamp $ts).
proc csp_unmove {{ts 1}} {
    $::_client setting set -key sync_moved:mute -value ""
    $::_client setting set -key chatsync_mutes_ts -value $ts
}

# -- the store ------------------------------------------------------------------

test chatsync-a-mute-goes-into-the-open-tier-sealed \
    {a mute is put in the store's open tier as entry mute/<chat>, sealed to our devices, which open it; nothing goes to the old node} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        ::drafts_srv clear_publishes
        tacky chatsync Mute -acc $acc -jid bob@example.com
        csp_settle
        list [csp_server [csp_bid bob@example.com] $o] [csp_old_publishes]
    } -result {{{mute/bob@example.com {{"muted":true,"mentions":true,"until":"never"}} 0}} 0}

test chatsync-another-devices-entry-is-applied-and-told \
    {an entry another device of ours wrote, merged from the node, is applied and told as notify <Settings>} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set ::csp_settings {}
        csp_event [csp_bid carol@example.com] [csp_bucket $o [csp_bid carol@example.com] \
            [list [list mute/carol@example.com {{"muted":true,"mentions":true,"until":"never"}} [csp_later] 0]]]
        list [csp_muted carol@example.com] [$::_client chatsync hasPolicy carol@example.com] $::csp_settings
    } -result {1 1 {{carol@example.com 1}}}

test chatsync-a-tombstone-from-another-device-unmutes \
    {a tombstone another device wrote for a chat muted here puts the chat back to its default} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        tacky chatsync Mute -acc $acc -jid alice@example.com
        csp_settle
        csp_event [csp_bid alice@example.com] [csp_bucket $o [csp_bid alice@example.com] \
            [list [list mute/alice@example.com "" [csp_later] 1]]]
        list [csp_muted alice@example.com] [$::_client chatsync hasPolicy alice@example.com]
    } -result {0 0}

test chatsync-two-devices-muting-different-chats-keep-both \
    {a chat muted here and another muted at once on another device, both in one bucket whose copy from the other device lacks ours, stay muted here and both go up in the merged bucket} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set bid [csp_bid alice@example.com]
        set i 0
        while {[csp_bid u$i@example.com] ne $bid} { incr i }
        set other u$i@example.com
        tacky chatsync Mute -acc $acc -jid alice@example.com
        csp_settle
        csp_event $bid [csp_bucket $o $bid \
            [list [list mute/$other {{"muted":true,"mentions":true,"until":"never"}} [csp_later] 0]]]
        list [csp_muted alice@example.com] [csp_muted $other] \
            [expr {[lmap e [csp_server $bid $o] { lindex $e 0 }] eq [lsort [list mute/alice@example.com mute/$other]]}]
    } -result {1 1 1}

test chatsync-the-old-node-is-not-in-caps \
    {caps carry no +notify for the old node, and no handler takes its events} \
    {*}$csp_env -body {
        csp_up
        $::_client conn feed [j iq -type get -from $::acc/phone -to $::acc/laptop -id d1 {
            j query -ns http://jabber.org/protocol/disco#info
        }]
        set features [xsearch [lindex [$::_client conn get_written] end] query feature -gather @var]
        list [expr {"$NS_MUTE+notify" in $features}] [expr {"$NS_MUTE" in $features}] \
            [expr {"$NS_SYNC+notify" in $features}]
    } -result {0 0 1}

# -- the move --------------------------------------------------------------------

test chatsync-the-move-takes-the-old-list-at-its-stamp-once \
    {at its first session after the update a device that held a list reads the old node once, applies the newer sealed list another device wrote, puts each chat at the list's stamp and marks the move; nothing is published to the old node, and the next session reads it no more} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set ts [csp_later]
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o \
            $NS_MUTE current $ts [csp_mutes_xml {bob@example.com 1 carol@example.com 0}]]
        csp_unmove
        ::drafts_srv clear_publishes
        $::_client conn clear
        csp_up
        set reads [csp_old_reads]
        set entry [[$::_client sync tier open] own_get mute/bob@example.com]
        set moved [list [$::_client sync moved mute] [$::_client sync was_moved open mute]]
        $::_client conn clear
        csp_up
        list $reads [csp_muted bob@example.com] [csp_muted carol@example.com] \
            [dict get $entry value] [expr {[dict get $entry ts] == $ts}] $moved \
            [csp_old_reads] [csp_old_publishes] \
            [csp_logged "chatsync: the mute list moved into the sync store (2 chat(s) put)"]
    } -result {1 1 0 {{"muted":true,"mentions":true,"until":"never"}} 1 {1 1} 0 0 1}

test chatsync-a-newer-store-entry-wins-over-the-old-list \
    {at the move a chat's entry in the store newer than the old list (an updated device changed it since) is what applies, and the list's older value does not replace it in the store} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set ts [csp_later]
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o \
            $NS_MUTE current $ts [csp_mutes_xml {bob@example.com 1}]]
        csp_event [csp_bid bob@example.com] [csp_bucket $o [csp_bid bob@example.com] \
            [list [list mute/bob@example.com {{"muted":false,"mentions":true,"quiet":false}} [expr {$ts + 1000000}] 0]]]
        csp_unmove
        csp_up
        list [csp_muted bob@example.com] [dict get [[$::_client sync tier open] own_get mute/bob@example.com] dev]
    } -result {0 777}

test chatsync-a-fresh-device-on-a-moved-account-does-not-read-the-old-node \
    {a device that held no list, on an account whose store says it moved, does not read the old node (stale by then) and marks itself moved} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o \
            $NS_MUTE current [csp_later] [csp_mutes_xml {bob@example.com 1}]]
        $::_client setting set -key sync_moved:mute -value ""
        $::_client conn clear
        csp_up
        list [$::_client sync was_moved open mute] [csp_old_reads] [csp_muted bob@example.com] \
            [$::_client sync moved mute]
    } -result {1 0 0 1}
