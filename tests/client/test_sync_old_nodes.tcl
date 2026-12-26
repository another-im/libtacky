# Tests for the end of the old lists' nodes (sync.tcl OldRun and OldSweep,
# docs/protocol/sync-0.md section 7.5): deleted once this device read them
# and the store's node holds what they held, again when a 1.3 device put
# one back (once a session, unread, nothing told), and never when this
# device could not read one, the store did not take a list, or its publish
# is not through. And an account as libtacky 1.3.11 left it, every list on
# its node and in the settings, updated straight to this version.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set SO_MUTE https://ns.another.im/mute/0
set SO_PINS https://ns.another.im/chatpins/0
set SO_SYNC https://ns.another.im/sync/0

set so_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::so_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
} -extra-cleanup {
    lassign $::so_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    catch {[$::_client cget -owner] setting set -key olm_enabled -value ""}
    ::drafts_h::cleanup
    unset -nocomplain ::so_saved ::so_told
}]

proc so_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}
proc so_up {} {
    ::drafts_h::up $::_client $::acc laptop
    so_settle
}
proc so_set {key value} { $::_client setting set -key $key -value $value }
proc so_get {key} { $::_client setting get -key $key }
proc so_ago {s} { expr {[tacky::clock microseconds] - $s * 1000000} }

# Another device of ours, its seal key published; verified here with
# so_verify once this client is up.
proc so_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}
proc so_verify {o} { ::drafts_h::verify $::_client $::acc $o }

# $xml as device $o sealed it on the old node $node at $ts.
proc so_old {o node ts xml} {
    ::drafts_srv put $::acc $node current [::drafts_h::pteFromOther $::_client $o $node current $ts $xml]
}
proc so_pins {args} {
    ::tacky::core::xml::write [j chats -ns $::SO_PINS { foreach c $args { j chat -jid $c } }]
}

# This device as one of 1.3.11 at its first start after the update, for the
# pins alone: nothing moved, the node declared, $pins stamped $ts. $fresh 1:
# the account not moved either.
proc so_unmoved {pins ts {fresh 1}} {
    foreach k {sync_moved sync_old_deleted sync_old_read} { so_set $k:chatpin "" }
    so_set chatlist_pinned $pins
    so_set chatlist_pinned_ts $ts
    $::_client chatlist DeclareOld
    if {$fresh} { [$::_client sync tier open] own_delete moved/chatpin; so_settle }
}

# What went to the server to take the node away: `delete` or `retract` each.
proc so_ends {node} {
    set out {}
    foreach st [$::_client conn get_written] {
        foreach what {delete retract} {
            if {[xsearch $st pubsub $what -get @node] eq $node} { lappend out $what }
        }
    }
    return $out
}
# How often our own nodes were listed.
proc so_lists {} {
    set n 0
    foreach st [$::_client conn get_written] {
        set q [lindex [xsearch $st query -ns http://jabber.org/protocol/disco#items] 0]
        if {$q ne "" && [xsearch $q -get @node] eq "" && [xsearch $st -get @to] eq $::acc} { incr n }
    }
    return $n
}

test sync-old-a-node-put-back-goes-once-a-session-unread {a 1.3 device puts its pins back after every delete: each session lists our nodes once and deletes that one once, never reading it, taking nothing from it and telling the host nothing; a resume does neither, and a node that was not put back is asked for no more} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        so_verify $o
        so_up
        so_set chatlist_pinned kept@example.com
        set ::so_told {}
        foreach ev {<Item> <Remove>} { tacky listen chatlist $ev {apply {{ev} { lappend ::so_told $ev }}} }
        tacky listen sync <Failed> {apply {{ev} { lappend ::so_told $ev }}}
        set out {}
        foreach i {1 2 3} {
            so_old $o $SO_PINS [so_ago 10] [so_pins theirs$i@example.com]
            $::_client conn clear
            so_up
            set reads [llength [lsearch -all -exact [lmap st [$::_client conn get_written] {
                xsearch $st pubsub items -get @node }] $SO_PINS]]
            lappend out [list [so_lists] [so_ends $SO_PINS] $reads [::drafts_srv has $acc $SO_PINS]]
        }
        so_old $o $SO_PINS [so_ago 10] [so_pins theirs@example.com]
        $::_client conn clear
        $::_client OnInterrupted gone
        $::_client bus publish <Resumed>
        so_settle
        lappend out [list [so_lists] [so_ends $SO_PINS]]
        ::drafts_srv drop $acc $SO_PINS
        $::_client conn clear
        so_up
        lappend out [list [so_lists] [so_ends $SO_PINS]] [so_get chatlist_pinned] $::so_told
    } -result {{1 delete 0 0} {1 delete 0 0} {1 delete 0 0} {0 {}} {1 {}} kept@example.com {}}

test sync-old-a-refused-delete-of-a-node-put-back-is-one-try-a-session {the server refuses the delete of a node put back: one try a session, and nothing else changes} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        so_old $o $SO_PINS [so_ago 10] [so_pins theirs@example.com]
        ::drafts_srv refuse $SO_PINS forbidden
        set out {}
        foreach i {1 2 3} {
            $::_client conn clear
            so_up
            lappend out [so_ends $SO_PINS]
        }
        lappend out [so_get sync_old_deleted:chatpin]
    } -result {delete delete delete 1}

