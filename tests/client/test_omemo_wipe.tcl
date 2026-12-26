# tacky_omemo's own identities, listed and wiped by hand (own_devices,
# wipe_own_device, wipe_own_devices): the user's ruling of 2026-10-01, no
# automatic cleanup but a manual call to wipe them, all or one by one,
# OMEMO 2 included. The harness (omemo_harness.tcl) plays the client and the
# PEP service; our other devices are omemo_test_peers whose keys the
# test publishes under our JID, as an old install or 0.9.9-alpha1 left them.
#
# juliet@capulet.lit is the account under test. Her other devices: 111 on
# both lists with a bundle under each (an alpha1 install), 222 on the :2 list
# alone with a label, and 333 a legacy bundle no list names any more.
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness

namespace eval ::test::omwipe {
    variable JULIET  juliet@capulet.lit/balcony
    variable JBARE   juliet@capulet.lit
    variable NS_EVENT http://jabber.org/protocol/pubsub#event
}

set common [list -setup {
    omemo_fake_server create srv
    omemo_test_client create c -jid $::test::omwipe::JULIET
    unset -nocomplain ::got ::err
} -cleanup {
    ::test::omwipe::cleanup
}]

proc ::test::omwipe::cleanup {} {
    foreach v {::O111 ::O222 ::O333} {
        if {[info exists $v]} { catch {[set $v] destroy} }
    }
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::O111 ::O222 ::O333 ::got ::err
}

# ---- helpers ------------------------------------------------------------------

proc ::test::omwipe::settle {} {
    variable JBARE
    for {set i 0} {$i < 40} {incr i} {
        update
        if {[srv answer c $JBARE] == 0} {
            update
            if {[srv answer c $JBARE] == 0} return
        }
    }
}

proc ::test::omwipe::up {} { c ready; settle }

proc ::test::omwipe::dnode {p} { ::xmpp::client::omemo::devicesNode $p }
proc ::test::omwipe::bnode {p dev} { ::xmpp::client::omemo::bundlesNode $p $dev }

# Our list under $p as the server holds it, sorted.
proc ::test::omwipe::served {p} {
    variable JBARE
    set node [srv item $JBARE [dnode $p] current]
    if {$node eq ""} { return {} }
    lsort -integer [::xmpp::client::omemo::deviceListFromNode $node]
}

# Device $dev's bundle under $p, from account $h, put on the server.
proc ::test::omwipe::putBundle {p dev h} {
    variable JBARE
    srv put $JBARE [bnode $p $dev] [expr {$p eq "v2" ? $dev : "current"}] \
        [::xmpp::client::omemo::bundleToNode [$h bundle $p]]
}
proc ::test::omwipe::hasBundle {p dev} {
    variable JBARE
    expr {[srv item $JBARE [bnode $p $dev] [expr {$p eq "v2" ? $dev : "current"}]] ne ""}
}

# What 0.9.9-alpha1 and the installs before it left on the server; with
# $self, this device's id on the :2 list too, its :2 bundle beside it.
proc ::test::omwipe::seed {{self 0}} {
    variable JBARE
    foreach dev {111 222 333} {
        set ::O$dev [omemo_peer $JBARE $dev]
    }
    set own [c omemo device_id]
    srv put $JBARE [dnode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $own 111]]
    set v2 {111 222}
    if {$self} { lappend v2 $own }
    srv put $JBARE [dnode v2] current [::xmpp::client::omemo::deviceListToNode v2 $v2 \
        {222 {label Phone labelsig c2lnbmVk}}]
    putBundle legacy 111 $::O111
    putBundle v2 111 $::O111
    putBundle v2 222 $::O222
    putBundle legacy 333 $::O333
    if {$self} {
        set ownV2 [omemo_peer $JBARE $own]
        putBundle v2 $own $ownV2
        $ownV2 destroy
    }
}

# Connected, seeded, and the lists read once more, as a reconnect would:
# our own devices' bundles fetched, so 111 has a trust row.
proc ::test::omwipe::upSeeded {{self 0}} {
    up
    seed $self
    c disconnect
    up
}

# A call with -command and -onerror, run until the server has answered.
proc ::test::omwipe::call {method args} {
    unset -nocomplain ::got ::err
    c omemo $method {*}$args -command {set ::got} -onerror {set ::err}
    settle
    if {[info exists ::err]} { return [list error $::err] }
    return $::got
}

# own_devices as {device this lists bundles label} rows.
proc ::test::omwipe::listing {} {
    lmap row [call own_devices] {
        list [dict get $row device] [dict get $row this] [dict get $row lists] \
            [dict get $row bundles] [dict get $row label]
    }
}

# A wipe's rows as {device profile list bundle}, and the rest of the reply.
proc ::test::omwipe::rows {reply} {
    lmap r [dict get $reply results] {
        list [dict get $r device] [dict get $r profile] [dict get $r list] [dict get $r bundle]
    }
}

# Every publish written to a :2 node.
proc ::test::omwipe::v2Writes {} {
    set n 0
    foreach s [c written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "set"} continue
        foreach path {{pubsub publish} {pubsub retract} {pubsub delete}} {
            if {[string match urn:xmpp:omemo:2* [xsearch $s {*}$path -get @node]]} { incr n }
        }
    }
    return $n
}

# Our trust_list rows' device ids.
proc ::test::omwipe::ownRows {} {
    lsort -integer [lmap r [c omemo trust_list -jid $::test::omwipe::JBARE] {
        dict get $r device
    }]
}

# ---- own_devices --------------------------------------------------------------

