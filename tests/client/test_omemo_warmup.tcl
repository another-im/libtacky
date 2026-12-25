# What a sign-in asks for and when (omemo.tcl WarmBundles, sync.tcl
# SignersIn, pte_seal.tcl CheckRecipients): the bundles nothing waits for go
# after the account's catch-up, our own :2 ones as one request, while a send
# and the sync store ask for the keys they need by themselves.
#
# juliet@capulet.lit is the account under test, romeo@montague.lit a peer
# (test_omemo.tcl); the sync store's cases run over a whole client
# (drafts_harness.tcl).
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

namespace eval ::test::warm {
    variable JBARE juliet@capulet.lit
    variable ROMEO romeo@montague.lit
}

set common [list -setup {
    set ::xmpp::client::omemo::WARM_HOLD_MS 10000
    omemo_fake_server create srv
    omemo_test_client create c -jid juliet@capulet.lit/balcony
    set ::warm_peers {}
} -cleanup {
    set ::xmpp::client::omemo::WARM_HOLD_MS 0
    foreach h $::warm_peers { catch {$h destroy} }
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::warm_peers
    tacky::clock thaw -drop
}]

proc ::test::warm::settle {} {
    variable JBARE
    for {set i 0} {$i < 40} {incr i} {
        update
        if {[srv answer c $JBARE] == 0} {
            update
            if {[srv answer c $JBARE] == 0} return
        }
    }
}

# $jid with the devices $devs, on both lists, each with both bundles but those
# of {profile device} in $without.
proc ::test::warm::devices {jid devs {without {}}} {
    foreach dev $devs {
        set h [omemo_peer $jid $dev]
        lappend ::warm_peers $h
        foreach p {legacy v2} {
            if {[list $p $dev] in $without} continue
            srv put $jid [::xmpp::client::omemo::bundlesNode $p $dev] [expr {$p eq "v2" ? $dev : "current"}] \
                [::xmpp::client::omemo::bundleToNode [$h bundle $p]]
        }
    }
    foreach p {legacy v2} {
        srv put $jid [::xmpp::client::omemo::devicesNode $p] current \
            [::xmpp::client::omemo::deviceListToNode $p $devs]
    }
}

# The bundle requests written, less those for this device's own: {PROFILE ID}
# for one device's, {node MAX} for our :2 node's newest.
proc ::test::warm::asked {} {
    set own [c omemo device_id]
    set out {}
    foreach s [c written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "get"} continue
        set node [xsearch $s pubsub items -get @node]
        set prefix [::xmpp::client::omemo::bundlesNode legacy ""]
        if {[string match $prefix* $node]} {
            set dev [string range $node [string length $prefix] end]
            if {$dev ne $own} { lappend out [list legacy $dev] }
        } elseif {$node eq [::xmpp::client::omemo::bundlesNode v2]} {
            set dev [xsearch $s pubsub items item -get @id]
            if {$dev eq ""} {
                lappend out [list node [xsearch $s pubsub items -get @max_items]]
            } elseif {$dev ne $own} {
                lappend out [list v2 $dev]
            }
        }
    }
    lsort $out
}

proc ::test::warm::signIn {} {
    c bus publish message:<CatchupStarted> -jid ""
    c ready
    settle
}

test omemo-warmup-waits-for-the-catch-up {the bundles of our own devices and of a contact's are not asked for while the account's catch-up runs; at its end they are, our :2 ones with one request for twice as many as our list names} \
    {*}$common -body {
        ::test::warm::devices $::test::warm::JBARE {801 802 803 804}
        ::test::warm::devices $::test::warm::ROMEO {901}
        ::test::warm::signIn
        foreach p {legacy v2} { c omemo FetchDevicelist $::test::warm::ROMEO $p }
        ::test::warm::settle
        set during [::test::warm::asked]
        c bus publish message:<CatchupDone> -jid romeo@montague.lit -count 1
        ::test::warm::settle
        lappend during [::test::warm::asked]
        c bus publish message:<CatchupDone> -jid "" -count 1
        ::test::warm::settle
        list $during [::test::warm::asked] [llength [lsearch -all -inline -not -exact \
            [lmap r [c omemo trust_list -jid $::test::warm::JBARE] {dict get $r fingerprint}] ""]]
    } -result {{{}} {{legacy 801} {legacy 802} {legacy 803} {legacy 804} {node 10} {v2 901}} 5}

