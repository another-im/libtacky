# Our OMEMO nodes' publishes (omemo.tcl Publish, through pubsub.tcl
# publishItem) on a server that refuses publish-options on every node that
# exists, as MongooseIM 6.10's mod_pubsub_old does, and answers a fetch of a
# node's configuration with undefined-condition: the device lists and the
# bundles still go out, the node configured to access_model open (and
# max_items for :2's bundles) with our fields alone, and the item published
# without options once the server has taken that configuration. Also the
# `handle` accessor chatsync signs and checks with.
#
# The harness (omemo_harness.tcl) plays the client and the server; its
# `mongoose 1` gives the server MongooseIM's ways.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness

namespace eval ::test::ompub {
    variable JULIET juliet@capulet.lit/balcony
    variable JBARE  juliet@capulet.lit
}

set common [list -setup {
    omemo_fake_server create srv
    omemo_test_client create c -jid $::test::ompub::JULIET
    set ::ompub_log {}
    set ::ompub_sink [jlog cget -logproc]
    jlog configure -logproc {apply {{opts} {lappend ::ompub_log $opts}}}
} -cleanup {
    jlog configure -logproc $::ompub_sink
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::ompub_log ::ompub_sink
}]

# Answer what juliet writes until she writes nothing more.
proc ::test::ompub::settle {} {
    for {set i 0} {$i < 40} {incr i} {
        update
        if {[srv answer c $::test::ompub::JBARE] == 0} { update; break }
    }
}

# Bring juliet up against the fake server and forget what that wrote.
proc ::test::ompub::up {} {
    c ready
    settle
    c clear
}

proc ::test::ompub::warnings {} {
    lmap o $::ompub_log {
        if {[dict get $o -level] ne "warning"} continue
        dict get $o -text
    }
}

# The publishes to $node since $from in the server's log, as withOptions flags.
proc ::test::ompub::flags {node {from 0}} {
    lmap e [lrange [srv publish_log] $from end] {
        if {[lindex $e 1] ne $node} continue
        lindex $e 3
    }
}

# Whether the server's lists of juliet name $dev: the 0.3 one, the :2 one.
proc ::test::ompub::onLists {dev} {
    lmap p {legacy v2} {
        set node [srv item $::test::ompub::JBARE [::xmpp::client::omemo::devicesNode $p] current]
        expr {$node ne "" && $dev in [::xmpp::client::omemo::deviceListFromNode $node]}
    }
}

# -- handle ---------------------------------------------------------------------

test omemo-handle-appears-at-ready {handle is empty before the identity exists and is the module after, answering for this device} \
    {*}$common -body {
        set before [c omemo handle]
        ::test::ompub::up
        set h [c omemo handle]
        list $before [expr {$h ne ""}] [expr {[$h device_id] == [c omemo device_id]}]
    } -result {{} 1 1}

# -- MongooseIM ----------------------------------------------------------------------

test omemo-publish-first-connect-on-mongooseim {on a fresh account the nodes do not exist yet, so the publishes with options are taken as they are: nothing configured, nothing bare, no warning} \
    {*}$common -body {
        srv mongoose 1
        ::test::ompub::up
        list [lsort -unique [lmap e [srv publish_log] { lindex $e 3 }]] \
            [llength [srv configured]] [::test::ompub::warnings]
    } -result {1 0 {}}