test omemo-own-devices-lists-both-profiles {own_devices names every device on either list or with a bundle under either profile, this device marked} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        c clear
        set rows [::test::omwipe::listing]
        set others [lsort -integer -index 0 [lmap r $rows {
            if {[lindex $r 0] == $own} continue
            set r
        }]]
        list $others [expr {[lsearch -inline -index 0 $rows $own] eq [list $own 1 {legacy v2} {legacy v2} {}]}]
    } -result {{{111 0 {legacy v2} {legacy v2} {}} {222 0 v2 v2 Phone} {333 0 {} legacy {}}} 1}

test omemo-own-devices-fingerprints {a device's fingerprint is its legacy bundle's key, this device's its own} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set rows [::test::omwipe::call own_devices]
        set fp {}
        foreach r $rows { dict set fp [dict get $r device] [dict get $r fingerprint] }
        list [expr {[dict get $fp 111] eq [$::O111 fingerprint]}] \
            [expr {[dict get $fp 333] eq [$::O333 fingerprint]}] \
            [expr {[dict get $fp [c omemo device_id]] eq [c omemo own_fingerprint]}]
    } -result {1 1 1}

test omemo-own-devices-trust-and-last-active {each of our devices carries this device's trust in it and when it was last heard from, as trust_list has them; this device has neither} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        set known {}
        foreach r [c omemo trust_list -jid $::test::omwipe::JBARE] {
            dict set known [dict get $r device] [list [dict get $r trust] [dict get $r last_active]]
        }
        set out {}
        foreach r [lsort -integer -index 1 [lmap r [::test::omwipe::call own_devices] {
                    list x [dict get $r device] [dict get $r trust] [dict get $r last_active]}]] {
            lassign $r - dev trust last
            if {$dev == $own} {
                lappend out self [list $trust $last]
            } elseif {[dict exists $known $dev]} {
                lappend out $dev [expr {[dict get $known $dev] eq [list $trust $last]}]
            } else {
                lappend out $dev [list $trust $last]
            }
        }
        list [dict exists $known 111] [dict get $out 111] [dict get $out self]
    } -result {1 1 {{} 0}}

test omemo-own-devices-resource {each of our devices carries the resource it was last seen sending from, as trust_list has it: this device the one bound now, another the one its message came from, "" and 0 for one not heard from} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        c omemo NoteResource $::test::omwipe::JBARE/phone 111 0
        set out {}
        foreach r [::test::omwipe::call own_devices] {
            set dev [expr {[dict get $r device] == $own ? "self" : [dict get $r device]}]
            dict set out $dev [list [dict get $r resource] [expr {[dict get $r resource_seen] > 0}]]
        }
        list [dict get $out self] [dict get $out 111] [dict get $out 222]
    } -result {{balcony 1} {phone 1} {{} 0}}

test omemo-own-devices-changes-nothing {listing applies nothing: our :2 list read is not taken for our devices, and nothing is published} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set before [c omemo device_list -jid $::test::omwipe::JBARE]
        srv clear_publishes
        ::test::omwipe::call own_devices
        list [expr {[c omemo device_list -jid $::test::omwipe::JBARE] eq $before}] \
            [srv publishes] [srv removals]
    } -result {1 {} {}}

test omemo-own-devices-without-disco {a server that does not list our nodes still has each legacy bundle asked for} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        # disco#items refused: 333 is named by no list, so nothing finds it,
        # and 111's bundle is still read.
        rename srv srv_real
        proc srv {args} {
            if {[lindex $args 0] eq "answer"} {
                foreach s [c written] {
                    if {[llength [xsearch $s query -ns http://jabber.org/protocol/disco#items]]
                            && ![info exists ::refusedDisco([xsearch $s -get @id])]} {
                        set ::refusedDisco([xsearch $s -get @id]) 1
                        c feed [j iq -type error -id [xsearch $s -get @id] -from [lindex $args 2] {
                            j error -type cancel {
                                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                            }
                        }]
                    }
                }
            }
            uplevel 1 [list srv_real {*}$args]
        }
        set rows [::test::omwipe::listing]
        rename srv {}
        rename srv_real srv
        array unset ::refusedDisco
        lsort -integer -index 0 [lmap r $rows {
            if {[lindex $r 1]} continue
            set r
        }]
    } -result {{111 0 {legacy v2} {legacy v2} {}} {222 0 v2 v2 Phone}}

test omemo-own-devices-unreadable-list-is-an-error {a device list the server will not let us read fails the listing, rather than answering half of it} \
    {*}$common -body {
        ::test::omwipe::up
        rename srv srv_real
        proc srv {args} {
            if {[lindex $args 0] eq "answer"} {
                foreach s [c written] {
                    set id [xsearch $s -get @id]
                    if {[xsearch $s pubsub items -get @node] eq [::test::omwipe::dnode v2]
                            && ![info exists ::refused($id)]} {
                        set ::refused($id) 1
                        c feed [j iq -type error -id $id -from [lindex $args 2] {
                            j error -type auth {
                                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                            }
                        }]
                    }
                }
            }
            uplevel 1 [list srv_real {*}$args]
        }
        set out [::test::omwipe::call own_devices]
        rename srv {}
        rename srv_real srv
        array unset ::refused
        list [lindex $out 0] [string match *forbidden* [lindex $out 1]]
    } -result {error 1}

# ---- wipe_own_device ----------------------------------------------------------

test omemo-wipe-one-under-v2-only {wiping a device under v2 takes it off the :2 list, the other entries and labels as they were, and retracts its :2 bundle; legacy is untouched, and so is this device} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        set reply [::test::omwipe::call wipe_own_device -device 111 -profile v2]
        set v2 [srv item $::test::omwipe::JBARE [::test::omwipe::dnode v2] current]
        set labels {}
        ::xmpp::client::omemo::deviceListFromNode $v2 skipped labels
        list [::test::omwipe::rows $reply] [dict get $reply ok] [dict get $reply renewed] \
            [expr {[dict get $reply device] == $own}] \
            [expr {[::test::omwipe::served v2] eq [lsort -integer [list 222 $own]]}] $labels \
            [::test::omwipe::hasBundle v2 111] [::test::omwipe::hasBundle v2 222] \
            [expr {[::test::omwipe::served legacy] eq [lsort -integer [list $own 111]]}] \
            [::test::omwipe::hasBundle legacy 111] [expr {[c omemo device_id] == $own}]
    } -result {{{111 v2 removed removed}} 1 0 1 1 {222 {label Phone labelsig c2lnbmVk}} 0 1 1 1 1}

