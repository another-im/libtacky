# Tests for the account's privacy choices (privacy.tcl, issue #88): the
# rows of "Unknown users" and "What the people you talk to see" are each
# account's (setting set -acc A), read by the gates before the
# installation's, and synced to the account's devices as libtacky's
# entries privacy/<key> of the sync store's verified tier
# (docs/protocol/sync-0.md section 7.4): the first read after the update
# takes the more private value; a verified device's change is applied and
# told once with its device, an unverified one's never; privacy_local keeps
# a device's own values and, turned off, takes the account's without
# putting any; setting privacy_status names the devices that follow.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NODE_V https://ns.another.im/sync/0#verified
set NS_SYNC https://ns.another.im/sync/0

set pv_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::pv_changed {}
    set ::pv_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    tacky listen setting <Changed> {apply {{ev} {
        if {![dict exists $ev -acc]} return
        set e [list [dict get $ev -key] [dict get $ev -value]]
        if {[dict exists $ev -synced]} { lappend e synced [dict get $ev -synced] dev [dict get $ev -dev] }
        lappend ::pv_changed $e
    }}}
} -extra-cleanup {
    lassign $::pv_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::pv_changed ::pv_saved
}]

proc pv_up {} { ::drafts_h::up $::_client $::acc laptop }
proc pv_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}
proc pv_tier {} { $::_client sync tier verified }
proc pv_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}
# The store's value of privacy/$key here, "-" for none, "del" for a tombstone.
proc pv_entry {key} {
    set e [[pv_tier] own_get privacy/$key]
    if {$e eq ""} { return - }
    if {[dict get $e del]} { return del }
    dict get $e value
}
proc pv_own {key} { $::_client setting get -key $key }
# The account's other device $o puts privacy/$key = $value, a tombstone
# (unset) when $del (a PEP event of its bucket of the verified tier, stamped
# after everything here).
proc pv_from {o key value {del 0}} {
    set bid [::tacky_sync::BidOf tacky privacy/$key]
    set ts [expr {[tacky::clock microseconds] + 10}]
    set entries {}
    # The bucket as that device holds it: what this device put there too.
    foreach {k e} [[pv_tier] own_list "" -deleted 1] {
        if {[::tacky_sync::BidOf tacky $k] ne $bid || $k eq "privacy/$key"} continue
        lappend entries [list tacky $k [dict get $e value] [dict get $e ts] [dict get $e dev] [dict get $e del]]
    }
    lappend entries [list tacky privacy/$key $value $ts [dict get $o dev] $del]
    set xml [::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
        foreach e [lsort -index 1 $entries] {
            lassign $e ns k v t d del
            if {$del} {
                j e -space $ns -k $k -ts $t -dev $d -del 1
            } else {
                j e -space $ns -k $k -ts $t -dev $d -body $v
            }
        }
    }]]
    ::drafts_h::event $::_client $::acc $::NODE_V $bid \
        [::drafts_h::pteFromOther $::_client $o $::NODE_V $bid [expr {$ts + 1}] $xml]
    pv_settle
}

# Up with the verified tier's read failing (the first read after the update
# not done), the other device $o verified: what it puts waits in the store.
proc pv_up_unjoined {} {
    set o [pv_other]
    oo::objdefine [pv_tier] method failed {} { return 1 }
    pv_up
    ::drafts_h::verify $::_client $::acc $o
    pv_settle
    return $o
}
# The next session's read, which no longer fails.
proc pv_join {} {
    catch {oo::objdefine [pv_tier] deletemethod failed}
    $::_client conn fire_ready 0
    pv_settle
}
proc pv_changes {key} {
    lsearch -all -inline -index 0 -exact $::pv_changed $key
}
proc pv_synced {} {
    lmap e $::pv_changed { if {[llength $e] < 6} continue; set e }
}

# -- the gates read the account's value --------------------------------------