test omemo-publish-bundle-republish-on-mongooseim {our :2 bundle changed on an existing node: refused with options, the node configured to open and max_items max with our fields alone (the form fetch refused), and the bundle published without options lands on the server} \
    {*}$common -body {
        srv mongoose 1
        ::test::ompub::up
        set node [::xmpp::client::omemo::bundlesNode v2]
        set dev [c omemo device_id]
        # What the server holds for this device is not our bundle any more
        # (a pre-key taken, say): the next PublishBundle writes it.
        set other [omemo_peer romeo@montague.lit 4242]
        srv put $::test::ompub::JBARE $node $dev \
            [::xmpp::client::omemo::bundleToNode [$other bundle v2]]
        set from [llength [srv publish_log]]
        c omemo PublishBundle v2
        ::test::ompub::settle
        set held [::xmpp::client::omemo::bundleFromNode [srv item $::test::ompub::JBARE $node $dev] v2]
        set conf [lindex [srv configured] end]
        $other destroy
        list [::test::ompub::flags $node $from] [lindex $conf 1] \
            [dict get [lindex $conf 2] pubsub#access_model] [dict get [lindex $conf 2] pubsub#max_items] \
            [expr {[dict get $held identity_key] eq [tacky::omemo::ratchet identity_convert \
                [binary decode hex [c omemo own_fingerprint]] -from legacy -to v2]}] \
            [::test::ompub::warnings]
    } -result [list {1 1 0} [::xmpp::client::omemo::bundlesNode v2] open max 1 {}]

test omemo-publish-devicelist-update-on-mongooseim {a device list update on an existing node: configured to open with our fields alone and published without options, the server's list then the new one, and recorded as ours} \
    {*}$common -body {
        srv mongoose 1
        ::test::ompub::up
        set node [::xmpp::client::omemo::devicesNode v2]
        set dev [c omemo device_id]
        set from [llength [srv publish_log]]
        c omemo PublishDevicelist v2 [list $dev 5151]
        ::test::ompub::settle
        set conf [lindex [srv configured] end]
        list [::test::ompub::flags $node $from] [lindex $conf 1] [lindex $conf 2] \
            [expr {[lsort [::xmpp::client::omemo::deviceListFromNode \
                [srv item $::test::ompub::JBARE $node current]]] eq [lsort [list $dev 5151]]}] \
            [::test::ompub::warnings]
    } -result [list {1 1 0} [::xmpp::client::omemo::devicesNode v2] {pubsub#access_model open} 1 {}]

test omemo-publish-legacy-devicelist-update-on-mongooseim {the 0.3 device list goes the same way} \
    {*}$common -body {
        srv mongoose 1
        ::test::ompub::up
        set node [::xmpp::client::omemo::devicesNode legacy]
        set dev [c omemo device_id]
        set from [llength [srv publish_log]]
        c omemo PublishDevicelist legacy [list $dev 5151]
        ::test::ompub::settle
        list [::test::ompub::flags $node $from] \
            [expr {[lsort [::xmpp::client::omemo::deviceListFromNode \
                [srv item $::test::ompub::JBARE $node current]]] eq [lsort [list $dev 5151]]}]
    } -result {{1 1 0} 1}

test omemo-publish-refused-otherwise-is-not-retried {a refusal that is no precondition-not-met (forbidden) reaches the module as it is: one publish, a warning, nothing configured} \
    {*}$common -body {
        ::test::ompub::up
        set node [::xmpp::client::omemo::devicesNode v2]
        srv refuse $node forbidden
        srv clear_publishes
        c clear
        c omemo PublishDevicelist v2 [list [c omemo device_id] 5151]
        ::test::ompub::settle
        set pubs [lmap s [c written] {
            if {[xsearch $s pubsub publish -get @node] ne $node} continue
            set s
        }]
        list [llength $pubs] [llength [lmap s [c written] {
                if {[xsearch $s pubsub configure] eq ""} continue
                set s
            }]] [::test::ompub::warnings]
    } -result [list 1 0 [list "OMEMO v2 device list publish rejected (auth: forbidden)"]]

# -- our lists wait for every profile's bundle ----------------------------------------

test omemo-publish-lists-wait-for-every-bundle {a new device goes on neither list while one profile's bundle is still going out (a peer speaking both, told by one list, fetches both bundles), and on both once it is up} \
    {*}$common -body {
        srv mongoose 1
        srv hold [::xmpp::client::omemo::bundlesNode v2]
        c ready
        ::test::ompub::settle
        set dev [c omemo device_id]
        set listed {}
        foreach p {legacy v2} {
            set node [srv item $::test::ompub::JBARE [::xmpp::client::omemo::devicesNode $p] current]
            lappend listed [expr {$node ne "" && $dev in [::xmpp::client::omemo::deviceListFromNode $node]}]
        }
        set legacyBundle [srv has $::test::ompub::JBARE [::xmpp::client::omemo::bundlesNode legacy $dev]]
        srv unhold [::xmpp::client::omemo::bundlesNode v2]
        ::test::ompub::settle
        foreach p {legacy v2} {
            set node [srv item $::test::ompub::JBARE [::xmpp::client::omemo::devicesNode $p] current]
            lappend listed [expr {$node ne "" && $dev in [::xmpp::client::omemo::deviceListFromNode $node]}]
        }
        list $legacyBundle $listed
    } -result {1 {0 0 1 1}}

# The max_items of each publish of the :2 bundle juliet has written.
proc ::test::ompub::asked {} {
    lmap s [c written] {
        if {[xsearch $s pubsub publish -get @node] ne [::xmpp::client::omemo::bundlesNode v2]} continue
        set n none
        xsearch $s pubsub publish-options x field -script f {
            if {[xsearch $f -get @var] eq "pubsub#max_items"} { set n [xsearch $f value -get body] }
        }
        set n
    }
}

test omemo-publish-first-bundle-waits-for-the-features {the OMEMO 2 bundle of a new device asks max_items "max", which Openfire before OF-3416 never answers: it waits for our server's features, a while, and asks a number when they do not come; with a node there that has "max" it waits for nothing} \
    {*}$common -body {
        set was $::xmpp::client::omemo::FEATURES_WAIT_MS
        set b [::xmpp::client::omemo::bundlesNode v2]
        set out {}
        foreach {how ms} {told 60000 late 50 fits 60000} {
            set ::xmpp::client::omemo::FEATURES_WAIT_MS $ms
            if {$how eq "fits"} { srv form $b {pubsub#access_model open pubsub#max_items max} }
            c own_info ?
            c ready
            ::test::ompub::settle
            lappend out $how [::test::ompub::asked] [::test::ompub::onLists [c omemo device_id]]
            if {$how eq "told"} { c own_info $::xmpp::client::omemo::CONFIG_NODE_MAX }
            if {$how eq "late"} { after 150 {set ::ompub_t 1}; vwait ::ompub_t }
            ::test::ompub::settle
            lappend out [::test::ompub::asked] [::test::ompub::onLists [c omemo device_id]]
            c destroy
            srv destroy
            omemo_fake_server create srv
            omemo_test_client create c -jid $::test::ompub::JULIET
        }
        set out
    } -cleanup {
        set ::xmpp::client::omemo::FEATURES_WAIT_MS $was
        jlog configure -logproc $::ompub_sink
        catch {c destroy}
        catch {srv destroy}
        unset -nocomplain ::ompub_log ::ompub_sink ::ompub_t
    } -result {told {} {0 0} max {1 1} late {} {0 0} 1000 {1 1} fits max {1 1} max {1 1}}

test omemo-publish-unanswered-bundle-goes-up-again {a server that never answers the first publish of a bundle is asked for it after a while: it goes up again, once, and the new device on both lists; one that answers is not asked} \
    {*}$common -body {
        set was $::xmpp::client::omemo::BUNDLE_ANSWER_MS
        set ::xmpp::client::omemo::BUNDLE_ANSWER_MS 50
        set b [::xmpp::client::omemo::bundlesNode v2]
        set out {}
        foreach lost {1 0} {
            if {$lost} { srv hold $b }
            c ready
            ::test::ompub::settle
            if {$lost} { srv swallow c; srv unhold $b }
            set dev [c omemo device_id]
            set early [::test::ompub::onLists $dev]
            foreach _ {1 2} {
                after 150 {set ::ompub_t 1}; vwait ::ompub_t
                ::test::ompub::settle
            }
            lappend out $early [::test::ompub::onLists $dev] [llength [lsearch -all \
                [lmap s [c written] { xsearch $s pubsub publish -get @node }] $b]]
            c destroy
            srv destroy
            omemo_fake_server create srv
            omemo_test_client create c -jid $::test::ompub::JULIET
        }
        set out
    } -cleanup {
        set ::xmpp::client::omemo::BUNDLE_ANSWER_MS $was
        jlog configure -logproc $::ompub_sink
        catch {c destroy}
        catch {srv destroy}
        unset -nocomplain ::ompub_log ::ompub_sink ::ompub_t
    } -result {{0 0} {1 1} 2 {1 1} {1 1} 1}

test omemo-publish-waits-end-with-the-client {a client closed while a bundle waits for the features, or for its answer, leaves no timer behind} \
    {*}$common -body {
        set was [list $::xmpp::client::omemo::FEATURES_WAIT_MS $::xmpp::client::omemo::BUNDLE_ANSWER_MS]
        lassign {40 40} ::xmpp::client::omemo::FEATURES_WAIT_MS ::xmpp::client::omemo::BUNDLE_ANSWER_MS
        set handler [interp bgerror {}]
        set ::ompub_bg {}
        interp bgerror {} {apply {{msg opts} { lappend ::ompub_bg $msg }}}
        foreach asked {? ""} {
            c own_info $asked
            c ready
            ::test::ompub::settle
            c destroy
            srv destroy
            omemo_fake_server create srv
            omemo_test_client create c -jid $::test::ompub::JULIET
        }
        after 120 {set ::ompub_t 1}; vwait ::ompub_t
        set ::ompub_bg
    } -cleanup {
        lassign $was ::xmpp::client::omemo::FEATURES_WAIT_MS ::xmpp::client::omemo::BUNDLE_ANSWER_MS
        interp bgerror {} $handler
        jlog configure -logproc $::ompub_sink
        catch {c destroy}
        catch {srv destroy}
        unset -nocomplain ::ompub_log ::ompub_sink ::ompub_t ::ompub_bg
    } -result {}

test omemo-publish-nothing-encrypted-before-we-are-listed {while our lists wait for our bundles nothing is encrypted from this device (a peer would not find it on our lists), and <SelfReady> wakes the held sends once the lists go out} \
    {*}$common -body {
        srv hold [::xmpp::client::omemo::bundlesNode v2]
        set ::ompub_ready 0
        c bus subscribe ::test::ompub omemo:<SelfReady> {apply {args { incr ::ompub_ready }}}
        c ready
        ::test::ompub::settle
        set before [list [catch {c omemo PlanWith romeo@montague.lit legacy} msg opts] \
            [dict get $opts -errorcode] [string match "our device is not on our * device list yet" $msg]]
        set ::ompub_ready 0
        srv unhold [::xmpp::client::omemo::bundlesNode v2]
        ::test::ompub::settle
        catch {c omemo PlanWith romeo@montague.lit legacy} msg
        list $before [expr {$::ompub_ready > 0}] [string match "our device is not on our*" $msg]
    } -result {{1 TACKY_OMEMO_NOT_READY 1} 1 0}

# -- <Listed>: when others can write to this device --------------------------------

# What <Listed> said since the last `clear`: its profiles, "?" beside those
# told with another device id than device_id's.
proc ::test::ompub::listed {} {
    lmap e [c events <Listed>] {
        set ps [dict get $e -profiles]
        if {[dict get $e -device] != [c omemo device_id]} { lappend ps ? }
        set ps
    }
}

test omemo-listed-after-the-server-has-the-lists {at a first sign-in <Listed> names a version once the server has acknowledged the bundle and the list, not when they were sent, and grows to both} \
    {*}$common -body {
        srv hold [::xmpp::client::omemo::devicesNode v2]
        srv hold [::xmpp::client::omemo::devicesNode legacy]
        c ready
        ::test::ompub::settle
        set sent [llength [lmap s [c written] {
            if {![string match *device* [xsearch $s pubsub publish -get @node]]} continue
            set s
        }]]
        set before [::test::ompub::listed]
        srv unhold [::xmpp::client::omemo::devicesNode legacy]
        ::test::ompub::settle
        set half [::test::ompub::listed]
        srv unhold [::xmpp::client::omemo::devicesNode v2]
        ::test::ompub::settle
        list $sent $before $half [::test::ompub::listed]
    } -result {2 {} legacy {legacy {v2 legacy}}}

test omemo-listed-not-for-a-refused-list {a list or a bundle the server refuses leaves its version out, whatever was sent} \
    {*}$common -body {
        srv refuse [::xmpp::client::omemo::devicesNode v2] forbidden
        ::test::ompub::up
        c omemo pull -event <Listed>
        set list [::test::ompub::listed]
        c disconnect
        c clear
        srv accept [::xmpp::client::omemo::devicesNode v2]
        srv drop $::test::ompub::JBARE [::xmpp::client::omemo::bundlesNode v2]
        srv refuse [::xmpp::client::omemo::bundlesNode v2] forbidden
        c ready
        ::test::ompub::settle
        list $list [::test::ompub::listed]
    } -result {legacy legacy}

test omemo-listed-once-a-connection {a reconnect tells it again once the server was asked, a resumed stream and a bundle put up again do not} \
    {*}$common -body {
        ::test::ompub::up
        c disconnect
        set down [::test::ompub::listed]
        c ready
        set asked [::test::ompub::listed]
        ::test::ompub::settle
        set again [lindex [::test::ompub::listed] end]
        c clear
        c resumed
        ::test::ompub::settle
        foreach p {v2 legacy} { c omemo PublishBundle $p }
        ::test::ompub::settle
        set quiet [::test::ompub::listed]
        c omemo pull -event <Listed>
        list $down $asked $again $quiet [::test::ompub::listed]
    } -result {{} {} {v2 legacy} {} {{v2 legacy}}}

test omemo-listed-overwritten-by-another-device {a list another device of ours writes without this one takes its version away, and gives it back once this device's own is acknowledged} \
    {*}$common -body {
        ::test::ompub::up
        srv hold [::xmpp::client::omemo::devicesNode v2]
        c omemo ApplyDevicelist $::test::ompub::JBARE v2 5151
        ::test::ompub::settle
        set gone [::test::ompub::listed]
        srv unhold [::xmpp::client::omemo::devicesNode v2]
        ::test::ompub::settle
        list $gone [::test::ompub::listed]
    } -result {legacy {legacy {v2 legacy}}}

# Our own list past a peer's bound, as an account of many old installs has it.
proc ::test::ompub::long {n} {
    set ids {}
    for {set i 1} {$i <= $n} {incr i} { lappend ids $i }
    foreach p {v2 legacy} {
        srv put $::test::ompub::JBARE [::xmpp::client::omemo::devicesNode $p] current \
            [::xmpp::client::omemo::deviceListToNode $p $ids {}]
    }
    return $ids
}

# How often $node was published since the last clear_publishes.
proc ::test::ompub::times {node} { llength [lsearch -all -exact -index 1 [srv publishes] $node] }

test omemo-own-list-longer-than-a-peers-bound {a new device of an account whose list names more than MAX_LIST_DEVICES is put on it once, after all the others, and stays quiet} \
    {*}$common -body {
        set ids [::test::ompub::long [expr {$::xmpp::client::omemo::MAX_LIST_DEVICES + 5}]]
        ::test::ompub::up
        set dev [c omemo device_id]
        lmap p {v2 legacy} {
            set node [::xmpp::client::omemo::devicesNode $p]
            set there [::xmpp::client::omemo::deviceListFromNode [srv item $::test::ompub::JBARE $node current]]
            set first [::test::ompub::times $node]
            c omemo ApplyDevicelist $::test::ompub::JBARE $p \
                [::c.omemo.listing ParseDevicelist [j message -from $::test::ompub::JBARE {
                    j event -ns http://jabber.org/protocol/pubsub#event {
                        j items -node $node { j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode $p $there {}] } }
                    }
                }] $p]
            ::test::ompub::settle
            list [expr {$there eq [list {*}$ids $dev]}] $first [::test::ompub::times $node]
        }
    } -result {{1 1 1} {1 1 1}}

test omemo-own-list-full {a list of ours that names MAX_OWN_LIST_DEVICES already is left as it is, with a warning: read up to the bound, it would never show this device} \
    {*}$common -body {
        set ids [::test::ompub::long [expr {$::xmpp::client::omemo::MAX_OWN_LIST_DEVICES + 1}]]
        ::test::ompub::up
        list [lmap p {v2 legacy} {
            set node [::xmpp::client::omemo::devicesNode $p]
            list [::test::ompub::times $node] \
                [expr {[::xmpp::client::omemo::deviceListFromNode [srv item $::test::ompub::JBARE $node current]] eq $ids}]
        }] [llength [lsearch -all [::test::ompub::warnings] {*list is full*}]]
    } -result {{{0 1} {0 1}} 2}

test omemo-listed-nothing-once-retired {a device that takes itself off the lists is on none, and says so} \
    {*}$common -body {
        ::test::ompub::up
        c omemo retireDevice
        ::test::ompub::settle
        ::test::ompub::listed
    } -result {legacy {}}

test omemo-listed-anew-for-a-new-identity {a wiped device's new identity stands nowhere at first, then under both versions} \
    {*}$common -body {
        ::test::ompub::up
        c omemo wipe_own_device -device [c omemo device_id]
        ::test::ompub::settle
        set told [::test::ompub::listed]
        list [expr {"" in $told || "?" in [join $told]}] [lindex $told end]
    } -result {1 {v2 legacy}}

# -- a device just made: its lists right behind its bundles ------------------------

# The OMEMO nodes a first sign-in publishes to while the server answers no
# publish of a bundle, the :2 bundles node's form saying FIELDS: `bundle` or
# `list` each, in the order written; and once it answers, how many lists went
# out in all.
proc ::test::ompub::firstWrites {fields} {
    set b [::xmpp::client::omemo::bundlesNode v2]
    if {$fields ne ""} { srv form $b $fields }
    srv hold $b
    c ready
    settle
    set early [kinds]
    srv unhold $b
    settle
    list $early [llength [lsearch -all [kinds] list]]
}
proc ::test::ompub::kinds {} {
    lmap s [c written] {
        switch -glob -- [xsearch $s pubsub publish -get @node] {
            *bundles* { string cat bundle }
            *device*  { string cat list }
            default   continue
        }
    }
}

test omemo-first-lists-right-behind-the-bundles {where the OMEMO 2 bundles node is configured as our publish asks, a new device's lists are written right behind its bundles, not a round trip later, and once} \
    {*}$common -body {
        ::test::ompub::firstWrites {pubsub#access_model open pubsub#max_items max}
    } -result {{bundle bundle list list} 2}

test omemo-first-lists-wait-where-the-bundle-may-be-refused {a node of another configuration, whose publish is refused first, keeps the lists waiting for the bundles' answers: a peer told of the device before finds no bundle} \
    {*}$common -body {
        set out {}
        foreach fields {
            {pubsub#access_model presence pubsub#max_items max}
            {pubsub#access_model open pubsub#max_items 10}
            {}
        } {
            lappend out [::test::ompub::firstWrites $fields]
            c destroy
            srv destroy
            omemo_fake_server create srv
            omemo_test_client create c -jid $::test::ompub::JULIET
        }
        srv mongoose 1
        lappend out [::test::ompub::firstWrites {}]
    } -result {{{bundle bundle} 2} {{bundle bundle} 2} {{bundle bundle} 2} {{bundle bundle} 2}}

test omemo-first-listing-asked-ahead-survives-a-lost-drop {a second <Ready> with no <Disconnect> before it, our lists still unanswered, asks for them anew and lists the device} \
    {*}$common -body {
        c ready
        c ready
        ::test::ompub::settle
        c omemo pull -event <Listed>
        lindex [::test::ompub::listed] end
    } -result {v2 legacy}

test omemo-first-list-heard-back-as-it-was {the list a new device's publish was built from, told once more by the server while that publish is on its way (it tells our nodes at our presence), is not answered with a second publish; once ours is acknowledged the list is read again, and one another device did write over ours is mended} \
    {*}$common -body {
        set node [::xmpp::client::omemo::devicesNode v2]
        srv put $::test::ompub::JBARE $node current [::xmpp::client::omemo::deviceListToNode v2 5151]
        srv hold $node
        c ready
        ::test::ompub::settle
        c omemo ApplyDevicelist $::test::ompub::JBARE v2 5151
        ::test::ompub::settle
        set count {{} { llength [lsearch -all -exact [lmap s [c written] { xsearch $s pubsub publish -get @node }] [::xmpp::client::omemo::devicesNode v2]] }}
        set once [apply $count]
        srv unhold $node
        ::test::ompub::settle
        set after [apply $count]
        c omemo pull -event <Listed>
        set listed [lindex [::test::ompub::listed] end]
        # Written over in truth: held, and the server keeps the other's.
        c clear
        srv put $::test::ompub::JBARE $node current [::xmpp::client::omemo::deviceListToNode v2 5151]
        c omemo ApplyDevicelist $::test::ompub::JBARE v2 5151
        ::test::ompub::settle
        c omemo pull -event <Listed>
        list $once $after $listed [apply $count] [lindex [::test::ompub::listed] end]
    } -result {1 1 {v2 legacy} 1 {v2 legacy}}

test omemo-first-list-refused-while-another-came {our publish refused after a list without this device came: the list is read again and this device put on it} \
    {*}$common -body {
        set node [::xmpp::client::omemo::devicesNode v2]
        srv put $::test::ompub::JBARE $node current [::xmpp::client::omemo::deviceListToNode v2 5151]
        srv hold $node
        c ready
        ::test::ompub::settle
        c omemo ApplyDevicelist $::test::ompub::JBARE v2 5151
        srv refuse $node internal-server-error
        srv unhold $node
        srv answer c $::test::ompub::JBARE
        srv accept $node
        ::test::ompub::settle
        c omemo pull -event <Listed>
        lindex [::test::ompub::listed] end
    } -result {v2 legacy}