test omemo-wipe-one-under-both {wiping a device under both profiles takes it off both lists, deletes its legacy bundle node and its :2 item, and its trust row goes} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        set before [expr {111 in [::test::omwipe::ownRows]}]
        set reply [::test::omwipe::call wipe_own_device -device 111]
        list $before [::test::omwipe::rows $reply] [dict get $reply ok] \
            [expr {[::test::omwipe::served legacy] eq $own}] \
            [expr {[::test::omwipe::served v2] eq [lsort -integer [list 222 $own]]}] \
            [srv has $::test::omwipe::JBARE [::test::omwipe::bnode legacy 111]] \
            [::test::omwipe::hasBundle v2 111] [::test::omwipe::hasBundle v2 222] \
            [expr {111 in [::test::omwipe::ownRows]}] \
            [lsearch -all -inline [srv removals] *111*]
    } -result [list 1 {{111 legacy removed removed} {111 v2 removed removed}} 1 1 1 0 0 1 0 \
        [list [list juliet@capulet.lit delete eu.siacs.conversations.axolotl.bundles:111] \
              [list juliet@capulet.lit retract urn:xmpp:omemo:2:bundles 111]]]

test omemo-wipe-one-keeps-what-the-other-list-still-names {a device wiped under v2 alone keeps its key and trust, being still on our legacy list; only its :2 session goes} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set before [lsearch -inline -index 1 [lmap r [c omemo trust_list -jid $::test::omwipe::JBARE] {
            list [dict get $r fingerprint] [dict get $r device]
        }] 111]
        ::test::omwipe::call wipe_own_device -device 111 -profile v2
        set after [lsearch -inline -index 1 [lmap r [c omemo trust_list -jid $::test::omwipe::JBARE] {
            list [dict get $r fingerprint] [dict get $r device]
        }] 111]
        list [expr {$before ne "" && $before eq $after}] [lindex $after 0 0]
    } -match glob -result {1 ?*}

test omemo-wipe-tells-the-bus-of-devices-on-no-list {a wipe that takes a device of ours off every list says omemo:<Wiped> with it, for the other modules' publications of it to go; one still on the other profile's list is not said} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set ::wiped {}
        c bus subscribe ::test::omwipe omemo:<Wiped> [list apply {{args} { lappend ::wiped [dict get $args -devices] }}]
        ::test::omwipe::call wipe_own_device -device 222 -profile v2
        set one $::wiped
        ::test::omwipe::call wipe_own_device -device 111 -profile v2
        set two $::wiped
        ::test::omwipe::call wipe_own_device -device 111 -profile legacy
        c bus unsubscribe ::test::omwipe
        list $one $two $::wiped
    } -result {222 222 {222 111}}

test omemo-wipe-one-orphan-bundle {a legacy bundle no list names is deleted, and its row says the list had nothing to take} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set reply [::test::omwipe::call wipe_own_device -device 333]
        list [::test::omwipe::rows $reply] \
            [srv has $::test::omwipe::JBARE [::test::omwipe::bnode legacy 333]]
    } -result {{{333 legacy absent removed}} 0}

test omemo-wipe-one-unknown-device {a device on none of our lists and with no bundle is refused, and nothing is written} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        srv clear_publishes
        set out [::test::omwipe::call wipe_own_device -device 999]
        list [lindex $out 0] [string match *999* [lindex $out 1]] [srv publishes] [srv removals]
    } -result {error 1 {} {}}

test omemo-wipe-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a wipe of a device we do not have is an error <MethodError> naming the method; it was only logged} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set ::got NONE
        # The harness has no tacky front end: a stand-in hears the emit.
        set ::me {}
        proc ::tacky {sub args} {
            if {$sub eq "emit" && [lrange $args 0 1] eq {error <MethodError>}} {
                lappend ::me [lrange $args 2 end]
            }
        }
        try {
            c omemo wipe_own_device -device 999 -command {set ::got}
            ::test::omwipe::settle
        } finally {
            rename ::tacky ""
        }
        set me $::me
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [string match *999* [dict get $e -message]]
    } -result {NONE 1 omemo wipe_own_device 1}

test omemo-wipe-refusals {a wipe is refused before the identity exists, for a bad profile or device, and while another runs} \
    {*}$common -body {
        set out {}
        lappend out [catch {c omemo wipe_own_devices} msg] [lindex $::errorCode 1]
        ::test::omwipe::upSeeded
        lappend out [catch {c omemo wipe_own_devices -profile omemo3} msg] [lindex $::errorCode 1]
        lappend out [catch {c omemo wipe_own_device -device 0} msg] [lindex $::errorCode 1]
        c omemo wipe_own_devices -command {set ::got}
        lappend out [catch {c omemo wipe_own_device -device 111} msg] [lindex $::errorCode 1]
        ::test::omwipe::settle
        lappend out [dict get $::got ok]
    } -result {1 NOT_READY 1 BAD_ARGS 1 BAD_ARGS 1 BUSY 1}