test privacy-the-gates-read-the-account-s-own-value-before-the-installation-s {an account's own send_chat_markers, send_chat_states, room_markers_public, messages_from_strangers and calls_from_strangers decide for that account whatever the installation says, and the installation's decides for an account that has none} \
    {*}$pv_env -body {
        tacky setting set -key send_chat_markers -value 1
        tacky setting set -key send_chat_states -value 1
        set before [list [$::_client message MarkersEnabled] [$::_client message ChatStatesEnabled] \
            [$::_client message RoomMarkersAllowed room@conference.example.com]]
        $::_client setting set -key send_chat_markers -value 0
        $::_client setting set -key send_chat_states -value 0
        $::_client setting set -key room_markers_public -value 1
        $::_client setting set -key messages_from_strangers -value 0
        $::_client setting set -key calls_from_strangers -value 1
        list $before [$::_client message MarkersEnabled] [$::_client message ChatStatesEnabled] \
            [$::_client message RoomMarkersAllowed room@conference.example.com] \
            [tacky_privacy_value $::_client messages_from_strangers] \
            [tacky_privacy_value $::_client calls_from_strangers] \
            [tacky setting get -key messages_from_strangers]
    } -result {{1 1 {}} 0 0 1 0 1 1}

test privacy-an-installation-write-sets-every-account-s-value {a host of before 1.4.0 writing a privacy choice without -acc sets each account's own value too, and one that is no privacy choice stays the installation's alone} \
    {*}$pv_env -body {
        $::_client setting set -key send_chat_markers -value 1
        tacky setting set -key send_chat_markers -value 0
        tacky setting set -key otr_enabled -value 0
        set r [list [pv_own send_chat_markers] [pv_own otr_enabled] [$::_client message MarkersEnabled]]
        tacky setting set -key otr_enabled -value ""
        set r
    } -result {0 {} 0}

test privacy-an-installation-write-reaches-an-account-whose-client-is-not-built {a privacy choice written without -acc becomes the own value of a disabled account too, whose client nobody built, so turning it on again keeps no older choice} \
    {*}$pv_env -body {
        tacky account add -acc other@example.com -password pw -enabled 0
        set built [expr {[info commands [$::_client cget -owner].client(other@example.com)] ne ""}]
        tacky setting set -key send_chat_markers -value 0
        list $built [tacky setting get -acc other@example.com -key send_chat_markers]
    } -result {0 0}

test privacy-an-installation-write-of-the-same-value-again-leaves-the-accounts-alone {a host writing the installation's privacy choice again unchanged (as an older host does at every start) does not write the accounts, so a choice another device synced to an account since stands} \
    {*}$pv_env -body {
        tacky setting set -key send_chat_states -value 1
        $::_client setting set -key send_chat_states -value 0
        tacky setting set -key send_chat_states -value 1
        set a [pv_own send_chat_states]
        tacky setting set -key send_chat_states -value ""
        list $a [pv_own send_chat_states]
    } -result {0 {}}

test privacy-an-installation-s-choice-of-before-the-update-decides-before-and-after-the-first-read {an installation's messages_from_strangers 1 and send_chat_markers 0 of before the update, the account holding none, decide for the account from its start, before any read of the store, and are the account's own after its first read} \
    {*}$pv_env -body {
        tacky setting set -key send_chat_markers -value 0
        tacky setting set -key messages_from_strangers -value 1
        $::_client setting set -key send_chat_markers -value ""
        $::_client setting set -key messages_from_strangers -value ""
        set before [list [tacky_privacy_value $::_client messages_from_strangers] [$::_client message MarkersEnabled]]
        set o [pv_up_unjoined]
        set during [list [tacky_privacy_value $::_client messages_from_strangers] [$::_client message MarkersEnabled] \
            [$::_client sync moved privacy]]
        pv_join
        list $before $during [pv_own messages_from_strangers] [pv_own send_chat_markers] \
            [tacky_privacy_value $::_client messages_from_strangers] [$::_client message MarkersEnabled] \
            [pv_entry messages_from_strangers] [pv_entry send_chat_markers]
    } -result {{1 0} {1 0 0} 1 0 1 0 1 0}

# -- the first read after the update ------------------------------------------

test privacy-the-first-read-puts-this-device-s-choices-into-an-empty-store {at the verified tier's first read with nothing stored the values chosen on this device (the installation's where the account has none: messages_from_strangers 1 of the fixture, send_chat_states 0) are put into the store and become the account's own, a key nobody chose here is neither put nor written (calls_from_strangers following the chosen messages_from_strangers is put as unset, which leaves no entry in an empty store), and the device is marked joined with its marker} \
    {*}$pv_env -body {
        tacky setting set -key send_chat_states -value 0
        set before [list [pv_entry messages_from_strangers] [$::_client sync moved privacy]]
        pv_up
        pv_settle
        set dev [$::_client omemo device_id]
        list $before \
            [lmap k {messages_from_strangers calls_from_strangers contacts_first send_chat_markers room_markers_public send_chat_states send_idle} {
                list [pv_entry $k] [pv_own $k]
            }] \
            [$::_client sync moved privacy] [dict get [[pv_tier] own_get privacy-device/$dev] value]
    } -result {{- 0} {{1 1} {- {}} {- {}} {- {}} {- {}} {0 0} {- {}}} 1 {{"local":false}}}