test sync-old-a-first-delete-refused-is-tried-once-more-then-left {a node never deleted whose delete the server refuses and never lists (its disco#items refused) is tried at two sessions and then left; the move stands} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        so_verify $o
        so_unmoved mine@example.com [so_ago 60]
        so_old $o $SO_PINS [so_ago 10] [so_pins theirs@example.com]
        ::drafts_srv refuse $SO_PINS forbidden
        ::drafts_srv refuse_items {cancel service-unavailable}
        set out {}
        foreach i {1 2 3} {
            $::_client conn clear
            so_up
            lappend out [so_ends $SO_PINS] [so_get sync_old_deleted:chatpin]
        }
        lappend out [$::_client sync moved chatpin]
    } -result {delete 0 delete 1 {} 1 1}

test sync-old-a-list-not-readable-here-stays-for-the-device-that-reads-it {the old list is signed by an own device not verified here: this device moves its own pins and leaves the node, session after session, and writes no moved/chatpin; once another device that could read it wrote the marker a fresh device skips the node, and one that never had to read it deletes it} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        so_unmoved mine@example.com [so_ago 60]
        so_old $o $SO_PINS [so_ago 10] [so_pins theirs@example.com]
        set out {}
        foreach i {1 2} {
            $::_client conn clear
            so_up
            lappend out [list [so_ends $SO_PINS] [::drafts_srv has $acc $SO_PINS] \
                [$::_client sync moved chatpin] [$::_client sync was_moved open chatpin]]
        }
        lappend out [so_get chatlist_pinned]
        # Another device's marker, on a device with no list of its own.
        [$::_client sync tier open] own_set moved/chatpin "{}"
        so_settle
        so_unmoved {} 0 0
        foreach e {chatpin/mine@example.com} { [$::_client sync tier open] own_delete $e }
        $::_client conn clear
        so_up
        lappend out [so_ends $SO_PINS] [::drafts_srv has $acc $SO_PINS]
    } -result {{{} 1 1 0} {{} 1 1 0} mine@example.com delete 0}

test sync-old-nothing-goes-before-the-store-is-on-the-server {the server refuses the store's publish: the old node, read and moved here, stays, this session and the next; once the store is up it goes} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        so_verify $o
        so_unmoved {} 0
        so_old $o $SO_PINS [so_ago 10] [so_pins theirs@example.com]
        ::drafts_srv refuse $SO_SYNC not-allowed
        set out {}
        foreach i {1 2} {
            $::_client conn clear
            so_up
            lappend out [so_get chatlist_pinned] [$::_client sync moved chatpin] [so_ends $SO_PINS]
        }
        ::drafts_srv accept $SO_SYNC
        $::_client conn clear
        so_up
        lappend out [so_ends $SO_PINS] [::drafts_srv has $acc $SO_PINS]
    } -result {theirs@example.com 1 {} theirs@example.com 1 {} delete 0}

