# Tests for the sync of the per-chat OMEMO choice (omemo set_enabled /
# set_mode): since 1.4.0 one entry per chat in the sync store's verified
# tier (omemo-chat/<jid>, sync.tcl, docs/protocol/sync-0.md section 7.4),
# sealed and signed, never in clear; another own device's entry applied
# here and told to the hosts, a tombstone back to the default, one from an
# own device the user has not verified not; two devices changing
# different chats at once both kept; and the move of 1.3.10's list
# (https://ns.another.im/omemo-chats/0, section 7.5): read once under its
# old rules, its choices put at its stamp, a newer store entry winning, not
# read by a fresh device on a moved account nor at a later session, never
# published again and gone from caps.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_OC https://ns.another.im/omemo-chats/0
set NS_SYNC https://ns.another.im/sync/0
set NODE_V https://ns.another.im/sync/0#verified

proc oc_log {record} { lappend ::oc_log [dict get $record -text] }

set oc_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    ::drafts_h::drawBeside
    set ::oc_log {}
    set ::oc_savedLogproc [jlog cget -logproc]
    set ::oc_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc oc_log -defaultlevel debug
    set ::oc_events {}
    foreach ev {<Enabled> <ChatState>} {
        tacky listen omemo $ev [list apply {{name ev} {
            lappend ::oc_events [list $name [dict get $ev -jid]]
        }} $ev]
    }
    set ::oc_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
} -extra-cleanup {
    jlog configure -logproc $::oc_savedLogproc -defaultlevel $::oc_savedLevel
    lassign $::oc_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::oc_events ::oc_log ::oc_savedLogproc ::oc_savedLevel ::oc_saved
}]

proc oc_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}

proc oc_tier {} { $::_client sync tier verified }

# The store's entry for $jid here: its value, "deleted" for a tombstone, ""
# for none.
proc oc_entry {jid} {
    set e [[oc_tier] own_get omemo-chat/$jid]
    if {$e eq ""} { return "" }
    if {[dict get $e del]} { return deleted }
    dict get $e value
}

proc oc_entry_ts {jid} { dict get [[oc_tier] own_get omemo-chat/$jid] ts }

# The entry for $jid in the verified node's bucket as device $o opens it:
# its value, "deleted", or "" when the bucket lacks it.
proc oc_on_node {o jid} {
    set key omemo-chat/$jid
    set bid [::tacky_sync::BidOf tacky $key]
    set item [::drafts_srv item $::acc $::NODE_V $bid]
    if {$item eq ""} { return "" }
    set xml [::xmpp::client::pte_seal::open [list $::NODE_V $bid] [::drafts_h::stamp $item] \
        [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]]
    foreach e [xsearch [::tacky::core::xml::parse $xml] e] {
        if {[xsearch $e -get @space] ne "tacky" || [xsearch $e -get @k] ne $key} continue
        if {[xsearch $e -get @del] eq "1"} { return deleted }
        return [xsearch $e -get body]
    }
    return ""
}