test privacy-the-first-read-takes-the-account-s-more-private-value {a device updating after another takes the store's value where it is the more private one, told once with the device that set it, and puts nothing for that key} \
    {*}$pv_env -body {
        set o [pv_up_unjoined]
        pv_from $o messages_from_strangers 0
        pv_from $o contacts_first 1
        set ::pv_changed {}
        pv_join
        list [pv_entry messages_from_strangers] [dict get [[pv_tier] own_get privacy/messages_from_strangers] dev] \
            [pv_own messages_from_strangers] [pv_entry contacts_first] [pv_own contacts_first] \
            [pv_changes messages_from_strangers] [pv_changes contacts_first]
    } -result {0 777 0 1 1 {{messages_from_strangers 0 synced 1 dev 777}} {{contacts_first 1 synced 1 dev 777}}}

test privacy-the-first-read-puts-a-more-private-value-over-the-account-s {a device whose own value is the more private one puts it over the store's, so the first device to update does not make its value the account's by being first} \
    {*}$pv_env -body {
        $::_client setting set -key send_chat_markers -value 0
        $::_client setting set -key contacts_first -value 1
        set o [pv_up_unjoined]
        pv_from $o send_chat_markers 1
        pv_from $o contacts_first 0
        pv_join
        set me [$::_client omemo device_id]
        list [pv_entry send_chat_markers] [expr {[dict get [[pv_tier] own_get privacy/send_chat_markers] dev] == $me}] \
            [pv_own send_chat_markers] [pv_entry contacts_first] [pv_own contacts_first]
    } -result {0 1 0 1 1}

test privacy-calls-from-strangers-unset-ranks-as-the-messages-value-it-follows {at the first read calls_from_strangers unset ranks as the messages_from_strangers value it follows on its side: following this device's 1 it is no more private than the account's explicit 1, which stays (no tombstone put), and it loses to the account's 0} \
    {*}$pv_env -body {
        set o [pv_up_unjoined]
        pv_from $o calls_from_strangers 1
        pv_join
        set a [list [pv_entry calls_from_strangers] [pv_own calls_from_strangers]]
        $::_client setting set -key sync_moved:privacy -value ""
        pv_from $o calls_from_strangers 0
        pv_join
        list $a [pv_entry calls_from_strangers] [pv_own calls_from_strangers]
    } -result {{1 1} 0 0}

test privacy-calls-from-strangers-unset-following-a-chosen-1-keeps-an-explicit-calls-1 {a device that chose messages_from_strangers 1 and left calls unset (its calls gate 1) does not erase the account's explicit calls_from_strangers 1 set beside messages 0 on a verified device: messages 0 wins, calls 1 stays, so strangers may still ring} \
    {*}$pv_env -body {
        set o [pv_up_unjoined]
        set before [tacky_privacy_effective $::_client calls_from_strangers]
        pv_from $o messages_from_strangers 0
        pv_from $o calls_from_strangers 1
        pv_join
        list $before [pv_entry messages_from_strangers] [pv_entry calls_from_strangers] \
            [pv_own calls_from_strangers] [tacky_privacy_effective $::_client calls_from_strangers]
    } -result {1 0 1 1 1}

test privacy-the-store-s-calls-unset-ranks-as-the-store-s-messages-value {the store's unset calls_from_strangers following the store's messages_from_strangers 1 ranks as 1: over this device's explicit calls 1 it is an equal rank, kept without a change told} \
    {*}$pv_env -body {
        $::_client setting set -key calls_from_strangers -value 1
        set o [pv_up_unjoined]
        pv_from $o messages_from_strangers 1
        pv_from $o calls_from_strangers "" 1
        set ::pv_changed {}
        pv_join
        list [pv_entry calls_from_strangers] [tacky_privacy_effective $::_client calls_from_strangers] \
            [pv_synced]
    } -result {del 1 {}}