test sync-old-a-full-store-moves-nothing-and-the-node-stays {the store has no room for the list: the move is not marked, neither here nor for the account, and the node stays; the next session, with room, moves and deletes it} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        so_verify $o
        so_unmoved {} 0
        so_old $o $SO_PINS [so_ago 10] [so_pins theirs@example.com]
        set most [set ::tacky_sync::OPEN_MAX_ENTRIES]
        set ::tacky_sync::OPEN_MAX_ENTRIES 0
        try {
            $::_client conn clear
            so_up
        } finally {
            set ::tacky_sync::OPEN_MAX_ENTRIES $most
        }
        set out [list [$::_client sync moved chatpin] [$::_client sync was_moved open chatpin] \
            [so_ends $SO_PINS] [so_get chatlist_pinned]]
        $::_client conn clear
        so_up
        lappend out [$::_client sync moved chatpin] [so_ends $SO_PINS] \
            [expr {[[$::_client sync tier open] own_get chatpin/theirs@example.com] ne ""}]
    } -result {0 0 {} theirs@example.com 1 delete 1}

test sync-old-a-full-store-does-not-hang-the-omemo-move {the verified tier has no room for a chat's OMEMO choice and settles twice in that session: the choice stays here and the node on the server; the next session, with room, moves it} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        so_verify $o
        foreach k {sync_moved sync_old_deleted sync_old_read} { so_set $k:omemo-chats "" }
        so_set omemo.enabled.bob@example.com 0
        so_set omemo.chats_ts [so_ago 60]
        set [$::_client.omemo.migrate info vars HeldBefore] [dict create omemo-chats 1]
        $::_client.omemo.migrate DeclareOld omemo-chats
        set node https://ns.another.im/omemo-chats/0
        so_old $o $node [so_ago 90] "<chats xmlns='$node'/>"
        set most [set ::tacky_sync::MAX_ENTRIES]
        set ::tacky_sync::MAX_ENTRIES 0
        try {
            so_up
            $::_client bus publish sync:<Settled> -tier verified -state ready
            so_settle
        } finally {
            set ::tacky_sync::MAX_ENTRIES $most
        }
        set out [list [$::_client sync moved omemo-chats] [::drafts_srv has $acc $node]]
        so_up
        lappend out [$::_client sync moved omemo-chats] [::drafts_srv has $acc $node] \
            [so_get omemo.enabled.bob@example.com] \
            [expr {[[$::_client sync tier verified] own_get omemo-chat/bob@example.com] ne ""}]
    } -result {0 1 1 0 0 1}

test sync-old-an-empty-mute-node-is-left-alone {the emptied mute/0 stays listed: later sessions look whether it holds an item and send no retraction; one put back is retracted once more} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        set xml "<chats xmlns='$SO_MUTE'/>"
        set out {}
        foreach back {1 0 0 1} {
            if {$back} { so_old $o $SO_MUTE [so_ago 10] $xml }
            $::_client conn clear
            so_up
            lappend out [so_ends $SO_MUTE]
        }
        set out
    } -result {retract {} {} retract}

test sync-old-a-server-that-names-no-items-still-loses-the-mute-list {a server that lists mute/0 and answers item-not-found when asked for its items (Openfire): a mute list put back is retracted all the same, by one try a session} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        ::drafts_srv hide_node_items 1
        set xml "<chats xmlns='$SO_MUTE'/>"
        set out {}
        foreach back {1 1 0} {
            if {$back} { so_old $o $SO_MUTE [so_ago 10] $xml }
            $::_client conn clear
            so_up
            lappend out [so_ends $SO_MUTE] [::drafts_srv item $acc $SO_MUTE]
        }
        set out
    } -result {retract {} retract {} retract {}}

test sync-old-the-marker-waits-for-the-list-on-the-server {the server refuses the bucket of a moved pin but would take the marker's: no moved/chatpin is written, which another device would delete the node on; once the pin is up the marker goes and then the node} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        so_verify $o
        so_unmoved {} 0
        so_old $o $SO_PINS [so_ago 10] [so_pins theirs@example.com]
        ::drafts_srv refuse $SO_SYNC not-allowed
        so_up
        set out [list [$::_client sync moved chatpin] [$::_client sync was_moved open chatpin]]
        ::drafts_srv accept $SO_SYNC
        ::drafts_srv clear_publishes
        so_up
        set bids [lmap p [::drafts_srv publishes] { lindex $p 2 }]
        lappend out [$::_client sync was_moved open chatpin] [::drafts_srv has $acc $SO_PINS] \
            [expr {[lsearch -exact $bids [::tacky_sync::BidOf tacky chatpin/theirs@example.com]] \
                < [lsearch -exact $bids [::tacky_sync::BidOf tacky moved/chatpin]]}]
    } -result {1 0 1 0 1}