# A bucket of the verified tier as another device $o seals it: each of
# $entries {jid value ts ?del?} under omemo-chat/<jid>.
proc oc_bucket {o bid entries} {
    set stamp 0
    set xml [::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
        foreach e $entries {
            lassign $e jid value ts del
            if {$ts > $stamp} { set stamp $ts }
            if {$del eq "1"} {
                j e -space tacky -k omemo-chat/$jid -ts $ts -dev [dict get $o dev] -del 1
            } else {
                j e -space tacky -k omemo-chat/$jid -ts $ts -dev [dict get $o dev] -body $value
            }
        }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NODE_V $bid [expr {$stamp + 1}] $xml
}

# Another device $o's buckets of the verified tier as PEP events, a bucket
# each for $entries (as oc_bucket's).
proc oc_store_event {o entries} {
    set by {}
    foreach e $entries { dict lappend by [::tacky_sync::BidOf tacky omemo-chat/[lindex $e 0]] $e }
    dict for {bid es} $by {
        ::drafts_h::event $::_client $::acc $::NODE_V $bid [oc_bucket $o $bid $es]
    }
    update
}

# 1.3.10's <chats/> as device $o published it, stamped $ts, each of $chats
# {jid enabled mode} ("" enabled for none).
proc oc_old_list {o ts chats} {
    set xml [::tacky::core::xml::write [j chats -ns $::NS_OC {
        foreach c $chats {
            lassign $c jid en mode
            if {$en eq ""} { j chat -jid $jid -mode $mode } else { j chat -jid $jid -enabled $en -mode $mode }
        }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_OC current $ts $xml
}

# How many reads of the old node this client sent, and publishes to it.
proc oc_old_reads {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_OC} { incr n }
    }
    return $n
}
proc oc_old_publishes {} {
    if {[info commands ::drafts_srv] eq ""} { return 0 }
    llength [lsearch -all -index 1 -exact [::drafts_srv publishes] $::NS_OC]
}

proc oc_on_wire {text} {
    foreach st [$::_client conn get_written] {
        if {[string first $text [::tacky::core::xml::write $st]] >= 0} { return 1 }
    }
    return 0
}

proc oc_choice {jid} {
    list [$::_client setting get -key omemo.enabled.$jid] [$::_client omemo mode -jid $jid]
}

proc oc_logged {pattern} { llength [lsearch -all -glob $::oc_log $pattern] }

proc oc_features {} {
    $::_client conn feed [j iq -type get -from $::acc/phone -to $::acc/laptop -id d1 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    xsearch [lindex [$::_client conn get_written] end] query feature -gather @var
}

# The other own device, 777, its seal key published.
proc oc_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

# The other own device trusted here by the user: the verified tier is read
# only from a device of ours the user verified, never from one
# that blind trust alone would encrypt to.
proc oc_verify_other {} {
    $::_client omemo SetTrust -jid $::acc -device 777 -state trusted
}

# This device as one that has not moved yet: the old list declared again
# (what a 1.3.10 install upgraded to this version has at its start), held
# before ($held 1) or not.
proc oc_not_moved {held} {
    $::_client setting set -key sync_moved:omemo-chats -value ""
    set [$::_client.omemo.migrate info vars HeldBefore] [dict create omemo-chats $held]
    $::_client.omemo.migrate DeclareOld omemo-chats
}

# -- this device's choices ----------------------------------------------------

test omemo-chatsync-a-choice-is-an-entry-of-the-verified-tier {a switch or a mode set is an entry of the verified tier, sealed to this device and a trusted own device and signed, never in clear; a chat back to the default is a tombstone; nothing goes to the old node} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        $::_client conn clear
        $::_client omemo set_enabled -jid secret-friend@hidden.example -value 0
        $::_client omemo set_mode -jid bob@example.com -mode modern
        $::_client omemo set_mode -jid cy@example.com -mode legacy
        oc_settle
        set out [list [oc_on_node $other secret-friend@hidden.example] [oc_on_node $other bob@example.com] \
            [oc_entry cy@example.com] [oc_on_wire secret-friend]]
        $::_client omemo set_mode -jid cy@example.com -mode auto
        oc_settle
        lappend out [oc_entry cy@example.com] [oc_on_node $other cy@example.com] [oc_old_publishes]
    } -result {{{"enabled":false,"mode":"auto"}} {{"mode":"modern"}} {{"mode":"legacy"}} 0 deleted deleted 0}

test omemo-chatsync-a-full-store-leaves-the-choice-here {a choice the store cannot take (TACKY SYNC FULL) is kept here and said, and the switch is not refused} \
    {*}$oc_env -body {
        ::drafts_h::up $::_client $acc laptop
        # The chat's bucket filled up to the last few bytes.
        set bid [::tacky_sync::BidOf tacky omemo-chat/alice@example.com]
        set i 0
        foreach size {16000 1000 100 10 1} {
            while 1 {
                while {[::tacky_sync::BidOf tacky filler/$i] ne $bid} { incr i }
                if {[catch {[oc_tier] own_set filler/$i [string repeat z $size]}]} break
                incr i
            }
        }
        set r [$::_client omemo set_enabled -jid alice@example.com -value 1]
        list $r [oc_choice alice@example.com] [oc_entry alice@example.com] \
            [oc_logged "OMEMO: the choice for alice@example.com stays on this device, not synced: *"]
    } -result {1 {1 auto} {} 1}

# -- another device's choices -------------------------------------------------

test omemo-chatsync-another-device-s-entry-is-applied-and-told {an entry another own device the user trusts wrote is applied here and told to the hosts as a switch would be; its tombstone takes the chat back to the default} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        $::_client omemo set_enabled -jid gone@example.com -value 0
        oc_settle
        set ::oc_events {}
        set ts [expr {[clock microseconds] + 5000000}]
        oc_store_event $other [list [list alice@example.com {{"enabled":false,"mode":"legacy"}} $ts] \
            [list bob@example.com {{"mode":"modern"}} $ts] [list gone@example.com "" $ts 1]]
        list [oc_choice alice@example.com] [oc_choice bob@example.com] [oc_choice gone@example.com] \
            [lsort -unique $::oc_events]
    } -result {{0 legacy} {{} modern} {{} auto} {{<ChatState> alice@example.com} {<ChatState> bob@example.com} {<ChatState> gone@example.com} {<Enabled> alice@example.com} {<Enabled> bob@example.com} {<Enabled> gone@example.com}}}

test omemo-chatsync-two-devices-changing-different-chats-both-keep-theirs {a choice made here and another device's choice for another chat, made at the same time, are both kept: the old list's newer-replaces-all would have lost one} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        $::_client omemo set_enabled -jid alice@example.com -value 1
        set ts [expr {[oc_entry_ts alice@example.com] + 1}]
        oc_store_event $other [list [list bob@example.com {{"enabled":false,"mode":"auto"}} $ts]]
        oc_settle
        list [oc_choice alice@example.com] [oc_choice bob@example.com] \
            [oc_on_node $other alice@example.com] [oc_entry bob@example.com]
    } -result {{1 auto} {0 auto} {{"enabled":true,"mode":"auto"}} {{"enabled":false,"mode":"auto"}}}