# ---- wipe_own_devices ---------------------------------------------------------

test omemo-wipe-all-keeps-this-device {wiping everything keeps this device under both profiles, takes every other device off both lists and deletes their bundles, retracting the others' :2 items} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        set reply [::test::omwipe::call wipe_own_devices]
        list [::test::omwipe::rows $reply] [dict get $reply ok] [dict get $reply renewed] \
            [expr {[c omemo device_id] == $own}] \
            [expr {[::test::omwipe::served legacy] eq $own}] \
            [expr {[::test::omwipe::served v2] eq $own}] \
            [::test::omwipe::hasBundle v2 $own] \
            [srv has $::test::omwipe::JBARE [::test::omwipe::bnode legacy 111]] \
            [srv has $::test::omwipe::JBARE [::test::omwipe::bnode legacy 333]] \
            [::test::omwipe::hasBundle legacy $own] \
            [expr {[::test::omwipe::ownRows] eq $own}] \
            [expr {[lmap r [::test::omwipe::listing] { lrange $r 0 3 }]
                eq [list [list $own 1 {legacy v2} {legacy v2}]]}]
    } -result {{{111 legacy removed removed} {111 v2 removed removed} {222 v2 removed removed} {333 legacy absent removed}} 1 0 1 1 1 1 0 0 1 1 1}

test omemo-wipe-all-under-v2-keeps-this-device {wiping everything under v2 alone keeps this device on the :2 list with its :2 bundle, and leaves the legacy publications as they were} \
    {*}$common -body {
        ::test::omwipe::upSeeded 1
        set own [c omemo device_id]
        set reply [::test::omwipe::call wipe_own_devices -profile v2]
        list [lsearch -inline -index 0 [::test::omwipe::rows $reply] $own] [dict get $reply renewed] \
            [expr {[c omemo device_id] == $own}] \
            [expr {[::test::omwipe::served v2] eq $own}] [::test::omwipe::hasBundle v2 $own] \
            [::test::omwipe::hasBundle v2 111] \
            [expr {[::test::omwipe::served legacy] eq [lsort -integer [list $own 111]]}]
    } -result {{} 0 1 1 1 0 1}

test omemo-wipe-this-device-under-v2-renews-the-identity {wiping this device by its id under v2, a profile it speaks, renews the identity, and the new device goes on both lists} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set old [c omemo device_id]
        set reply [::test::omwipe::call wipe_own_device -device $old -profile v2]
        set new [c omemo device_id]
        list [::test::omwipe::rows $reply] [dict get $reply renewed] [expr {$new != $old}] \
            [expr {[::test::omwipe::served v2] eq [lsort -integer [list 111 222 $new]]}] \
            [expr {[::test::omwipe::served legacy] eq [lsort -integer [list 111 $new]]}] \
            [::test::omwipe::hasBundle v2 $new]
    } -match glob -result {{{* v2 removed removed}} 1 1 1 1 1}

test omemo-wipe-all-include-self-renews-the-identity {with -include_self, this device's legacy publication goes too, and a fresh identity takes its place: a new device id on our list, its bundle published, <IdentityReady> sent} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set old [c omemo device_id]
        set oldFp [c omemo own_fingerprint]
        c clear
        set reply [::test::omwipe::call wipe_own_devices -profile legacy -include_self 1]
        set new [c omemo device_id]
        set ev [c events <IdentityReady>]
        list [lsearch -inline -index 0 [::test::omwipe::rows $reply] $old] \
            [dict get $reply renewed] [expr {[dict get $reply device] == $new}] \
            [expr {$new != $old && $new ni {111 222 333}}] \
            [expr {[c omemo own_fingerprint] ne $oldFp}] \
            [expr {[::test::omwipe::served legacy] eq $new}] \
            [::test::omwipe::hasBundle legacy $new] \
            [srv has $::test::omwipe::JBARE [::test::omwipe::bnode legacy $old]] \
            [llength $ev] [expr {[dict get [lindex $ev 0] -device] == $new}] \
            [expr {[::test::omwipe::served v2] eq [lsort -integer [list 111 222 $new]]}]
    } -match glob -result {{* legacy removed removed} 1 1 1 1 1 1 0 1 1 1}

test omemo-wipe-this-device-renews-and-keeps-peers {wiping this device by its id under legacy renews the identity, and what we know of peers and our other devices stays} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set old [c omemo device_id]
        set reply [::test::omwipe::call wipe_own_device -device $old -profile legacy]
        set new [c omemo device_id]
        list [::test::omwipe::rows $reply] [dict get $reply renewed] [expr {$new != $old}] \
            [expr {[::test::omwipe::served legacy] eq [lsort -integer [list $new 111]]}] \
            [expr {111 in [::test::omwipe::ownRows]}] \
            [expr {[lsearch -inline -index 0 [::test::omwipe::listing] 111]
                eq {111 0 {legacy v2} {legacy v2} {}}}]
    } -match glob -result {{{* legacy removed removed}} 1 1 1 1 1}

# ---- what puts a device back, and what does not ----------------------------------