test omemo-warmup-one-trust-list-for-the-node {the four keys our :2 node brings are told in one <TrustList> of ours, not one each} \
    {*}$common -body {
        ::test::warm::devices $::test::warm::JBARE {801 802 803 804}
        ::test::warm::signIn
        srv mute [::xmpp::client::omemo::bundlesNode v2]
        c clear
        c bus publish message:<CatchupDone> -jid "" -count 0
        foreach dev {801 802 803 804} { srv mute [::xmpp::client::omemo::bundlesNode legacy $dev] }
        srv unmute [::xmpp::client::omemo::bundlesNode v2]
        ::test::warm::settle
        llength [c events <TrustList>]
    } -result 1

test omemo-warmup-a-bundle-the-node-lacks-is-asked-by-itself {a device of ours with no :2 bundle in the node's answer is asked for by itself, and its :2 bundle alone counts as gone; so are all of them when the node's read is refused} \
    {*}$common -body {
        ::test::warm::devices $::test::warm::JBARE {801 802 803 804} {{v2 803}}
        ::test::warm::signIn
        c bus publish message:<CatchupDone> -jid "" -count 0
        ::test::warm::settle
        set one [lsearch -all -inline -index 0 -exact [::test::warm::asked] v2]
        c destroy
        srv destroy
        omemo_fake_server create srv
        ::test::warm::devices $::test::warm::JBARE {801 802 803 804}
        omemo_test_client create c -jid juliet@capulet.lit/balcony
        ::test::warm::signIn
        srv fail_read [::xmpp::client::omemo::bundlesNode v2] internal-server-error
        c bus publish message:<CatchupDone> -jid "" -count 0
        ::test::warm::settle
        list $one [lsearch -all -inline -index 0 -exact [::test::warm::asked] v2]
    } -result {{{v2 803}} {{v2 801} {v2 802} {v2 803} {v2 804}}}

test omemo-warmup-a-lost-node-answer {the node's read never answered: its deadline over, each bundle is asked for by itself} \
    {*}$common -body {
        ::test::warm::devices $::test::warm::JBARE {801 802 803}
        ::test::warm::signIn
        tacky::clock freeze
        srv mute [::xmpp::client::omemo::bundlesNode v2]
        c bus publish message:<CatchupDone> -jid "" -count 0
        ::test::warm::settle
        srv unmute [::xmpp::client::omemo::bundlesNode v2]
        set before [lsearch -all -inline -not -index 0 -exact [::test::warm::asked] legacy]
        tacky::clock advance $::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS
        ::test::warm::settle
        list $before [lsearch -all -inline -not -index 0 -exact [::test::warm::asked] legacy]
    } -result {{{node 8}} {{node 8} {v2 801} {v2 802} {v2 803}}}

test omemo-warmup-a-long-catch-up-is-not-waited-out {a catch-up longer than WARM_HOLD_MS: the bundles are asked for then, and its end asks for none again} \
    {*}$common -body {
        tacky::clock freeze
        ::test::warm::devices $::test::warm::JBARE {801 802 803}
        ::test::warm::signIn
        tacky::clock advance 9000
        ::test::warm::settle
        set before [llength [::test::warm::asked]]
        tacky::clock advance 1000
        ::test::warm::settle
        set at [llength [::test::warm::asked]]
        c bus publish message:<CatchupDone> -jid "" -count 0
        ::test::warm::settle
        list $before $at [llength [::test::warm::asked]]
    } -result {0 4 4}

test omemo-warmup-a-send-in-the-catch-up-reaches-every-device {a message sent while the warm-ups wait asks for the bundles it needs, waits for them, and goes to every device of the peer's and of ours} \
    {*}$common -body {
        ::test::warm::devices $::test::warm::JBARE {801 802 803 804}
        ::test::warm::devices $::test::warm::ROMEO {901 902}
        ::test::warm::signIn
        c bus subscribe warmtest omemo:<SelfReady> {apply {{args} {incr ::warm_woken}}}
        set ::warm_woken 0
        set first [catch {c omemo encrypt $::test::warm::ROMEO "o speak again"} - opts]
        lappend first [lindex [dict get $opts -errorcode] 0]
        ::test::warm::settle
        catch {c omemo encrypt $::test::warm::ROMEO "o speak again"}
        ::test::warm::settle
        set enc [c omemo encrypt $::test::warm::ROMEO "o speak again"]
        set rids [lsort [lsearch -all -inline -not -exact [xsearch $enc header key -gather @rid] [c omemo device_id]]]
        # None asked for under :2, which this send (0.3's) had no use for.
        list $first $rids [lsearch -all -inline -not -index 0 -exact [::test::warm::asked] legacy] [expr {$::warm_woken > 0}]
    } -result {{1 TACKY_OMEMO_NOT_READY} {801 802 803 804 901 902} {} 1}