test omemo-chatsync-an-older-entry-changes-nothing {another device's entry older than the choice here (an old "off" replayed) changes nothing} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        $::_client omemo set_enabled -jid alice@example.com -value 1
        set ts [oc_entry_ts alice@example.com]
        set ::oc_events {}
        oc_store_event $other [list [list alice@example.com {{"enabled":false,"mode":"auto"}} [expr {$ts - 1}]]]
        list [oc_choice alice@example.com] $::oc_events
    } -result {{1 auto} {}}

test omemo-chatsync-an-entry-from-an-own-device-not-trusted-is-not-applied {an entry signed by an own device that blind trust alone takes (one the server may have added to our list) is not applied; once the user trusts that device it is} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo set_enabled -jid alice@example.com -value 1
        set ::oc_events {}
        set ts [expr {[clock microseconds] + 5000000}]
        set bid [::tacky_sync::BidOf tacky omemo-chat/alice@example.com]
        set item [oc_bucket $other $bid [list [list alice@example.com {{"enabled":false,"mode":"legacy"}} $ts]]]
        ::drafts_h::event $::_client $acc $NODE_V $bid $item
        update
        set ignored [list [oc_choice alice@example.com] $::oc_events]
        # Once trusted, the device's next publish is taken.
        oc_verify_other
        ::drafts_h::event $::_client $acc $NODE_V $bid $item
        oc_settle
        list $ignored [oc_choice alice@example.com]
    } -result {{{1 auto} {}} {0 legacy}}