test omemo-wipe-is-not-undone-by-a-republish-in-flight {a republish of our list built while a wipe is in flight leaves the wiped device off} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        c clear
        c omemo wipe_own_device -device 111 -profile legacy -command {set ::got}
        # Answer the reads, but not the wipe's writes.
        for {set i 0} {$i < 10} {incr i} {
            set wrote 0
            foreach s [c written] {
                if {[xsearch $s pubsub publish -get @node] eq [::test::omwipe::dnode legacy]} {
                    set wrote 1
                }
            }
            if {$wrote} break
            srv answer c $::test::omwipe::JBARE
            update
        }
        # Our list's +notify without this device -- a stale one, still naming
        # 111 -- has the module put this device back on it.
        c feed [j message -from $::test::omwipe::JBARE -to $::test::omwipe::JULIET {
            j event -ns $::test::omwipe::NS_EVENT {
                j items -node [::test::omwipe::dnode legacy] {
                    j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode legacy {111}] }
                }
            }
        }]
        ::test::omwipe::settle
        list $wrote [dict get $::got ok] [expr {[::test::omwipe::served legacy] eq $own}] \
            [c omemo ListedProfiles $::test::omwipe::JBARE 111]
    } -result {1 1 1 v2}

test omemo-wipe-is-not-undone-by-our-list-coming-back {after a wipe our own list's +notify, without the wiped device, republishes nothing} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        ::test::omwipe::call wipe_own_device -device 111
        srv clear_publishes
        c feed [j message -from $::test::omwipe::JBARE -to $::test::omwipe::JULIET {
            j event -ns $::test::omwipe::NS_EVENT {
                j items -node [::test::omwipe::dnode legacy] {
                    j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode legacy [list $own]] }
                }
            }
        }]
        ::test::omwipe::settle
        list [srv publishes] [expr {[::test::omwipe::served legacy] eq $own}]
    } -result {{} 1}

# ---- errors -------------------------------------------------------------------

test omemo-wipe-reports-errors {a server's refusal is the row's outcome and ok goes false; item-not-found counts as nothing there; the refused device keeps its local rows} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        srv refuse [::test::omwipe::bnode legacy 111] forbidden
        srv refuse [::test::omwipe::bnode legacy 333] item-not-found
        set reply [::test::omwipe::call wipe_own_device -device 111 -profile legacy]
        set reply2 [::test::omwipe::call wipe_own_device -device 333]
        list [::test::omwipe::rows $reply] [dict get $reply ok] \
            [::test::omwipe::rows $reply2] [dict get $reply2 ok] \
            [::test::omwipe::hasBundle legacy 111] [expr {111 in [::test::omwipe::ownRows]}]
    } -result {{{111 legacy removed forbidden}} 0 {{333 legacy absent absent}} 1 1 1}

test omemo-wipe-list-refused {a list the server will not take is the row's error, and the device stays on our list as known here} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        srv refuse [::test::omwipe::dnode legacy] forbidden
        set reply [::test::omwipe::call wipe_own_device -device 111 -profile legacy]
        list [::test::omwipe::rows $reply] [dict get $reply ok] \
            [c omemo ListedProfiles $::test::omwipe::JBARE 111]
    } -result {{{111 legacy forbidden removed}} 0 {v2 legacy}}

# ---- retire (issue #119) -----------------------------------------------------

# Our $p list as the server holds it now, its +notify delivered to us; with
# $devices put there first when given.
proc ::test::omwipe::notified {p {devices ""}} {
    variable JBARE; variable JULIET; variable NS_EVENT
    if {$devices ne ""} {
        srv put $JBARE [dnode $p] current [::xmpp::client::omemo::deviceListToNode $p $devices]
    }
    set list [srv item $JBARE [dnode $p] current]
    c feed [j message -from $JBARE -to $JULIET {
        j event -ns $NS_EVENT {
            j items -node [dnode $p] { j item -id current { j #as-is $list } }
        }
    }]
}

# Whether this device is on each list and has each bundle, legacy first.
proc ::test::omwipe::here {} {
    set own [c omemo device_id]
    lmap {what p} {served legacy served v2 hasBundle legacy hasBundle v2} {
        if {$what eq "served"} { expr {$own in [served $p]} } else { hasBundle $p $own }
    }
}

test omemo-retire-takes-this-device-off {retire publishes both lists without this device, every other entry and label as it was, removes both of its bundles, and answers a row per version; the identity is kept} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        set before [::test::omwipe::here]
        set reply [::test::omwipe::call retire]
        set labels {}
        ::xmpp::client::omemo::deviceListFromNode \
            [srv item $::test::omwipe::JBARE [::test::omwipe::dnode v2] current] skipped labels
        list $before [::test::omwipe::here] [::test::omwipe::served legacy] [::test::omwipe::served v2] $labels \
            [string map [list $own OWN] [::test::omwipe::rows $reply]] [dict get $reply ok] [dict get $reply renewed] \
            [expr {[dict get $reply device] == $own && [c omemo device_id] == $own}] \
            [::test::omwipe::hasBundle legacy 111] [::test::omwipe::hasBundle v2 222]
    } -result {{1 1 1 1} {0 0 0 0} 111 {111 222} {222 {label Phone labelsig c2lnbmVk}} {{OWN legacy removed removed} {OWN v2 removed removed}} 1 0 1 1 1}

test omemo-retire-keeps-an-entry-this-device-cannot-read {an entry of a list whose id is not one, and a list longer than this device reads, go out as they were read} \
    {*}$common -body {
        ::test::omwipe::up
        set own [c omemo device_id]
        srv put $::test::omwipe::JBARE [::test::omwipe::dnode v2] current [j devices -ns urn:xmpp:omemo:2 {
            j device -id 0 -label odd
            for {set d 1001} {$d < 1151} {incr d} { j device -id $d }
            j device -id $own
        }]
        ::test::omwipe::call retire
        set list [srv item $::test::omwipe::JBARE [::test::omwipe::dnode v2] current]
        set ids [xsearch $list device -gather @id]
        list [llength $ids] [lindex $ids 0] [lindex $ids end] [expr {$own in $ids}]
    } -result {151 0 1150 0}

test omemo-retired-stays-off {a retired device is not put back by its list's +notify, a list another device wrote with it on, a resume, or a pre-key spent, and a rename publishes nothing; the next connect puts it back} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        ::test::omwipe::call retire
        set out {}
        foreach p {legacy v2} { ::test::omwipe::notified $p }
        ::test::omwipe::settle
        lappend out [::test::omwipe::here]
        # A device that held the older list puts it back with 999 added.
        ::test::omwipe::notified legacy [list 111 $own 999]
        ::test::omwipe::settle
        lappend out [::test::omwipe::here] [::test::omwipe::served legacy]
        c resumed
        ::test::omwipe::settle
        c.omemo.publishing FlushPublishBundle
        c omemo set_device_label -label other
        ::test::omwipe::settle
        lappend out [::test::omwipe::here]
        c disconnect
        ::test::omwipe::up
        lappend out [::test::omwipe::here]
    } -result {{0 0 0 0} {0 0 0 0} {111 999} {0 0 0 0} {1 1 1 1}}

test omemo-retire-unreadable-list-changes-nothing {one list that cannot be read fails the request naming it, with nothing published or removed, and the device goes on} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        srv fail_read [::test::omwipe::dnode v2] internal-server-error
        srv clear_publishes
        set reply [::test::omwipe::call retire]
        set after [list [srv publishes] [srv removals] [::test::omwipe::here]]
        srv mend_read [::test::omwipe::dnode v2]
        list $reply $after [dict get [::test::omwipe::call retire] ok]
    } -result {{error {our v2 device list could not be read: internal-server-error}} {{} {} {1 1 1 1}} 1}