test sync-old-another-device-s-word-lets-the-delete-go {this device's marker waits to go up when another device's copy of the bucket comes with it: nothing is left to publish, no head either, and the node goes all the same} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        so_verify $o
        set T [$::_client sync tier open]
        so_set sync_moved:chatpin ""
        so_set sync_old_read:chatpin 1
        set [$T info vars OldTried] {}
        so_old $o $SO_PINS [so_ago 10] [so_pins theirs@example.com]
        set bid [::tacky_sync::BidOf tacky moved/chatpin]
        set xml [$T BucketXml $bid]
        set ::tacky_sync::PUBLISH_MS 60000
        # Something of this device's own in that bucket, not up yet ...
        dict set [$T info vars Dirty] $bid 1
        $::_client conn clear
        $::_client sync mark_moved open chatpin
        so_settle
        set out [list [$T quiet] [so_ends $SO_PINS]]
        # ... and the same from the other device.
        ::drafts_h::event $::_client $acc $SO_SYNC $bid \
            [::drafts_h::pteFromOther $::_client $o $SO_SYNC $bid [tacky::clock microseconds] $xml]
        so_settle
        lappend out [$T quiet] [so_ends $SO_PINS]
    } -result {0 {} 1 delete}

test sync-old-no-matrix-seeds-are-made-over-ones-not-readable {matrix-secrets/0 holds the account's seeds, signed by an own device not verified here, and no master key is known: this device makes none and is not moved, session after session; once the user verifies that device it takes the account's seeds} \
    {*}$so_env -constraints olmBuilt -body {
        set o [so_other]
        so_up
        set node https://ns.another.im/matrix-secrets/0
        set seed [binary encode base64 [string repeat s 32]]
        so_old $o $node [so_ago 100] "<secrets xmlns='$node' master='$seed' self='$seed' user='$seed'/>"
        [$::_client cget -owner] setting set -key olm_enabled -value 1
        $::_client matrix OnSetting olm_enabled 1
        # In use here: a user verified on this device.
        $::_client matrix Put xsign_verified/@bob:m [dict create master MB signed "" ts 5]
        set out {}
        foreach i {1 2} {
            so_up
            lappend out [$::_client matrix Get xsign] [$::_client sync moved matrix-secrets] \
                [::drafts_srv has $acc $node]
        }
        so_verify $o
        so_settle
        lappend out [expr {[dict get [$::_client matrix Get xsign] master] eq $seed}]
        so_up
        lappend out [expr {[dict get [$::_client matrix Get xsign] master] eq $seed}] \
            [$::_client sync moved matrix-secrets] [::drafts_srv has $acc $node]
    } -result {{} 0 1 {} 0 1 1 1 1 0}

test sync-a-closed-store-re-reads-nothing {a re-read asked for our devices' sake and the account closed before it ran: no background error} \
    {*}$so_env -body {
        so_up
        set T [$::_client sync tier verified]
        set ::so_told {}
        set was [interp bgerror {}]
        interp bgerror {} {apply {{msg opts} { lappend ::so_told $msg }}}
        try {
            set [$T info vars HeadUnread] 1
            $T OnTrustList -jid $acc
            $T destroy
            update
        } finally { interp bgerror {} $was }
        set ::so_told
    } -result {}

test sync-old-the-mute-list-is-retracted-never-deleted {mute/0's item goes by a retraction, at the move and when put back: a 1.3 device without OMEMO unmutes every chat at a <delete/> event of that node} \
    {*}$so_env -body {
        set o [so_other]
        so_up
        set out {}
        foreach i {1 2} {
            so_old $o $SO_MUTE [so_ago 10] [::tacky::core::xml::write [j chats -ns $SO_MUTE {
                j chat -jid bob@example.com -muted 1 -mentions 1 -until never }]]
            $::_client conn clear
            so_up
            lappend out [so_ends $SO_MUTE] [::drafts_srv item $acc $SO_MUTE]
        }
        set out
    } -result {retract {} retract {}}