test omemo-chatsync-junk-entries-are-left-out {from another device: an entry whose jid is no chat's bare JID, whose enabled is no boolean, whose mode is none or whose value is no JSON object is left out} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        set ts [expr {[clock microseconds] + 5000000}]
        oc_store_event $other [list \
            [list alice@example.com {{"enabled":false,"mode":"legacy"}} $ts] \
            [list room@muc.example.com?join {{"enabled":false,"mode":"auto"}} $ts] \
            [list https://ns.another.im/tags/0 {{"enabled":false,"mode":"auto"}} $ts] \
            [list bob@example.com {{"enabled":"maybe","mode":"auto"}} $ts] \
            [list cy@example.com {{"mode":"fancy"}} $ts] \
            [list dee@example.com {not json} $ts] \
            [list eve@example.com {["mode"]} $ts]]
        lindex [$::_client.omemo.migrate chatsSnapshot] 1
    } -result {{jid alice@example.com enabled 0 mode legacy}}

# -- the move of 1.3.10's list ---------------------------------------------------

test omemo-chatsync-the-old-node-is-read-once-under-its-old-rules {a device not moved reads the old node once at the tier's first read, under the old signer rule (a list by an own device not trusted is not applied), and the newer list is applied here and lands in the store at its stamp; nothing goes up to the old node, caps carry no +notify for it, and a later session does not read it} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        oc_settle
        set ts [expr {[clock microseconds] - 60000000}]
        ::drafts_srv put $acc $NS_OC current [oc_old_list $other $ts {{alice@example.com 0 legacy}}]
        oc_not_moved 1
        $::_client conn clear
        $::_client conn fire_ready 0
        oc_settle
        set untrusted [list [oc_old_reads] [oc_choice alice@example.com] [$::_client sync moved omemo-chats]]
        oc_verify_other
        oc_not_moved 1
        $::_client conn clear
        $::_client conn fire_ready 0
        oc_settle
        set read [list [oc_old_reads] [oc_choice alice@example.com] [oc_entry alice@example.com] \
            [expr {[oc_entry_ts alice@example.com] == $ts}] [$::_client sync moved omemo-chats] \
            [$::_client sync was_moved verified omemo-chats]]
        $::_client omemo set_mode -jid alice@example.com -mode modern
        $::_client conn clear
        $::_client conn fire_ready 0
        oc_settle
        list $untrusted $read [oc_old_reads] [oc_old_publishes] [expr {"$NS_OC+notify" in [oc_features]}]
    } -result {{1 {{} auto} 1} {1 {0 legacy} {{"enabled":false,"mode":"legacy"}} 1 1 1} 0 0 0}

# The device's mark, the store's moved/omemo-chats, the stale choice's
# entry and whether the old node is still there.
proc oc_moved {} {
    list [$::_client sync moved omemo-chats] [$::_client sync was_moved verified omemo-chats] \
        [oc_entry bob@example.com] [::drafts_srv has $::acc $::NS_OC]
}

test omemo-chatsync-a-failed-read-of-the-old-node-moves-nothing {a read of the old node that fails (refused, or failed with the stream mid-read) moves nothing: the stale choice here stays out of the store, nothing marked, no moved/omemo-chats, the node not deleted; the next session reads it again and its newer list wins} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        oc_settle
        set ts [expr {[clock microseconds] - 60000000}]
        $::_client setting set -key omemo.mode.bob@example.com -value legacy
        $::_client setting set -key omemo.chats_ts -value [expr {$ts - 10}]
        $::_client setting set -key sync_old_deleted:omemo-chats -value ""
        [oc_tier] own_delete moved/omemo-chats
        ::drafts_srv put $acc $NS_OC current [oc_old_list $other $ts {{alice@example.com 0 legacy}}]
        oc_not_moved 1
        ::drafts_srv refuse_read $NS_OC internal-server-error
        $::_client conn clear
        $::_client conn fire_ready 0
        oc_settle
        set out [list [oc_old_reads] {*}[oc_moved]]
        ::drafts_srv accept $NS_OC
        ::drafts_srv mute $NS_OC
        $::_client conn clear
        $::_client conn fire_ready 0
        oc_settle
        $::_client iq failAll "the stream is gone"
        oc_settle
        lappend out [oc_old_reads] {*}[oc_moved]
        ::drafts_srv unmute $NS_OC
        $::_client conn clear
        $::_client conn fire_ready 0
        oc_settle
        lappend out [oc_old_reads] {*}[oc_moved] [oc_choice alice@example.com] [oc_choice bob@example.com]
    } -result {1 0 0 {} 1 1 0 0 {} 1 1 1 1 {} 0 {0 legacy} {{} auto}}