test omemo-retire-refused-list-keeps-its-bundle {a list the server refuses says so in its row and its bundle is kept, while the other version is done; both refused, the device goes on as it was} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        srv refuse [::test::omwipe::dnode v2] forbidden
        srv refuse [::test::omwipe::dnode legacy] forbidden
        set none [::test::omwipe::call retire]
        set out [list [string map [list $own OWN] [::test::omwipe::rows $none]] [::test::omwipe::here]]
        srv accept [::test::omwipe::dnode legacy]
        set half [::test::omwipe::call retire]
        lappend out [string map [list $own OWN] [::test::omwipe::rows $half]] [dict get $half ok] [::test::omwipe::here]
    } -result {{{OWN legacy forbidden kept} {OWN v2 forbidden kept}} {1 1 1 1} {{OWN legacy removed removed} {OWN v2 forbidden kept}} 0 {0 1 0 1}}

test omemo-retire-does-not-drop-a-device-added-meanwhile {a device another client adds while the lists are being read is on the list that goes out, and one added while ours was out, which ours wrote over, is put back} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        # Between the reads: the legacy list is answered, then 998 is added,
        # then the :2 list is answered.
        set ::got ""
        set at [llength [c written]]
        c omemo retire -command {set ::got}
        set asked [lrange [c written] $at end]
        c feed [srv Reply [lindex [lmap s $asked {
            if {[xsearch $s pubsub items -get @node] ne [::test::omwipe::dnode legacy]} continue
            set s
        }] 0] $::test::omwipe::JBARE]
        ::test::omwipe::notified legacy [list 111 $own 998]
        # While ours is out: 999 is added first, and ours written over it.
        srv hold [::test::omwipe::dnode legacy]
        ::test::omwipe::settle
        ::test::omwipe::notified legacy [list 111 $own 998 999]
        srv unhold [::test::omwipe::dnode legacy]
        ::test::omwipe::settle
        list [::test::omwipe::served legacy] [::test::omwipe::here] [dict get $::got ok]
    } -result {{111 998 999} {0 0 0 0} 1}

test omemo-retire-cut-by-a-disconnect-is-answered {a retire whose connection goes is answered: before anything was written as a failure, after it with what the server did not answer} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        c omemo retire -command {set ::got} -onerror {set ::err}
        c disconnect
        set out [list $::err]
        ::test::omwipe::up
        srv hold [::test::omwipe::dnode v2]
        c omemo retire -command {set ::got} -onerror {set ::err}
        ::test::omwipe::settle
        c disconnect
        lappend out [string map [list $own OWN] [::test::omwipe::rows $::got]] [dict get $::got ok]
        srv unhold [::test::omwipe::dnode v2]
        ::test::omwipe::up
        lappend out [::test::omwipe::here] [dict get [::test::omwipe::call retire] ok]
    } -result {{our device lists could not be read: disconnected} {{OWN legacy removed removed} {OWN v2 remote-server-timeout kept}} 0 {1 1 1 1} 1}

test omemo-retire-refused-without-a-connection {retire is refused while there is no connection, and while a wipe runs} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        c omemo wipe_own_device -device 111 -command {set ::got}
        catch {c omemo retire} - busy
        ::test::omwipe::settle
        c disconnect
        catch {c omemo retire} - offline
        list [dict get $busy -errorcode] [dict get $offline -errorcode]
    } -result {{OMEMO BUSY} {OMEMO NOT_READY}}