test privacy-the-first-read-ranks-the-account-s-unset-against-this-device-s-value {at the first read a tombstone in the store is the account's value unset, ranked as the key's default (calls_from_strangers' between 0 and 1): it wins over this device's less private calls_from_strangers 1 and messages_from_strangers 1, which are not put, and loses to its more private contacts_first 1, which is put} \
    {*}$pv_env -body {
        $::_client setting set -key calls_from_strangers -value 1
        $::_client setting set -key messages_from_strangers -value 1
        $::_client setting set -key contacts_first -value 1
        set o [pv_up_unjoined]
        pv_from $o calls_from_strangers "" 1
        pv_from $o messages_from_strangers "" 1
        pv_from $o contacts_first "" 1
        pv_join
        list [pv_entry calls_from_strangers] [pv_own calls_from_strangers] \
            [pv_entry messages_from_strangers] [pv_own messages_from_strangers] \
            [pv_entry contacts_first] [pv_own contacts_first]
    } -result {del {} del {} 1 1}

# The store's privacy/send_chat_markers 0, put by device 777 (trusted here
# without a key compared, which the tier takes as a signer while blind trust
# still lets every other own device read it), sits in a bucket that own
# device 888, not verified here, signed last: at this device's first read
# the bucket is unknown here, unless $verified (777 and 888 verified).
# $markers is this device's account value ("" for none).
proc pv_over_888 {markers {verified 0}} {
    if {$markers ne ""} { $::_client setting set -key send_chat_markers -value $markers }
    set o [pv_other]
    set u [::drafts_h::other $::acc 888]
    ::drafts_h::publishKey $::acc $u
    oo::objdefine [pv_tier] method failed {} { return 1 }
    pv_up
    if {$verified} {
        ::drafts_h::verify $::_client $::acc $o
        ::drafts_h::verify $::_client $::acc $u
    } else {
        $::_client omemo SetTrust -jid $::acc -device 777 -state trusted -blind 1
    }
    pv_settle
    set bid [::tacky_sync::BidOf tacky privacy/send_chat_markers]
    set ts [expr {[tacky::clock microseconds] + 10}]
    set xml [::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
        j e -space tacky -k privacy-device/888 -ts [expr {$ts + 1}] -dev 888 -body {{"local":false}}
        j e -space tacky -k privacy/send_chat_markers -ts $ts -dev 777 -body 0
    }]]
    ::drafts_srv put $::acc $::NODE_V $bid [::drafts_h::pteFromOther $::_client $u $::NODE_V $bid [expr {$ts + 2}] $xml]
    ::drafts_srv put $::acc $::NODE_V head [::drafts_h::pteFromOther $::_client $u $::NODE_V head [expr {$ts + 3}] \
        [::tacky::core::xml::write [j head -ns $::NS_SYNC -buckets 64 {
            j b -id $bid -ts [expr {$ts + 2}] -dev 888 -sha [::tacky_sync::Sha $xml] -size 10
        }]]]
    pv_join
    return $u
}

test privacy-the-first-read-over-an-unverified-device-s-bucket-puts-no-less-private-value {at the first read a key whose bucket an own device not verified here signed last is unknown: this device's chosen send_chat_markers 1 is not put, so the verified devices keep the account's 0, and stays this device's own} \
    {*}$pv_env -body {
        pv_over_888 1
        list [$::_client sync moved privacy] [pv_entry send_chat_markers] [pv_own send_chat_markers] \
            [pv_changes send_chat_markers]
    } -result {1 - 1 {{send_chat_markers 1}}}

test privacy-the-first-read-over-an-unverified-device-s-bucket-with-nothing-chosen-puts-and-takes-nothing {at the first read where nothing was chosen here for send_chat_markers and its bucket is unknown (an own device not verified here signed it last), nothing is put and nothing is taken: the key stays unset here} \
    {*}$pv_env -body {
        pv_over_888 ""
        list [$::_client sync moved privacy] [pv_entry send_chat_markers] [pv_own send_chat_markers] \
            [pv_changes send_chat_markers]
    } -result {1 - {} {}}

test privacy-the-first-read-over-an-unverified-device-s-bucket-puts-the-private-value {at the first read over a bucket an own device not verified here signed last, this device's private value (send_chat_markers 0) is put: it can lower nothing} \
    {*}$pv_env -body {
        pv_over_888 0
        list [$::_client sync moved privacy] [pv_entry send_chat_markers] \
            [expr {[dict get [[pv_tier] own_get privacy/send_chat_markers] dev] == [$::_client omemo device_id]}] \
            [pv_own send_chat_markers]
    } -result {1 0 1 0}