test omemo-warmup-waits-out-a-drop {a catch-up a drop settles asks for nothing on the dead stream; the resumed one brings the bundles} \
    {*}$common -body {
        ::test::warm::devices $::test::warm::JBARE {801 802 803}
        oo::objdefine c {method conn {args} { return $::warm_state }}
        set ::warm_state connected
        ::test::warm::signIn
        set ::warm_state interrupted
        c bus publish message:<CatchupDone> -jid "" -count 0
        ::test::warm::settle
        set down [::test::warm::asked]
        set ::warm_state connected
        c resumed
        ::test::warm::settle
        list $down [llength [::test::warm::asked]]
    } -result {{} 4}

test omemo-warmup-a-bound-device-is-asked-once {the OMEMO key of a contact's device that something of its is bound to (a Megolm device's binding) waits for the catch-up, is asked for under one version, the other only when that has none, and whoever wanted several hears once for those that came together; a device the user refused is asked for at once} \
    {*}$common -body {
        ::test::warm::devices $::test::warm::ROMEO {901 902 903 904} {{v2 903}}
        ::test::warm::signIn
        foreach p {legacy v2} { c omemo FetchDevicelist $::test::warm::ROMEO $p }
        ::test::warm::settle
        c omemo SetTrust -jid $::test::warm::ROMEO -device 904 -state untrusted
        ::test::warm::settle
        set refused [::test::warm::asked]
        c clear
        set ::warm_heard 0
        foreach dev {901 902 903} { c omemo VoiceVouch $::test::warm::ROMEO $dev "" "" {incr ::warm_heard} }
        ::test::warm::settle
        set during [::test::warm::asked]
        c bus publish message:<CatchupDone> -jid "" -count 0
        ::test::warm::settle
        list $refused $during [::test::warm::asked] $::warm_heard
    } -result {{{legacy 904} {v2 904}} {} {{legacy 903} {v2 901} {v2 902} {v2 903}} 2}

# ---- the sync store and the seal --------------------------------------------

set acc user@example.com
set warm_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::warm_saved [list $::tacky_sync::PUBLISH_MS $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    set ::xmpp::client::omemo::WARM_HOLD_MS 10000
    foreach t {mute chatpin unread folders channels sender omemo-chat omemo-trust
               matrix-verified matrix-secrets} {
        $::_client setting set -key sync_moved:$t -value 1
    }
} -extra-cleanup {
    lassign $::warm_saved ::tacky_sync::PUBLISH_MS ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    set ::xmpp::client::omemo::WARM_HOLD_MS 0
    ::drafts_h::cleanup
    unset -nocomplain ::warm_saved
}]

# The reads of the open tier's node: a list of the item ids asked for each.
proc ::test::warm::reads {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq "https://ns.another.im/sync/0"} {
            lappend out [lsort [xsearch $st pubsub items item -gather @id]]
        }
    }
    return $out
}

# The open tier as device $o wrote it: $keys, each `1`, its head saying each
# bucket is $size long. The bucket ids.
proc ::test::warm::store {o {keys one} {size 200}} {
    set node https://ns.another.im/sync/0
    set now [clock microseconds]
    set dev [dict get $o dev]
    set in {}
    foreach k $keys { dict lappend in [::tacky_sync::BidOf shared $k] $k }
    set lines {}
    dict for {bid ks} $in {
        set xml [::tacky::core::xml::write [j bucket -ns $node -id $bid {
            foreach k $ks { j e -space shared -k $k -ts $now -dev $dev -body 1 }
        }]]
        dict set lines $bid [::tacky_sync::Sha $xml]
        ::drafts_srv put $::acc $node $bid [::drafts_h::pteFromOther $::_client $o $node $bid $now $xml]
    }
    set head [::tacky::core::xml::write [j head -ns $node -buckets 64 {
        dict for {bid sha} $lines { j b -id $bid -ts $now -dev $dev -sha $sha -size $size }
    }]]
    ::drafts_srv put $::acc $node head [::drafts_h::pteFromOther $::_client $o $node head $now $head]
    return [dict keys $in]
}