test omemo-wipe-cut-by-a-disconnect-ends {a wipe whose connection goes while its list is out is answered, wipes and retires are taken again, and a wipe of this device that did not come through leaves it on its lists} \
    {*}$common -body {
        tacky::clock freeze
        try {
            set out {}
            foreach which {111 own} {
                if {$which eq "111"} {
                    ::test::omwipe::upSeeded
                } else {
                    # 333 stays on, so the list goes out rather than its delete;
                    # the bundles keep any prune from publishing the list again.
                    set which [c omemo device_id]
                    foreach p {legacy v2} {
                        ::test::omwipe::putBundle $p 222 $::O222
                        ::test::omwipe::putBundle $p 333 $::O333
                        srv put $::test::omwipe::JBARE [::test::omwipe::dnode $p] current \
                            [::xmpp::client::omemo::deviceListToNode $p [list 333 $which]]
                    }
                    c disconnect
                    ::test::omwipe::up
                }
                unset -nocomplain ::got ::err
                foreach p {legacy v2} { srv hold [::test::omwipe::dnode $p] }
                c omemo wipe_own_device -device $which -command {set ::got} -onerror {set ::err}
                ::test::omwipe::settle
                # The server took the publishes; the acks are lost.
                foreach p {legacy v2} {
                    srv put $::test::omwipe::JBARE [::test::omwipe::dnode $p] current \
                        [::xmpp::client::omemo::deviceListToNode $p {222 333}]
                }
                srv swallow c
                foreach p {legacy v2} { srv unhold [::test::omwipe::dnode $p] }
                c disconnect
                c ready
                for {set i 0} {$i < 12} {incr i} { ::test::omwipe::settle; tacky::clock advance 30000 }
                ::test::omwipe::settle
                lappend out [info exists ::got] [catch {c omemo wipe_own_device -device 222 -command list -onerror list} e] \
                    [lmap p {legacy v2} { expr {[c omemo device_id] in [::test::omwipe::served $p]} }]
                ::test::omwipe::settle
            }
            set out
        } finally {
            tacky::clock thaw -drop
        }
    } -result {1 0 {1 1} 1 0 {1 1}}

# One round trip: what is written now is answered in order, each answer to a
# publish of a device list behind the +notify the server sends us of it.
# $after, a script, runs once those have come: what another device does then;
# with $ahead its +notify overtakes our answers.
proc ::test::omwipe::trip {{after {}} {ahead 0}} {
    variable JBARE; variable JULIET; variable NS_EVENT
    set heard {}
    foreach s [c written] {
        set id [xsearch $s -get @id]
        if {[dict get $s tag] ne "iq" || [info exists ::tripped($id)]
                || [xsearch $s -get @type] ni {get set}} continue
        set ::tripped($id) 1
        set to [xsearch $s -get @to]
        set reply [srv Reply $s [expr {$to eq "" ? $JBARE : [jid bare $to]}]]
        set node [xsearch $s pubsub publish -get @node]
        if {$node in [list [dnode legacy] [dnode v2]]} {
            set list [srv item $JBARE $node current]
            lappend heard [j message -from $JBARE -to $JULIET {
                j event -ns $NS_EVENT { j items -node $node { j item -id current { j #as-is $list } } }
            }]
        }
        if {$reply ne ""} { lappend heard $reply }
    }
    set n [llength $heard]
    if {$ahead} { uplevel 1 $after }
    foreach h $heard { c feed $h }
    if {!$ahead} { uplevel 1 $after }
    update
    return $n
}
proc ::test::omwipe::tripAll {} {
    for {set i 0} {$i < 80} {incr i} { update; if {![trip]} return }
    error "never quiet"
}
# From here on `trip` alone answers.
proc ::test::omwipe::byTrips {} {
    array unset ::tripped
    foreach s [c written] { set ::tripped([xsearch $s -get @id]) 1 }
}

test omemo-retire-soon-after-a-connect {however soon after a connect that has this device's bundle and lists still going out, a retire that answers ok has it off both lists with no bundle} \
    {*}$common -body {
        lmap trips {0 1 2 3 4 5} {
            array unset ::tripped
            foreach s [c written] { set ::tripped([xsearch $s -get @id]) 1 }
            c ready
            ::test::omwipe::tripAll
            c omemo retire -command {set ::got}
            ::test::omwipe::tripAll
            c disconnect
            c ready
            for {set i 0} {$i < $trips} {incr i} { ::test::omwipe::trip }
            unset -nocomplain ::got
            c omemo retire -command {set ::got}
            # What holds when it is answered, not some time after.
            for {set i 0} {$i < 80 && ![info exists ::got]} {incr i} { ::test::omwipe::trip }
            ::test::omwipe::tripAll
            set r [list [dict get $::got ok] [::test::omwipe::here]]
            c disconnect
            set r
        }
    } -result [lrepeat 6 {1 {0 0 0 0}}]

# Another device writes the list as it was, this device on it, whenever ours
# went out without it: $times times.
proc ::test::omwipe::writtenBack {times {ahead 0}} {
    variable JBARE
    set own [c omemo device_id]
    for {set i 0} {$i < 120 && ![info exists ::got]} {incr i} {
        ::test::omwipe::trip {
            if {$times > 0 && ![info exists ::got] && $own ni [::test::omwipe::served legacy]} {
                incr times -1
                ::test::omwipe::notified legacy [list 111 $own 999]
            }
        } $ahead
    }
}

test omemo-retire-written-back-before-the-answer {a list another device writes with this device on, after our publish was answered and before the bundles' removal is, is published without it again before the answer} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        ::test::omwipe::byTrips
        c omemo retire -command {set ::got}
        ::test::omwipe::writtenBack 2
        set at [::test::omwipe::here]
        list $at [::test::omwipe::served legacy] [dict get $::got ok]
    } -result {{0 0 0 0} {111 999} 1}

test omemo-retire-written-back-for-ever-is-said {a list that names this device again however often it is taken off, its +notify ahead of our answers, ends the retire with that list in conflict and ok false} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        ::test::omwipe::byTrips
        set own [c omemo device_id]
        c omemo retire -command {set ::got}
        ::test::omwipe::writtenBack 1000 1
        list [string map [list $own OWN] [::test::omwipe::rows $::got]] [dict get $::got ok] \
            [expr {$own in [::test::omwipe::served legacy]}]
    } -result {{{OWN legacy conflict removed} {OWN v2 removed removed}} 0 1}

test omemo-retire-refused-the-second-time-is-said {a list written back that the server then refuses to take without this device answers with that error, and the device does not go back on by itself} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        ::test::omwipe::byTrips
        set own [c omemo device_id]
        c omemo retire -command {set ::got}
        ::test::omwipe::trip
        ::test::omwipe::trip {
            ::test::omwipe::notified legacy [list 111 $own]
            srv refuse [::test::omwipe::dnode legacy] forbidden
        }
        ::test::omwipe::tripAll
        list [string map [list $own OWN] [::test::omwipe::rows $::got]] [dict get $::got ok] [c omemo listed_device_id]
    } -match glob -result {{{OWN legacy forbidden removed} {OWN v2 removed removed}} 0 *}

# ---- what a server's odd answers do to a wipe and a retire (2026-12-25) ----------------

test omemo-retire-lists-that-keep-changing-change-nothing {our lists written by another device at every read end the retire after RETIRE_ROUNDS with nothing published or removed} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        srv clear_publishes
        unset -nocomplain ::got ::err
        c omemo retire -command {set ::got} -onerror {set ::err}
        set node [::test::omwipe::dnode legacy]
        for {set i 0} {$i < 10 && ![info exists ::err] && ![info exists ::got]} {incr i} {
            # Another device's list, before the read is answered.
            c feed [j message -from $::test::omwipe::JBARE { j event -ns $::test::omwipe::NS_EVENT {
                j items -node $node { j item -id current {
                    j #as-is [::xmpp::client::omemo::deviceListToNode legacy [list $own 111 [expr {1000 + $i}]]]
                } } } }]
            srv answer c $::test::omwipe::JBARE
        }
        list $::err [srv publishes] [srv removals] $i
    } -result [list "our device lists keep changing" {} {} $::xmpp::client::omemo::RETIRE_ROUNDS]