test privacy-the-first-read-over-a-verified-device-s-bucket-takes-the-account-s-value {the same bucket signed last by an own device verified here is read: the account's send_chat_markers 0 wins over this device's 1, which is not put} \
    {*}$pv_env -body {
        pv_over_888 "" 1
        list [$::_client sync moved privacy] [pv_entry send_chat_markers] [pv_own send_chat_markers]
    } -result {1 0 0}

test privacy-the-first-read-waits-while-the-tier-s-read-failed {while the verified tier's read failed nothing is put or taken and the device is not marked joined: its own values stand until a later session reads the tier, which takes the store's send_chat_states 0 and puts no default (send_idle)} \
    {*}$pv_env -body {
        set o [pv_up_unjoined]
        pv_from $o send_chat_states 0
        set during [list [pv_entry send_idle] [pv_own send_chat_states] [$::_client sync moved privacy]]
        pv_join
        list $during [pv_entry send_idle] [pv_own send_chat_states] [$::_client sync moved privacy]
    } -result {{- {} 0} - 0 1}

# -- after the first read --------------------------------------------------------

test privacy-a-verified-device-s-change-is-applied-and-told-once {after the first read a privacy choice another own device the user verified puts is written as the account's here and told once as setting <Changed> with synced and that device} \
    {*}$pv_env -body {
        set o [pv_other]
        pv_up
        ::drafts_h::verify $::_client $acc $o
        pv_settle
        set ::pv_changed {}
        pv_from $o send_chat_markers 0
        list [pv_own send_chat_markers] [$::_client message MarkersEnabled] $::pv_changed
    } -result {0 0 {{send_chat_markers 0 synced 1 dev 777}}}

test privacy-a-synced-unset-means-the-key-s-default-not-this-installation-s-value {once the account joined, a verified device's unset calls_from_strangers is the account's unset (it follows messages_from_strangers) here as on every device, not this installation's 1, so strangers' calls do not ring here alone} \
    {*}$pv_env -body {
        tacky setting set -key calls_from_strangers -value 1
        set o [pv_other]
        pv_up
        ::drafts_h::verify $::_client $acc $o
        pv_settle
        set a [list [pv_own calls_from_strangers] [tacky_privacy_value $::_client calls_from_strangers]]
        pv_from $o calls_from_strangers "" 1
        set r [list $a [pv_own calls_from_strangers] [tacky_privacy_value $::_client calls_from_strangers] \
            [tacky setting get -key calls_from_strangers]]
        tacky setting set -key calls_from_strangers -value ""
        set r
    } -result {{1 1} {} {} 1}

test privacy-an-unverified-device-s-change-is-never-applied {a privacy choice put by an own device trusted blindly but not verified here changes nothing: no read receipts turned on behind the user's back} \
    {*}$pv_env -body {
        set o [pv_other]
        $::_client setting set -key send_chat_markers -value 0
        pv_up
        pv_settle
        set ::pv_changed {}
        pv_from $o send_chat_markers 1
        list [pv_own send_chat_markers] [pv_entry send_chat_markers] $::pv_changed
    } -result {0 0 {}}

test privacy-a-change-here-is-put-into-the-store {after the first read the account's privacy choice written here goes into the store at once, a clear as a tombstone, and a setting that is no privacy choice does not} \
    {*}$pv_env -body {
        pv_up
        pv_settle
        $::_client setting set -key send_chat_states -value 0
        set a [pv_entry send_chat_states]
        $::_client setting set -key calls_from_strangers -value 0
        set b [pv_entry calls_from_strangers]
        $::_client setting set -key calls_from_strangers -value ""
        list $a $b [pv_entry calls_from_strangers] [pv_entry tune_notify]
    } -result {0 0 del -}

test privacy-before-the-first-read-nothing-is-put-or-taken {before the first read (no OMEMO identity yet, the store local) a change here stays the account's on this device and the store's entries wait} \
    {*}$pv_env -body {
        $::_client setting set -key send_chat_states -value 0
        set ts [expr {[tacky::clock microseconds] - 1000}]
        $::_client sync put tacky privacy/send_idle 0 $ts 777
        list [pv_entry send_chat_states] [pv_own send_idle] [$::_client sync moved privacy]
    } -result {- {} 0}

# -- a device that keeps its own rules -------------------------------------------