# -- a device of 1.3.11 updated straight to this version -------------------------
#
# Every old list in the settings and rows libtacky 1.3.11 keeps it in, and
# on its node as the phone, a verified device of ours on 1.3.11 too, last
# published it: with one thing more, set there while this one was away.
# (tests/upgrade/run.sh does the same with 1.3.11's own library.)

set SO_LISTS {
    mute https://ns.another.im/mute/0 chatpin https://ns.another.im/chatpins/0
    unread https://ns.another.im/chatunread/0 folders https://ns.another.im/folders/0
    autofetch-senders https://ns.another.im/autofetch-senders/0
    omemo-chats https://ns.another.im/omemo-chats/0 omemo-trust https://ns.another.im/omemo-trust/0
    matrix-verified https://ns.another.im/matrix-verified/0
    matrix-secrets https://ns.another.im/matrix-secrets/0
}
set SO_FP1 [string repeat 05ab 16]
set SO_FP2 [string repeat 05cd 16]

proc so_v1311_store {t} {
    set c $::_client
    so_set chatsync_mutes [dict create bob@example.com {muted 1 mentions 1 until never}]
    so_set chatsync_mutes_ts $t
    $c chatsync Load
    so_set chatlist_pinned {bob@example.com}
    so_set chatlist_pinned_ts $t
    so_set chatlist_unread [dict create bob@example.com $t]
    so_set chatlist_unread_ts $t
    so_set chatlist_folders [dict create room@conference.example.com {Work}]
    so_set chatlist_folders_ts $t
    so_set autofetch_senders [list [dict create jid bob@example.com]]
    so_set autofetch_senders_ts $t
    so_set omemo.enabled.bob@example.com 0
    so_set omemo.chats_ts $t
    so_set omemo.trust_sync_ts $t
    # 1.3.11's row of a decision (omemo.tcl PutDecision there).
    $c omemo PutText $::xmpp::client::omemo::DECISION_MODULE {bob@example.com 4242} \
        [dict create fp $::SO_FP1 state untrusted ts $t done 1]
    set [$c.omemo.decisions info vars DecisionsLoaded] 0
    $c matrix Put xsign_verified/@bob:m [dict create master MB signed "" ts $t]
}

proc so_v1311_nodes {o t} {
    set w ::tacky::core::xml::write
    set n $::SO_LISTS
    so_old $o [dict get $n mute] $t [$w [j chats -ns [dict get $n mute] {
        j chat -jid bob@example.com -muted 1 -mentions 1 -until never
        j chat -jid carol@example.com -muted 1 -mentions 1 -until never
    }]]
    so_old $o [dict get $n chatpin] $t [so_pins bob@example.com carol@example.com]
    so_old $o [dict get $n unread] $t [$w [j chats -ns [dict get $n unread] {
        j chat -jid bob@example.com -ts [expr {$t - 9}]
        j chat -jid carol@example.com -ts $t
    }]]
    so_old $o [dict get $n folders] $t [$w [j chats -ns [dict get $n folders] {
        j chat -jid room@conference.example.com { j folder -body Work }
        j chat -jid hall@conference.example.com { j folder -body Fun }
    }]]
    so_old $o [dict get $n autofetch-senders] $t [$w [j senders -ns [dict get $n autofetch-senders] {
        j sender -jid bob@example.com
        j sender -jid carol@example.com
    }]]
    so_old $o [dict get $n omemo-chats] $t [$w [j chats -ns [dict get $n omemo-chats] {
        j chat -jid bob@example.com -enabled 0 -mode auto
        j chat -jid carol@example.com -mode legacy
    }]]
    so_old $o [dict get $n omemo-trust] $t [$w [j decisions -ns [dict get $n omemo-trust] {
        j device -jid carol@example.com -id 5151 -fp $::SO_FP2 -state trusted -ts $t
    }]]
    so_old $o [dict get $n matrix-verified] $t [$w [j verified -ns [dict get $n matrix-verified] {
        j user -id @carol:m -master MC -ts $t -body ""
    }]]
    set seed [binary encode base64 [string repeat s 32]]
    so_old $o [dict get $n matrix-secrets] $t [$w [j secrets -ns [dict get $n matrix-secrets] \
        -master $seed -self $seed -user $seed]]
}