test omemo-retire-an-item-with-no-list-changes-nothing {a list node whose item holds no list is no empty list: the retire ends with nothing written, or our other devices would go off it} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        srv put $::test::omwipe::JBARE [::test::omwipe::dnode v2] current [j other -ns x:y]
        srv clear_publishes
        list [::test::omwipe::call retire] [srv publishes] [srv removals]
    } -result {{error {our v2 device list could not be read: its item holds no list}} {} {}}

test omemo-retire-bundle-refused-is-said {a server that refuses the bundle's removal says so in the row, the lists being without this device} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        srv refuse [::test::omwipe::bnode legacy $own] forbidden
        set r [::test::omwipe::call retire]
        list [string map [list $own OWN] [::test::omwipe::rows $r]] [dict get $r ok] \
            [::test::omwipe::served legacy] [::test::omwipe::served v2]
    } -result {{{OWN legacy removed forbidden} {OWN v2 removed removed}} 0 111 {111 222}}

test omemo-own-devices-no-nodes-at-all {an account whose nodes are all gone still lists this device alone; a bundles node that cannot be read, or one 0.3 bundle that cannot, fails the listing} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        set own [c omemo device_id]
        srv refuse_read [::test::omwipe::bnode v2 0] forbidden
        set v2 [::test::omwipe::call own_devices]
        srv accept [::test::omwipe::bnode v2 0]
        srv refuse_read [::test::omwipe::bnode legacy 111] forbidden
        set legacy [::test::omwipe::call own_devices]
        srv accept [::test::omwipe::bnode legacy 111]
        foreach n [list [::test::omwipe::dnode legacy] [::test::omwipe::dnode v2] [::test::omwipe::bnode v2 0] \
                [::test::omwipe::bnode legacy 111] [::test::omwipe::bnode legacy 333] [::test::omwipe::bnode legacy $own]] {
            srv drop $::test::omwipe::JBARE $n
        }
        list $v2 $legacy [string map [list $own OWN] [::test::omwipe::listing]]
    } -result {{error {our OMEMO 2 bundles could not be read: forbidden}} {error {our legacy bundle of 111 could not be read: forbidden}} {{OWN 1 {} {} {}}}}

test omemo-wipe-unreadable-publications-wipe-nothing {a wipe whose publications cannot be read is refused with nothing written, and the next one is taken; one with nothing to wipe is answered ok} \
    {*}$common -body {
        ::test::omwipe::upSeeded
        srv refuse_read [::test::omwipe::dnode v2] forbidden
        srv clear_publishes
        set r [::test::omwipe::call wipe_own_devices]
        set wrote [list [srv publishes] [srv removals]]
        srv accept [::test::omwipe::dnode v2]
        set again [dict get [::test::omwipe::call wipe_own_devices] ok]
        set none [::test::omwipe::call wipe_own_devices]
        list $r $wrote $again [dict get $none ok] [dict get $none results]
    } -result {{error {our v2 device list could not be read: forbidden}} {{} {}} 1 1 {}}