test privacy-a-local-device-puts-nothing-and-takes-nothing {with privacy_local 1 a change here is not put, another verified device's change is not applied (send_chat_markers, never chosen here, stays unset), and this device's marker says local} \
    {*}$pv_env -body {
        set o [pv_other]
        pv_up
        ::drafts_h::verify $::_client $acc $o
        pv_settle
        $::_client setting set -key privacy_local -value 1
        $::_client setting set -key send_chat_states -value 0
        set ::pv_changed {}
        pv_from $o send_chat_markers 0
        set dev [$::_client omemo device_id]
        list [pv_entry send_chat_states] [pv_own send_chat_markers] [pv_entry send_chat_markers] \
            [dict get [[pv_tier] own_get privacy-device/$dev] value] $::pv_changed
    } -result {- {} 0 {{"local":true}} {}}

test privacy-turned-off-again-a-local-device-takes-the-account-s-values-and-puts-none {back at privacy_local 0 a device takes the account's value of each key the store holds, told once each, and puts none of its own: a device that lived apart does not overwrite the others} \
    {*}$pv_env -body {
        set o [pv_other]
        pv_up
        ::drafts_h::verify $::_client $acc $o
        pv_settle
        pv_from $o send_chat_states 1
        $::_client setting set -key privacy_local -value 1
        $::_client setting set -key send_chat_states -value 0
        $::_client setting set -key messages_from_strangers -value 0
        pv_from $o send_chat_markers 0
        set ::pv_changed {}
        $::_client setting set -key privacy_local -value 0
        list [pv_own send_chat_states] [pv_entry send_chat_states] [pv_own send_chat_markers] \
            [pv_own messages_from_strangers] [pv_entry messages_from_strangers] \
            [pv_changes send_chat_states] [pv_synced]
    } -result {1 1 0 1 1 {{send_chat_states 1 synced 1 dev 777}} {{send_chat_markers 0 synced 1 dev 777} {send_chat_states 1 synced 1 dev 777}}}

# -- the host's view ----------------------------------------------------------------

test privacy-status-names-the-devices-that-follow {setting privacy_status -acc tells whether this device joined and keeps its own, and lists each device's marker; a device of an older build is not among them} \
    {*}$pv_env -body {
        set before [tacky setting privacy_status -acc $acc]
        pv_up
        pv_settle
        $::_client setting set -key privacy_local -value 1
        set after [tacky setting privacy_status -acc $acc]
        set me [$::_client omemo device_id]
        list [dict get $before joined] [dict get $before local] [dict get $before devices] \
            [dict get $after joined] [dict get $after local] \
            [expr {[dict get $after devices] eq [list [dict create dev $me local 1]]}]
    } -result {0 0 {} 1 1 1}

# -- a client with no installation behind it ------------------------------------

set pv_bare [tacky_env -mock conn -own-pep 1 -backend-client {-host example.com -port 5222
        -username user -password pass -resource laptop} -extra-setup {
    set ::pv_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
} -extra-cleanup {
    lassign $::pv_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::pv_saved
}]

test privacy-a-client-with-no-installation-behind-it-joins-nothing {a client built with no backend (a bare fixture) has no value of its own to bring: its first read of the store writes no default into the account, so its gates keep having no rule} \
    {*}$pv_bare -body {
        ::drafts_h::up c $acc laptop
        pv_settle
        list [c sync moved privacy] [c setting get -key messages_from_strangers] \
            [catch {tacky_privacy_value c messages_from_strangers}]
    } -result {0 {} 1}

test privacy-the-store-s-unset-winning-over-the-installation-s-value-is-told {at the first read a verified device's unset (a tombstone) is more private than the installation's 1 of before the update: the account's stored value stays "" but its gate moves from 1 to the default, and the host is told once, as a synced change with that device} \
    {*}$pv_env -body {
        tacky setting set -key messages_from_strangers -value 1
        $::_client setting set -key messages_from_strangers -value ""
        set before [tacky_privacy_value $::_client messages_from_strangers]
        set o [pv_up_unjoined]
        pv_from $o messages_from_strangers "" 1
        set ::pv_changed {}
        pv_join
        list $before [tacky_privacy_value $::_client messages_from_strangers] \
            [pv_own messages_from_strangers] [pv_changes messages_from_strangers]
    } -result {1 {} {} {{messages_from_strangers {} synced 1 dev 777}}}