# Every list as this device has it, and the keys the store holds.
proc so_all {} {
    set c $::_client
    set decisions [lsort [lmap e [$c.omemo.decisions decisionsSnapshot] {
        list [dict get $e jid] [dict get $e device] [dict get $e state]
    }]]
    set keys {}
    foreach tier {open verified secret} {
        foreach {k e} [[$c sync tier $tier] own_list ""] {
            if {![string match moved/* $k] && ![string match privacy* $k] && ![string match channels/* $k]} { lappend keys $k }
        }
    }
    list mutes [lsort [dict keys [so_get chatsync_mutes]]] pins [so_get chatlist_pinned] \
        unread [lsort [dict keys [so_get chatlist_unread]]] folders [lsort -stride 2 [so_get chatlist_folders]] \
        senders [lmap e [$c file trusted_senders] { dict get $e jid }] \
        omemo [list [so_get omemo.enabled.bob@example.com] [so_get omemo.mode.carol@example.com]] \
        trust $decisions matrix [$c matrix Keys xsign_verified/*] \
        seeds [expr {[$c matrix Get xsign] ne ""}] keys [lsort $keys]
}

test sync-old-a-1.3.11-device-keeps-every-list {a device of 1.3.11 updated straight to this version, beside a phone still on 1.3.11: a first session whose old nodes cannot be read moves and deletes nothing; the next reads each of the nine once, keeps what it had and takes what the phone added, puts all of it into the store and marks it, and only then do the nodes go; another start changes nothing} \
    {*}$so_env -constraints olmBuilt -body {
        [$::_client cget -owner] setting set -key olm_enabled -value 1
        $::_client matrix OnSetting olm_enabled 1
        set o [so_other]
        set t [so_ago 100]
        dict for {type node} $SO_LISTS { ::drafts_srv refuse_read $node internal-server-error }
        so_up
        so_verify $o
        so_v1311_store $t
        so_v1311_nodes $o [expr {$t + 10}]
        so_up
        set out [list [lmap {type node} $SO_LISTS { ::drafts_srv has $acc $node }] \
            [lmap {type node} $SO_LISTS { $::_client sync moved $type }]]
        dict for {type node} $SO_LISTS { ::drafts_srv accept $node }
        $::_client conn clear
        so_up
        set all [so_all]
        lappend out [lmap {type node} $SO_LISTS { expr {[::drafts_srv item $acc $node current] ne ""} }] \
            [lmap {type node} $SO_LISTS { so_ends $node }] \
            [lmap {type node} $SO_LISTS { $::_client sync moved $type }]
        $::_client conn clear
        so_up
        lappend out [expr {[so_all] eq $all}] [lsort -unique [concat {*}[lmap {type node} $SO_LISTS { so_ends $node }]]]
        list {*}$out {*}$all
    } -result {{1 1 1 1 1 1 1 1 1} {0 0 0 0 0 0 0 0 0} {0 0 0 0 0 0 0 0 0} {retract delete delete delete delete delete delete delete delete} {1 1 1 1 1 1 1 1 1} 1 {} mutes {bob@example.com carol@example.com} pins {bob@example.com carol@example.com} unread {bob@example.com carol@example.com} folders {hall@conference.example.com Fun room@conference.example.com Work} senders {bob@example.com carol@example.com} omemo {0 legacy} trust {{bob@example.com 4242 untrusted} {carol@example.com 5151 trusted} {user@example.com 777 trusted}} matrix {xsign_verified/@bob:m xsign_verified/@carol:m} seeds 1 keys {chatpin/bob@example.com chatpin/carol@example.com folders/hall@conference.example.com folders/room@conference.example.com matrix-secrets matrix-verified/@bob:m matrix-verified/@carol:m mute/bob@example.com mute/carol@example.com omemo-chat/bob@example.com omemo-chat/carol@example.com omemo-trust/bob@example.com/4242 omemo-trust/carol@example.com/5151 omemo-trust/user@example.com/777 sender/bob@example.com sender/carol@example.com unread/bob@example.com unread/carol@example.com}}

cleanupTests