test sync-waits-for-the-key-of-what-it-read {the store's head signed by a device of ours whose key is not in yet: that bundle is asked for, during the catch-up too, and the head read once it is here; not the whole node, twice} \
    {*}$warm_env -body {
        ::drafts_h::up $::_client $::acc laptop
        # Three more devices since; one wrote to the store, sealed to us too.
        set others [lmap dev {777 778 779} { ::drafts_h::other $::acc $dev }]
        foreach o $others { ::drafts_h::publishKey $::acc $o }
        set bid [::test::warm::store [lindex $others 1]]
        $::_client conn clear
        $::_client conn fire_ready 0
        ::drafts_h::settle $::acc
        list [expr {[::test::warm::reads] eq [list head $bid]}] \
            [dict get [$::_client sync get -ns shared -key one] value]
    } -result {1 1}

test sync-a-whole-store-is-one-request {a device that has none of a store's twenty-odd buckets reads the node in one request; a store too large for one answer, or whose one answer never came, eight buckets at a time} \
    {*}$warm_env -body {
        ::drafts_h::up $::_client $::acc laptop
        set o [::drafts_h::other $::acc 777]
        ::drafts_h::publishKey $::acc $o
        for {set i 0} {$i < 30} {incr i} { lappend keys k$i }
        set n [llength [::test::warm::store $o $keys 40000]]
        set out {}
        foreach size {40000 200} {
            ::test::warm::store $o $keys $size
            $::_client conn clear
            $::_client conn fire_ready 0
            ::drafts_h::settle $::acc
            lappend out [lmap r [::test::warm::reads] { expr {$r eq "" ? "all" : [llength $r]} }]
            lappend out [llength [dict get [$::_client sync list -ns shared] entries]]
        }
        # Again, the read's first answer lost: the second try is by eight.
        ::test::warm::store $o $keys 200
        $::_client conn clear
        tacky::clock freeze
        ::drafts_srv mute https://ns.another.im/sync/0
        $::_client conn fire_ready 0
        ::drafts_h::settle $::acc
        ::drafts_srv unmute https://ns.another.im/sync/0
        $::_client conn clear
        tacky::clock advance $::tacky_sync::READ_WAIT_MS
        ::drafts_h::settle $::acc
        tacky::clock thaw -drop
        lappend out [tcl::mathfunc::max {*}[lmap r [::test::warm::reads] { llength $r }]]
        list [expr {[tcl::mathop::+ {*}[lrange [lindex $out 0] 1 end]] == $n}] \
            [tcl::mathfunc::max {*}[lindex $out 0]] {*}[lrange $out 1 end]
    } -result {1 8 30 {1 all} 30 8}

test pte-reseal-one-pass-when-all-our-keys-are-in {devices of ours whose keys come after the catch-up: the account's sealed nodes are read for a pass once, when all of them are in, and an item is then sealed to each} \
    {*}$warm_env -body {
        ::drafts_h::up $::_client $::acc laptop
        set node urn:test:list:0
        $::_client pte_seal resealable $node 1
        set others [lmap dev {777 778 779} { ::drafts_h::other $::acc $dev }]
        foreach o $others { ::drafts_h::publishKey $::acc $o }
        set ts [clock microseconds]
        set me [::drafts_h::self $::_client]
        ::drafts_srv put $::acc $node current [$::_client pte_seal sealFor lists $node current $ts <l/>]
        $::_client conn clear
        $::_client conn fire_ready 0
        ::drafts_h::settle $::acc
        set reads {llength [lsearch -all -exact [lmap st [$::_client conn get_written] {
            xsearch $st pubsub items -get @node
        }] $node]}
        set during [eval $reads]
        $::_client bus publish message:<CatchupDone> -jid "" -count 0
        for {set i 0} {$i < 5} {incr i} { after 5; update; ::drafts_h::settle $::acc }
        set rids [::drafts_h::rids [::drafts_srv item $::acc $node current]]
        list $during [eval $reads] [lsort [lsearch -all -inline -not -exact $rids [dict get $me dev]]]
    } -result {0 1 {777 778 779}}

cleanupTests
