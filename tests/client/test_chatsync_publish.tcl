# Tests for mute.tcl over the sync store with an OMEMO identity: a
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
    $::_client setting set -key sync_old_deleted:mute -value ""
    $::_client setting set -key chatsync_mutes_ts -value $ts
}

# What this client wrote this session to the old node, in order: `read`
# for an items get, `delete` for an owner delete, `retract` for a retraction.
proc csp_old_ops {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_MUTE} { lappend out read }
        if {[xsearch $st pubsub delete -get @node] eq $::NS_MUTE} { lappend out delete }
        if {[xsearch $st pubsub retract -get @node] eq $::NS_MUTE} { lappend out retract }
    }
    return $out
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
    } -result {{{mute/bob@example.com {{"muted":true,"mentions":true,"until":"never","unset":"before"}} 0}} 0}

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

# A timed mute's entry of a chat with no level of its own, $s seconds long.
proc csp_timed {s} {
    set until [clock format [expr {[tacky::clock seconds] + $s}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
    return "{\"muted\":true,\"mentions\":false,\"until\":\"$until\",\"back\":\"mentions\",\"before\":\"mentions\",\"unset\":\"back\"}"
}

test chatsync-forget-goes-to-the-other-devices \
    {a level taken away here is a tombstone on the node, and an older level of another device that arrives after it does not come back; a newer one does} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set room room@conf.example.com?join
        set bid [csp_bid $room]
        tacky notify set -acc $acc -chat $room -muted 0
        csp_settle
        set old [expr {[dict get [[$::_client sync tier open] own_get mute/$room] ts] + 1}]
        tacky notify forget -acc $acc -chat $room
        csp_settle
        set out [list [csp_server $bid $o]]
        foreach ts [list $old [csp_later]] {
            csp_event $bid [csp_bucket $o $bid [list [list mute/$room {{"muted":true,"mentions":false}} $ts 0]]]
            lappend out [dict get [$::_client notify get -chat $room] source] [csp_server $bid $o]
        }
        set out
    } -result {{{mute/room@conf.example.com?join {} 1}} default {{mute/room@conf.example.com?join {} 1}} own {{mute/room@conf.example.com?join {} 1}}}

test chatsync-a-mute-ending-on-two-devices-is-told-once \
    {another device's timed mute of a room with no level ends here and there at once: told once here, whether the other's tombstone comes before the end or after it, and a longer mute put there before the end came here is not ended by this one's} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set out {}
        foreach order {after before longer} {
            tacky::clock freeze
            set room $order@conf.example.com?join
            set bid [csp_bid $room]
            set ts [tacky::clock microseconds]
            csp_event $bid [csp_bucket $o $bid [list [list mute/$room [csp_timed 60] $ts 0]]]
            set gone [list mute/$room "" [expr {$ts + 1}] 1]
            set ::csp_settings {}
            if {$order eq "before"} { csp_event $bid [csp_bucket $o $bid [list $gone]] }
            tacky::clock advance 61000
            csp_settle
            if {$order eq "after"} { csp_event $bid [csp_bucket $o $bid [list $gone]] }
            if {$order eq "longer"} {
                csp_event $bid [csp_bucket $o $bid \
                    [list [list mute/$room [csp_timed 600] [expr {$ts + 30000000}] 0]]]
            }
            lappend out [list $order $::csp_settings [dict get [$::_client notify get -chat $room] source] \
                [dict get [[$::_client sync tier open] own_get mute/$room] del]]
            tacky::clock thaw
        }
        join $out \n
    } -result [join {
        {after {{after@conf.example.com?join 1}} default 1}
        {before {{before@conf.example.com?join 1}} default 1}
        {longer {{longer@conf.example.com?join 1} {longer@conf.example.com?join 1}} own 0}
    } \n]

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

# -- the old node's item gone (sync.tcl OldRun, sync-0.md 7.5; more of it in
#    test_sync_old_nodes.tcl) ------------------------------------------------

test chatsync-the-old-list-is-retracted-after-the-move-and-when-put-back \
    {once its move is done (the old node read, its list in the store, the device marked) the device retracts the item of https://ns.another.im/mute/0 (never a <delete/>, which a 1.3 device without OMEMO takes for an emptied list); one a 1.3 device put back is retracted at the next session, unread} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set ts [csp_later]
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o \
            $NS_MUTE current $ts [csp_mutes_xml {bob@example.com 1}]]
        csp_unmove
        set ::csp_log {}
        $::_client conn clear
        csp_up
        set first [csp_old_ops]
        set gone [list [::drafts_srv item $acc $NS_MUTE] [csp_muted bob@example.com] \
            [$::_client setting get -key sync_old_deleted:mute]]
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o \
            $NS_MUTE current [csp_later 120] [csp_mutes_xml {carol@example.com 1}]]
        $::_client conn clear
        csp_up
        list $first $gone [csp_old_ops] [::drafts_srv item $acc $NS_MUTE] \
            [csp_muted bob@example.com] [csp_muted carol@example.com] \
            [llength [lsearch -all -exact [::drafts_srv removals] [list $acc retract $NS_MUTE current]]] \
            [csp_logged "sync: the old node $NS_MUTE is gone"]
    } -result {{read retract} {{} 1 1} retract {} 1 0 2 1}