test privacy-a-device-where-nothing-was-chosen-takes-the-account-s-values {a new device, with no value of the account's and none of the installation's, takes at its first read what the account's verified devices hold, less private than its defaults too, puts nothing over them and is told each as a synced change} \
    {*}$pv_env -body {
        tacky setting set -key messages_from_strangers -value ""
        set o [pv_up_unjoined]
        pv_from $o messages_from_strangers 1
        pv_from $o room_markers_public 1
        pv_from $o send_chat_markers 0
        set ::pv_changed {}
        pv_join
        list [pv_entry messages_from_strangers] [pv_own messages_from_strangers] \
            [pv_entry room_markers_public] [pv_own room_markers_public] \
            [pv_entry send_chat_markers] [pv_own send_chat_markers] \
            [pv_changes messages_from_strangers]
    } -result {1 1 1 1 0 0 {{messages_from_strangers 1 synced 1 dev 777}}}

test privacy-a-value-taken-at-a-first-read-whose-mark-fails-is-not-a-choice {where marking the first read fails (the store full, say) a value taken for a key nothing was chosen for is set back to unset, so at the next session's read it is no choice of this device's: a verified device's later, less private change is taken, not put over} \
    {*}$pv_env -body {
        tacky setting set -key messages_from_strangers -value ""
        $::_client setting set -key messages_from_strangers -value ""
        set o [pv_up_unjoined]
        pv_from $o messages_from_strangers 0
        oo::objdefine [pv_tier] method own_set {k args} {
            if {$k eq "moved/privacy"} { error "sync: the store would hold more" }
            next $k {*}$args
        }
        pv_join
        set a [list [$::_client sync moved privacy] [pv_own messages_from_strangers]]
        oo::objdefine [pv_tier] deletemethod own_set
        pv_from $o messages_from_strangers 1
        pv_join
        list $a [$::_client sync moved privacy] [pv_entry messages_from_strangers] [pv_own messages_from_strangers]
    } -result {{0 {}} 1 1 1}

test privacy-a-device-where-nothing-was-chosen-puts-no-defaults {a new device joining a store that holds nothing of a key writes no default there and none into the account: a device that updates later with a choice of its own is not met by a value nobody chose} \
    {*}$pv_env -body {
        tacky setting set -key messages_from_strangers -value ""
        set o [pv_up_unjoined]
        pv_join
        list [pv_entry messages_from_strangers] [pv_own messages_from_strangers] \
            [pv_entry send_chat_markers] [pv_own send_chat_markers] \
            [$::_client sync moved privacy]
    } -result {- {} - {} 1}

test privacy-a-choice-made-here-still-meets-the-store-s-by-the-more-private {the installation's value of before the update is a choice: against the store's less private value it wins and is put, against a more private one it gives way} \
    {*}$pv_env -body {
        tacky setting set -key messages_from_strangers -value 0
        tacky setting set -key room_markers_public -value 1
        $::_client setting set -key messages_from_strangers -value ""
        $::_client setting set -key room_markers_public -value ""
        set o [pv_up_unjoined]
        pv_from $o messages_from_strangers 1
        pv_from $o room_markers_public 0
        pv_join
        list [pv_entry messages_from_strangers] [pv_own messages_from_strangers] \
            [pv_entry room_markers_public] [pv_own room_markers_public]
    } -result {0 0 0 0}

test privacy-calls-from-strangers-follows-a-chosen-messages-from-strangers-at-the-first-read {a device that chose messages_from_strangers 0 and left calls_from_strangers unset has chosen for calls too (unset follows messages): it does not take the account's calls_from_strangers 1 but puts its unset over it; a device that chose neither takes the account's 1, told as synced} \
    {*}$pv_env -body {
        tacky setting set -key messages_from_strangers -value 0
        $::_client setting set -key messages_from_strangers -value ""
        set o [pv_up_unjoined]
        pv_from $o calls_from_strangers 1
        pv_join
        set a [list [pv_entry calls_from_strangers] [pv_own calls_from_strangers] [pv_own messages_from_strangers]]
        $::_client setting set -key sync_moved:privacy -value ""
        tacky setting set -key messages_from_strangers -value ""
        $::_client setting set -key messages_from_strangers -value ""
        pv_from $o calls_from_strangers 1
        set ::pv_changed {}
        pv_join
        list $a [pv_entry calls_from_strangers] [pv_own calls_from_strangers] [pv_changes calls_from_strangers]
    } -result {{del {} 0} 1 1 {{calls_from_strangers 1 synced 1 dev 777}}}