test omemo-chatsync-the-move-puts-the-list-here-at-its-stamp-and-a-newer-entry-wins {the move puts each choice held here at the old list's stamp, puts only; an entry the store holds newer for a chat wins over the old list and is applied here; one the store holds older is overwritten} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        oc_settle
        # What 1.3.10 kept here: two choices under the list's stamp.
        set ts [expr {[clock microseconds] - 60000000}]
        $::_client setting set -key omemo.enabled.alice@example.com -value 1
        $::_client setting set -key omemo.mode.bob@example.com -value legacy
        $::_client setting set -key omemo.chats_ts -value $ts
        oc_not_moved 1
        # Another device moved already: bob's newer, alice's older.
        oc_store_event $other [list [list bob@example.com {{"mode":"modern"}} [expr {$ts + 10}]] \
            [list alice@example.com {{"enabled":false,"mode":"auto"}} [expr {$ts - 10}]]]
        $::_client conn fire_ready 0
        oc_settle
        list [oc_choice alice@example.com] [oc_choice bob@example.com] \
            [expr {[oc_entry_ts alice@example.com] == $ts}] [oc_on_node $other alice@example.com] \
            [oc_entry bob@example.com] [$::_client sync moved omemo-chats]
    } -result {{1 auto} {{} modern} 1 {{"enabled":true,"mode":"auto"}} {{"mode":"modern"}} 1}

test omemo-chatsync-a-fresh-device-on-a-moved-account-does-not-read-the-old-node {a device that held no list, whose tier holds moved/omemo-chats, moves without reading the old node: that node is stale} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        oc_verify_other
        oc_settle
        ::drafts_srv put $acc $NS_OC current \
            [oc_old_list $other [expr {[clock microseconds] + 60000000}] {{alice@example.com 0 legacy}}]
        oc_not_moved 0
        $::_client conn clear
        $::_client conn fire_ready 0
        oc_settle
        list [$::_client sync was_moved verified omemo-chats] [oc_old_reads] [oc_choice alice@example.com] \
            [$::_client sync moved omemo-chats]
    } -result {1 0 {{} auto} 1}

test omemo-chatsync-without-an-identity-the-list-here-moves-alone {with no OMEMO identity (the store local) a list held here moves into the store without the old node; a device holding none waits for the identity} \
    {*}$oc_env -body {
        $::_client setting set -key omemo.enabled.alice@example.com -value 0
        $::_client setting set -key omemo.chats_ts -value 1000
        set [$::_client.omemo.migrate info vars HeldBefore] [dict create omemo-chats 1]
        $::_client bus publish sync:<Settled> -tier verified -state local
        set held [list [oc_entry alice@example.com] [$::_client sync moved omemo-chats] [oc_old_reads]]
        $::_client setting set -key sync_moved:omemo-chats -value ""
        set [$::_client.omemo.migrate info vars HeldBefore] [dict create omemo-chats 0]
        $::_client bus publish sync:<Settled> -tier verified -state local
        list $held [$::_client sync moved omemo-chats]
    } -result {{{{"enabled":false,"mode":"auto"}} 1 0} 0}

test omemo-chatsync-a-far-stamp-kept-heals-and-a-real-old-list-wins {choices kept under a list stamp in the year 10000 (a store a far sync entry shifted on 1.4.0-rc4): the stamp is lowered (to 1, saved), so the old node's real list of a minute ago is applied at the move} \
    {*}$oc_env -body {
        set other [oc_other]
        ::drafts_h::up $::_client $acc laptop
        oc_settle
        oc_verify_other
        set ts [expr {[clock microseconds] - 60000000}]
        ::drafts_srv put $acc $NS_OC current [oc_old_list $other $ts {{alice@example.com 0 legacy}}]
        $::_client setting set -key omemo.chats_ts -value 253402300800000000
        oc_not_moved 1
        $::_client conn fire_ready 0
        oc_settle
        list [expr {[$::_client setting get -key omemo.chats_ts] == $ts}] [oc_choice alice@example.com]
    } -result {1 {0 legacy}}

cleanupTests