test chatsync-every-moved-types-old-node-is-deleted-by-a-device-moved-before \
    {a device that moved every list before (sync_moved:<type>) and never deleted deletes each old node at its tier's read: mute, chatpins, chatunread, folders on the open tier, autofetch-senders, omemo-chats, omemo-trust, matrix-verified on the verified one, matrix-secrets on the secret one; never drafts-keys/0 or the bookmarks} \
    {*}$csp_env -constraints olmBuilt -body {
        csp_up
        set nodes {
            mute https://ns.another.im/mute/0 chatpin https://ns.another.im/chatpins/0
            unread https://ns.another.im/chatunread/0 folders https://ns.another.im/folders/0
            autofetch-senders https://ns.another.im/autofetch-senders/0
            omemo-chats https://ns.another.im/omemo-chats/0 omemo-trust https://ns.another.im/omemo-trust/0
            matrix-verified https://ns.another.im/matrix-verified/0
            matrix-secrets https://ns.another.im/matrix-secrets/0
        }
        dict for {type node} $nodes {
            ::drafts_srv put $acc $node current [j x -ns $node]
            $::_client setting set -key sync_moved:$type -value 1
            # (Read before it was moved: a new account that has not used Matrix
            # yet has not read the last two.)
            $::_client setting set -key sync_old_read:$type -value 1
            $::_client setting set -key sync_old_deleted:$type -value ""
        }
        ::drafts_srv put $acc urn:xmpp:bookmarks:1 room@conference.example.com [j conference -ns urn:xmpp:bookmarks:1]
        set before [llength [::drafts_srv removals]]
        $::_client conn clear
        csp_up
        set deleted [lmap r [lrange [::drafts_srv removals] $before end] { lindex $r 2 }]
        list [lsort $deleted] [::drafts_srv has $acc https://ns.another.im/drafts-keys/0] \
            [::drafts_srv has $acc urn:xmpp:bookmarks:1] \
            [lmap type [dict keys $nodes] { $::_client setting get -key sync_old_deleted:$type }]
    } -result {{https://ns.another.im/autofetch-senders/0 https://ns.another.im/chatpins/0 https://ns.another.im/chatunread/0 https://ns.another.im/folders/0 https://ns.another.im/matrix-secrets/0 https://ns.another.im/matrix-verified/0 https://ns.another.im/mute/0 https://ns.another.im/omemo-chats/0 https://ns.another.im/omemo-trust/0} 1 1 {1 1 1 1 1 1 1 1 1}}

test chatsync-the-old-node-is-not-deleted-before-the-move \
    {while the old node's read is unanswered the move waits, and so does the delete: nothing deleted, the device not marked} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o \
            $NS_MUTE current [csp_later] [csp_mutes_xml {bob@example.com 1}]]
        csp_unmove
        ::drafts_srv mute $NS_MUTE
        $::_client conn clear
        csp_up
        list [csp_old_ops] [::drafts_srv has $acc $NS_MUTE] [$::_client sync moved mute] \
            [$::_client setting get -key sync_old_deleted:mute]
    } -result {read 1 0 {}}

test chatsync-a-failed-read-of-the-old-node-moves-nothing \
    {a read of the old node that fails (refused, or failed with the stream mid-read) is no read: nothing marked moved, no moved/mute in the store, the node not deleted; the next session reads it again and moves it, the node's newer list applied} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o \
            $NS_MUTE current [csp_later] [csp_mutes_xml {bob@example.com 1}]]
        csp_unmove
        [$::_client sync tier open] own_delete moved/mute
        csp_settle
        set out {}
        ::drafts_srv refuse_read $NS_MUTE internal-server-error
        $::_client conn clear
        csp_up
        lappend out [csp_old_ops] [$::_client sync moved mute] [$::_client sync was_moved open mute] \
            [::drafts_srv has $acc $NS_MUTE] [csp_muted bob@example.com]
        ::drafts_srv accept $NS_MUTE
        ::drafts_srv mute $NS_MUTE
        $::_client conn clear
        csp_up
        $::_client iq failAll "the stream is gone"
        csp_settle
        lappend out [csp_old_ops] [$::_client sync moved mute] [$::_client sync was_moved open mute] \
            [::drafts_srv has $acc $NS_MUTE]
        ::drafts_srv unmute $NS_MUTE
        $::_client conn clear
        csp_up
        lappend out [csp_old_ops] [$::_client sync moved mute] [csp_muted bob@example.com]
    } -result {read 0 0 1 0 read 0 0 1 {read retract} 1 1}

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

# -- a replay of an older item (sync-0.md section 4, issue 87) -------------------
#
# 777's copy of a bucket, sealed by 777 and kept by the server, comes again
# as an event of the account's own node, byte for byte.

set ::cspr_day [expr {86400 * 1000000}]

# 777's copy of bucket BID: ENTRIES {key value ts}, horizon GC (0 none),
# sealed at STAMP.
proc cspr_copy {o bid entries gc stamp} {
    set attrs [list -id $bid]
    if {$gc} { lappend attrs -gc $gc }
    set xml [::tacky::core::xml::write [j bucket -ns $::NS_SYNC {*}$attrs {
        foreach e $entries {
            lassign $e key value ts
            j e -space tacky -k $key -ts $ts -dev 777 -body $value
        }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_SYNC $bid $stamp $xml
}

# A key of the store in bucket BID that is no chat's mute.
proc cspr_key_in {bid} {
    for {set i 0} {1} {incr i} {
        if {[::tacky_sync::BidOf tacky ex/k$i] eq $bid} { return ex/k$i }
    }
}

# 777's copy of CHAT's bucket as it stood 30 days ago: one other entry of
# then, and a horizon of 120 days ago.
proc cspr_old_copy {o chat} {
    set now [tacky::clock microseconds]
    set bid [csp_bid $chat]
    cspr_copy $o $bid [list [list [cspr_key_in $bid] x [expr {$now - 30 * $::cspr_day}]]] \
        [expr {$now - 120 * $::cspr_day}] [expr {$now - 30 * $::cspr_day}]
}

# 1 when the node's bucket holds a live mute of CHAT, as $o opens it.
proc cspr_on_node {o chat} {
    foreach e [csp_server [csp_bid $chat] $o] {
        lassign $e key value del
        if {$key eq "mute/$chat"} { return [expr {!$del}] }
    }
    return 0
}

test chatsync-a-replayed-old-copy-leaves-a-mute-of-today {777's old copy of the bucket (a horizon of 120 days ago) is read, bob is muted today, the old copy comes again: bob stays muted} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set bid [csp_bid bob@example.com]
        set old [cspr_old_copy $o bob@example.com]
        ::drafts_srv put $acc $NS_SYNC $bid $old
        csp_event $bid $old
        tacky chatsync Mute -acc $acc -jid bob@example.com
        csp_settle
        set before [csp_muted bob@example.com]
        set up [cspr_on_node $o bob@example.com]
        csp_event $bid $old
        list $before $up [csp_muted bob@example.com]
    } -result {1 1 1}

test chatsync-a-replayed-old-copy-leaves-a-mute-moved-from-1.3 {the old copy is read; the move puts bob's mute from a 1.3 list of 200 days ago into the store at that stamp; the old copy comes again: bob stays muted} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set bid [csp_bid bob@example.com]
        set old [cspr_old_copy $o bob@example.com]
        ::drafts_srv put $acc $NS_SYNC $bid $old
        csp_event $bid $old
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o $NS_MUTE current \
            [expr {[tacky::clock microseconds] - 200 * $::cspr_day}] [csp_mutes_xml {bob@example.com 1}]]
        csp_unmove
        csp_up
        set before [csp_muted bob@example.com]
        set up [cspr_on_node $o bob@example.com]
        csp_event $bid $old
        list $before $up [csp_muted bob@example.com]
    } -result {1 1 1}

test chatsync-a-mute-a-release-candidate-moved-survives-an-old-copy {a store from 1.4.0's release candidates: bob's mute moved in at its 1.3 list's stamp of 200 days ago and on the node, kept with no record of the item that carried it; 777's old copy (a horizon of 120 days ago) comes again: bob stays muted and his mute stays on the node} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set T [$::_client sync tier open]
        set key mute/bob@example.com
        set bid [csp_bid bob@example.com]
        set now [tacky::clock microseconds]
        $::_client sync put tacky $key {{"muted":true,"mentions":true,"until":"never"}} \
            [expr {$now - 200 * $::cspr_day}] [$T Dev]
        $::_client chatsync OnEntry $key [$T own_get $key] 1
        csp_settle
        set acc_id [$::_client account_id]
        set row [encoding convertfrom utf-8 [dict get [[$::_client store] module_prefix $acc_id sync] b:$bid]]
        set entries [dict get $row entries]
        dict for {k e} $entries { dict set entries $k [dict remove $e up] }
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text $acc_id sync b:$bid \
            [dict replace $row entries $entries]]]
        $T Load
        $::_client conn clear
        csp_up
        csp_event $bid [cspr_old_copy $o bob@example.com]
        list [csp_muted bob@example.com] [cspr_on_node $o bob@example.com]
    } -result {1 1}

test chatsync-a-far-stamp-kept-heals-and-a-real-old-list-wins \
    {a mute list kept stamped in the year 10000 (a store a far sync entry shifted on 1.4.0-rc4): the stamp is lowered (to 1, saved), so the old node's real list is applied at the move; an old list sealed in the year 10000 is refused} \
    {*}$csp_env -body {
        set o [csp_other]
        csp_up
        set ts [expr {[tacky::clock microseconds] - 60000000}]
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o \
            $NS_MUTE current $ts [csp_mutes_xml {bob@example.com 1}]]
        csp_unmove 253402300800000000
        csp_up
        set first [list [$::_client setting get -key chatsync_mutes_ts] [csp_muted bob@example.com]]
        ::drafts_srv put $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $o \
            $NS_MUTE current 253402300799000000 [csp_mutes_xml {carol@example.com 1}]]
        csp_unmove
        csp_up
        list $first [csp_muted carol@example.com] \
            [csp_logged "chatsync: the mute list on the server was refused: stamped too far ahead"]
    } -result {{1 1} 0 1}