test privacy-a-local-device-where-nothing-was-chosen-joins-without-taking {with privacy_local 1 at the first read and nothing chosen here, nothing is put and nothing taken: the account's send_chat_markers 0 stays the store's alone, this device's key unset} \
    {*}$pv_env -body {
        $::_client setting set -key privacy_local -value 1
        set o [pv_up_unjoined]
        pv_from $o send_chat_markers 0
        pv_join
        list [$::_client sync moved privacy] [pv_entry send_chat_markers] [pv_own send_chat_markers] \
            [pv_entry send_chat_states]
    } -result {1 0 {} -}

test privacy-after-a-join-with-nothing-chosen-the-user-s-choices-go-as-ordinary-writes {after a first read that chose nothing here an unset key reads as its default (send_chat_markers on), the user's first choice here is put into the store at once, and a write without -acc reaches the account and the store as well} \
    {*}$pv_env -body {
        set o [pv_up_unjoined]
        pv_join
        set a [list [tacky_privacy_value $::_client send_chat_markers] [$::_client message MarkersEnabled]]
        $::_client setting set -key send_chat_markers -value 0
        tacky setting set -key send_chat_states -value 0
        list $a [pv_entry send_chat_markers] [$::_client message MarkersEnabled] \
            [pv_own send_chat_states] [pv_entry send_chat_states] [$::_client message ChatStatesEnabled]
    } -result {{{} 1} 0 0 0 0 0}

test privacy-a-device-where-nothing-was-chosen-never-takes-an-unverified-device-s-value {a new device with nothing chosen takes only what the verified tier holds: a value an own device not verified here puts is neither taken at the first read nor after it} \
    {*}$pv_env -body {
        set o [pv_other]
        oo::objdefine [pv_tier] method failed {} { return 1 }
        pv_up
        pv_settle
        pv_from $o room_markers_public 1
        pv_join
        set a [list [$::_client sync moved privacy] [pv_own room_markers_public]]
        pv_from $o room_markers_public 1
        list $a [pv_own room_markers_public] [pv_entry room_markers_public]
    } -result {{1 {}} {} -}

# {value source} of each of $keys in setting privacy_status -acc $acc.
proc pv_eff {acc keys} {
    set st [tacky setting privacy_status -acc $acc]
    lmap k $keys { list [dict get $st values $k] [dict get $st sources $k] }
}

test privacy-status-gives-each-choice-s-effective-value-in-every-state {setting privacy_status -acc gives the value each gate uses now and where it comes from: before the first read and while it fails an empty account value is the installation's; joined, a chosen value is the account's and one never chosen the default; an unset synced after the join is the default even where the installation holds another value; an unset calls_from_strangers reports the source of the messages_from_strangers value it follows; under privacy_local the account's own} \
    {*}$pv_env -body {
        set keys {send_chat_markers messages_from_strangers send_chat_states calls_from_strangers room_markers_public}
        tacky setting set -key send_chat_markers -value 0
        tacky setting set -key send_chat_states -value 0
        $::_client setting set -key send_chat_markers -value ""
        $::_client setting set -key send_chat_states -value ""
        set before [pv_eff $acc $keys]
        set o [pv_up_unjoined]
        pv_from $o room_markers_public 1
        set failed [pv_eff $acc $keys]
        pv_join
        set joined [pv_eff $acc $keys]
        pv_from $o send_chat_states "" 1
        set unset [pv_eff $acc {send_chat_states}]
        $::_client setting set -key privacy_local -value 1
        $::_client setting set -key send_chat_states -value 0
        set local [pv_eff $acc {send_chat_states}]
        list $before $failed $joined $unset $local
    } -result {{{0 installation} {1 installation} {0 installation} {1 installation} {0 default}} {{0 installation} {1 installation} {0 installation} {1 installation} {0 default}} {{0 account} {1 account} {0 account} {1 account} {1 account}} {{1 default}} {{0 account}}}

test privacy-status-gives-a-disabled-account-s-effective-values {an account that is disabled (and never read the store) gets its values from the installation where it holds none of its own, and from itself where it does} \
    {*}$pv_env -body {
        tacky account add -acc other@example.com -password pw -enabled 0
        tacky setting set -key send_chat_markers -value 0
        tacky setting set -acc other@example.com -key send_chat_markers -value 1
        tacky setting set -acc other@example.com -key send_chat_states -value ""
        tacky setting set -key room_markers_public -value 1
        tacky setting set -acc other@example.com -key room_markers_public -value ""
        list [dict get [tacky setting privacy_status -acc other@example.com] joined] \
            [pv_eff other@example.com {send_chat_markers room_markers_public send_chat_states messages_from_strangers}]
    } -result {0 {{1 account} {1 installation} {1 default} {1 installation}}}
