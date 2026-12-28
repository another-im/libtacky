# tacky_omemo tests: the module over tacky::omemo::ratchet, driven by the stanzas it
# writes and the events it raises. No network: `omemo_fake_server` plays the
# PEP service, and the peer (romeo) is an `omemo_test_peer` -- another
# client's device on the same ratchet.
#
# JIDs follow the XEP convention: juliet@capulet.lit is "us" (the account under
# test), romeo@montague.lit is the peer.
#
# Every test brings its own client and server up; nothing is shared. The
# harness stands in for tacky_client until Phase 3 makes that constructible
# under Tcl 9 (see omemo_harness.tcl).
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness
package require tacky::testhelpers::mock

namespace eval ::test::omemo {
    variable JULIET  juliet@capulet.lit/balcony
    variable JBARE   juliet@capulet.lit
    variable ROMEO   romeo@montague.lit
    variable RDEV    4242
    variable NS_L    eu.siacs.conversations.axolotl
    variable NS_V2   urn:xmpp:omemo:2
    variable NS_EME  urn:xmpp:eme:0
}

set common [list -setup {
    omemo_fake_server create srv
    omemo_test_client create c -jid $::test::omemo::JULIET
    set ::R [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
    set ::test::omemo::events {}
} -cleanup {
    ::test::omemo::cleanup
}]

# One cleanup for every test, so no test can leave a client or server behind
# for the next one. Anything a test creates beyond the common set (c2, ::J2,
# ::R2, ::R3) is torn down here too, which is why no test carries its own -cleanup:
# tcltest keeps only the last -cleanup given, and a per-test one would replace
# this, not add to it.
proc ::test::omemo::cleanup {} {
    foreach v {::R ::J2 ::R2 ::R3} {
        if {[info exists $v]} { catch {[set $v] destroy} }
    }
    catch {c2 destroy}
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::R ::J2 ::R2 ::R3 ::got
    set ::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS 10000
    set ::xmpp::client::omemo::NEW_DEVICE_RETRY_MS 5000
    set ::xmpp::client::omemo::LIST_RETRY_MS 5000
    set ::xmpp::client::omemo::HEAL_WINDOW_MS 60000
    set ::xmpp::client::omemo::PROVISIONAL_MAX 8
    set ::xmpp::client::omemo::UNLISTED_HOLD_MS 10000
    set ::xmpp::client::omemo::SPK_FORGET_DELAY_MS 300000
    set ::xmpp::client::omemo::BUNDLE_MAX_AGE_MS 240000
    set ::xmpp::client::omemo::SPENT_GRACE_MS 300000
    set ::xmpp::client::omemo::REPUBLISH_MIN_MS 300000
    set ::xmpp::client::omemo::REPUBLISH_URGENT_MS 30000
    set ::xmpp::client::omemo::REPUBLISH_URGENT_SPENT 50
    set ::xmpp::client::omemo::SPENT_FULL_UNPUB 75
    set ::xmpp::client::omemo::SPENT_FULL_REPUBLISH_MS 5000
    set ::xmpp::client::omemo::KEX_BUDGET 10
    set ::xmpp::client::omemo::KEX_BUDGET_STRANGER 3
    set ::xmpp::client::omemo::HEAL_JID_MAX 8
    set ::xmpp::client::omemo::LIST_REFETCH_MS 30000
    if {[tacky::clock frozen]} { tacky::clock thaw -drop }
}

# ---- helpers ------------------------------------------------------------------

# Answer everything the client wrote, letting `after idle` and timers run in
# between, until a round answers nothing.
proc ::test::omemo::settle {{client c}} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer $client $JBARE] == 0} {
            update
            if {[srv answer $client $JBARE] == 0} return
        }
    }
}

# Connect juliet and let the initial round trips (own lists, own bundles, the
# publishes they trigger) finish.
proc ::test::omemo::up {} {
    c ready
    settle
}

# An identity's first bundles are small and are filled up FIRST_FILL_MS after
# (PublishFirstBundles): done now, for a case about what stands later.
proc ::test::omemo::filled {} {
    foreach p $::xmpp::client::omemo::PROFILES { c omemo PublishBundle $p }
    settle
}

# How many pre-keys our bundles on the server offer, OMEMO 2's first.
proc ::test::omemo::offered {} {
    variable JBARE
    set dev [c omemo device_id]
    list [llength [xsearch [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2] $dev] prekeys pk]] \
        [llength [xsearch [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] prekeys preKeyPublic]]
}

# Make romeo sendable-to: the first encrypt kicks the fetches, settle answers them.
proc ::test::omemo::warm {} {
    variable ROMEO
    catch {c omemo encrypt $ROMEO warm-up}
    settle
}

proc ::test::omemo::pause {ms} {
    set ::test::omemo::tick 0
    after $ms {set ::test::omemo::tick 1}
    vwait ::test::omemo::tick
}

# Romeo's server-side keys, under one profile.
proc ::test::omemo::romeoOffers {{p legacy}} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode $p] current \
        [::xmpp::client::omemo::deviceListToNode $p [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode $p $RDEV] [expr {$p eq "v2" ? $RDEV : "current"}] \
        [::xmpp::client::omemo::bundleToNode [$::R bundle $p]]
}

# Romeo learns juliet's keys from what she published -- so this also checks
# that her published bundle is one another client can consume.
proc ::test::omemo::romeoLearnsJuliet {{p legacy} {acct ""}} {
    variable JBARE; variable ROMEO; variable RDEV
    if {$acct eq ""} { set acct $::R }
    set dev [c omemo device_id]
    $acct set_device_list $JBARE $p [list $dev]
    $acct set_device_list $ROMEO $p [list $RDEV]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode $p $dev] [expr {$p eq "v2" ? $dev : "current"}]]
    if {$bundle eq ""} { error "juliet published no $p bundle" }
    $acct set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle $p]
}

# A live <message/> from romeo carrying $text, as his client would send it:
# ciphertext, cleartext fallback, EME marker, stanza-id. `outer` are nodes put
# beside the ciphertext -- what a server on the path could add.
proc ::test::omemo::romeoSends {text {p legacy} {acct ""} {outer {}}} {
    variable JULIET; variable JBARE; variable ROMEO
    if {$acct eq ""} { set acct $::R }
    # Under :2 the text rides in an SCE envelope addressed to juliet.
    set pt [expr {$p eq "v2" ? [$acct envelope $text $JBARE]
        : [encoding convertto utf-8 $text]}]
    set r [$acct encrypt $p [list $JBARE] $pt]
    set enc [::xmpp::client::omemo::encToNode [dict get $r enc]]
    return [j message -from $ROMEO/garden -to $JULIET -type chat -id m[incr ::test::omemo::seq] {
        j #as-is $enc
        j encryption -ns urn:xmpp:eme:0 -namespace [::xmpp::client::omemo::ns $p] -name OMEMO
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::test::omemo::seq -by $JBARE
        foreach n $outer { j #as-is $n }
    }]
}

# A working session both ways: romeo's key exchange read, juliet's reply read
# by romeo, so romeo's next message is a plain SignalMessage on it.
proc ::test::omemo::acknowledged {} {
    variable ROMEO; variable JBARE
    romeoLearnsJuliet
    romeoOffers legacy
    c feed [romeoSends hello]
    warm
    set node [c omemo encrypt $ROMEO ack]
    set d [$::R decrypt $JBARE [::xmpp::client::omemo::encFromNode $node]]
    if {[dict get $d status] ne "ok"} { error "romeo cannot read juliet's reply: $d" }
    settle
}

# The same message with the MAC of juliet's key damaged: the ratchet refuses
# it (crypto), which is the broken session a heal is for.
proc ::test::omemo::breakKey {msg} {
    set rid [c omemo device_id]
    set children {}
    foreach c [dict get $msg children] {
        if {[dict get $c tag] eq "encrypted"} {
            set inner {}
            foreach cc [dict get $c children] {
                if {[dict get $cc tag] eq "header"} {
                    set keys {}
                    foreach k [dict get $cc children] {
                        if {[xsearch $k -get @rid] eq $rid} {
                            binary scan [binary decode base64 [dict get $k body]] cu* bytes
                            lset bytes end [expr {[lindex $bytes end] ^ 1}]
                            dict set k body [binary encode base64 [binary format cu* $bytes]]
                        }
                        lappend keys $k
                    }
                    dict set cc children $keys
                }
                lappend inner $cc
            }
            dict set c children $inner
        }
        lappend children $c
    }
    dict set msg children $children
    return $msg
}

# The same message with its payload damaged: the key unwraps, the body does not.
proc ::test::omemo::corrupt {msg} {
    set children {}
    foreach c [dict get $msg children] {
        if {[dict get $c tag] eq "encrypted"} {
            set inner {}
            foreach cc [dict get $c children] {
                if {[dict get $cc tag] eq "payload"} {
                    set b [dict get $cc body]
                    set first [expr {[string index $b 0] eq "A" ? "B" : "A"}]
                    dict set cc body $first[string range $b 1 end]
                }
                lappend inner $cc
            }
            dict set c children $inner
        }
        lappend children $c
    }
    dict set msg children $children
    return $msg
}

proc ::test::omemo::errcode {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $::errorCode }
    return OK
}

# Written IQ fetches (pubsub items) of $node, to $jid.
proc ::test::omemo::fetchesOf {jid node} {
    set n 0
    foreach s [c written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "get"} continue
        set to [xsearch $s -get @to]
        if {$to ne $jid && !($to eq "" && $jid eq $::test::omemo::JBARE)} continue
        if {[xsearch $s pubsub items -get @node] eq $node} { incr n }
    }
    return $n
}

# $msg with its fallback <body/> taken out: what a sealed signal looks like.
proc ::test::omemo::withoutBody {msg} {
    dict set msg children [lmap c [dict get $msg children] {
        if {[dict get $c tag] eq "body"} continue
        set c
    }]
    return $msg
}

proc ::test::omemo::bodies {} {
    lmap s [c delivered] { xsearch $s body -get body }
}

# Subscribe to a bus event, collecting its args in ::test::omemo::events.
proc ::test::omemo::watch {event} {
    c bus subscribe test-$event $event [list apply {{event args} {
        lappend ::test::omemo::events [list $event {*}$args]
    }} $event]
}
proc ::test::omemo::busEvents {event} {
    lmap e $::test::omemo::events {
        if {[lindex $e 0] ne $event} continue
        lrange $e 1 end
    }
}

# ---- identity and publication -------------------------------------------------

test omemo-identity-generated-on-ready {an identity appears at <Ready> and is stored} \
    {*}$common -body {
        set before [c omemo device_id]
        ::test::omemo::up
        set d [c omemo device_id]
        set rows [[c store] module_prefix [c account_id] omemo]
        list before $before nonzero [expr {$d > 0}] width [expr {$d < (1 << 31)}] \
            fp [regexp {^[0-9a-f]{64}$} [c omemo own_fingerprint]] \
            identity [dict exists $rows ratchet] \
            prekeys [::test::omemo::offered]
    } -result {before 0 nonzero 1 width 1 fp 1 identity 1 prekeys {25 25}}

test omemo-first-bundles-are-small-and-not-read-first {the bundles of a device just made go out at once, no read of them before, with a part of their pre-keys, so that the lists come up soon under a server's rate limit; the rest follow} \
    {*}$common -body {
        set was $::xmpp::client::omemo::FIRST_FILL_MS
        set ::xmpp::client::omemo::FIRST_FILL_MS 300
        try {
            ::test::omemo::up
        } finally { set ::xmpp::client::omemo::FIRST_FILL_MS $was }
        set reads [lsearch -all -inline -glob [lmap s [c written] { xsearch $s pubsub items -get @node }] *bundles*]
        set first [::test::omemo::offered]
        ::test::omemo::pause 500
        ::test::omemo::settle
        list $reads $first [::test::omemo::offered]
    } -result {{} {25 25} {100 100}}

test omemo-first-bundles-of-a-session-that-ended-are-filled-at-the-next {a device whose first session ended before its bundles were filled puts the whole ones up at the next connect, still on its lists} \
    {*}$common -body {
        ::test::omemo::up
        srv clear_publishes
        c disconnect
        ::test::omemo::up
        list [::test::omemo::offered] [lsearch -glob [srv publishes] *device*]
    } -result {{100 100} -1}

test omemo-identity-is-told-behind-its-bundles {<IdentityReady>, at which other modules publish, comes once the first bundles are written} \
    {*}$common -body {
        set ::omemo_at_ready {}
        c bus subscribe ::test::omemo omemo:<IdentityReady> {apply {args {
            lappend ::omemo_at_ready [llength [lsearch -all -glob [lmap s [c written] {
                xsearch $s pubsub publish -get @node }] *bundles*]]
        }}}
        ::test::omemo::up
        set at $::omemo_at_ready
        unset ::omemo_at_ready
        set at
    } -result 2

# omemo FirstListing: 1 from a new device's <Ready> until its lists went out;
# omemo:<ListsOut> ends it.
test omemo-first-listing-holds-until-the-lists-went-out {others' publishes are asked to wait while a new device is put on its lists, FIRST_LIST_HOLD_MS at most, and never for a device made before} \
    {*}$common -body {
        set ::omemo_out 0
        c bus subscribe ::test::omemo omemo:<ListsOut> {apply {args { incr ::omemo_out }}}
        srv hold [::xmpp::client::omemo::bundlesNode v2]
        c ready
        ::test::omemo::settle
        set held [list [c omemo FirstListing] $::omemo_out]
        srv unhold [::xmpp::client::omemo::bundlesNode v2]
        ::test::omemo::settle
        lappend held [c omemo FirstListing] $::omemo_out
        c disconnect
        c ready
        lappend held [c omemo FirstListing] $::omemo_out
        set was $::xmpp::client::omemo::FIRST_LIST_HOLD_MS
        set ::xmpp::client::omemo::FIRST_LIST_HOLD_MS 100
        omemo_test_client create c2 -jid juliet@capulet.lit/other
        try {
            c2 ready
            lappend held [c2 omemo FirstListing]
            ::test::omemo::pause 300
            lappend held [c2 omemo FirstListing]
        } finally {
            set ::xmpp::client::omemo::FIRST_LIST_HOLD_MS $was
            unset ::omemo_out
        }
        set held
    } -result {1 0 0 1 0 1 1 0}

# Each profile's bundle is on the server before the list that names this
# device (XEP-0384 has a new device do so): a peer told of the device by the
# list's +notify fetches the bundle at once, and one that finds nothing
# leaves the device out of its sends for its whole connection. The order of
# what the fake server took, per profile: bundle (this device's) or list.
proc ::test::omemo::publishOrder {} {
    set dev [c omemo device_id]
    lmap p $::xmpp::client::omemo::PROFILES {
        set order {}
        foreach pub [srv publishes] {
            set node [lindex $pub 1]
            if {$node eq [::xmpp::client::omemo::devicesNode $p]} { lappend order list }
            if {$node eq [::xmpp::client::omemo::bundlesNode $p $dev]} { lappend order bundle }
        }
        set order
    }
}

test omemo-bundle-is-published-before-the-list {a new device, and one whose list and bundle the server lost, publish each profile's bundle before the list that names it} \
    {*}$common -body {
        ::test::omemo::up
        set first [::test::omemo::publishOrder]
        foreach p $::xmpp::client::omemo::PROFILES {
            srv drop $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode $p]
            srv drop $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode $p [c omemo device_id]]
        }
        srv clear_publishes
        c disconnect
        ::test::omemo::up
        set want [lrepeat [llength $::xmpp::client::omemo::PROFILES] {bundle list}]
        list [expr {$first eq $want}] [expr {[::test::omemo::publishOrder] eq $want}]
    } -result {1 1}

test omemo-reconnect-publishes-nothing-when-server-is-current {a reconnect against an up-to-date server writes no publish} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::filled
        srv clear_publishes
        c disconnect
        ::test::omemo::up
        srv publishes
    } -result {}

test omemo-stale-bundle-is-republished {a bundle on the server that differs from ours is replaced} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::filled
        set dev [c omemo device_id]
        set node [::xmpp::client::omemo::bundlesNode legacy $dev]
        # Someone else's bundle under our node.
        srv put $::test::omemo::JBARE $node current \
            [::xmpp::client::omemo::bundleToNode [$::R bundle legacy]]
        srv clear_publishes
        c disconnect
        ::test::omemo::up
        set romeos [$::R bundle legacy]
        set published [::xmpp::client::omemo::bundleFromNode \
            [srv item $::test::omemo::JBARE $node current] legacy]
        list [lmap p [srv publishes] { lindex $p 1 }] \
            [expr {![::xmpp::client::omemo::sameBundle $published $romeos]}]
    } -match glob -result {eu.siacs.conversations.axolotl.bundles:* 1}

# Two shapes a real peer produced on 2026-09-18 that no fixture ever had, both
# of which cost us the whole publication and so the device with it.
test omemo-bundle-keeps-a-uint32-prekey-id {a pre-key id above 2^31 is kept, not refused} \
    {*}$common -body {
        set b [$::R bundle legacy]
        set pks [dict get $b prekeys]
        dict set b prekeys [lreplace $pks 0 0 [dict replace [lindex $pks 0] id 0xfffffffe]]
        set back [::xmpp::client::omemo::bundleFromNode [::xmpp::client::omemo::bundleToNode $b] legacy]
        set ids [lmap k [dict get $back prekeys] { dict get $k id }]
        list [llength $ids] [expr {0xfffffffe in $ids}]
    } -result {100 1}

test omemo-bundle-skips-one-unusable-prekey {an unusable id loses its own key, not the bundle} \
    {*}$common -body {
        set b [$::R bundle legacy]
        set pks [dict get $b prekeys]
        dict set b prekeys [lreplace $pks 0 0 [dict replace [lindex $pks 0] id 0]]
        # The skipped ids come back to the caller rather than being logged
        # here: only the caller knows which peer and which device they are.
        set back [::xmpp::client::omemo::bundleFromNode \
            [::xmpp::client::omemo::bundleToNode $b] legacy skipped]
        # 99 keys left, and the bundle is still taken.
        list [llength [dict get $back prekeys]] $skipped \
             [catch {c.omemo.bundling SetBundle stranger@example.com 7 $back}]
    } -result {99 0 0}

test omemo-bundle-empty-field-is-named {a device that published nothing gets its own code} \
    {*}$common -body {
        set b [$::R bundle legacy]
        dict set b identity_key ""
        catch {::xmpp::client::omemo::bundleFromNode \
            [::xmpp::client::omemo::bundleToNode $b] legacy} err opts
        list [lrange [dict get $opts -errorcode] 0 1] $err
    } -result {{TACKY_OMEMO EMPTY_BUNDLE} {bundle's identity is empty}}

test omemo-selfready-on-bus {own lists settled publishes omemo:<SelfReady>} \
    {*}$common -body {
        ::test::omemo::watch omemo:<SelfReady>
        ::test::omemo::up
        expr {[llength [::test::omemo::busEvents omemo:<SelfReady>]] > 0}
    } -result 1

test omemo-notify-features-registered {caps advertises +notify for both device list nodes, and since 1.4.0-rc2 XEP-0434/0450's trust messages, auto trust being on by default} \
    {*}$common -body {
        lsort [c features]
    } -result {eu.siacs.conversations.axolotl.devicelist+notify urn:xmpp:atm:1 urn:xmpp:omemo:2:devices+notify urn:xmpp:tm:1}

test omemo-identity-persists-across-clients {a second client on the same store has the same identity without <Ready>} \
    {*}$common -body {
        ::test::omemo::up
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store [c store]
        list [expr {[c2 omemo device_id] == [c omemo device_id]}] \
             [expr {[c2 omemo own_fingerprint] eq [c omemo own_fingerprint]}]
    } -result {1 1}

test omemo-offline-getters-answer {getters answer before <Ready>} \
    {*}$common -body {
        list [c omemo account_jid] [c omemo own_fingerprint] [c omemo blind_trust] \
             [c omemo trust_list -jid $::test::omemo::ROMEO] [c omemo device_list -jid $::test::omemo::ROMEO]
    } -result {juliet@capulet.lit {} 1 {} {}}

test omemo-tackymethod-callback {a tackymethod answers through -command} \
    {*}$common -body {
        ::test::omemo::up
        set ::got ""
        c omemo device_id -command {apply {{r} {set ::got $r}}}
        expr {$::got == [c omemo device_id]}
    } -result 1

# ---- outgoing --------------------------------------------------------------------

test omemo-encrypt-fetches-then-succeeds {encrypt is NOT_READY until lists and bundle arrive, then wraps for the peer} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::watch omemo:<DevicelistResolved>
        ::test::omemo::watch omemo:<SessionReady>
        set first [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO "hi romeo"}]
        set fetchedLists [list \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy]] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode v2]]]
        ::test::omemo::romeoOffers legacy
        ::test::omemo::settle
        set node [c omemo encrypt $::test::omemo::ROMEO "hi romeo"]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]]
        list $first $fetchedLists \
            resolved [llength [::test::omemo::busEvents omemo:<DevicelistResolved>]] \
            ready [expr {[llength [::test::omemo::busEvents omemo:<SessionReady>]] > 0}] \
            ns [dict get $node ns] sid [expr {[xsearch $node header -get @sid] == [c omemo device_id]}] \
            rid [xsearch $node header key -get @rid] \
            romeo [dict get $d status] [encoding convertfrom utf-8 [dict get $d plaintext]]
    } -result [list TACKY_OMEMO_NOT_READY \
        {1 0} resolved 1 \
        ready 1 ns eu.siacs.conversations.axolotl sid 1 rid 4242 romeo ok {hi romeo}]

test omemo-encrypt-terminal-without-devices {a peer with no OMEMO nodes is TERMINAL once both lists are known} \
    {*}$common -body {
        ::test::omemo::up
        set first [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
        ::test::omemo::settle
        list $first [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_TERMINAL}

test omemo-encrypt-before-ready {encrypt before the account exists is NOT_READY, not an error} \
    {*}$common -body {
        ::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}
    } -result TACKY_OMEMO_NOT_READY

test omemo-encrypt-includes-own-other-devices {our other devices are recipients too, this device not: nothing reads our own messages back, and its self-session's key exchange would ride in every message (2026-10-30)} \
    {*}$common -body {
        ::test::omemo::up
        set ::J2 [omemo_peer $::test::omemo::JBARE 999]
        set dev [c omemo device_id]
        srv put $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $dev 999]]
        srv put $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode legacy 999] current \
            [::xmpp::client::omemo::bundleToNode [$::J2 bundle legacy]]
        ::test::omemo::romeoOffers legacy
        c disconnect
        ::test::omemo::up
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set node [c omemo encrypt $::test::omemo::ROMEO "to both"]
        set d [$::J2 decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]]
        # The sender's own key (its session with itself) is not among them.
        set rids [lsort -integer [xsearch $node header key -gather @rid]]
        set mine [expr {$dev in $rids}]
        set rids [lsearch -all -inline -not -integer $rids $dev]
        list $rids [dict get $d status] self $mine
    } -result {{999 4242} ok self 0}

test omemo-note-to-self-alone-is-sealed-to-this-device {a note to oneself from an account with no other device is still sealed, to this device alone} \
    {*}$common -body {
        ::test::omemo::up
        set node [c omemo encrypt $::test::omemo::JBARE "to me"]
        list [expr {[xsearch $node header key -gather @rid] eq [list [c omemo device_id]]}] \
            [llength [xsearch $node payload]]
    } -result {1 1}

test omemo-bundle-timeout-gives-up-on-device {an unanswered bundle fetch fails the device instead of holding the chat: the send that finds no one else asks once more, and when that times out too, fails} \
    {*}$common -body {
        set ::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS 60
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        srv mute [::xmpp::client::omemo::bundlesNode legacy $::test::omemo::RDEV]
        ::test::omemo::watch omemo:<SessionReady>
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set during [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
        ::test::omemo::pause 150
        set again [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
        ::test::omemo::pause 150
        list $during $again [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}] \
            [expr {[llength [::test::omemo::busEvents omemo:<SessionReady>]] > 0}]
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_NOT_READY TACKY_OMEMO_TERMINAL 1}

# ---- a message before there is an identity -------------------------------------
#
# A new account still reading its own lists (or a build without the
# library) has no identity, so nothing can be keyed for it: a message, 1:1
# or a room's, live or archived, gets the not_for_us placeholder rather than
# being dropped as malformed (audit finding 6).

# Romeo's message turned into a room's: from lab@chat.capulet.lit/romeo.
proc ::test::omemo::asRoomMessage {msg} {
    dict set msg attrs from lab@chat.capulet.lit/romeo
    dict set msg attrs type groupchat
    return $msg
}

test omemo-no-identity-message-is-a-placeholder {before this device has an identity, a 1:1 message, a room's and an archived one are each the not_for_us placeholder, and the live ones are told as <DecryptFailed>} \
    {*}$common -body {
        # Romeo's client keys it for the devices it knows of ours; there is
        # none of this one, which has published nothing.
        set msg [j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET \
                -type chat -id nk1 {
            j encrypted -ns $::test::omemo::NS_L {
                j header -sid $::test::omemo::RDEV {
                    j key -rid 1 -body AAAA
                    j iv -body AAAAAAAAAAAAAAAA
                }
                j payload -body AAAA
            }
            j body -body $::xmpp::client::omemo::FALLBACK_BODY
            j stanza-id -ns urn:xmpp:sid:0 -id sid-nk1 -by $::test::omemo::JBARE
        }]
        set before [c omemo device_id]
        c feed $msg
        set room [c omemo decryptRoomMessage lab@chat.capulet.lit [::test::omemo::asRoomMessage $msg]]
        set mamRoom [c omemo decryptForwarded [::test::omemo::asRoomMessage $msg]]
        set mam [c omemo decryptForwarded $msg]
        set ph [dict get $::xmpp::client::omemo::DECRYPT_FAILED not_for_us]
        list $before [expr {[::test::omemo::bodies] eq [list $ph]}] \
            [expr {[xsearch $room body -get body] eq $ph}] \
            [expr {[xsearch $mamRoom body -get body] eq $ph}] \
            [expr {[xsearch $mam body -get body] eq $ph}] \
            [lmap e [c events <DecryptFailed>] {dict get $e -reason}]
    } -result {0 1 1 1 1 {not_for_us not_for_us}}

# ---- a device list fetch that fails ------------------------------------------
#
# A peer's list whose fetch fails for a passing reason (a timeout, which the
# iq module answers itself, or any wait-type error) is no answer: it stays
# unknown, the send waits, and the list is asked for again, by a timer and by
# the next send. Only the server's settled answer (item-not-found, forbidden,
# no PEP...) is recorded as an empty list and makes the send TERMINAL.

# The last device list request of $jid's $p list juliet wrote.
proc ::test::omemo::listIq {jid p} {
    set last ""
    foreach s [c written] {
        if {[dict get $s tag] ne "iq"} continue
        if {[xsearch $s -get @to] ne $jid} continue
        if {[xsearch $s pubsub items -get @node] eq [::xmpp::client::omemo::devicesNode $p]} { set last $s }
    }
    return $last
}

# Answer romeo's last legacy list request with an error of $type and $cond.
proc ::test::omemo::failRomeoList {type cond} {
    set iq [listIq $::test::omemo::ROMEO legacy]
    c feed [j iq -from $::test::omemo::ROMEO -type error -id [xsearch $iq -get @id] {
        j error -type $type { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

test omemo-peer-list-transient-error-recovers {a peer's device list fetch that fails with a timeout does not end every later send for the connection: the next send asks again and goes out} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        set first [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO one}]
        ::test::omemo::failRomeoList wait remote-server-timeout
        ::test::omemo::settle
        # romeo's server is back: the next send should reach him.
        set second [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO two}]
        ::test::omemo::settle
        list $first $second [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO three}]
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_NOT_READY OK}

test omemo-peer-list-transient-error-is-asked-again {a peer's device list that failed for a passing reason is asked for again on its own, and the waiting send is woken when it comes} \
    {*}$common -body {
        set ::xmpp::client::omemo::LIST_RETRY_MS 30
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::watch omemo:<DevicelistResolved>
        catch {c omemo encrypt $::test::omemo::ROMEO one}
        ::test::omemo::failRomeoList cancel internal-server-error
        update
        set before [list [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy]] \
            [llength [::test::omemo::busEvents omemo:<DevicelistResolved>]]]
        ::test::omemo::pause 80
        ::test::omemo::settle
        list $before [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy]] \
            [llength [::test::omemo::busEvents omemo:<DevicelistResolved>]] \
            [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO two}]
    } -result {{1 0} 2 1 OK}

# A message sent while the peer's list, held already, is being read again (a
# chat just opened) waits for the answer.
proc ::test::omemo::romeoAddsDevice {} {
    variable ROMEO; variable RDEV
    romeoOffers legacy
    keyedFor warm-up
    settle
    set ::R2 [omemo_peer $ROMEO 5151]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy 5151] current \
        [::xmpp::client::omemo::bundleToNode [$::R2 bundle legacy]]
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $RDEV 5151]]
}

# The devices a message to romeo is keyed for, or its errorcode.
proc ::test::omemo::keyedFor {text} {
    variable ROMEO
    if {[catch {c omemo encrypt_message $ROMEO $text} nodes opts]} { return [dict get $opts -errorcode] }
    lsort [lmap k [xsearch [lindex $nodes 0] header key] { xsearch $k -get @rid }]
}

test omemo-send-waits-for-a-list-being-read {a message sent while the peer's list is read again waits for it, is woken, and is keyed for the device the read brought; with no read out nothing waits} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoAddsDevice
        set before [::test::omemo::keyedFor zero]
        ::test::omemo::watch omemo:<DevicelistResolved>
        c omemo prepare_chat -jid $::test::omemo::ROMEO
        set during [::test::omemo::keyedFor one]
        ::test::omemo::settle
        list $before $during [expr {[llength [::test::omemo::busEvents omemo:<DevicelistResolved>]] > 0}] \
            [::test::omemo::keyedFor two]
    } -result {4242 TACKY_OMEMO_NOT_READY 1 {4242 5151}}

test omemo-send-waits-for-a-slow-list-read-no-longer {a read of the peer's list nobody answers holds a message LIST_SEND_WAIT_MS, and the message goes by the list held; one that fails lets it go at once} \
    {*}$common -body {
        set keep $::xmpp::client::omemo::LIST_SEND_WAIT_MS
        try {
            ::test::omemo::up
            ::test::omemo::romeoAddsDevice
            c omemo prepare_chat -jid $::test::omemo::ROMEO
            set ::xmpp::client::omemo::LIST_SEND_WAIT_MS 30
            ::test::omemo::watch omemo:<DevicelistResolved>
            set out [list [::test::omemo::keyedFor one]]
            ::test::omemo::pause 80
            lappend out [expr {[llength [::test::omemo::busEvents omemo:<DevicelistResolved>]] > 0}] \
                [::test::omemo::keyedFor two]
            c disconnect
            c clear
            c ready
            ::test::omemo::settle
            ::test::omemo::keyedFor warm-up
            ::test::omemo::settle
            c clear
            set ::xmpp::client::omemo::LIST_SEND_WAIT_MS 5000
            c omemo prepare_chat -jid $::test::omemo::ROMEO
            lappend out [::test::omemo::keyedFor three]
            foreach p {legacy v2} {
                set iq [::test::omemo::listIq $::test::omemo::ROMEO $p]
                c feed [j iq -from $::test::omemo::ROMEO -type error -id [xsearch $iq -get @id] {
                    j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
            lappend out [::test::omemo::keyedFor four]
        } finally {
            set ::xmpp::client::omemo::LIST_SEND_WAIT_MS $keep
        }
    } -result {TACKY_OMEMO_NOT_READY 1 4242 TACKY_OMEMO_NOT_READY {4242 5151}}

test omemo-a-list-read-begun-as-another-ends-holds-a-send-no-longer-than-its-time {the peer's list is asked for again as the word of the last read comes, and a message waits for that second read: LIST_SEND_WAIT_MS as for any, though nobody answers it} \
    {*}$common -body {
        set keep $::xmpp::client::omemo::LIST_SEND_WAIT_MS
        try {
            ::test::omemo::up
            ::test::omemo::romeoAddsDevice
            c omemo prepare_chat -jid $::test::omemo::ROMEO
            set out [list [::test::omemo::keyedFor one]]
            set ::xmpp::client::omemo::LIST_SEND_WAIT_MS 200
            c bus subscribe test-again omemo:<Devicelist> {apply {args {
                c bus unsubscribe test-again
                # Only the read of the list just heard of is out again.
                c omemo FetchDevicelist $::test::omemo::ROMEO legacy
                set ::test::omemo::second [::test::omemo::keyedFor two]
            }}}
            srv answer c $::test::omemo::JBARE
            update
            lappend out $::test::omemo::second
            ::test::omemo::watch omemo:<DevicelistResolved>
            ::test::omemo::pause 400
            lappend out [expr {[llength [::test::omemo::busEvents omemo:<DevicelistResolved>]] > 0}]
        } finally {
            set ::xmpp::client::omemo::LIST_SEND_WAIT_MS $keep
        }
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_NOT_READY 1}

test omemo-peer-list-retries-are-bounded {a peer whose list keeps failing is asked again LIST_RETRIES times, then only by a send} \
    {*}$common -body {
        set ::xmpp::client::omemo::LIST_RETRY_MS 5
        set ::xmpp::client::omemo::LIST_RETRIES 3
        try {
            ::test::omemo::up
            catch {c omemo encrypt $::test::omemo::ROMEO one}
            for {set i 0} {$i < 6} {incr i} {
                ::test::omemo::failRomeoList wait remote-server-timeout
                ::test::omemo::pause 60
            }
            set n [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy]]
            catch {c omemo encrypt $::test::omemo::ROMEO two}
            list $n [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy]]
        } finally {
            set ::xmpp::client::omemo::LIST_RETRIES 5
        }
    } -result {4 5}

test omemo-peer-list-settled-refusal-is-terminal {a peer's device list the server refuses for good (forbidden) is taken as empty: the send fails at once rather than waiting} \
    {*}$common -body {
        ::test::omemo::up
        set first [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO one}]
        ::test::omemo::failRomeoList auth forbidden
        ::test::omemo::settle
        list $first [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO two}]
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_TERMINAL}

# Interop #9 C48: Prosody answers a JID the peer blocked service-unavailable
# on its device lists; after the unblock (XEP-0191 §3.4, no event to this
# side) a send asks again once the refusal is LIST_REFUSED_RECHECK_MS old.
test omemo-peer-list-refusal-is-asked-again-by-a-later-send {a peer's list recorded empty from a refusal other than item-not-found is fetched again by a send once the refusal is old, and the send goes out when the list comes} \
    {*}$common -body {
        set keep $::xmpp::client::omemo::LIST_REFUSED_RECHECK_MS
        try {
            ::test::omemo::up
            set first [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO one}]
            ::test::omemo::failRomeoList cancel service-unavailable
            ::test::omemo::settle
            # Fresh: the send fails, nothing is asked again.
            set second [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO two}]
            set node [::xmpp::client::omemo::devicesNode legacy]
            set n [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
            # romeo unblocked us; the refusal is old by now.
            set ::xmpp::client::omemo::LIST_REFUSED_RECHECK_MS 0
            ::test::omemo::romeoOffers legacy
            set third [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO three}]
            set m [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
            ::test::omemo::settle
            list $first $second $third [expr {$m - $n}] \
                [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO four}]
        } finally {
            set ::xmpp::client::omemo::LIST_REFUSED_RECHECK_MS $keep
        }
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_TERMINAL TACKY_OMEMO_NOT_READY 1 OK}

# A peer we share no presence subscription with sends us no +notify: a list
# read empty (its devices retired, a new one not listed yet) stays so for the
# connection unless a send asks again once the read is LIST_EMPTY_RECHECK_MS
# old.
test omemo-peer-list-read-empty-is-asked-again-by-a-later-send {a peer's list read empty is fetched again by a send once the read is old, and the send goes out when the list names a device} \
    {*}$common -body {
        set keep $::xmpp::client::omemo::LIST_EMPTY_RECHECK_MS
        try {
            ::test::omemo::up
            set node [::xmpp::client::omemo::devicesNode legacy]
            srv put $::test::omemo::ROMEO $node current \
                [::xmpp::client::omemo::deviceListToNode legacy {}]
            set first [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO one}]
            ::test::omemo::settle
            # Fresh: the send fails, nothing is asked again.
            set second [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO two}]
            set n [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
            # romeo's new device lists itself; no event comes; the read is old.
            ::test::omemo::romeoOffers legacy
            set ::xmpp::client::omemo::LIST_EMPTY_RECHECK_MS 0
            set third [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO three}]
            set m [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
            ::test::omemo::settle
            list $first $second $third [expr {$m - $n}] \
                [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO four}]
        } finally {
            set ::xmpp::client::omemo::LIST_EMPTY_RECHECK_MS $keep
        }
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_TERMINAL TACKY_OMEMO_NOT_READY 1 OK}

# A new account reads its own lists before it draws a device id. A server
# that refuses them for good, or keeps failing them, must not leave it
# without an identity for the whole connection (dropping every message):
# it goes ahead with the lists it could read and publishes its own.
proc ::test::omemo::refuseOwnLists {rounds type cond} {
    set fetches 0
    for {set i 0} {$i < $rounds} {incr i} {
        foreach s [c written] {
            if {[dict get $s tag] ne "iq"} continue
            set id [xsearch $s -get @id]
            if {[info exists done($id)]} continue
            set done($id) 1
            # Both lists are refused; the legacy one's fetches are counted.
            set node [xsearch $s pubsub items -get @node]
            if {$node in [list [::xmpp::client::omemo::devicesNode legacy] \
                        [::xmpp::client::omemo::devicesNode v2]]
                    && [xsearch $s -get @type] eq "get"} {
                if {$node eq [::xmpp::client::omemo::devicesNode legacy]} { incr fetches }
                c feed [j iq -type error -id $id {
                    j error -type $type { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
        }
        ::test::omemo::pause 60
    }
    return $fetches
}

test omemo-new-account-own-list-refused-gets-identity {a new account whose server refuses its own device list fetch for good (not item-not-found) still gets an OMEMO identity, at once, and publishes its list} \
    {*}$common -body {
        set ::xmpp::client::omemo::NEW_DEVICE_RETRY_MS 30
        c ready
        set fetches [::test::omemo::refuseOwnLists 6 cancel feature-not-implemented]
        # The list goes out once the bundle is published (ListHeld).
        ::test::omemo::settle
        set dev [c omemo device_id]
        set published 0
        foreach s [c written] {
            if {[xsearch $s pubsub publish -get @node] eq [::xmpp::client::omemo::devicesNode legacy]
                    && $dev in [xsearch $s pubsub publish item list device -gather @id]} { incr published }
        }
        list [expr {$dev != 0}] $fetches [expr {$published > 0}]
    } -result {1 1 1}

test omemo-new-account-own-list-failing-gets-identity-after-retries {a new account whose own device list fetch keeps failing for a passing reason asks NEW_DEVICE_RETRIES times more, then gets an identity and publishes its bundle, but not its list: the one it could not read may name our other devices} \
    {*}$common -body {
        set ::xmpp::client::omemo::NEW_DEVICE_RETRY_MS 2
        c ready
        set fetches [::test::omemo::refuseOwnLists 10 wait internal-server-error]
        # The bundle is published and the hold on the list released.
        ::test::omemo::settle
        set dev [c omemo device_id]
        list [expr {$dev != 0}] [expr {$fetches == $::xmpp::client::omemo::NEW_DEVICE_RETRIES + 1}] \
            [lsort -unique [lmap pub [srv publishes] {
                expr {[lindex $pub 1] in [list [::xmpp::client::omemo::bundlesNode legacy $dev] \
                    [::xmpp::client::omemo::bundlesNode v2]] ? "bundle" : "list"}
            }]]
    } -result {1 1 bundle}

test omemo-prepare-chat-warms-peer {prepare_chat fetches lists and bundles and calls back with the devices} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        set ::got ""
        c omemo prepare_chat -jid $::test::omemo::ROMEO -command {apply {{devs} {set ::got $devs}}}
        ::test::omemo::settle
        list $::got [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]] \
            [expr {[dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] fingerprint] eq [$::R fingerprint]}]
    } -result {4242 1 1}

# Audit S15: every prepare_chat is answered -- a second one for the same
# peer while the first waits, and both when the link drops before the
# lists come.
test omemo-prepare-chat-answers-every-caller {two prepare_chat calls for one peer are both answered, once each} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        set ::got {}
        c omemo prepare_chat -jid $::test::omemo::ROMEO -command {apply {{devs} {lappend ::got first $devs}}}
        c omemo prepare_chat -jid $::test::omemo::ROMEO -command {apply {{devs} {lappend ::got second $devs}}}
        ::test::omemo::settle
        set ::got
    } -result {first 4242 second 4242}

test omemo-prepare-chat-answered-on-disconnect {a prepare_chat the link drop cuts short is answered, not left hanging} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        set ::got {}
        c omemo prepare_chat -jid $::test::omemo::ROMEO -command {apply {{devs} {lappend ::got [list answered $devs]}}}
        c disconnect
        ::test::omemo::settle
        set ::got
    } -result {{answered {}}}

# Issue #120: one of the peer's lists read, the other answered with a passing
# error: the send waits, and the host is told for which list.
proc ::test::omemo::halfKnown {} {
    variable ROMEO
    set ::xmpp::client::omemo::LIST_RETRY_MS 40
    up
    romeoOffers legacy
    srv fail_read [::xmpp::client::omemo::devicesNode v2] internal-server-error
}
proc ::test::omemo::toldLists {} {
    lmap e [c events <ChatState>] {
        if {[dict get $e -jid] ne $::test::omemo::ROMEO} continue
        dict get $e -state unknown_lists
    }
}

test omemo-chat-state-names-the-list-a-send-waits-for {while one of a peer's lists cannot be read the send waits, <ChatState> and chat_state name that version, and once it is read they name none and the send goes} \
    {*}$common -body {
        ::test::omemo::halfKnown
        c clear
        set waits [expr {[catch {c omemo encrypt_message $::test::omemo::ROMEO hi}] ? $::errorCode : "sent"}]
        ::test::omemo::settle
        set still [expr {[catch {c omemo encrypt_message $::test::omemo::ROMEO hi}] ? $::errorCode : "sent"}]
        set told [lindex [::test::omemo::toldLists] end]
        set st [c omemo chat_state -jid $::test::omemo::ROMEO]
        srv mend_read [::xmpp::client::omemo::devicesNode v2]
        ::test::omemo::pause 120
        ::test::omemo::settle
        list $waits $still $told [dict get $st unknown_lists] [dict get $st peer_supports] \
            [lindex [::test::omemo::toldLists] end] \
            [expr {[catch {c omemo encrypt_message $::test::omemo::ROMEO hi}] ? $::errorCode : "sent"}]
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_NOT_READY v2 v2 yes {} sent}

test omemo-chat-state-tells-a-list-that-fails-after-a-reconnect {a host last told that every list is known hears it when a list cannot be read on the next connection} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        c omemo prepare_chat -jid $::test::omemo::ROMEO
        ::test::omemo::settle
        set before [dict get [c omemo chat_state -jid $::test::omemo::ROMEO] unknown_lists]
        c disconnect
        ::test::omemo::up
        c clear
        foreach p {v2 legacy} { srv fail_read [::xmpp::client::omemo::devicesNode $p] internal-server-error }
        catch {c omemo encrypt_message $::test::omemo::ROMEO hi}
        ::test::omemo::settle
        list $before [lindex [::test::omemo::toldLists] end]
    } -result {{} {v2 legacy}}

test omemo-chat-state-unknown-lists-follow-the-mode {a list of a version the chat is not written in holds no send and is not named} \
    {*}$common -body {
        ::test::omemo::halfKnown
        c omemo set_mode -jid $::test::omemo::ROMEO -mode legacy
        c omemo prepare_chat -jid $::test::omemo::ROMEO -command {set ::got} -onerror {lappend ::got failed}
        ::test::omemo::settle
        list $::got [dict get [c omemo chat_state -jid $::test::omemo::ROMEO] unknown_lists]
    } -result {4242 {}}

test omemo-prepare-chat-names-the-list-it-could-not-read {prepare_chat fails naming the version whose list could not be read, and answers the devices once it can} \
    {*}$common -body {
        ::test::omemo::halfKnown
        set ::got {}
        c omemo prepare_chat -jid $::test::omemo::ROMEO -command {lappend ::got ok} -onerror {lappend ::got failed}
        ::test::omemo::settle
        srv mend_read [::xmpp::client::omemo::devicesNode v2]
        c omemo prepare_chat -jid $::test::omemo::ROMEO -command {lappend ::got ok} -onerror {lappend ::got failed}
        ::test::omemo::settle
        set ::got
    } -result {failed {the OMEMO 2 (v2) device list of romeo@montague.lit could not be read} ok 4242}

test omemo-prepare-chat-without-an-identity-says-so {before this account has an OMEMO identity prepare_chat fails NOT_READY, blaming none of the peer's lists and asking nothing} \
    {*}$common -body {
        ::test::omemo::romeoOffers legacy
        c clear
        set ::got {}
        catch {c omemo prepare_chat -jid $::test::omemo::ROMEO -command {lappend ::got ok} -onerror {lappend ::got failed}} msg opts
        list [dict getdef $opts -errorcode none] $msg $::got [llength [c written]]
    } -result {{OMEMO NOT_READY} {OMEMO is not ready} {} 0}

# ---- incoming --------------------------------------------------------------------

test omemo-inbound-decrypts-and-reinjects {a live message is decrypted into a plaintext stanza for tacky_message} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c clear
        c feed [::test::omemo::romeoSends "hi juliet"]
        set s [lindex [c delivered] 0]
        set eme [lindex [xsearch $s encryption] 0]
        set rows [[c store] module_prefix [c account_id] omemo session/]
        list n [llength [c delivered]] body [xsearch $s body -get body] \
            decrypted [dict get $s decrypted] fp [expr {[dict get $s sender_fp] eq "claimed:[$::R fingerprint]"}] \
            sid [xsearch $s stanza-id -get @id] eme [dict get $eme attrs namespace] \
            bodies [llength [xsearch $s body]] from [xsearch $s -get @from] \
            session [dict keys $rows] \
            trustlist [llength [c events <TrustList>]] \
            row [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] trust]
    } -result {n 1 body {hi juliet} decrypted 1 fp 1 sid sid-1 eme eu.siacs.conversations.axolotl bodies 1 from romeo@montague.lit/garden session session/legacy/romeo@montague.lit/4242 trustlist 1 row undecided}

# Audit N8: a sender device id written another way (0x1092, 4242 in hex)
# is the same device, not an alias with a row of its own.
test omemo-inbound-device-id-is-canonical {a key exchange under sid 0x1092 is device 4242's, under 4242} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c clear
        set m [::test::omemo::romeoSends "hi juliet"]
        dict set m children [lmap ch [dict get $m children] {
            if {[dict get $ch tag] eq "encrypted"} {
                dict set ch children [lmap h [dict get $ch children] {
                    if {[dict get $h tag] eq "header"} { dict set h attrs sid 0x1092 }
                    set h
                }]
            }
            set ch
        }]
        c feed $m
        set rows [[c store] module_prefix [c account_id] omemo session/]
        list [xsearch [lindex [c delivered] 0] body -get body] [dict keys $rows] \
            [lmap r [c omemo trust_list -jid $::test::omemo::ROMEO] {dict get $r device}]
    } -result {{hi juliet} session/legacy/romeo@montague.lit/4242 4242}

# Audit N9: when the store will not take what a message moved, the ratchet
# goes back to what the store holds -- so the same message, delivered again
# once the store works, still reads -- instead of running ahead of it.
test omemo-inbound-store-failure-undoes-the-move {a decrypt whose save fails leaves the ratchet as it was, and the message reads when it comes again} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c clear
        set m [::test::omemo::romeoSends "hi juliet"]
        set ::failCommit 1
        set probe {apply {{cmd op} {
            if {$::failCommit && [lindex $cmd 1] eq "commit"} { error "disk full" }
        }}}
        set st [c store]
        trace add execution $st enter $probe
        try {
            c feed $m
        } finally {
            trace remove execution $st enter $probe
        }
        set first [xsearch [lindex [c delivered] 0] body -get body]
        set rows [dict keys [[c store] module_prefix [c account_id] omemo session/]]
        c clear
        c feed $m
        list $first $rows [xsearch [lindex [c delivered] 0] body -get body]
    } -result [list {[OMEMO] Could not read message payload} {} {hi juliet}]

test omemo-inbound-consumed-prekey-republishes {a key exchange consumes a pre-key, and the bundle is republished once under each profile (the pre-keys are the device's, offered by both)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        srv clear_publishes
        c feed [::test::omemo::romeoSends a]
        ::test::omemo::settle
        set dev [c omemo device_id]
        set pubs [srv publishes]
        list [llength [lsearch -all -glob $pubs "* [::xmpp::client::omemo::bundlesNode legacy $dev] *"]] \
             [llength [lsearch -all -glob $pubs "* [::xmpp::client::omemo::bundlesNode v2 $dev] *"]]
    } -result {1 1}

# A bounce is our own message coming back (type='error', from the peer, our
# sid, our keys). Read as the peer's it was a device of romeo's with our id, a
# missing session and a heal against a bundle that does not exist; it is the
# message module's, as a failed send.
test omemo-inbound-bounce-is-not-decrypted {a type='error' echo of our own message is left to the message module, not decrypted or healed} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set node [c omemo encrypt $::test::omemo::ROMEO "undeliverable"]
        # Encrypting an own message builds the session with oneself, which
        # consumes a one-time pre-key and schedules a bundle republish (the
        # fix for the self-session pre-key leak); let it flush so what is
        # measured below is the bounce's effect alone.
        ::test::omemo::settle
        c clear
        set bounce [j message -from $::test::omemo::ROMEO -to $::test::omemo::JULIET -type error -id m1 {
            j #as-is $node
            j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
            j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set claimed [c omemo OnMessage $bounce]
        ::test::omemo::settle
        set fetches [lmap s [c written] { xsearch $s pubsub items -get @node }]
        list $claimed [llength [c events <DecryptFailed>]] \
             [llength [lsearch -all -glob $fetches *bundles*]] \
             [llength [lmap s [c written] { if {[dict get $s tag] ne "message"} continue; set s }]] \
             [expr {[c omemo decryptForwarded $bounce] eq $bounce}]
    } -result {0 0 0 0 1}


# ---- a contact's flood of key exchanges (tester's report, 2026-12-08) -------
#
# Every fresh key exchange spends one of our one-time pre-keys. Until the
# fix each one had both profiles' bundles (a hundred pre-keys each) put up
# again at once, and an answer sent, so a contact that kept sending fresh
# ones (a "heal" button held down, a script) filled our stream past
# ejabberd's default c2s shaper and every message we wrote waited behind it.

# $k fresh key exchanges from romeo's one device, each on a session started
# over from our bundle, read live one after the other with the server
# answering in between; the number of each profile's bundle publishes, the
# messages we wrote, the bytes we wrote, and the texts read.
proc ::test::omemo::kexFlood {k {acct ""}} {
    variable JBARE
    if {$acct eq ""} { set acct $::R }
    set dev [c omemo device_id]
    srv clear_publishes
    c clear
    set read {}
    for {set i 1} {$i <= $k} {incr i} {
        $acct forget_session $JBARE $dev legacy
        c feed [::test::omemo::romeoSends "flood $i" legacy $acct]
        ::test::omemo::settle
    }
    foreach s [c delivered] {
        set b [xsearch $s body -get body]
        if {[string match "flood *" $b]} { lappend read $b }
    }
    set pubs [srv publishes]
    set bytes 0
    foreach s [c written] { incr bytes [string length [tacky::core::xml::write $s]] }
    list [llength [lsearch -all -glob $pubs "* [::xmpp::client::omemo::bundlesNode legacy $dev] *"]] \
         [llength [lsearch -all -glob $pubs "* [::xmpp::client::omemo::bundlesNode v2 $dev] *"]] \
         [llength [lmap s [c written] { if {[dict get $s tag] ne "message"} continue; set s }]] \
         $bytes [llength $read]
}

test omemo-kex-flood-is-bounded {thirty fresh key exchanges from a contact, read live one after the other: our bundles go up once, KEX_BUDGET of them are read and answered, the rest spend nothing; we write some 20 KB where each exchange cost 17 KB before (510 KB)} \
    {*}$common -body {
        ::test::omemo::up
        c set_subscription $::test::omemo::ROMEO both
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        lassign [::test::omemo::kexFlood 30] legacy v2 messages bytes read
        puts stderr "KEXFLOOD legacy-publishes $legacy v2-publishes $v2 messages $messages bytes $bytes read $read"
        list $legacy $v2 $read [expr {$messages <= 12}] [expr {$bytes < 40000}]
    } -result {1 1 10 1 1}

# Our bundles go up at once after a quiet REPUBLISH_MIN_MS, then once that
# long after: the exchanges between share one republish.
test omemo-republish-waits-the-min-interval {the first key exchange puts our bundles up at once; the next two inside REPUBLISH_MIN_MS put them up once, when it has passed} \
    {*}$common -body {
        set ::xmpp::client::omemo::REPUBLISH_MIN_MS 600
        ::test::omemo::up
        c set_subscription $::test::omemo::ROMEO both
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        set first [::test::omemo::kexFlood 1]
        set more [::test::omemo::kexFlood 2]
        srv clear_publishes
        ::test::omemo::pause 800
        ::test::omemo::settle
        set dev [c omemo device_id]
        list [lrange $first 0 1] [lrange $more 0 1] [lindex $more 4] \
            [llength [lsearch -all -glob [srv publishes] "* [::xmpp::client::omemo::bundlesNode legacy $dev] *"]] \
            [llength [lsearch -all -glob [srv publishes] "* [::xmpp::client::omemo::bundlesNode v2 $dev] *"]]
    } -result {{1 1} {0 0} 2 1 1}

test omemo-republish-sooner-past-the-floor {REPUBLISH_URGENT_SPENT pre-keys spent since our bundles went up put them up again REPUBLISH_URGENT_MS after the last time, not REPUBLISH_MIN_MS} \
    {*}$common -body {
        set ::xmpp::client::omemo::REPUBLISH_URGENT_SPENT 3
        set ::xmpp::client::omemo::REPUBLISH_URGENT_MS 300
        ::test::omemo::up
        c set_subscription $::test::omemo::ROMEO both
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::kexFlood 1
        set two [::test::omemo::kexFlood 2]
        ::test::omemo::pause 500
        ::test::omemo::settle
        set after2 [llength [srv publishes]]
        ::test::omemo::kexFlood 1
        ::test::omemo::pause 500
        ::test::omemo::settle
        set dev [c omemo device_id]
        list [lrange $two 0 1] $after2 \
            [llength [lsearch -all -glob [srv publishes] "* [::xmpp::client::omemo::bundlesNode legacy $dev] *"]]
    } -result {{0 0} 0 1}

# XEP-0384 §6 across the delay: a pre-key spent while our bundles still
# offer it is held until the republish that drops it has been answered,
# and SPENT_GRACE_MS after, whatever its own deadline.
test omemo-spent-prekey-held-until-the-republish-drops-it {a pre-key spent while the republish waits still opens another device's exchange on it after its own grace; once the republish is up and the grace from it over, one more on it is unreadable} \
    {*}$common -body {
        set ::xmpp::client::omemo::SPENT_GRACE_MS 200
        set ::xmpp::client::omemo::REPUBLISH_MIN_MS 1500
        ::test::omemo::up
        set dev [c omemo device_id]
        c set_subscription $::test::omemo::ROMEO both
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {4242 5151 6161 7171}]
        ::test::omemo::romeoLearnsJuliet
        # The first exchange puts our bundles up at once; the next waits.
        c feed [::test::omemo::romeoSends first]
        ::test::omemo::settle
        set bundle [::xmpp::client::omemo::bundleFromNode \
            [srv item $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] legacy]
        set ::omemo_test_peer_prekey [dict get [lindex [dict get $bundle prekeys] 0] id]
        set peers {}
        foreach {v d} {::R2 5151 ::R3 6161 ::J2 7171} {
            set $v [omemo_peer $::test::omemo::ROMEO $d]
            [set $v] set_device_list $::test::omemo::JBARE legacy [list $dev]
            [set $v] set_device_list $::test::omemo::ROMEO legacy [list $d]
            [set $v] set_bundle $::test::omemo::JBARE $dev $bundle
        }
        set m2 [::test::omemo::romeoSends "spends it" legacy $::R2]
        set m3 [::test::omemo::romeoSends "in the delay" legacy $::R3]
        set m4 [::test::omemo::romeoSends "too late" legacy $::J2]
        unset ::omemo_test_peer_prekey
        c clear
        c feed $m2
        ::test::omemo::settle
        ::test::omemo::pause 400
        c feed $m3
        ::test::omemo::settle
        set held [::test::omemo::bodies]
        # The republish runs, is answered; the grace from it passes.
        ::test::omemo::pause 1300
        ::test::omemo::settle
        ::test::omemo::pause 400
        c clear
        c feed $m4
        ::test::omemo::settle
        list $held [lindex [::test::omemo::bodies] 0]
    } -result {{{spends it} {in the delay}} {[OMEMO] Could not decrypt message}}

# ---- the spent pre-keys' cap (since 1.3.8, audit 2026-12-07 BUNDLE tail) ----
#
# The store holds 100 spent pre-keys at most and wipes its oldest to hold
# another. Until 1.3.8 a flood of fresh key exchanges inside one republish
# delay could so wipe a pre-key our bundle on the server still offered and
# another sender had drawn: that sender's first message unreadable.

# One fresh key exchange from $peer (romeo's device by default) on a
# pre-key our store holds now, read live: 1 when its text was read.
proc ::test::omemo::spendFresh {text {peer ""}} {
    variable JBARE
    if {$peer eq ""} { set peer $::R }
    set dev [c omemo device_id]
    $peer set_bundle $JBARE $dev [c omemo OwnBundle legacy]
    $peer forget_session $JBARE $dev legacy
    c clear
    c feed [::test::omemo::romeoSends $text legacy $peer]
    ::test::omemo::settle
    expr {$text in [::test::omemo::bodies]}
}

# The ids of the spent pre-keys our store holds.
proc ::test::omemo::heldIds {} {
    tacky::omemo::ratchet store spent_prekeys [set [lindex [c.omemo.identity info vars Keys] 0]]
}

test omemo-spent-cap-keeps-what-our-bundle-offers {at the store's cap a live key exchange first makes room by wiping a held pre-key no published bundle offers any longer; with every held one still on our bundle it is undone (unreadable, nothing spent) rather than push one out, so another sender's exchange on a pre-key it drew from that bundle still opens} \
    {*}$common -body {
        set ::xmpp::client::omemo::KEX_BUDGET 1000
        set ::xmpp::client::omemo::REPUBLISH_MIN_MS 100000000
        set ::xmpp::client::omemo::REPUBLISH_URGENT_SPENT 1000000
        set ::xmpp::client::omemo::SPENT_FULL_UNPUB 1000
        ::test::omemo::up
        c set_subscription $::test::omemo::ROMEO both
        set dev [c omemo device_id]
        ::test::omemo::romeoOffers legacy
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omemo::RDEV 5151]]
        ::test::omemo::romeoLearnsJuliet
        # A second device of romeo's fetched the bundle and drew a pre-key
        # from it, to write later.
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        $::R2 set_device_list $::test::omemo::JBARE legacy [list $dev]
        $::R2 set_device_list $::test::omemo::ROMEO legacy [list 5151]
        # The first exchange puts our bundles up at once: its pre-key leaves
        # them, held for its grace alone. The rest stay on them (Unpub).
        set read [::test::omemo::spendFresh "flood 1"]
        set drawn [dict get [lindex [dict get [c omemo OwnBundle legacy] prekeys] 0] id]
        set ::omemo_test_peer_prekey $drawn
        incr read [::test::omemo::spendFresh "flood 2"]
        unset ::omemo_test_peer_prekey
        for {set i 3} {$i <= 100} {incr i} { incr read [::test::omemo::spendFresh "flood $i"] }
        set held [llength [::test::omemo::heldIds]]
        set r101 [::test::omemo::spendFresh "flood 101"]
        set r102 [::test::omemo::spendFresh "flood 102"]
        set ::omemo_test_peer_prekey $drawn
        $::R2 set_bundle $::test::omemo::JBARE $dev [::xmpp::client::omemo::bundleFromNode \
            [srv item $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] legacy]
        c clear
        c feed [::test::omemo::romeoSends "the one drawn" legacy $::R2]
        ::test::omemo::settle
        unset ::omemo_test_peer_prekey
        list $read $held $r101 $r102 [::test::omemo::bodies] \
            [llength [::test::omemo::heldIds]] \
            [expr {$drawn in [::test::omemo::heldIds]}]
    } -result {100 100 1 0 {{the one drawn}} 100 1}

test omemo-spent-near-the-cap-republishes-now {once SPENT_FULL_UNPUB of the held pre-keys are still on our bundles, the bundles go up again at once, not REPUBLISH_MIN_MS after the last time; that publish takes them off the bundles} \
    {*}$common -body {
        set ::xmpp::client::omemo::KEX_BUDGET 1000
        set ::xmpp::client::omemo::REPUBLISH_MIN_MS 100000000
        set ::xmpp::client::omemo::REPUBLISH_URGENT_SPENT 1000000
        set ::xmpp::client::omemo::SPENT_FULL_UNPUB 4
        set ::xmpp::client::omemo::SPENT_FULL_REPUBLISH_MS 0
        ::test::omemo::up
        c set_subscription $::test::omemo::ROMEO both
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        set dev [c omemo device_id]
        ::test::omemo::spendFresh "first"
        srv clear_publishes
        set counts {}
        for {set i 1} {$i <= 4} {incr i} {
            ::test::omemo::spendFresh "more $i"
            lappend counts [llength [lsearch -all -glob [srv publishes] "* [::xmpp::client::omemo::bundlesNode legacy $dev] *"]]
        }
        list $counts [dict size [set [lindex [c.omemo.spent info vars Unpub] 0]]]
    } -result {{0 0 0 1} 0}

test omemo-kex-past-the-budget-spends-nothing {a key exchange past its JID's budget is unreadable, spends no pre-key and keeps the session there is: the next message on it reads} \
    {*}$common -body {
        set ::xmpp::client::omemo::KEX_BUDGET 2
        ::test::omemo::up
        c set_subscription $::test::omemo::ROMEO both
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::kexFlood 2
        set dev [c omemo device_id]
        set before [c omemo OwnBundle legacy]
        set kept [$::R session_bytes $::test::omemo::JBARE $dev]
        set flood [::test::omemo::kexFlood 1]
        set after [c omemo OwnBundle legacy]
        # Romeo goes back to the session juliet kept.
        $::R forget_session $::test::omemo::JBARE $dev
        dict set [$::R info vars Sessions] [list $::test::omemo::JBARE $dev legacy] \
            [tacky::omemo::ratchet session from_bytes $kept]
        c clear
        c feed [::test::omemo::romeoSends "on the old one"]
        list [lindex $flood 4] [expr {$before eq $after}] [lindex [::test::omemo::bodies] 0]
    } -result {0 1 {on the old one}}

test omemo-kex-budget-stranger-own-and-archive {a stranger's live key exchanges spend KEX_BUDGET_STRANGER pre-keys at most; our own account's are not counted, nor archived ones} \
    {*}$common -body {
        set ::xmpp::client::omemo::KEX_BUDGET_STRANGER 2
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        set stranger [lindex [::test::omemo::kexFlood 4] 4]
        set dev [c omemo device_id]
        set archived 0
        for {set i 0} {$i < 3} {incr i} {
            $::R forget_session $::test::omemo::JBARE $dev
            set n [c omemo decryptForwarded [::test::omemo::romeoSends "old $i"]]
            if {[xsearch $n body -get body] eq "old $i"} { incr archived }
        }
        list $stranger $archived [c omemo KexBudget $::test::omemo::JBARE] [c omemo KexBudget $::test::omemo::JBARE] \
            [c omemo KexBudget $::test::omemo::JBARE]
    } -result {2 3 1 1 1}

test omemo-heal-per-jid-cap {no more than HEAL_JID_MAX devices of one JID are healed inside the window} \
    {*}$common -body {
        set ::xmpp::client::omemo::HEAL_JID_MAX 2
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {4242 4243 4244 4245}]
        c omemo FetchDevicelist $::test::omemo::ROMEO legacy [list apply {args {}}]
        ::test::omemo::settle
        foreach d {4242 4243 4244 4245} { c omemo Heal $::test::omemo::ROMEO $d legacy }
        set n [llength [dict keys [set [c.omemo.healing info vars HealAt]]]]
        # A reset goes past it.
        c omemo Heal $::test::omemo::ROMEO 4245 legacy 1
        list $n [llength [dict keys [set [c.omemo.healing info vars HealAt]]]]
    } -result {2 3}

test omemo-unlisted-list-read-once-per-interval {messages from a device romeo's list does not name have the list read once in LIST_REFETCH_MS, not once per message} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        $::R2 set_device_list $::test::omemo::ROMEO legacy {5151}
        c clear
        set node [::xmpp::client::omemo::devicesNode legacy]
        for {set i 0} {$i < 5} {incr i} {
            $::R2 forget_session $::test::omemo::JBARE [c omemo device_id]
            c feed [::test::omemo::romeoSends "unlisted $i" legacy $::R2]
            ::test::omemo::settle
        }
        ::test::omemo::fetchesOf $::test::omemo::ROMEO $node
    } -result 1
# XEP-0380, the cases the notice stays out of: an OTR query is a request in
# clear, a hint on a message with no text hides nothing, and the archive gets
# the same notice as the live path.
test omemo-eme-otr-query-is-not-a-notice {an OTR query with no hint is text, not an unreadable message} \
    {*}$common -body {
        ::test::omemo::up
        c omemo ForeignEncryption [j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET -type chat {
            j body -body "?OTRv3? romeo would like an Off-the-Record conversation."
        }]
    } -result {}

test omemo-eme-hint-on-a-chat-state-is-ignored {a hint on a message with no body and no payload makes no notice} \
    {*}$common -body {
        ::test::omemo::up
        c omemo OnMessage [j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET -type chat {
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0
            j composing -ns http://jabber.org/protocol/chatstates
        }]
    } -result 0

test omemo-eme-archived-openpgp-is-a-notice {an archived OpenPGP message is the same notice, its stanza-id kept, and its <openpgp/>, to be opened once the key is here (openpgp.tcl OpenOld)} \
    {*}$common -body {
        ::test::omemo::up
        set n [c omemo decryptForwarded [j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET -type chat {
            j openpgp -ns urn:xmpp:openpgp:0 -body aGVsbG8=
            j body -body "fallback"
            j stanza-id -ns urn:xmpp:sid:0 -id s1 -by $::test::omemo::JBARE
        }]]
        list [xsearch $n body -get body] [dict get $n unreadable] [xsearch $n stanza-id -get @id] \
             [llength [xsearch $n openpgp]] [dict exists $n decrypted] \
             [expr {[c omemo decryptForwarded $n] eq $n}]
    } -result {{[OpenPGP for XMPP] This message is encrypted in a way this client cannot read.} unreadable:urn:xmpp:openpgp:0 s1 1 0 1}

test omemo-inbound-replay-is-silent {the same stanza twice is delivered once, with no failure event} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c clear
        set m [::test::omemo::romeoSends once]
        c feed $m
        c feed $m
        list [::test::omemo::bodies] [llength [c events <DecryptFailed>]]
    } -result {once 0}

test omemo-inbound-reply-round-trip {juliet answers on the session the inbound message built} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        c feed [::test::omemo::romeoSends hello]
        ::test::omemo::warm
        set node [c omemo encrypt $::test::omemo::ROMEO "hello back"]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]]
        list [xsearch $node header key -get @prekey] [dict get $d status] [encoding convertfrom utf-8 [dict get $d plaintext]]
    } -result {{} ok {hello back}}

test omemo-inbound-reflected-own-stanza-dropped {a server echo of our own stanza is claimed and dropped} \
    {*}$common -body {
        ::test::omemo::up
        set dev [c omemo device_id]
        set echo [j message -from $::test::omemo::JULIET -to $::test::omemo::ROMEO -type chat {
            j encrypted -ns $::test::omemo::NS_L {
                j header -sid $dev { j key -rid 4242 -body AAAA; j iv -body AAAAAAAAAAAAAAAA }
                j payload -body AAAA
            }
        }]
        list [c omemo OnMessage $echo] [llength [c delivered]] [llength [c events <DecryptFailed>]]
    } -result {1 0 0}

test omemo-inbound-bad-sid-is-a-placeholder {a header without a numeric sid is claimed and leaves the malformed placeholder; with no fallback body beside it (no message, 2026-11-19) it is claimed and dropped} \
    {*}$common -body {
        ::test::omemo::up
        set bad [j message -from $::test::omemo::ROMEO -type chat {
            j encrypted -ns $::test::omemo::NS_L { j header -sid abc { j key -rid 1 -body AAAA } }
            j body -body $::xmpp::client::omemo::FALLBACK_BODY
        }]
        set out [list [c omemo OnMessage $bad] [::test::omemo::bodies]]
        c clear
        lappend out [c omemo OnMessage [::test::omemo::withoutBody $bad]] [llength [c delivered]] \
            [llength [c events <DecryptFailed>]]
    } -result {1 {{[OMEMO] Could not read message payload}} 1 0 0}

test omemo-inbound-plaintext-not-claimed {a stanza without <encrypted/> is left to the chain} \
    {*}$common -body {
        ::test::omemo::up
        c omemo OnMessage [j message -from $::test::omemo::ROMEO -type chat { j body -body plain }]
    } -result 0

test omemo-inbound-not-for-us-surfaces {a message keyed for another of our devices shows a placeholder} \
    {*}$common -body {
        ::test::omemo::up
        set ::J2 [omemo_peer $::test::omemo::JBARE 999]
        $::R set_device_list $::test::omemo::JBARE legacy {999}
        $::R set_device_list $::test::omemo::ROMEO legacy [list $::test::omemo::RDEV]
        $::R set_bundle $::test::omemo::JBARE 999 [$::J2 bundle legacy]
        c clear
        c feed [::test::omemo::romeoSends "not yours"]
        list [::test::omemo::bodies] [lmap e [c events <DecryptFailed>] { dict get $e -device }]
    } -result {{{[OMEMO] Message not encrypted for this device}} 4242}

test omemo-inbound-keytransport-is-silent {a key-transport message builds the session and shows nothing} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        set h [$::R heal $::test::omemo::JBARE [c omemo device_id]]
        c clear
        c feed [j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET -type chat {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $h enc]]
        }]
        ::test::omemo::warm
        set node [c omemo encrypt $::test::omemo::ROMEO "after transport"]
        list [dict get $h status] [llength [c delivered]] [llength [c events <DecryptFailed>]] \
            [dict get [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]] status]
    } -result {ok 0 0 ok}

# A payload that opens to "" is a message the sender sent: it is kept, with
# an empty body. A key transport has no payload and leaves no row.
test omemo-inbound-empty-payload-is-an-empty-message {a legacy <payload/> that opens to "" is delivered as a message with an empty body} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        # encToNode writes no <payload/> for an empty ciphertext: the wire
        # form of an empty message carries the element, empty.
        set enc [lindex [xsearch [::test::omemo::romeoSends ""] encrypted] 0]
        dict lappend enc children [dict create tag payload ns {} attrs {} body {} tail {} children {}]
        c clear
        c feed [j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET -type chat -id em1 {
            j #as-is $enc
        }]
        ::test::omemo::settle
        set d [c delivered]
        list [llength $d] [llength [xsearch [lindex $d 0] body]] [xsearch [lindex $d 0] body -get body] \
            [dict get [lindex $d 0] decrypted] [llength [c events <DecryptFailed>]]
    } -result {1 1 {} 1 0}

test omemo-inbound-v2-empty-text-is-an-empty-message {a :2 envelope whose <body/> is empty is delivered as a message with an empty body} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        c clear
        c feed [::test::omemo::romeoSends "" v2]
        ::test::omemo::settle
        set d [c delivered]
        list [llength $d] [llength [xsearch [lindex $d 0] body]] [xsearch [lindex $d 0] body -get body]
    } -result {1 1 {}}

test omemo-mam-keytransport-has-no-body {an archived key transport (no <payload/>) comes out of decryptForwarded with no <body> at all, not an empty one} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        set plain [c omemo decryptForwarded [::test::omemo::romeoSends ""]]
        list [dict get $plain decrypted] [llength [xsearch $plain body]]
    } -result {1 0}

test omemo-synthesise-plain-without-body {SynthesiseBodyless carries no <body>, SynthesisePlain with "" an empty one, and neither the cleartext fallback} \
    {*}$common -body {
        set msg [j message -from $::test::omemo::ROMEO -to $::test::omemo::JBARE -type chat -id wire-nb {
            j body -body "OMEMO encrypted message fallback"
            j encrypted -ns eu.siacs.conversations.axolotl {
                j header -sid 42 { j key -rid 99 -body Zm9v; j iv -body AAAA }
            }
        }]
        set none [c.omemo.reader SynthesiseBodyless $msg legacy]
        set empty [c omemo SynthesisePlain $msg "" "" legacy]
        list [llength [xsearch $none body]] [llength [xsearch $empty body]] \
            [xsearch $empty body -get body]
    } -result {0 1 {}}

test omemo-mam-self-sent-has-no-body {our own archived OMEMO send comes out of decryptForwarded with no <body> at all} \
    {*}$common -body {
        ::test::omemo::up
        set ourDev [c omemo device_id]
        set msg [j message -from $::test::omemo::JBARE -to $::test::omemo::ROMEO -type chat -id wire-ob {
            j body -body "fallback"
            j encrypted -ns eu.siacs.conversations.axolotl {
                j header -sid $ourDev { j key -rid 7 -body Zm9v; j iv -body AAAA }
                j payload -body Zm9v
            }
        }]
        llength [xsearch [c omemo decryptForwarded $msg] body]
    } -result 0

test omemo-inbound-broken-session-heals {a message the ratchet refuses on a working session shows a placeholder and re-keys the device} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        c feed [::test::omemo::breakKey [::test::omemo::romeoSends broken]]
        set fetched [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
        ::test::omemo::settle
        set transport ""
        foreach s [c written] {
            if {[dict get $s tag] eq "message" && [xsearch $s -get @to] eq $::test::omemo::ROMEO} { set transport $s }
        }
        set enc [lindex [xsearch $transport encrypted] 0]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $enc]]
        list [::test::omemo::bodies] [llength [c events <DecryptFailed>]] fetched $fetched \
            payload [llength [xsearch $enc payload]] hint [llength [xsearch $transport store]] \
            romeo [dict get $d status] [dict get $d is_key_transport] [dict get $d session_established]
    } -result {{{[OMEMO] Could not decrypt message}} 1 fetched 1 payload 0 hint 1 romeo ok 1 1}

# What sets a heal off is refused before anything of it is checked, so it
# may be anyone's: the heal starts the session over in place, the state it
# had kept (Rekey), and romeo's next message on the session as it was still
# reads, before he has read the heal and after.
test omemo-heal-keeps-the-session-it-rekeys {a heal on a working session keeps it: romeo's message on it reads before he has read the heal's key transport, and his message after it reads too} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        c feed [::test::omemo::breakKey [::test::omemo::romeoSends broken]]
        ::test::omemo::settle
        set transport ""
        foreach st [c written] {
            if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq $::test::omemo::ROMEO} { set transport $st }
        }
        c feed [::test::omemo::romeoSends "on the old session"]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode [lindex [xsearch $transport encrypted] 0]]]
        c feed [::test::omemo::romeoSends "after the heal"]
        list [::test::omemo::bodies] [dict get $d status] [dict get $d session_established]
    } -result {{{[OMEMO] Could not decrypt message} {on the old session} {after the heal}} ok 1}

# After a heal the session's current state is the new one; a message read
# before under the old state and delivered again (a stream-management
# resend, an overlapping archive page) is the duplicate it is, not a broken
# session: nothing shown, and no heal that would let the old state go. The
# heal window is opened up so that only the duplicate's own word stops a
# second heal.
test omemo-replay-after-a-heal-is-silent {a message read before a heal and delivered again after it shows nothing, fails nothing and heals nothing, and romeo's next message on the old session still reads} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        set m [::test::omemo::romeoSends "read once"]
        c feed $m
        c feed [::test::omemo::breakKey [::test::omemo::romeoSends broken]]
        ::test::omemo::settle
        set ::xmpp::client::omemo::HEAL_WINDOW_MS 0
        set fetched [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
        c clear
        c feed [dict set m attrs id again]
        ::test::omemo::settle
        c feed [::test::omemo::romeoSends "on the old session"]
        list [::test::omemo::bodies] [llength [c events <DecryptFailed>]] $fetched \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
    } -result {{{on the old session}} 0 1 0}

test omemo-inbound-tampered-payload-does-not-heal {a payload altered on the way, its key intact, shows the placeholder but fetches no bundle and sends no key transport: the session is fine} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::romeoOffers legacy
        c clear
        c feed [::test::omemo::corrupt [::test::omemo::romeoSends tampered]]
        ::test::omemo::settle
        # A heal's key transport starts a new session, so its key is a key
        # exchange; the empty message that answers romeo's key exchange
        # (ack_due) goes on the session there is, and is not one.
        set transports 0
        foreach st [c written] {
            if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq $::test::omemo::ROMEO
                    && "true" in [xsearch $st encrypted header key -get @prekey]} { incr transports }
        }
        c feed [::test::omemo::romeoSends "and then this"]
        list [::test::omemo::bodies] [llength [c events <DecryptFailed>]] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]] $transports
    } -result {{{[OMEMO] Could not decrypt message} {and then this}} 1 0 0}

test omemo-heal-on-a-bundle-that-builds-nothing-keeps-the-session {a heal whose fetched bundle the ratchet cannot build from (pre-keys that do not decode) raises no background error, sends nothing, and leaves the working session reading romeo's next message} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        set b [$::R bundle legacy]
        dict set b prekeys [lmap k [dict get $b prekeys] { dict set k key [string range [dict get $k key] 0 4] }]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy $::test::omemo::RDEV] current \
            [::xmpp::client::omemo::bundleToNode $b]
        set ::test::omemo::bg {}
        set old [interp bgerror {}]
        interp bgerror {} {apply {{msg opts} { lappend ::test::omemo::bg $msg }}}
        try {
            c clear
            c feed [::test::omemo::breakKey [::test::omemo::romeoSends broken]]
            ::test::omemo::settle
        } finally {
            interp bgerror {} $old
        }
        set transports 0
        foreach st [c written] {
            if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq $::test::omemo::ROMEO} { incr transports }
        }
        c feed [::test::omemo::romeoSends "still readable"]
        list $::test::omemo::bg $transports [::test::omemo::bodies]
    } -result {{} 0 {{[OMEMO] Could not decrypt message} {still readable}}}

test omemo-heal-rate-limited {a second failure inside the window does not fetch again} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c feed [::test::omemo::breakKey [::test::omemo::romeoSends one]]
        ::test::omemo::settle
        set before [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
        c feed [::test::omemo::breakKey [::test::omemo::romeoSends two]]
        ::test::omemo::settle
        expr {[::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]] - $before}
    } -result 0

test omemo-reset-sessions-rekeys-past-the-window {reset_sessions fetches the bundle again and sends a key transport, even right after a heal} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        ::test::omemo::warm
        # A heal just ran for this device, so its window is closed to another.
        c feed [::test::omemo::breakKey [::test::omemo::romeoSends one]]
        ::test::omemo::settle
        c clear
        set n [c omemo reset_sessions -jid $::test::omemo::ROMEO]
        ::test::omemo::settle
        set after [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
        set transports 0
        foreach st [c written] {
            if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq $::test::omemo::ROMEO} { incr transports }
        }
        list $n $after [expr {$transports > 0}]
    } -result {1 1 1}

test omemo-reset-sessions-without-devices-refuses {reset_sessions names the peer when no device of it is known} \
    {*}$common -body {
        ::test::omemo::up
        list [catch {c omemo reset_sessions -jid nobody@example.org} msg] $msg
    } -result {1 {no OMEMO device of nobody@example.org is known yet}}

test omemo-undecryptable-keytransport-does-not-heal {an unreadable key transport is dropped without a heal} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        # A key transport for a device that is not ours.
        set kt [j message -from $::test::omemo::ROMEO -to $::test::omemo::JULIET -type chat {
            j encrypted -ns $::test::omemo::NS_L {
                j header -sid 4242 { j key -rid [c omemo device_id] -body AAAA; j iv -body AAAAAAAAAAAAAAAA }
            }
        }]
        c clear
        c feed $kt
        ::test::omemo::settle
        list [llength [c delivered]] [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
    } -result {0 0}

# ---- MAM --------------------------------------------------------------------------

# XEP-0384 §6. Two devices that fetched juliet's bundle and drew the same
# one-time pre-key (each draws one at random, 1 in 100 for a pair), their
# key exchanges read in the account's catch-up walk: the second opens as
# the first did, and only once the walk settles is the pre-key gone. Until
# 1.3.0-beta6 the first used it up and the second device's whole backlog
# read as crypto (the catch-up rig on ejabberd, 2026-11-22). The second
# device is romeo's other one, a key of its own.
proc ::test::omemo::twoOnOnePrekey {{three 0}} {
    variable JBARE; variable ROMEO
    ::test::omemo::romeoLearnsJuliet
    set dev [c omemo device_id]
    set bundle [::xmpp::client::omemo::bundleFromNode \
        [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] legacy]
    set ::omemo_test_peer_prekey [dict get [lindex [dict get $bundle prekeys] 0] id]
    set out [list [::test::omemo::romeoSends "from the garden"]]
    foreach {v d text} {::R2 5151 "from the orchard" ::R3 6161 "from the wall"} {
        if {$v eq "::R3" && !$three} break
        set $v [omemo_peer $ROMEO $d]
        [set $v] set_device_list $JBARE legacy [list $dev]
        [set $v] set_device_list $ROMEO legacy [list $d]
        [set $v] set_bundle $JBARE $dev $bundle
        lappend out [::test::omemo::romeoSends $text legacy [set $v]]
    }
    unset ::omemo_test_peer_prekey
    return $out
}

test omemo-walk-holds-a-prekey-two-senders-drew {two devices' key exchanges on one one-time pre-key, read in the account's catch-up walk, both open; once the walk settles a third on it does not} \
    {*}$common -body {
        ::test::omemo::up
        lassign [::test::omemo::twoOnOnePrekey 1] first second third
        c emit message <CatchupStarted> -jid ""
        set a [c omemo decryptForwarded $first]
        set b [c omemo decryptForwarded $second]
        c emit message <CatchupDone> -jid "" -count 2
        set c3 [c omemo decryptForwarded $third]
        list [xsearch $a body -get body] [xsearch $b body -get body] [dict getdef $b omemo_unreadable ""] \
            [string match *[$::R2 fingerprint] [dict get $b sender_fp]] [dict getdef $c3 omemo_unreadable ""]
    } -result {{from the garden} {from the orchard} {} 1 crypto}

test omemo-walk-a-prekey-spent-live-is-held-past-its-settle {a pre-key a live key exchange spends while the account's catch-up walk runs is still on our bundle as the walk settles: another sender's exchange on it opens then; one the walk's own pages spent goes, as before} \
    {*}$common -body {
        ::test::omemo::up
        lassign [::test::omemo::twoOnOnePrekey] first second
        ::test::omemo::romeoOffers legacy
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {4242 5151 6161}]
        c omemo FetchDevicelist $::test::omemo::ROMEO legacy
        ::test::omemo::settle
        set old [omemo_peer $::test::omemo::ROMEO 6161]
        $old set_device_list $::test::omemo::JBARE legacy [list [c omemo device_id]]
        $old set_device_list $::test::omemo::ROMEO legacy [list 6161]
        $old set_bundle $::test::omemo::JBARE [c omemo device_id] [c omemo OwnBundle legacy]
        set ::omemo_test_peer_prekey [dict get [lindex [dict get [c omemo OwnBundle legacy] prekeys] 5] id]
        set archived $::omemo_test_peer_prekey
        set page [::test::omemo::romeoSends "from the page" legacy $old]
        unset ::omemo_test_peer_prekey
        c clear
        c emit message <CatchupStarted> -jid ""
        c omemo decryptForwarded $page
        c feed $first
        set in [llength [::test::omemo::heldIds]]
        c emit message <CatchupDone> -jid "" -count 1
        c feed $second
        list $in [expr {$archived in [::test::omemo::heldIds]}] [::test::omemo::bodies]
    } -result {2 0 {{from the garden} {from the orchard}}}

test omemo-no-walk-a-prekey-two-senders-drew-opens-in-the-grace {since 1.3.0-rc9, outside a catch-up walk too: the first key exchange on a pre-key leaves it held for SPENT_GRACE_MS, so the second device's opens (two members' first words into a room at once); once that time has passed with no key exchange read, a third device's on it is unreadable (crypto)} \
    {*}$common -body {
        ::test::omemo::up
        set keep $::xmpp::client::omemo::SPENT_GRACE_MS
        set ::xmpp::client::omemo::SPENT_GRACE_MS 300
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {4242 5151 6161}]
        lassign [::test::omemo::twoOnOnePrekey 1] first second third
        set a [c omemo decryptForwarded $first]
        set b [c omemo decryptForwarded $second]
        # The grace runs from the republish that drops the pre-key (since
        # 2026-12-08: until then our bundle on the server still offers it).
        c emit mam <QueryEnd> -id q1
        ::test::omemo::settle
        after 600 {set ::test::omemo::graced 1}
        vwait ::test::omemo::graced
        set c3 [c omemo decryptForwarded $third]
        set ::xmpp::client::omemo::SPENT_GRACE_MS $keep
        list [xsearch $a body -get body] [xsearch $b body -get body] [dict getdef $b omemo_unreadable ""] \
            [string match *[$::R2 fingerprint] [dict get $b sender_fp]] [dict getdef $c3 omemo_unreadable ""]
    } -result {{from the garden} {from the orchard} {} 1 crypto}

test omemo-each-held-prekey-has-its-own-deadline {since 1.3.0 (FR13 C5): a later key exchange holds no earlier spent pre-key longer: the first pre-key's hold ends SPENT_GRACE_MS after its own exchange (a third device's exchange on it is then unreadable), while the second's, spent later, still opens a fourth's} \
    {*}$common -body {
        ::test::omemo::up
        set keep $::xmpp::client::omemo::SPENT_GRACE_MS
        set ::xmpp::client::omemo::SPENT_GRACE_MS 2000
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {4242 5151 6161 7171}]
        ::test::omemo::romeoLearnsJuliet
        set dev [c omemo device_id]
        set bundle [::xmpp::client::omemo::bundleFromNode \
            [srv item $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] legacy]
        set p1 [dict get [lindex [dict get $bundle prekeys] 0] id]
        set p2 [dict get [lindex [dict get $bundle prekeys] 1] id]
        set peers [list $::R]
        foreach d {5151 6161 7171} {
            set peer [omemo_peer $::test::omemo::ROMEO $d]
            $peer set_device_list $::test::omemo::JBARE legacy [list $dev]
            $peer set_device_list $::test::omemo::ROMEO legacy [list $d]
            $peer set_bundle $::test::omemo::JBARE $dev $bundle
            lappend peers $peer
        }
        set kex {}
        foreach peer $peers pk [list $p1 $p2 $p1 $p2] text {first second third fourth} {
            set ::omemo_test_peer_prekey $pk
            lappend kex [::test::omemo::romeoSends $text legacy $peer]
        }
        unset ::omemo_test_peer_prekey
        # Each read's republish lands at once (QueryEnd), so each grace
        # runs from its own exchange (since 2026-12-08 from the republish that
        # drops the pre-key).
        set a [c omemo decryptForwarded [lindex $kex 0]]
        c emit mam <QueryEnd> -id q1
        ::test::omemo::settle
        after 1200 {set ::test::omemo::graced 1}
        vwait ::test::omemo::graced
        set b [c omemo decryptForwarded [lindex $kex 1]]
        c emit mam <QueryEnd> -id q2
        ::test::omemo::settle
        after 1200 {set ::test::omemo::graced 1}
        vwait ::test::omemo::graced
        set c3 [c omemo decryptForwarded [lindex $kex 2]]
        set c4 [c omemo decryptForwarded [lindex $kex 3]]
        set ::xmpp::client::omemo::SPENT_GRACE_MS $keep
        list [xsearch $a body -get body] [xsearch $b body -get body] [dict getdef $c3 omemo_unreadable ""] \
            [xsearch $c4 body -get body]
    } -result {first second crypto fourth}

test omemo-a-held-prekey-opens-a-key-exchange-once {a key exchange read again while its pre-key is held is no second message: the replay is dropped (STATE), not shown} \
    {*}$common -body {
        ::test::omemo::up
        lassign [::test::omemo::twoOnOnePrekey] first second
        set a [c omemo decryptForwarded $first]
        set b [c omemo decryptForwarded $second]
        set again [c omemo decryptForwarded $second]
        list [xsearch $b body -get body] [xsearch $again body -get body] [dict getdef $again omemo_unreadable ""]
    } -result {{from the orchard} {} {}}

# A bundle of romeo's juliet fetched and has not started a session from
# yet, offering one one-time pre-key alone; then another sender (mercutio)
# takes that pre-key from the same bundle, romeo reads his key exchange and
# spends it, refills and publishes his bundle again without it. Returns the
# pre-key's id.
proc ::test::omemo::romeoPrekeySpentAfterFetch {} {
    variable ROMEO; variable RDEV
    set one [$::R bundle legacy]
    set pk [lindex [dict get $one prekeys] 0]
    dict set one prekeys [list $pk]
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy $RDEV] current \
        [::xmpp::client::omemo::bundleToNode $one]
    # The first send fetches romeo's list and bundle; no session yet.
    catch {c omemo encrypt $ROMEO first}
    settle
    set ::R2 [omemo_peer mercutio@verona.lit 777]
    $::R2 set_device_list $ROMEO legacy [list $RDEV]
    $::R2 set_bundle $ROMEO $RDEV $one
    set enc [dict get [$::R2 encrypt legacy [list $ROMEO] [encoding convertto utf-8 hi]] enc]
    set d [$::R decrypt mercutio@verona.lit $enc]
    if {[dict get $d status] ne "ok"} { error "romeo cannot read mercutio: $d" }
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy $RDEV] current \
        [::xmpp::client::omemo::bundleToNode [$::R bundle legacy]]
    return [dict get $pk id]
}

# juliet's message to romeo, encrypt asked again (as message.tcl does) while
# it says the keys are being fetched; what romeo reads of it.
proc ::test::omemo::romeoReadsSend {text} {
    variable ROMEO; variable JBARE
    for {set i 0} {$i < 3} {incr i} {
        if {![catch {c omemo encrypt $ROMEO $text} node]} break
        settle
    }
    if {$i == 3} { return "not sent: $node" }
    dict get [$::R decrypt $JBARE [::xmpp::client::omemo::encFromNode $node]] status
}

test omemo-a-stale-bundle-is-fetched-again-before-a-session {a bundle fetched longer ago than BUNDLE_MAX_AGE_MS is fetched again before a session is started from it: a one-time pre-key it offered may have been spent since by another sender, and the device no longer holds it past its grace (PREKEY, the first message unreadable); a bundle younger than that is used as it is} \
    {*}$common -body {
        ::test::omemo::up
        tacky::clock freeze
        set node [::xmpp::client::omemo::bundlesNode legacy $::test::omemo::RDEV]
        set ::xmpp::client::omemo::BUNDLE_MAX_AGE_MS 200
        ::test::omemo::romeoPrekeySpentAfterFetch
        set fresh [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
        tacky::clock advance 300
        set read [::test::omemo::romeoReadsSend "after a while"]
        list $fresh [::test::omemo::fetchesOf $::test::omemo::ROMEO $node] $read
    } -result {1 2 ok}

test omemo-a-fresh-bundle-is-not-fetched-again {a bundle fetched within BUNDLE_MAX_AGE_MS starts the session as it is, with no second fetch} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        set node [::xmpp::client::omemo::bundlesNode legacy $::test::omemo::RDEV]
        catch {c omemo encrypt $::test::omemo::ROMEO first}
        ::test::omemo::settle
        set read [::test::omemo::romeoReadsSend "right away"]
        list [::test::omemo::fetchesOf $::test::omemo::ROMEO $node] $read
    } -result {1 ok}

test omemo-a-stale-bundle-kept-when-its-fetch-again-times-out {a stale bundle's fetch again that is never answered keeps the bundle fetched before, and the device is written to from it rather than left out of the send} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        set node [::xmpp::client::omemo::bundlesNode legacy $::test::omemo::RDEV]
        catch {c omemo encrypt $::test::omemo::ROMEO first}
        ::test::omemo::settle
        tacky::clock freeze
        set ::xmpp::client::omemo::BUNDLE_MAX_AGE_MS 200
        set ::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS 100
        tacky::clock advance 300
        srv mute $node
        set e [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO again}]
        ::test::omemo::settle
        # The fetch's deadline: the bundle kept, fresh from now.
        tacky::clock advance 150
        set read [::test::omemo::romeoReadsSend "kept"]
        list $e [::test::omemo::fetchesOf $::test::omemo::ROMEO $node] $read
    } -result {TACKY_OMEMO_NOT_READY 2 ok}

test omemo-mam-decrypts-forwarded {decryptForwarded yields a plaintext stanza that keeps stanza-id} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        set plain [c omemo decryptForwarded [::test::omemo::romeoSends "from the archive"]]
        list [xsearch $plain body -get body] [dict get $plain decrypted] [xsearch $plain stanza-id -get @id] \
            [string match *[$::R fingerprint] [dict get $plain sender_fp]]
    } -match glob -result {{from the archive} 1 sid-* 1}

test omemo-mam-plaintext-passes-through {a plaintext archived message comes back unchanged} \
    {*}$common -body {
        ::test::omemo::up
        set m [j message -from $::test::omemo::ROMEO -type chat { j body -body clear }]
        expr {[c omemo decryptForwarded $m] eq $m}
    } -result 1

test omemo-mam-self-sent-blanks-body {our own archived ciphertext yields an empty body, not the fallback} \
    {*}$common -body {
        ::test::omemo::up
        set m [j message -from $::test::omemo::JULIET -to $::test::omemo::ROMEO -type chat {
            j encrypted -ns $::test::omemo::NS_L {
                j header -sid [c omemo device_id] { j key -rid 4242 -body AAAA; j iv -body AAAAAAAAAAAAAAAA }
                j payload -body AAAA
            }
            j body -body "I sent you an OMEMO encrypted message"
        }]
        set plain [c omemo decryptForwarded $m]
        list [xsearch $plain body -get body] [llength [xsearch $plain encrypted]]
    } -result {{} 0}

test omemo-mam-heal-postponed-to-query-end {a failure during MAM heals at mam:<QueryEnd>, not per message} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        c omemo decryptForwarded [::test::omemo::breakKey [::test::omemo::romeoSends a]]
        c omemo decryptForwarded [::test::omemo::breakKey [::test::omemo::romeoSends b]]
        ::test::omemo::settle
        set during [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
        c emit mam <QueryEnd> -id q1
        ::test::omemo::settle
        list $during [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
    } -result {0 1}

# What this device cannot read for a reason it can do nothing about at once
# (not_for_us, crypto) comes back marked omemo_unreadable, for message.tcl
# to count in its chat's run of the day. A new account's first walk
# (tacky_message FirstWalkLive) marks it the same, and queues no repair:
# its archive was written before this device had keys.
proc ::test::omemo::notForUs {body} {
    j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET -type chat {
        j encrypted -ns $::test::omemo::NS_L {
            j header -sid 4242 { j key -rid 31337 -body AAAA; j iv -body AAAAAAAAAAAAAAAA }
            j payload -body AAAA
        }
        j body -body $body
    }
}

test omemo-unreadable-marked-not-for-us \
    {an archived message for other devices comes back as its placeholder marked not_for_us, in a first walk or not} \
    {*}$common -body {
        ::test::omemo::up
        set first [c omemo decryptForwarded [::test::omemo::notForUs x] 1000000 1]
        set later [c omemo decryptForwarded [::test::omemo::notForUs x] 1000000 0]
        lmap n [list $first $later] {
            list [expr {[xsearch $n body -get body] eq [dict get $::xmpp::client::omemo::DECRYPT_FAILED not_for_us]}] \
                [dict getdef $n omemo_unreadable ""]
        }
    } -result {{1 not_for_us} {1 not_for_us}}

test omemo-unreadable-not-marked-for-other-failures \
    {a placeholder for any other failure (an untrusted or tampered message) is not marked for a run} \
    {*}$common -body {
        ::test::omemo::up
        set n [c omemo SynthesisePlain [::test::omemo::notForUs x] \
            [dict get $::xmpp::client::omemo::DECRYPT_FAILED untrusted] "" legacy {} untrusted]
        set c [c omemo SynthesisePlain [::test::omemo::notForUs x] \
            [dict get $::xmpp::client::omemo::DECRYPT_FAILED crypto] "" legacy {} crypto]
        list [dict exists $n omemo_unreadable] [dict getdef $c omemo_unreadable ""]
    } -result {0 crypto}

test omemo-first-walk-reads-what-it-can {a first walk still reads a message that is ours} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        set plain [c omemo decryptForwarded [::test::omemo::romeoSends "from the archive"] 1000000 1]
        list [xsearch $plain body -get body] [dict get $plain decrypted]
    } -result {{from the archive} 1}

test omemo-first-walk-no-heal {a broken archived message in a first walk is marked crypto and never healed} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        set r [c omemo decryptForwarded [::test::omemo::breakKey [::test::omemo::romeoSends a]] 1000000 1]
        ::test::omemo::settle
        c emit mam <QueryEnd> -id q1
        ::test::omemo::settle
        list [dict getdef $r omemo_unreadable ""] [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
    } -result {crypto 0}

# ---- heartbeats ------------------------------------------------------------------
#
# XEP-0384: a device that has read AO_HEARTBEAT_AFTER (53) messages from
# another without answering sends it an empty OMEMO message, so the sender's
# chain does not run on unanswered. Not implemented anywhere before 2026-09-30.

# The key transports juliet wrote to romeo (no payload, no body).
proc ::test::omemo::emptyMessagesTo {jid} {
    set out {}
    foreach s [c written] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $jid} continue
        set enc [lindex [xsearch $s encrypted] 0]
        if {$enc eq "" || [llength [xsearch $enc payload]]} continue
        lappend out $s
    }
    return $out
}

test omemo-heartbeat-after-53-unanswered {juliet sends romeo's device an empty message after 53 of his without a reply; under OMEMO 0.3 it carries the store hint 0.3 asks for, so an offline device reads it from its archive} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        for {set i 1} {$i <= 52} {incr i} { c feed [::test::omemo::romeoSends "m$i"] }
        set before [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
        c feed [::test::omemo::romeoSends "m53"]
        set beats [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]
        set enc [lindex [xsearch [lindex $beats 0] encrypted] 0]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $enc]]
        list $before [llength $beats] [llength [c delivered]] \
             [llength [xsearch [lindex $beats 0] store -ns urn:xmpp:hints]] \
             [dict get $d status] [dict get $d is_key_transport]
    } -result {0 1 53 1 ok 1}

test omemo-2-heartbeat-is-not-stored {an OMEMO 2 heartbeat after 53 unanswered carries no store hint: OMEMO 2 asks none, a device offline takes the ratchet step from our next message, and a stored one is a row every device of ours reads at every catch-up} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        ::test::omemo::romeoOffers v2
        c clear
        c feed [::test::omemo::romeoSends hello v2]
        ::test::omemo::settle
        # Juliet's answer to the key exchange, read by romeo: his next
        # messages are plain ones on the session.
        set answer [lindex [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO] 0]
        set d [$::R decrypt $::test::omemo::JBARE \
            [::xmpp::client::omemo::encFromNode [lindex [xsearch $answer encrypted] 0]]]
        if {[dict get $d status] ne "ok"} { error "romeo cannot read juliet's answer: $d" }
        c clear
        for {set i 1} {$i <= 53} {incr i} { c feed [::test::omemo::romeoSends "m$i" v2] }
        set beats [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]
        list [llength $beats] [xsearch [lindex $beats 0] encrypted -get ns] \
             [llength [xsearch [lindex $beats 0] store -ns urn:xmpp:hints]]
    } -result {1 urn:xmpp:omemo:2 0}

test omemo-answer-to-a-key-exchange-is-stored {the empty message that answers a key exchange carries a store hint: an offline sender learns from its archive that the exchange was taken, or repeats it on every message} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::romeoOffers legacy
        c clear
        c feed [::test::omemo::romeoSends hello]
        set answers [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]
        list [llength $answers] [llength [xsearch [lindex $answers 0] store -ns urn:xmpp:hints]]
    } -result {1 1}

test omemo-heartbeat-not-when-replying {a reply in between is the answer: no heartbeat at 53} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        for {set i 1} {$i <= 53} {incr i} {
            if {$i == 20} {
                set node [c omemo encrypt $::test::omemo::ROMEO "a reply"]
                $::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]
            }
            c feed [::test::omemo::romeoSends "m$i"]
        }
        llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]
    } -result 0

test omemo-heartbeat-postponed-during-mam {an archive page's heartbeat goes at mam:<QueryEnd>} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        for {set i 1} {$i <= 60} {incr i} {
            c omemo decryptForwarded [::test::omemo::romeoSends "old $i"]
        }
        set during [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
        c emit mam <QueryEnd> -id q1
        list $during [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
    } -result {0 1}

test omemo-heartbeat-once-per-account-walk {the account catch-up walk's pages hold their heartbeat until the walk settles: one, not one per page} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        c emit message <CatchupStarted> -jid ""
        set n 0
        set after {}
        foreach page {1 2 3} {
            for {set i 1} {$i <= 60} {incr i} {
                c omemo decryptForwarded [::test::omemo::romeoSends "old [incr n]"]
            }
            c emit mam <QueryEnd> -id q$page
            lappend after [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
        }
        # A chat's own <CatchupDone> is not the walk's.
        c emit message <CatchupDone> -jid $::test::omemo::ROMEO -count 180
        lappend after [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
        c emit message <CatchupDone> -jid "" -count 180
        lappend after [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
        # Outside a walk a query's end flushes as before; romeo has read
        # our heartbeat, so his next messages are on a new ratchet key.
        foreach m [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO] {
            $::R decrypt $::test::omemo::JBARE \
                [::xmpp::client::omemo::encFromNode [lindex [xsearch $m encrypted] 0]]
        }
        for {set i 1} {$i <= 60} {incr i} {
            c omemo decryptForwarded [::test::omemo::romeoSends "later $i"]
        }
        c emit mam <QueryEnd> -id q4
        lappend after [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
    } -result {0 0 0 0 1 2}

# ---- the catch-up's peek: the archive's newest page read before the walk ----
#
# decryptForwarded's mode `peek` reads a message ahead of the ones before
# it. The ratchet opens it from skipped keys where that costs nothing the
# walk needs; what it may not open comes back as an empty message marked
# `omemo_sealed` (never `omemo_unreadable`, never a heal), for message.tcl
# to keep sealed until the walk's copy opens it in order.

# $n of romeo's messages, as nodes, none fed yet.
proc ::test::omemo::romeoBacklog {n} {
    set out {}
    for {set i 1} {$i <= $n} {incr i} { lappend out [romeoSends "m$i"] }
    return $out
}

proc ::test::omemo::bodyOf {node} {
    if {[dict exists $node omemo_sealed]} { return sealed:[dict get $node omemo_sealed] }
    if {[dict exists $node omemo_unreadable]} { return unreadable:[dict get $node omemo_unreadable] }
    set b [xsearch $node body -get node]
    expr {$b eq "" ? "bodyless" : [dict get $b body]}
}

test omemo-peek-opens-out-of-order-within-the-bound {the peek opens the newest message ahead of the nine before it, the walk opens those from the kept keys, and the walk's copy of the newest is a duplicate with nothing to show} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        set msgs [::test::omemo::romeoBacklog 10]
        set peek [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 9] "" peek]]
        set walk {}
        foreach m [lrange $msgs 0 8] {
            lappend walk [::test::omemo::bodyOf [c omemo decryptForwarded $m]]
        }
        set again [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 9]]]
        list $peek $walk $again [llength [c written]]
    } -result {m10 {m1 m2 m3 m4 m5 m6 m7 m8 m9} bodyless 0}

test omemo-peek-keeps-a-row-sealed-past-the-bound {a message whose unwrap would drop kept keys stays sealed in the peek, nothing goes out for it, and the walk opens it and what came before it in order} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        # 1002 ahead: 1001 keys to keep for the ones before, past the
        # ratchet's 1000; 1000 ahead fits.
        set msgs [::test::omemo::romeoBacklog 1002]
        set far [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 1001] "" peek]]
        set written [llength [c written]]
        set near [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 999] "" peek]]
        set first [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 0]]]
        set last [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 1001]]]
        list $far $written $near $first $last
    } -result {{sealed:1001 keys} 0 m1000 m1 m1002}

test omemo-peek-keeps-a-broken-key-sealed {a key the ratchet refuses is no verdict in the peek: sealed, no heal; the walk's reading heals as today} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        set bad [::test::omemo::breakKey [::test::omemo::romeoSends a]]
        set node [::xmpp::client::omemo::bundlesNode legacy 4242]
        set peek [::test::omemo::bodyOf [c omemo decryptForwarded $bad "" peek]]
        set fetchedAfterPeek [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
        set walk [::test::omemo::bodyOf [c omemo decryptForwarded $bad]]
        c emit mam <QueryEnd> -id q1
        list $peek $fetchedAfterPeek $walk [expr {[::test::omemo::fetchesOf $::test::omemo::ROMEO $node] > 0}]
    } -result {sealed:crypto 0 unreadable:crypto 1}

test omemo-peek-keeps-a-key-exchange-over-a-session-sealed {a key exchange with a new base key is not taken ahead of its turn over a session there is (the state before the previous one would go, with the messages the walk still brings under it); the walk takes it} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        set old [::test::omemo::romeoSends "under the old session"]
        $::R forget_session $::test::omemo::JBARE [c omemo device_id]
        set fresh [::test::omemo::romeoSends "started over"]
        set peek [::test::omemo::bodyOf [c omemo decryptForwarded $fresh "" peek]]
        set walk [list [::test::omemo::bodyOf [c omemo decryptForwarded $old]] \
            [::test::omemo::bodyOf [c omemo decryptForwarded $fresh]]]
        list $peek $walk
    } -result {sealed:restart {{under the old session} {started over}}}

test omemo-peek-takes-a-key-exchange-where-there-is-no-session {a key exchange from a device we hold no session with is taken in the peek: nothing of it is lost} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::romeoOffers legacy
        c clear
        set msgs [::test::omemo::romeoBacklog 3]
        set peek [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 2] "" peek]]
        set walk [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 0]]]
        list $peek $walk
    } -result {m3 m1}

test omemo-peek-heartbeat-held-to-the-settle-once {the heartbeat the peek's newest message makes due goes once, at the account walk's settle; the walk's older messages, from the kept keys, make none} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        set msgs [::test::omemo::romeoBacklog 60]
        c emit message <CatchupStarted> -jid ""
        c omemo decryptForwarded [lindex $msgs 59] "" peek
        c emit mam <QueryEnd> -id peek
        set during [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
        foreach m [lrange $msgs 0 58] { c omemo decryptForwarded $m }
        c emit mam <QueryEnd> -id walk
        set walked [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
        c emit message <CatchupDone> -jid "" -count 60
        set settled [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
        c emit message <CatchupStarted> -jid ""
        c emit message <CatchupDone> -jid "" -count 0
        list $during $walked $settled [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
    } -result {0 0 1 1}

test omemo-peek-then-walk-across-a-restart {what the peek moved is in the store: a client started on the same store opens the older messages from the kept keys} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        set msgs [::test::omemo::romeoBacklog 5]
        set peek [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 4] "" peek]]
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store [c store]
        c2 ready
        ::test::omemo::settle c2
        set walk {}
        foreach m [lrange $msgs 0 3] {
            lappend walk [::test::omemo::bodyOf [c2 omemo decryptForwarded $m]]
        }
        set again [::test::omemo::bodyOf [c2 omemo decryptForwarded [lindex $msgs 4]]]
        c2 destroy
        list $peek $walk $again
    } -result {m5 {m1 m2 m3 m4} bodyless}

test omemo-own-devices-take-the-peers-profile {to a peer on 0.3 alone, our other device listed under both profiles is written in 0.3 beside the peer: one element for everyone, not a second one in :2 that only our device reads} \
    {*}$common -body {
        ::test::omemo::up
        set ::J2 [omemo_peer $::test::omemo::JBARE 999]
        set dev [c omemo device_id]
        foreach p {legacy v2} {
            srv put $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode $p] current \
                [::xmpp::client::omemo::deviceListToNode $p [list $dev 999]]
            srv put $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode $p 999] [expr {$p eq "v2" ? 999 : "current"}] \
                [::xmpp::client::omemo::bundleToNode [$::J2 bundle $p]]
        }
        ::test::omemo::romeoOffers legacy
        c disconnect
        ::test::omemo::up
        catch {c omemo encrypt_message $::test::omemo::ROMEO x}
        ::test::omemo::settle
        catch {c omemo encrypt_message $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set els [c omemo encrypt_message $::test::omemo::ROMEO "to both, once"]
        set el [lindex $els 0]
        set d [$::J2 decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $el]]
        list [llength $els] [dict get $el ns] [lsort -integer [xsearch $el header key -gather @rid]] \
            [dict get $d status] [encoding convertfrom utf-8 [dict get $d plaintext]]
    } -result {1 eu.siacs.conversations.axolotl {999 4242} ok {to both, once}}

# The empty messages client $cl wrote to $jid.
proc ::test::omemo::emptiesOf {cl jid} {
    set n 0
    foreach s [$cl written] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $jid} continue
        set enc [lindex [xsearch $s encrypted] 0]
        if {$enc eq "" || [llength [xsearch $enc payload]]} continue
        incr n
    }
    return $n
}

# An account walk whose pages read 60 of romeo's messages (a heartbeat due),
# dropped before it settles: the drop's own settle, offline, sends nothing.
proc ::test::omemo::walkDropped {} {
    ::test::omemo::up
    ::test::omemo::acknowledged
    c clear
    c emit message <CatchupStarted> -jid ""
    for {set i 1} {$i <= 60} {incr i} {
        c omemo decryptForwarded [::test::omemo::romeoSends "old $i"]
    }
    c emit mam <QueryEnd> -id q1
    c disconnect
    c emit message <CatchupDone> -jid "" -count 60
    ::test::omemo::emptiesOf c $::test::omemo::ROMEO
}

test omemo-heartbeat-held-across-a-drop {a heartbeat a walk held is not dropped with the connection: the next connection's walk sends it when it settles (audit 2026-10-30 A1 L2: the ratchet says it once per ratchet key)} \
    {*}$common -body {
        set offline [::test::omemo::walkDropped]
        c ready
        ::test::omemo::settle
        c emit message <CatchupStarted> -jid ""
        set during [::test::omemo::emptiesOf c $::test::omemo::ROMEO]
        c emit message <CatchupDone> -jid "" -count 0
        list $offline $during [::test::omemo::emptiesOf c $::test::omemo::ROMEO]
    } -result {0 0 1}

test omemo-heartbeat-held-across-a-restart {a heartbeat a walk held survives the app's end: a client started on the same store sends it when its first walk settles, once} \
    {*}$common -body {
        ::test::omemo::walkDropped
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store [c store]
        c2 ready
        ::test::omemo::settle c2
        c2 emit message <CatchupStarted> -jid ""
        c2 emit message <CatchupDone> -jid "" -count 0
        set first [::test::omemo::emptiesOf c2 $::test::omemo::ROMEO]
        c2 emit message <CatchupStarted> -jid ""
        c2 emit message <CatchupDone> -jid "" -count 0
        set out [list $first [::test::omemo::emptiesOf c2 $::test::omemo::ROMEO]]
        c2 destroy
        set out
    } -result {1 1}

test omemo-heal-held-across-a-drop {a heal a walk held is not dropped with the connection: the next connection's walk heals when it settles} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        c emit message <CatchupStarted> -jid ""
        c omemo decryptForwarded [::test::omemo::breakKey [::test::omemo::romeoSends a]]
        c disconnect
        c emit message <CatchupDone> -jid "" -count 1
        set node [::xmpp::client::omemo::bundlesNode legacy 4242]
        set offline [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
        c ready
        ::test::omemo::settle
        c emit message <CatchupStarted> -jid ""
        c emit message <CatchupDone> -jid "" -count 0
        ::test::omemo::settle
        list $offline [expr {[::test::omemo::fetchesOf $::test::omemo::ROMEO $node] > 0}]
    } -result {0 1}

# ---- trust -----------------------------------------------------------------------

test omemo-trust-transitions {free among undecided/trusted/untrusted, events on change only} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        c clear
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state untrusted
        list [lmap e [c events <TrustChanged>] { dict get $e -state }] \
             [llength [c events <TrustList>]] \
             [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] trust] \
             [::test::omemo::errcode {c omemo trust -jid $::test::omemo::ROMEO -device 77 -state trusted}] \
             [::test::omemo::errcode {c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state compromised}] \
             [::test::omemo::errcode {c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state maybe}]
    } -result {{trusted untrusted} 2 untrusted {OMEMO TRUST_NO_DEVICE} {OMEMO TRUST_TRANSITION} {OMEMO TRUST_TRANSITION}}

# A device listed before its bundle is there -- a device that has only just
# logged in -- has no key yet. Trusting it then would pin, as the key the user
# verified, whatever key came next, which the user was never shown (issue #5,
# point 1): refused, blind or not, and the key that lands is undecided.
test omemo-trust-before-the-key-is-refused {trusting a listed device whose key is not in yet is refused with TRUST_NO_KEY, blind or not, and the key that lands later is undecided and not verified} \
    {*}$common -body {
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omemo::RDEV]]
        ::test::omemo::warm
        ::test::omemo::romeoOffers legacy
        c clear
        set refused [list \
            [::test::omemo::errcode {c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state trusted}] \
            [::test::omemo::errcode {c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state trusted -blind 1}] \
            [::test::omemo::errcode {c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state untrusted -fingerprint abcd}]]
        set before [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        c omemo reset_sessions -jid $::test::omemo::ROMEO
        ::test::omemo::warm
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list $refused [dict get $before pending] [dict get $row trust] [dict get $row verified] \
            [expr {[dict get $row fingerprint] ne ""}] [llength [c events <TrustChanged>]]
    } -result {{{OMEMO TRUST_NO_KEY} {OMEMO TRUST_NO_KEY} {OMEMO FINGERPRINT_MISMATCH}} {} undecided 0 1 0}

# A refusal ahead of the key is kept and shown (issue #5, points 3 and 4):
# trust_list reports it as `pending` while the trust is still undecided, the
# fetch `trust` started failing (no bundle published yet) does not lose it,
# and the key a later fetch brings is untrusted from the start -- so with
# blind trust on, the device someone added to romeo's list is never
# encrypted to.
test omemo-untrusted-before-the-key-is-pending {a refusal of a listed device whose key is not in yet is reported as pending, outlives a failed fetch, and is the device's trust when a later fetch brings its key, so nothing is encrypted to it} \
    {*}$common -body {
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omemo::RDEV]]
        ::test::omemo::warm
        c clear
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state untrusted
        ::test::omemo::settle
        set waiting [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        set told [dict get [lindex [c events <TrustList>] end] -trustList]
        ::test::omemo::romeoOffers legacy
        c omemo reset_sessions -jid $::test::omemo::ROMEO
        ::test::omemo::warm
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list [dict get $waiting trust] [dict get $waiting pending] [dict get $waiting fingerprint] \
            [dict get [lindex $told 0] pending] \
            [dict get $row trust] [dict get $row pending] [expr {[dict get $row fingerprint] ne ""}] \
            [lmap e [c events <TrustChanged>] { dict get $e -state }] \
            [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
    } -result {undecided untrusted {} untrusted untrusted {} 1 untrusted {TACKY_OMEMO_TERMINAL UNTRUSTED}}

# Issue #5, point 2: the refusal is the store's, not memory's alone. A
# restart still reports it before any list is fetched, and applies it when
# the key comes.
test omemo-untrusted-before-the-key-survives-a-restart {a refusal given before the key is reported after a restart and is the device's trust when its key comes} \
    {*}$common -body {
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omemo::RDEV]]
        ::test::omemo::warm
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state untrusted
        ::test::omemo::settle
        set store [c store]
        # A second client's IQ ids start over: a server of its own.
        srv destroy
        omemo_fake_server create srv
        ::test::omemo::romeoOffers legacy
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store $store
        set offline [lmap r [c2 omemo trust_list -jid $::test::omemo::ROMEO] {
            list [dict get $r device] [dict get $r trust] [dict get $r pending]
        }]
        c2 ready
        ::test::omemo::settle c2
        catch {c2 omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle c2
        set row [lindex [c2 omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list $offline [dict get $row trust] [dict get $row pending] \
            [lmap {k v} [$store module_prefix [c2 account_id] omemo pending/] { set k }] \
            [::test::omemo::errcode {c2 omemo encrypt $::test::omemo::ROMEO x}]
    } -result {{{4242 undecided untrusted}} untrusted {} {} {TACKY_OMEMO_TERMINAL UNTRUSTED}}

# Issue #5, point 4: whichever path first brings the key applies the choice,
# a key exchange in a message as much as a bundle.
test omemo-untrusted-before-the-key-applies-from-a-key-exchange {a refusal given before the key is the device's trust when a key exchange brings the key first, and its stored row goes} \
    {*}$common -body {
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omemo::RDEV]]
        ::test::omemo::warm
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state untrusted
        ::test::omemo::settle
        set stored [lmap {k v} [[c store] module_prefix [c account_id] omemo pending/] { set k }]
        ::test::omemo::romeoLearnsJuliet
        c feed [::test::omemo::romeoSends hello]
        ::test::omemo::settle
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list $stored [dict get $row trust] [dict get $row pending] [expr {[dict get $row fingerprint] ne ""}] \
            [lmap {k v} [[c store] module_prefix [c account_id] omemo pending/] { set k }]
    } -result {pending/romeo@montague.lit/4242 untrusted {} 1 {}}

test omemo-undecided-takes-a-pending-refusal-back {undecided before the key takes a pending refusal back, from the store too, and the key that lands is undecided} \
    {*}$common -body {
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omemo::RDEV]]
        ::test::omemo::warm
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state untrusted
        ::test::omemo::settle
        c clear
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state undecided
        set back [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] pending]
        set stored [lmap {k v} [[c store] module_prefix [c account_id] omemo pending/] { set k }]
        set told [llength [c events <TrustList>]]
        ::test::omemo::romeoOffers legacy
        c omemo reset_sessions -jid $::test::omemo::ROMEO
        ::test::omemo::warm
        list $back $stored $told \
            [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] trust]
    } -result {{} {} 1 undecided}

# Blind trust is not the user's word: only a key they trusted themselves is
# `verified`, and only while it is that key.
test omemo-trust-verified-only-by-the-user {a key the user did not trust themselves is not verified; the user's trust makes it so, and any other choice undoes it} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set blind [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state untrusted
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state trusted
        set mine [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] verified]
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state undecided
        list [dict get $blind verified] $mine \
            [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] verified]
    } -result {0 1 0}

# "Clear inactive devices": the keys of devices no list names any more go;
# a listed one stays.
test omemo-forget-inactive {forget_inactive drops the rows of devices no list names, and keeps the listed ones} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set listed [c omemo forget_inactive -jid $::test::omemo::ROMEO]
        c omemo ApplyDevicelist $::test::omemo::ROMEO legacy [list 99]
        set active [lmap r [c omemo trust_list -jid $::test::omemo::ROMEO] { list [dict get $r device] [dict get $r active] }]
        c clear
        set n [c omemo forget_inactive -jid $::test::omemo::ROMEO]
        list $listed $active $n \
            [lmap r [c omemo trust_list -jid $::test::omemo::ROMEO] { dict get $r device }] \
            [llength [c events <TrustList>]]
    } -result {0 {{4242 0} {99 1}} 1 99 1}

test omemo-forget-inactive-does-not-turn-a-chat-to-the-clear {romeo's lists read empty and the user forgets his inactive devices, all he had: the chat stays encrypted, switched on in words, until the user switches it off; a choice of the user's is left as it is} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set r $::test::omemo::ROMEO
        foreach p {v2 legacy} { c omemo ApplyDevicelist $r $p {} }
        set see {list [c omemo PeerSupport $r] [c omemo is_enabled -jid $r] [c omemo ExplicitChoice $r] [c omemo DefaultPlaintext $r]}
        set out [list [eval $see] [c omemo forget_inactive -jid $r] [eval $see]]
        c omemo set_enabled -jid $r -value 0
        lappend out [c omemo forget_inactive -jid $r] [eval $see]
    } -result {{yes 1 {} 0} 1 {no 1 1 0} 0 {no 0 0 0}}

test omemo-trust-untrusted-device-not-encrypted-to {an untrusted only device makes the send TERMINAL} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state untrusted
        set blocked [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        list $blocked [dict get [c omemo encrypt $::test::omemo::ROMEO x] tag]
    } -result {{TACKY_OMEMO_TERMINAL UNTRUSTED} encrypted}

test omemo-trust-persists {trust decisions survive a client restart} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store [c store]
        dict get [lindex [c2 omemo trust_list -jid $::test::omemo::ROMEO] 0] trust
    } -result trusted

# The state a backup import leaves (backup.tcl): our own identity and
# sessions gone, what we know of other devices (the device/ rows) kept. The next account must be a new device *and* honour the kept rows in
# its first session, not TOFU the peer afresh and only find the rows on the
# launch after. The old device stays on the server's list, as it would, and is
# a recipient of every send; what the trust decision decides is whether romeo
# is reached at all: with his one device untrusted the module refuses the
# send (no peer named gets a key, whatever our own other device gets: the
# 2026-10-05 audit's account M1, which until then let such a message go out
# readable by our own devices alone), and trusting him again lets the same
# session encrypt to him.
test omemo-trust-survives-an-import {peer and trust rows without an identity bind the fresh identity's first session} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state untrusted
        set oldDev [c omemo device_id]
        set store [c store]
        set acct [c account_id]
        # What an import keeps of OMEMO (backup.tcl): the device/ rows.
        set ops {}
        foreach {key value} [$store module_prefix $acct omemo] {
            if {![string match device/* $key]} {
                lappend ops [::tacky::core::storage::op_module_delete $acct omemo $key]
            }
        }
        $store commit $ops
        set left [lsort [lmap {k v} [$store module_prefix $acct omemo] { set k }]]
        # The fake server remembers the IQ ids it answered and a second
        # client's ids start over, so the new device gets a server of its
        # own -- holding what the old device left there: its list and
        # bundle, and romeo's nodes.
        set oldList [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode legacy] current]
        set oldBundle [srv item $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode legacy $oldDev] current]
        srv destroy
        omemo_fake_server create srv
        ::test::omemo::romeoOffers legacy
        srv put $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode legacy] current $oldList
        srv put $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode legacy $oldDev] current $oldBundle
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store $store
        # Before <Ready>: no identity, so no account; the rows alone are not one.
        set offline [list [c2 omemo device_id] [c2 omemo trust_list -jid $::test::omemo::ROMEO]]
        c2 ready
        ::test::omemo::settle c2
        set row [lindex [c2 omemo trust_list -jid $::test::omemo::ROMEO] 0]
        # A message to romeo while his device is untrusted: refused as
        # terminal (nobody of his gets a key), once the fetches the encrypt
        # kicks off have been answered.
        set refused {}
        for {set i 0} {$i < 4} {incr i} {
            if {[catch {c2 omemo encrypt $::test::omemo::ROMEO x} node opts]} {
                if {[lindex [dict get $opts -errorcode] 0] eq "TACKY_OMEMO_TERMINAL"} {
                    set refused [dict get $opts -errorcode]
                    break
                }
            } else {
                set refused sent
                break
            }
            ::test::omemo::settle c2
        }
        set fetched [llength [lsearch -all -inline -exact \
            [lmap s [c2 written] { xsearch $s pubsub items -get @node }] \
            [::xmpp::client::omemo::bundlesNode legacy 4242]]]
        # Trusted again: the same session encrypts to him.
        c2 omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        set rids2 {}
        for {set i 0} {$i < 4} {incr i} {
            if {![catch {c2 omemo encrypt $::test::omemo::ROMEO x} node]} {
                set rids2 [lsort -integer [lmap k [xsearch $node header key] {
                    set r [xsearch $k -get @rid]
                    if {$r == [c2 omemo device_id]} continue   ;# the sender's own key
                    set r
                }]]
                break
            }
            ::test::omemo::settle c2
        }
        list left $left offline $offline \
             new_device [expr {[c2 omemo device_id] > 0 && [c2 omemo device_id] != $oldDev}] \
             trust [dict get $row trust] \
             fingerprint [expr {[dict get $row fingerprint] eq [$::R fingerprint]}] \
             new_fingerprint [dict get $row new_fingerprint] \
             untrusted_send $refused bundle_fetches $fetched \
             trusted_rids [expr {$rids2 eq [lsort -integer [list $oldDev 4242]]}]
    } -result {left device/romeo@montague.lit/4242 offline {0 {}}\
               new_device 1 trust untrusted fingerprint 1 new_fingerprint {}\
               untrusted_send {TACKY_OMEMO_TERMINAL UNTRUSTED} bundle_fetches 0 trusted_rids 1}

test omemo-blind-trust {BTBV defaults on, can be turned off, persists, and gates undecided devices} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set default [c omemo blind_trust]
        c omemo set_blind_trust -value 0
        set blocked [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        set allowed [dict get [c omemo encrypt $::test::omemo::ROMEO x] tag]
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store [c store]
        list $default [lmap e [c events <BlindTrust>] { dict get $e -value }] [c omemo blind_trust] \
             $blocked $allowed [c2 omemo blind_trust]
    } -result {1 0 0 {TACKY_OMEMO_TERMINAL UNDECIDED} encrypted 0}

test omemo-identity-change-is-compromised-and-sticky {a changed identity key flips the device to compromised until accepted} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set oldFp [$::R fingerprint]
        # The strict case: blind trust no longer decides for romeo, so the
        # change is recorded rather than taken (AutoAcceptKey).
        c omemo set_blind_trust -value 0
        # Romeo's device 4242 reappears with a new identity.
        set ::R2 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242] current \
            [::xmpp::client::omemo::bundleToNode [$::R2 bundle legacy]]
        c clear
        c omemo FetchBundle $::test::omemo::ROMEO 4242 legacy [list apply {args {}}]
        ::test::omemo::settle
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        set fpEvents [lmap e [c events <FingerprintChanged>] { expr {[dict get $e -fingerprint] eq [$::R2 fingerprint]} }]
        set refused [::test::omemo::errcode {c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted}]
        set blocked [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
        # Accept, refetch, talk to the new identity.
        c omemo accept_identity -jid $::test::omemo::ROMEO -device 4242
        set states [lmap e [c events <TrustChanged>] { dict get $e -state }]
        set after [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] trust]
        c omemo set_blind_trust -value 1
        c omemo FetchBundle $::test::omemo::ROMEO 4242 legacy [list apply {args {}}]
        ::test::omemo::settle
        set node [c omemo encrypt $::test::omemo::ROMEO "new key"]
        $::R2 set_device_list $::test::omemo::ROMEO legacy {4242}
        set d [$::R2 decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]]
        list [dict get $row trust] [expr {[dict get $row fingerprint] eq $oldFp}] \
             [expr {[dict get $row new_fingerprint] eq [$::R2 fingerprint]}] \
             $fpEvents $states $refused $blocked $after [dict get $d status]
    } \
    -result {compromised 1 1 1 {compromised undecided} {OMEMO TRUST_TRANSITION} {TACKY_OMEMO_TERMINAL UNTRUSTED} undecided ok}

test omemo-accept-identity-requires-compromised {accept_identity on a healthy device is refused} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        ::test::omemo::errcode {c omemo accept_identity -jid $::test::omemo::ROMEO -device 4242}
    } -result {OMEMO TRUST_TRANSITION}

# $acct learns juliet's keys as romeoLearnsJuliet has it, with the one-time
# pre-key at index $i of her bundle alone, so two peers learning the same
# bundle never spend the same pre-key.
proc ::test::omemo::learnsJulietWithPrekey {acct i} {
    variable JBARE
    romeoLearnsJuliet legacy $acct
    set dev [c omemo device_id]
    set b [::xmpp::client::omemo::bundleFromNode \
        [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] legacy]
    $acct set_bundle $JBARE $dev [dict replace $b prekeys [lrange [dict get $b prekeys] $i $i]]
}

# The impostor spends another one-time pre-key than romeo did: both learn
# the bundle before romeo's exchange is read (the cases below learn it after
# a settle, from the bundle republished without the spent one), and each
# picked one at random from it; when both picked the same (about one run in
# a hundred) the impostor's exchange met a spent pre-key, which the ratchet
# refuses before it compares identities, so it was dropped as a replay and
# the case failed with no body and no trust change.
test omemo-inbound-from-changed-identity-is-refused {a key exchange under a new identity is not decrypted} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::learnsJulietWithPrekey $::R 0
        c feed [::test::omemo::romeoSends first]
        # The strict case: blind trust no longer decides for romeo, so the
        # change is recorded rather than taken (AutoAcceptKey).
        c omemo set_blind_trust -value 0
        set ::R2 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        ::test::omemo::learnsJulietWithPrekey $::R2 1
        c clear
        c feed [::test::omemo::romeoSends impostor legacy $::R2]
        list [::test::omemo::bodies] [lmap e [c events <TrustChanged>] { dict get $e -state }] \
             [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] trust]
    } \
    -result {{{[OMEMO] Sender's identity key changed - possible MITM}} compromised compromised}

# Romeo's device $dev, now with the identity of $acct, on the server: his
# bundle there carries its key, and juliet fetches it.
proc ::test::omemo::romeoBundleIs {acct {dev 4242}} {
    variable ROMEO
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy $dev] current \
        [::xmpp::client::omemo::bundleToNode [$acct bundle legacy]]
    c omemo FetchBundle $ROMEO $dev legacy [list apply {args {}}]
    settle
}

proc ::test::omemo::romeoRow {{dev 4242}} {
    foreach row [c omemo trust_list -jid $::test::omemo::ROMEO] {
        if {[dict get $row device] == $dev} { return $row }
    }
    return ""
}

proc ::test::omemo::romeoDevices {} {
    lsort -integer [lmap row [c omemo trust_list -jid $::test::omemo::ROMEO] { dict get $row device }]
}

test omemo-inbound-from-changed-identity-leaves-the-session {a key exchange under a new identity to a device we have a session with is refused by the ratchet itself (IDENTITY), which moves nothing: the session and the store are as they were, no pre-key is spent, and the device is marked as changed as before} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        c feed [::test::omemo::romeoSends first]
        ::test::omemo::settle
        set sess [c omemo Session $::test::omemo::ROMEO $::test::omemo::RDEV]
        set before [list [tacky::omemo::ratchet session to_bytes $sess] \
            [llength [dict get [c omemo OwnBundle legacy] prekeys]]]
        # The strict case: blind trust no longer decides for romeo, so the
        # change is recorded rather than taken (AutoAcceptKey).
        c omemo set_blind_trust -value 0
        set ::R2 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        c clear
        c feed [::test::omemo::romeoSends impostor legacy $::R2]
        ::test::omemo::settle
        set now [c omemo Session $::test::omemo::ROMEO $::test::omemo::RDEV]
        set after [list [tacky::omemo::ratchet session to_bytes $now] \
            [llength [dict get [c omemo OwnBundle legacy] prekeys]]]
        set row [::test::omemo::romeoRow]
        list [::test::omemo::bodies] [expr {$now eq $sess}] [expr {$after eq $before}] \
            [dict get $row trust] [expr {[dict get $row new_fingerprint] eq [$::R2 fingerprint]}]
    } \
    -result {{{[OMEMO] Sender's identity key changed - possible MITM}} 1 1 compromised 1}

# A device's trust does not decide what is read (upstream tacky e316811):
# what an untrusted or compromised device sends under the key pinned for it
# opens, live and from the archive, with its sender_fp for the row's flag;
# what comes under another key than the pin still does not.
test omemo-untrusted-device-is-read {a message from a device the user marked untrusted is decrypted, live and from the archive, and carries its sender_fp} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        ::test::omemo::romeoLearnsJuliet
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state untrusted
        c clear
        c feed [::test::omemo::romeoSends "live"]
        set out [c omemo decryptForwarded [::test::omemo::romeoSends "archived"]]
        list [::test::omemo::bodies] [xsearch $out body -get body] \
            [expr {[dict get $out sender_fp] eq [$::R fingerprint]}] \
            [c omemo senderUntrusted $::test::omemo::ROMEO [$::R fingerprint]] \
            [c events <DecryptFailed>]
    } -result {live archived 1 1 {}}

# A stanza with no id at all: what makes two copies of one ciphertext one
# message is its key, which opens it once.
test omemo-archive-copy-of-a-live-ciphertext-without-an-id-shows-nothing {the archive's copy of an OMEMO message read live, with no id on either, has nothing to show; another message with the same text does} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        ::test::omemo::romeoLearnsJuliet
        set msg [::test::omemo::romeoSends "ok"]
        dict unset msg attrs id
        set again [::test::omemo::romeoSends "ok"]
        dict unset again attrs id
        c clear
        c feed $msg
        set out [::test::omemo::bodies]
        foreach m [list $msg $again] {
            set copy [c omemo decryptForwarded $m]
            lappend out [llength [xsearch $copy body]]
        }
        set out
    } -result {ok 0 1}

test omemo-compromised-device-is-read-under-its-pinned-key {a compromised device's messages under the key pinned for it are read; one under the key it now claims is not, and is told once} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet
        c feed [::test::omemo::romeoSends first]
        ::test::omemo::settle
        c omemo set_blind_trust -value 0
        set ::R2 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        c clear
        c feed [::test::omemo::romeoSends impostor legacy $::R2]
        ::test::omemo::settle
        c feed [::test::omemo::romeoSends "still me"]
        c feed [::test::omemo::romeoSends "impostor again" legacy $::R2]
        list [::test::omemo::bodies] [dict get [::test::omemo::romeoRow] trust] \
            [c omemo senderUntrusted $::test::omemo::ROMEO [$::R fingerprint]] \
            [c omemo senderUntrusted $::test::omemo::ROMEO [$::R2 fingerprint]]
    } -result {{{[OMEMO] Sender's identity key changed - possible MITM} {still me}} compromised 1 0}

test omemo-sender-untrusted-follows-blind-trust {an undecided device is a sender not trusted while blind trust does not decide for its JID, and a trusted one never is} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set fp [$::R fingerprint]
        set blind [c omemo senderUntrusted $::test::omemo::ROMEO $fp]
        c omemo set_blind_trust -value 0
        set strict [c omemo senderUntrusted $::test::omemo::ROMEO $fp]
        # A room's row names no real JID: the key is looked for everywhere.
        set inRoom [c omemo senderUntrusted room@conference.lit $fp]
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state trusted
        list $blind $strict $inRoom [c omemo senderUntrusted $::test::omemo::ROMEO $fp] \
            [c omemo senderUntrusted $::test::omemo::ROMEO ffff]
    } -result {0 1 1 0 0}

# The legacy key exchange $msg carries for juliet (or for device $rid), its
# one-time pre-key id rewritten to $id: what anyone can make of a captured
# stanza. Nothing of the exchange is checked before the ratchet looks the
# pre-key up, so one it does not hold is refused (PREKEY) with the identity
# the message claims unread by anything that verifies.
proc ::test::omemo::prekeyIdIs {msg id {rid ""}} {
    if {$rid eq ""} { set rid [c omemo device_id] }
    set varint {apply {{v} {
        set out {}
        while {$v >= 0x80} { lappend out [expr {($v & 0x7f) | 0x80}]; set v [expr {$v >> 7}] }
        lappend out $v
    }}}
    set children {}
    foreach c [dict get $msg children] {
        if {[dict get $c tag] eq "encrypted"} {
            set inner {}
            foreach cc [dict get $c children] {
                if {[dict get $cc tag] eq "header"} {
                    set keys {}
                    foreach k [dict get $cc children] {
                        if {[xsearch $k -get @rid] eq $rid} {
                            binary scan [binary decode base64 [dict get $k body]] cu* b
                            # The version byte, then protobuf fields; field 1
                            # is the one-time pre-key id.
                            set out [list [lindex $b 0]]
                            set i 1
                            while {$i < [llength $b]} {
                                set start $i
                                set key 0; set shift 0
                                while 1 {
                                    set x [lindex $b $i]; incr i
                                    set key [expr {$key | (($x & 0x7f) << $shift)}]; incr shift 7
                                    if {$x < 0x80} break
                                }
                                set len 0; set shift 0
                                while 1 {
                                    set x [lindex $b $i]; incr i
                                    set len [expr {$len | (($x & 0x7f) << $shift)}]; incr shift 7
                                    if {$x < 0x80} break
                                }
                                if {($key & 7) == 2} {
                                    lappend out {*}[lrange $b $start [expr {$i + $len - 1}]]
                                    incr i $len
                                } elseif {$key >> 3 == 1} {
                                    lappend out 0x08 {*}[{*}$varint $id]
                                } else {
                                    lappend out {*}[lrange $b $start [expr {$i - 1}]]
                                }
                            }
                            dict set k body [binary encode base64 [binary format cu* $out]]
                        }
                        lappend keys $k
                    }
                    dict set cc children $keys
                }
                lappend inner $cc
            }
            dict set c children $inner
        }
        lappend children $c
    }
    dict set msg children $children
    return $msg
}

# A key exchange on a pre-key we do not hold, spent or never ours, is refused
# before the ratchet checks anything of it (PREKEY), so the identity it
# claims is no one's word: whatever that identity, it is never a key change
# (the 2026-10-12 OMEMO audit's M1). It is unreadable, the placeholder of a
# broken session (and healed as one: omemo-inbound-forged-prekey-on-a-
# working-session-heals-once-and-keeps-it). A real key change is told by an
# exchange the ratchet authenticated, or by the device's next bundle.
test omemo-inbound-spent-prekey-under-a-new-identity-changes-no-trust {an exchange under another identity on a spent pre-key is unreadable and changes nothing of the device's trust} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        c omemo ApplyDevicelist $::test::omemo::ROMEO legacy [list $::test::omemo::RDEV 5151]
        set ::R3 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::learnsJulietWithPrekey $::R3 0
        $::R3 set_device_list $::test::omemo::ROMEO legacy {5151}
        set keep $::xmpp::client::omemo::SPENT_GRACE_MS
        set ::xmpp::client::omemo::SPENT_GRACE_MS 100
        # Our bundles go up again at once (warm's own session spent one).
        set ::xmpp::client::omemo::REPUBLISH_MIN_MS 0
        # The impostor draws the same pre-key from the same bundle.
        set ::R2 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        ::test::omemo::learnsJulietWithPrekey $::R2 0
        c feed [::test::omemo::romeoSends "spends it" legacy $::R3]
        # Spent for good: our bundle went up without it and the grace a
        # live key exchange gives it is over (SpentGrace, since 1.3.0-rc9;
        # from the republish since 2026-12-08).
        ::test::omemo::settle
        after 300 {set ::test::omemo::graced 1}
        vwait ::test::omemo::graced
        set ::xmpp::client::omemo::SPENT_GRACE_MS $keep
        # The strict case, where a key change would be recorded
        # (KeyChanged); the forged exchange below is read under blind trust,
        # where one would be taken (AutoAcceptKey).
        c omemo set_blind_trust -value 0
        set before [::test::omemo::romeoRow]
        c clear
        c feed [::test::omemo::romeoSends impostor legacy $::R2]
        ::test::omemo::settle
        list [::test::omemo::bodies] [expr {[::test::omemo::romeoRow] eq $before}] \
            [dict get $before trust] [dict get $before new_fingerprint] \
            [llength [c events <FingerprintChanged>]] [llength [c events <TrustChanged>]]
    } -result {{{[OMEMO] Could not decrypt message}} 1 undecided {} 0 0}

test omemo-inbound-forged-prekey-id-under-a-foreign-identity-changes-no-trust {a captured key exchange under another identity, its pre-key id rewritten to one we never had, neither marks the pinned device compromised nor offers its key as the device's new fingerprint} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set ::R2 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        ::test::omemo::learnsJulietWithPrekey $::R2 0
        set before [::test::omemo::romeoRow]
        set spare [llength [dict get [c omemo OwnBundle legacy] prekeys]]
        c clear
        c feed [::test::omemo::prekeyIdIs [::test::omemo::romeoSends forged legacy $::R2] 0xDEADBEEF]
        ::test::omemo::settle
        set row [::test::omemo::romeoRow]
        list [::test::omemo::bodies] [expr {$row eq $before}] [dict get $row trust] \
            [dict get $row new_fingerprint] [expr {[dict get $row fingerprint] ne [$::R2 fingerprint]}] \
            [llength [c events <FingerprintChanged>]] [llength [c events <TrustChanged>]] \
            [expr {[llength [dict get [c omemo OwnBundle legacy] prekeys]] == $spare}]
    } -result {{{[OMEMO] Could not decrypt message}} 1 undecided {} 1 0 0 1}

# The messages juliet wrote to romeo that carry a key exchange for him: a
# heal's key transport (the empty message that answers a key exchange goes
# on the session there is, and carries none).
proc ::test::omemo::keyExchangesToRomeo {} {
    lmap st [c written] {
        if {!([dict get $st tag] eq "message" && [xsearch $st -get @to] eq $::test::omemo::ROMEO
                && "true" in [xsearch $st encrypted header key -get @prekey])} continue
        set st
    }
}

# A message more than 2000 ahead of the chain (the ratchet's GAP) is refused
# before its MAC; a real one is a sender whose chain ran away from ours, and
# nothing but a new key exchange brings the two back: unreadable, like a
# broken session, and healed like one.
test omemo-inbound-gap-past-max-skip-heals-and-the-next-message-reads {a message 2002 ahead of the chain is the crypto placeholder, marked unreadable, re-keys the device once, changes no trust, and once romeo has read the heal his next message reads} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        set before [::test::omemo::romeoRow]
        # Romeo's chain runs 2001 messages ahead of what juliet has read.
        for {set i 0} {$i < 2001} {incr i} { $::R encrypt legacy [list $::test::omemo::JBARE] [encoding convertto utf-8 lost] }
        c clear
        c feed [::test::omemo::romeoSends "too far ahead"]
        ::test::omemo::settle
        set placeholder [lindex [c delivered] 0]
        set heals [::test::omemo::keyExchangesToRomeo]
        set fetched [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode [lindex [xsearch [lindex $heals 0] encrypted] 0]]]
        c feed [::test::omemo::romeoSends "after the heal"]
        list [::test::omemo::bodies] [dict getdef $placeholder omemo_unreadable ""] \
            [lmap e [c events <DecryptFailed>] { dict get $e -reason }] fetched $fetched heals [llength $heals] \
            romeo [dict get $d status] [dict get $d session_established] \
            [expr {[::test::omemo::romeoRow] eq $before}] \
            [llength [c events <FingerprintChanged>]] [llength [c events <TrustChanged>]]
    } -result {{{[OMEMO] Could not decrypt message} {after the heal}} crypto crypto fetched 1 heals 1 romeo ok 1 1 0 0}

# A key exchange on a pre-key juliet never had is anyone's to make; on a
# session that works it must not cost the session: it is unreadable and
# heals at most once a window, and the heal keeps the session it re-keys
# (Rekey), so romeo's next message on it still reads before he has seen
# the heal, and after it too. No trust moves.
test omemo-inbound-forged-prekey-on-a-working-session-heals-once-and-keeps-it {two forged key exchanges naming a pre-key juliet never had, on a working session, are two placeholders and one heal, change no trust, and romeo's messages read before and after he takes the heal} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        set ::R2 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        ::test::omemo::learnsJulietWithPrekey $::R2 0
        set before [::test::omemo::romeoRow]
        c clear
        c feed [::test::omemo::prekeyIdIs [::test::omemo::romeoSends forged legacy $::R2] 0xDEADBEEF]
        ::test::omemo::settle
        c feed [::test::omemo::prekeyIdIs [::test::omemo::romeoSends "forged again" legacy $::R2] 0xDEADBEEF]
        ::test::omemo::settle
        set heals [::test::omemo::keyExchangesToRomeo]
        set fetched [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
        # Romeo has not read the heal: his message goes on the session as it was.
        c feed [::test::omemo::romeoSends "on the old session"]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode [lindex [xsearch [lindex $heals 0] encrypted] 0]]]
        c feed [::test::omemo::romeoSends "after the heal"]
        list [::test::omemo::bodies] fetched $fetched heals [llength $heals] romeo [dict get $d status] \
            [expr {[::test::omemo::romeoRow] eq $before}] \
            [llength [c events <FingerprintChanged>]] [llength [c events <TrustChanged>]]
    } -result {{{[OMEMO] Could not decrypt message} {[OMEMO] Could not decrypt message} {on the old session} {after the heal}} fetched 1 heals 1 romeo ok 1 0 0}

# A fault of the ratchet's own (a panic it caught: INTERNAL) is no broken
# session: the message is unreadable, logged as an error, and nothing heals.
test omemo-inbound-ratchet-fault-is-unreadable-and-not-healed {a message the ratchet fails on internally is the crypto placeholder, fetches no bundle, sends no key transport, and the session reads romeo's next message} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        rename ::tacky::omemo::ratchet::session::decrypt_key ::test::omemo::decrypt_key
        proc ::tacky::omemo::ratchet::session::decrypt_key {args} {
            return -code error -errorcode {TACKY tacky::omemo -10 INTERNAL} \
                "::tacky::omemo::ratchet::session::decrypt_key: an internal failure of the ratchet"
        }
        try {
            c feed [::test::omemo::romeoSends faulted]
            ::test::omemo::settle
        } finally {
            rename ::tacky::omemo::ratchet::session::decrypt_key {}
            rename ::test::omemo::decrypt_key ::tacky::omemo::ratchet::session::decrypt_key
        }
        set placeholder [lindex [c delivered] 0]
        c feed [::test::omemo::romeoSends "read on"]
        list [::test::omemo::bodies] [dict getdef $placeholder omemo_unreadable ""] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]] \
            [llength [::test::omemo::keyExchangesToRomeo]]
    } -result {{{[OMEMO] Could not decrypt message} {read on}} crypto 0 0}

test omemo-inbound-plain-duplicate-is-silent {a plain message read before, delivered again under another stanza id, shows nothing, fails nothing and heals nothing} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        set m [::test::omemo::romeoSends once]
        c clear
        c feed $m
        c feed [dict set m attrs id again]
        ::test::omemo::settle
        list [::test::omemo::bodies] [llength [c events <DecryptFailed>]] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]] \
            [llength [::test::omemo::keyExchangesToRomeo]]
    } -result {once 0 0 0}

# A second heal before romeo has answered the first must not restart again:
# that would let go of the state romeo is still sending under. It sends the
# pending key exchange again, fetching nothing, and romeo's message on the
# old session still reads; the window is opened up so the second heal runs.
test omemo-second-heal-before-an-answer-resends-the-key-exchange {a second heal while the first re-key is unanswered fetches no bundle, sends the same key exchange again, and keeps the state romeo is still sending under} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        c feed [::test::omemo::breakKey [::test::omemo::romeoSends one]]
        ::test::omemo::settle
        set ::xmpp::client::omemo::HEAL_WINDOW_MS 0
        c feed [::test::omemo::breakKey [::test::omemo::romeoSends two]]
        ::test::omemo::settle
        set heals [::test::omemo::keyExchangesToRomeo]
        set bases [lmap h $heals {
            set k [lindex [xsearch [lindex [xsearch $h encrypted] 0] header key -get body] 0]
            binary encode hex [string range [binary decode base64 $k] 0 60]
        }]
        set fetched [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
        c feed [::test::omemo::romeoSends "on the old session"]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode [lindex [xsearch [lindex $heals end] encrypted] 0]]]
        c feed [::test::omemo::romeoSends "after the heal"]
        list [lrange [::test::omemo::bodies] 2 end] fetched $fetched heals [llength $heals] \
            [expr {[lindex $bases 0] eq [lindex $bases 1]}] romeo [dict get $d status]
    } -result {{{on the old session} {after the heal}} fetched 1 heals 2 1 romeo ok}

# Both sides started over naming a one-time pre-key the other no longer
# has (stood in for here by rewriting the id in every exchange that crosses):
# neither can take the other's exchange, and a heal that only sent its own
# again would leave them so for good. After HEAL_RESENDS such heals the next
# one fetches a fresh bundle and starts over, which romeo takes, and the two
# converge.
test omemo-heals-that-only-resend-give-way-to-a-fresh-rekey {with juliet's and romeo's exchanges both unreadable to the other, juliet's heals resend her pending exchange three times, the fourth fetches a bundle and starts over with a new exchange romeo takes, and his next message reads} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        set ::xmpp::client::omemo::HEAL_WINDOW_MS 0
        set node [::xmpp::client::omemo::bundlesNode legacy 4242]
        # Romeo starts over too, his exchange naming a pre-key juliet lacks.
        $::R forget_session $::test::omemo::JBARE [c omemo device_id]
        set sent 0
        for {set i 0} {$i < 5} {incr i} {
            c feed [::test::omemo::prekeyIdIs [::test::omemo::romeoSends "stale $i"] 0xDEADBEEF]
            ::test::omemo::settle
            # Juliet's exchanges as romeo sees them: lacking his pre-key,
            # but for the last heal's, which is the fresh one.
            set heals [::test::omemo::keyExchangesToRomeo]
            foreach h [lrange $heals $sent end] {
                set enc [lindex [xsearch $h encrypted] 0]
                if {$i < 4} { set enc [lindex [xsearch [::test::omemo::prekeyIdIs [j message {j #as-is $enc}] 0xDEADBEEF 4242] encrypted] 0] }
                set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $enc]]
                lappend seen [dict get $d status]
            }
            set sent [llength $heals]
            lappend fetches [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
        }
        set bases [lmap h $heals {
            set k [lindex [xsearch [lindex [xsearch $h encrypted] 0] header key -get body] 0]
            binary encode hex [string range [binary decode base64 $k] 0 60]
        }]
        c clear
        c feed [::test::omemo::romeoSends "converged"]
        list $fetches [llength $heals] [llength [lsort -unique [lrange $bases 0 3]]] \
            [expr {[lindex $bases 4] ne [lindex $bases 0]}] $seen [::test::omemo::bodies]
    } -result {{1 1 1 1 2} 5 1 1 {crypto crypto crypto crypto ok} converged}

test omemo-key-change-under-blind-trust-is-taken {under blind trust, with no device of romeo verified, a device that comes back under a new identity (a reinstall) keeps going: still undecided, pinned to the new key with no pending one, <FingerprintChanged> told, and the next message reaches the new identity, as Conversations does} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        c clear
        ::test::omemo::romeoBundleIs $::R2
        set row [::test::omemo::romeoRow]
        set node [c omemo encrypt $::test::omemo::ROMEO "after the reinstall"]
        $::R2 set_device_list $::test::omemo::ROMEO legacy {4242}
        set d [$::R2 decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]]
        list [dict get $row trust] [expr {[dict get $row fingerprint] eq [$::R2 fingerprint]}] \
            [dict get $row new_fingerprint] \
            [lmap e [c events <FingerprintChanged>] { expr {[dict get $e -fingerprint] eq [$::R2 fingerprint]} }] \
            [lmap e [c events <TrustChanged>] { dict get $e -state }] [dict get $d status]
    } -result {undecided 1 {} 1 {} ok}

test omemo-trust-is-for-the-key-shown {trust with the fingerprint the user was shown is refused when blind trust has taken another key for the device since, whatever the state asked for, changing nothing and telling nothing; with the current one, in any spelling, it is taken (issue #154)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set shown [dict get [::test::omemo::romeoRow] fingerprint]
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        ::test::omemo::romeoBundleIs $::R2
        c clear
        set refused [lmap how {{trusted} {trusted -blind 1} {untrusted} {undecided}} {
            ::test::omemo::errcode {
                c omemo trust -jid $::test::omemo::ROMEO -device 4242 -fingerprint $shown -state {*}$how
            }
        }]
        set row [::test::omemo::romeoRow]
        set still [list [dict get $row trust] [dict get $row verified] [llength [c events <TrustChanged>]]]
        set now [dict get $row fingerprint]
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted \
            -fingerprint [string toupper [regsub -all {(.{8})} $now {\1 }]]
        set row [::test::omemo::romeoRow]
        list [lsort -unique $refused] [llength $refused] $still [expr {$now eq [$::R2 fingerprint]}] \
            [dict get $row trust] [dict get $row verified]
    } -result {{{OMEMO FINGERPRINT_MISMATCH}} 4 {undecided 0 0} 1 trusted 1}

test omemo-compromised-device-heals-under-blind-trust {a device left compromised by a change made while blind trust did not decide is taken at its next bundle once it does again: undecided under the key it claims} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        c omemo set_blind_trust -value 0
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        ::test::omemo::romeoBundleIs $::R2
        set stuck [dict get [::test::omemo::romeoRow] trust]
        c omemo set_blind_trust -value 1
        c clear
        ::test::omemo::romeoBundleIs $::R2
        set row [::test::omemo::romeoRow]
        list $stuck [dict get $row trust] [expr {[dict get $row fingerprint] eq [$::R2 fingerprint]}] \
            [dict get $row new_fingerprint] [lmap e [c events <TrustChanged>] { dict get $e -state }]
    } -result {compromised undecided 1 {} undecided}

test omemo-inbound-from-reinstalled-device-under-blind-trust-is-read {under blind trust a key exchange from a device back under a new identity is read, and the device is pinned to that identity} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::learnsJulietWithPrekey $::R 0
        c feed [::test::omemo::romeoSends first]
        set ::R2 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        ::test::omemo::learnsJulietWithPrekey $::R2 1
        c clear
        c feed [::test::omemo::romeoSends "new install"]
        c feed [::test::omemo::romeoSends "new install" legacy $::R2]
        set row [::test::omemo::romeoRow]
        list [lrange [::test::omemo::bodies] end end] [dict get $row trust] \
            [expr {[dict get $row fingerprint] eq [$::R2 fingerprint]}] [dict get $row new_fingerprint]
    } -result {{{new install}} undecided 1 {}}

test omemo-key-change-after-a-verified-device-is-not-taken {once the user has verified a device of romeo, blind trust no longer decides for him, and another device of his that changes its key is compromised, the change recorded for the user to accept} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        c omemo ApplyDevicelist $::test::omemo::ROMEO legacy [list $::test::omemo::RDEV 5151]
        set ::R3 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::romeoBundleIs $::R3 5151
        c omemo trust -jid $::test::omemo::ROMEO -device 5151 -state trusted
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        ::test::omemo::romeoBundleIs $::R2
        set row [::test::omemo::romeoRow]
        list [dict get $row trust] [expr {[dict get $row new_fingerprint] eq [$::R2 fingerprint]}] \
            [dict get [::test::omemo::romeoRow 5151] trust]
    } -result {compromised 1 trusted}

test omemo-accept-identity-pins-the-key-shown {accept_identity with the fingerprint the user was shown is refused when the device has claimed another key since, changing nothing, and pins the key shown otherwise (written in any case, with spaces)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        # The strict case: blind trust no longer decides for romeo, so the
        # change is recorded rather than taken (AutoAcceptKey).
        c omemo set_blind_trust -value 0
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        ::test::omemo::romeoBundleIs $::R2
        set shown [dict get [::test::omemo::romeoRow] new_fingerprint]
        set ::J2 [omemo_peer $::test::omemo::ROMEO 4242]
        ::test::omemo::romeoBundleIs $::J2
        set refused [::test::omemo::errcode {
            c omemo accept_identity -jid $::test::omemo::ROMEO -device 4242 -fingerprint $shown
        }]
        set still [dict get [::test::omemo::romeoRow] trust]
        set third [$::J2 fingerprint]
        c omemo accept_identity -jid $::test::omemo::ROMEO -device 4242 \
            -fingerprint [string toupper [regsub -all {(.{8})} $third {\1 }]]
        set row [::test::omemo::romeoRow]
        list [expr {$shown eq [$::R2 fingerprint]}] $refused $still \
            [expr {[dict get $row fingerprint] eq $third}] [dict get $row trust]
    } -result {1 {OMEMO FINGERPRINT_MISMATCH} compromised 1 undecided}

test omemo-key-exchange-under-a-new-key-keeps-a-trusted-device-trusted {a key exchange under another key from the peer's JID does not flip a device the user trusted: it stays trusted and pinned to its old key, the new key is recorded and told as <FingerprintChanged> with no <TrustChanged>, its message is the placeholder, and sends still go to the old key} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::romeoOffers legacy
        c feed [::test::omemo::romeoSends first]
        ::test::omemo::settle
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        c clear
        c feed [::test::omemo::romeoSends impostor legacy $::R2]
        ::test::omemo::settle
        set row [::test::omemo::romeoRow]
        set node [c omemo encrypt $::test::omemo::ROMEO "still you"]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]]
        list [::test::omemo::bodies] [dict get $row trust] \
            [expr {[dict get $row fingerprint] eq [$::R fingerprint]}] \
            [expr {[dict get $row new_fingerprint] eq [$::R2 fingerprint]}] \
            [lmap e [c events <FingerprintChanged>] { expr {[dict get $e -fingerprint] eq [$::R2 fingerprint]} }] \
            [c events <TrustChanged>] [dict get $d status] [dict get $d plaintext]
    } -result {{{[OMEMO] Sender's identity key changed - possible MITM}} trusted 1 1 1 {} ok {still you}}

# Until 1.2.0 SenderOf keyed the rows by the wire spelling: a key exchange
# from `Romeo@Montague.lit` was a fresh TOFU row beside romeo's verified one,
# read, filed in romeo's chat and shown clean, since senderUntrusted looked
# under the prepared JID (the review of 2026-11-07, H2).
test omemo-key-exchange-from-a-case-changed-jid-meets-the-same-pin {a key exchange under another key from the peer's JID spelled in another case is the peer's device's: the trusted device stays trusted under its pin, the new key is recorded on that one row and told, the message is the placeholder, and no row is made under the spelling} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::romeoOffers legacy
        c feed [::test::omemo::romeoSends first]
        ::test::omemo::settle
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        c clear
        set msg [::test::omemo::romeoSends impostor legacy $::R2]
        dict set msg attrs from Romeo@Montague.lit/garden
        c feed $msg
        ::test::omemo::settle
        set row [::test::omemo::romeoRow]
        list [::test::omemo::bodies] [dict get $row trust] \
            [expr {[dict get $row fingerprint] eq [$::R fingerprint]}] \
            [expr {[dict get $row new_fingerprint] eq [$::R2 fingerprint]}] \
            [lmap e [c events <FingerprintChanged>] { list [dict get $e -jid] [expr {[dict get $e -fingerprint] eq [$::R2 fingerprint]}] }] \
            [c events <TrustChanged>] [c omemo Row Romeo@Montague.lit 4242] \
            [llength [c omemo trust_list -jid $::test::omemo::ROMEO]]
    } -result {{{[OMEMO] Sender's identity key changed - possible MITM}} trusted 1 1 {{romeo@montague.lit 1}} {} {} 1}

test omemo-rows-under-a-wire-spelling-are-merged-under-the-prepared-jid {device, session and pending rows an older build keyed by a wire spelling are re-keyed under the prepared JID at load: the older pin kept, the other key recorded as new_key, the trust decided wins, the old rows gone} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        set m $::xmpp::client::omemo::MODULE
        set acc [c account_id]
        set row [c omemo Row $::test::omemo::ROMEO 4242]
        # The same device under another spelling, seen later, under another key.
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        set odd [dict replace $row key [$::R2 fingerprint] trust undecided first_seen [expr {[dict get $row first_seen] + 10}]]
        # A device known under the odd spelling alone, its session with it.
        set ::R3 [omemo_peer $::test::omemo::ROMEO 5151]
        set alone [dict replace $row key [$::R3 fingerprint] trust untrusted]
        set sess [[c store] module_get $acc $m session/legacy/$::test::omemo::ROMEO/4242]
        [c store] commit [list \
            [::tacky::core::storage::op_module_put_text $acc $m device/Romeo@Montague.lit/4242 $odd] \
            [::tacky::core::storage::op_module_put_text $acc $m device/Romeo@Montague.lit/5151 $alone] \
            [::tacky::core::storage::op_module_put $acc $m session/legacy/Romeo@Montague.lit/5151 $sess] \
            [::tacky::core::storage::op_module_put $acc $m session/legacy/Romeo@Montague.lit/4242 $sess]]
        c omemo LoadDevices
        set r4 [c omemo Row $::test::omemo::ROMEO 4242]
        set r5 [c omemo Row $::test::omemo::ROMEO 5151]
        set keys [lsort [lmap {k v} [[c store] module_prefix $acc $m device/] { set k }]]
        list [dict get $r4 trust] [expr {[dict get $r4 key] eq [dict get $row key]}] \
            [expr {[dict get $r4 new_key] eq [$::R2 fingerprint]}] \
            [dict get $r5 trust] [expr {[dict get $r5 key] eq [$::R3 fingerprint]}] \
            $keys [c omemo Row Romeo@Montague.lit 4242] \
            [expr {[[c store] module_get $acc $m session/legacy/$::test::omemo::ROMEO/5151] eq $sess}] \
            [[c store] module_get $acc $m session/legacy/Romeo@Montague.lit/4242]
    } -result [list trusted 1 1 untrusted 1 [list device/romeo@montague.lit/4242 device/romeo@montague.lit/5151] {} 1 {}]

test omemo-new-key-in-a-bundle-keeps-an-untrusted-device-untrusted {a bundle with another key (fetched by reset_sessions' heal) does not turn a device the user refused into a compromised one, which accepting would make undecided: it stays untrusted with the key recorded, and accepting the key keeps it untrusted} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state untrusted
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242] current \
            [::xmpp::client::omemo::bundleToNode [$::R2 bundle legacy]]
        c clear
        c omemo reset_sessions -jid $::test::omemo::ROMEO
        ::test::omemo::settle
        set row [::test::omemo::romeoRow]
        set fpEvents [llength [c events <FingerprintChanged>]]
        c omemo accept_identity -jid $::test::omemo::ROMEO -device 4242
        set after [::test::omemo::romeoRow]
        list [dict get $row trust] [expr {[dict get $row new_fingerprint] eq [$::R2 fingerprint]}] \
            $fpEvents [c events <TrustChanged>] [dict get $after trust] \
            [expr {[dict get $after fingerprint] eq [$::R2 fingerprint]}]
    } -result {untrusted 1 1 {} untrusted 1}

# ---- device ids the sender chooses ------------------------------------------------

test omemo-devicelist-duplicate-id-is-one-device {a device id listed twice is one device: listed once, and a message wraps one key for it} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [j list -ns $::test::omemo::NS_L { j device -id 4242; j device -id 4242 }]
        ::test::omemo::warm
        set node [c omemo encrypt $::test::omemo::ROMEO once]
        list [c omemo device_list -jid $::test::omemo::ROMEO] \
            [llength [lsearch -all [xsearch $node header key -gather @rid] 4242]]
    } -result {4242 1}

test omemo-key-exchange-from-an-unlisted-device-makes-no-device {a key exchange from a device the sender's known list does not name, nor the list asked for again: the message is read, and there is no row and no session for the device} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        $::R2 set_device_list $::test::omemo::ROMEO legacy {5151}
        c clear
        c feed [::test::omemo::romeoSends hi legacy $::R2]
        ::test::omemo::settle
        list [::test::omemo::bodies] [lmap e [c events <DecryptFailed>] { dict get $e -reason }] \
            [::test::omemo::romeoDevices] \
            [[c store] module_get [c account_id] omemo session/legacy/$::test::omemo::ROMEO/5151] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy]]
    } -result {hi {} 4242 {} 1}

test omemo-first-key-exchange-of-an-account-that-never-signed-in-is-read {juliet writes to romeo before his account ever signed in (his list read as no node, so empty); he signs in, lists his device and writes: his first message, a key exchange from a device the list we hold does not name, waits for the list read again and is read, no placeholder} \
    {*}$common -body {
        ::test::omemo::up
        # Nothing of romeo's on the server yet: the list reads as no node.
        ::test::omemo::warm
        set before [c omemo device_list -jid $::test::omemo::ROMEO]
        # Romeo signs in: his list and bundle go up, and he writes.
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        c feed [::test::omemo::romeoSends hello legacy]
        set held [::test::omemo::bodies]
        ::test::omemo::settle
        c feed [::test::omemo::romeoSends again legacy]
        ::test::omemo::settle
        list $before $held [::test::omemo::bodies] [c events <DecryptFailed>] \
            [c omemo device_list -jid $::test::omemo::ROMEO] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy]]
    } -result {{} {} {hello again} {} 4242 1}

test omemo-unlisted-key-exchange-waits-and-is-read-when-the-list-does-not-name-it {a key exchange from an unlisted device waits for the list read again, and is read when the fresh list still leaves the device out; messages held meanwhile are read in order} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        $::R2 set_device_list $::test::omemo::ROMEO legacy {5151}
        c clear
        c feed [::test::omemo::romeoSends one legacy $::R2]
        c feed [::test::omemo::romeoSends two legacy $::R2]
        set held [::test::omemo::bodies]
        ::test::omemo::settle
        list $held [::test::omemo::bodies] \
            [lmap e [c events <DecryptFailed>] { dict get $e -reason }] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy]]
    } -result {{} {one two} {} 1}

test omemo-a-device-added-after-its-list-was-read-is-read-at-once {a list read before the sender added a device: the new device's first key exchange waits for the list read again, which names it now, and is read} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        $::R2 set_device_list $::test::omemo::ROMEO legacy {5151}
        # Romeo's new device lists itself after juliet read his list.
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {4242 5151}]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 5151] current \
            [::xmpp::client::omemo::bundleToNode [$::R2 bundle legacy]]
        c clear
        c feed [::test::omemo::romeoSends hi legacy $::R2]
        ::test::omemo::settle
        list [::test::omemo::bodies] [c events <DecryptFailed>] [::test::omemo::romeoDevices]
    } -result {hi {} {4242 5151}}

test omemo-list-read-absent-is-read-again-on-omemo-caps-or-a-mutual-subscription {a list read as no node is read again once the contact's caps carry a device list +notify (resolved, or known at an available presence), or the subscription becomes mutual; once per absent read, and never for a list that was there} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::warm
        set node [::xmpp::client::omemo::devicesNode legacy]
        set rj $::test::omemo::ROMEO
        set n0 [::test::omemo::fetchesOf $rj $node]
        # Caps without OMEMO: nothing read.
        c peer_features $rj {urn:xmpp:jingle:1}
        c bus publish <CapsResolved> -jid $rj/garden
        ::test::omemo::settle
        set n1 [::test::omemo::fetchesOf $rj $node]
        # Caps with a device list +notify: read again, once.
        c peer_features $rj [list ${node}+notify]
        c bus publish <CapsResolved> -jid $rj/garden
        c bus publish <CapsResolved> -jid $rj/phone
        ::test::omemo::settle
        set n2 [::test::omemo::fetchesOf $rj $node]
        # Still no node: absent again; an available presence whose caps
        # (known already) carry it reads it again too.
        c bus publish <Presence> [j presence -from $rj/garden]
        ::test::omemo::settle
        set n2p [::test::omemo::fetchesOf $rj $node]
        # Absent again, and a mutual subscription reads it.
        c set_subscription $rj both
        c bus publish roster:<Changed> -action update -jid $rj
        ::test::omemo::settle
        set n3 [::test::omemo::fetchesOf $rj $node]
        # Now romeo lists a device: a list that is there is not read again.
        ::test::omemo::romeoOffers legacy
        c bus publish roster:<Changed> -action update -jid $rj
        ::test::omemo::settle
        set n4 [::test::omemo::fetchesOf $rj $node]
        c bus publish roster:<Changed> -action update -jid $rj
        c bus publish <CapsResolved> -jid $rj/garden
        ::test::omemo::settle
        list [expr {$n1 - $n0}] [expr {$n2 - $n1}] [expr {$n2p - $n2}] [expr {$n3 - $n2p}] \
            [expr {$n4 - $n3}] [expr {[::test::omemo::fetchesOf $rj $node] - $n4}] \
            [c omemo device_list -jid $rj]
    } -result {0 1 1 1 1 0 4242}

test omemo-key-exchange-read-before-the-list-is-provisional {a key exchange read before the sender's list is known makes its device known until the list comes: then a device the list does not name is forgotten, its session with it, and one it names stays} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::learnsJulietWithPrekey $::R 0
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::learnsJulietWithPrekey $::R2 1
        $::R2 set_device_list $::test::omemo::ROMEO legacy {5151}
        c feed [::test::omemo::romeoSends one legacy $::R2]
        c feed [::test::omemo::romeoSends two]
        set during [::test::omemo::romeoDevices]
        ::test::omemo::settle
        list [::test::omemo::bodies] $during [::test::omemo::romeoDevices] \
            [[c store] module_get [c account_id] omemo session/legacy/$::test::omemo::ROMEO/5151]
    } -result {{one two} {4242 5151} 4242 {}}

test omemo-provisional-devices-are-bounded {while a sender's list is unknown no more than PROVISIONAL_MAX of its devices are made known by key exchanges; the next is not read (once its wait for the list, which nobody answers here, is over)} \
    {*}$common -body {
        set ::xmpp::client::omemo::PROVISIONAL_MAX 1
        set ::xmpp::client::omemo::UNLISTED_HOLD_MS 50
        ::test::omemo::up
        srv mute [::xmpp::client::omemo::devicesNode legacy]
        ::test::omemo::learnsJulietWithPrekey $::R 0
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::learnsJulietWithPrekey $::R2 1
        $::R2 set_device_list $::test::omemo::ROMEO legacy {5151}
        c feed [::test::omemo::romeoSends one]
        c feed [::test::omemo::romeoSends two legacy $::R2]
        ::test::omemo::settle
        set during [::test::omemo::bodies]
        ::test::omemo::pause 120
        list $during [::test::omemo::bodies] [::test::omemo::romeoDevices]
    } -result {one {one {[OMEMO] Message from a device the sender does not list}} 4242}

# The same message with no key in it marked a key exchange: to a reader with
# no session with its sender, a message on a session it never had.
proc ::test::omemo::notKex {msg} {
    set children {}
    foreach c [dict get $msg children] {
        if {[dict get $c tag] eq "encrypted"} {
            set inner {}
            foreach cc [dict get $c children] {
                if {[dict get $cc tag] eq "header"} {
                    dict set cc children [lmap k [dict get $cc children] {
                        dict set k attrs [dict remove [dict get $k attrs] prekey]
                        set k
                    }]
                }
                lappend inner $cc
            }
            dict set c children $inner
        }
        lappend children $c
    }
    dict set msg children $children
    return $msg
}

# notKex takes the flag off a key exchange, and XEP-0384 0.9.1 §5.6 reads the
# kind of a key from its contents: the message stays a key exchange, from a
# device romeo's list does not name, so it is that placeholder.
test omemo-heal-only-a-listed-device {a broken message from a device the sender's list does not name is the placeholder, and fetches no bundle and keeps no heal deadline: the sid is the sender's to choose} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        $::R2 set_device_list $::test::omemo::ROMEO legacy {5151}
        set msg [::test::omemo::notKex [::test::omemo::romeoSends hi legacy $::R2]]
        c clear
        srv fail_read [::xmpp::client::omemo::devicesNode legacy] remote-server-timeout
        c feed $msg
        ::test::omemo::settle
        list [::test::omemo::bodies] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 5151]] \
            [dict keys [set [c.omemo.healing info vars HealAt]]]
    } -result {{{[OMEMO] Message from a device the sender does not list}} 0 {}}

test omemo-heal-deadlines-that-passed-are-forgotten {the heal deadlines kept across reconnects do not pile up: one whose window has passed is forgotten at the next heal} \
    {*}$common -body {
        set ::xmpp::client::omemo::HEAL_WINDOW_MS 20
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {4242 4243}]
        c omemo FetchDevicelist $::test::omemo::ROMEO legacy [list apply {args {}}]
        ::test::omemo::settle
        c omemo Heal $::test::omemo::ROMEO 4242 legacy
        ::test::omemo::pause 40
        c omemo Heal $::test::omemo::ROMEO 4243 legacy
        dict keys [set [c.omemo.healing info vars HealAt]]
    } -result {{romeo@montague.lit 4243 legacy}}

test omemo-heal-not-held-by-a-clock-set-back {a heal deadline further ahead than the window, which only a clock set back since can have made, does not hold the device's next heal for the whole step} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set node [::xmpp::client::omemo::bundlesNode legacy 4242]
        set before [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
        c omemo Heal $::test::omemo::ROMEO 4242 legacy
        ::test::omemo::settle
        # The clock set back a day since: the deadline is a day and a window away.
        dict set [c.omemo.healing info vars HealAt] [list $::test::omemo::ROMEO 4242 legacy] \
            [expr {[clock milliseconds] + 86400000}]
        c omemo Heal $::test::omemo::ROMEO 4242 legacy
        ::test::omemo::settle
        expr {[::test::omemo::fetchesOf $::test::omemo::ROMEO $node] - $before}
    } -result 2

test omemo-spk-stamp-ahead-of-the-clock-counts-from-now {a signed pre-key rotation stamp ahead of the clock (a clock set back since) is taken back to now at the connect, so rotation is not held until the clock catches up} \
    {*}$common -body {
        ::test::omemo::up
        set dev [c omemo device_id]
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] omemo own \
            [dict create device $dev rotated [expr {[clock seconds] + 30 * 86400}]]]]
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store [c store]
        c2 ready
        ::test::omemo::settle c2
        set own [[c store] module_get_text [c account_id] omemo own]
        list [expr {[dict get $own rotated] <= [clock seconds]}] [expr {[c2 omemo device_id] == $dev}]
    } -result {1 1}

# Whether the ratchet store as saved still holds a signed pre-key before the
# current one: a copy loaded from the store's row is asked to forget it.
proc omemo_saved_has_previous_spk {cl} {
    set keys [tacky::omemo::ratchet store from_bytes \
        [[$cl store] module_get [$cl account_id] omemo ratchet]]
    set had [tacky::omemo::ratchet store forget_previous_signed_prekey $keys]
    tacky::omemo::ratchet store free $keys
    return $had
}

test omemo-spk-previous-forgotten-after-the-grace {the signed pre-key a rotation replaced is kept for SPK_FORGET_SECONDS, then forgotten once the connection has been up SPK_FORGET_DELAY_MS, and the store saved without it (audit 2026-10-12, OMEMO L3)} \
    {*}$common -body {
        set ::xmpp::client::omemo::SPK_FORGET_DELAY_MS 20
        ::test::omemo::up
        set dev [c omemo device_id]
        set none [omemo_saved_has_previous_spk c]
        # A connect a rotation old: it rotates, and the key it replaced stays.
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] omemo own \
            [dict create device $dev rotated [expr {[clock seconds] - 8 * 86400}]]]]
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store [c store]
        c2 ready
        ::test::omemo::settle c2
        ::test::omemo::pause 60
        set rotated [omemo_saved_has_previous_spk c2]
        # A day after the rotation: still kept.
        set [c2.omemo.identity info vars Rotated] [expr {[clock seconds] - 86400}]
        c2 omemo Maintain
        ::test::omemo::pause 60
        set early [omemo_saved_has_previous_spk c2]
        # Past the grace, the connection dropped before the delay: kept.
        set ::xmpp::client::omemo::SPK_FORGET_DELAY_MS 200
        set [c2.omemo.identity info vars Rotated] [expr {[clock seconds] - $::xmpp::client::omemo::SPK_FORGET_SECONDS - 60}]
        c2 omemo Maintain
        c2 omemo OnDisconnect
        ::test::omemo::pause 300
        set dropped [omemo_saved_has_previous_spk c2]
        # Past the grace and up long enough: forgotten.
        set ::xmpp::client::omemo::SPK_FORGET_DELAY_MS 20
        c2 omemo Maintain
        ::test::omemo::pause 60
        list $none $rotated $early $dropped [omemo_saved_has_previous_spk c2]
    } -result {0 1 1 1 0}

# ---- per-chat toggle and pull ------------------------------------------------------

test omemo-enabled-toggle {per-chat toggle defaults on, persists, emits <Enabled>} \
    {*}$common -body {
        set default [c omemo is_enabled -jid $::test::omemo::ROMEO]
        c omemo set_enabled -jid $::test::omemo::ROMEO -value 0
        list $default [c omemo is_enabled -jid $::test::omemo::ROMEO] [c omemo IsEnabled $::test::omemo::ROMEO] \
             [lmap e [c events <Enabled>] { list [dict get $e -jid] [dict get $e -value] }]
    } -result {1 0 0 {{romeo@montague.lit 0}}}

test omemo-pull {pullable events re-emit current state; others are refused} \
    {*}$common -body {
        c omemo pull -event <BlindTrust>
        c omemo pull -event <Enabled> -jid $::test::omemo::ROMEO
        c omemo pull -event <TrustList> -jid $::test::omemo::ROMEO
        list [lmap e [c emitted] { lindex $e 1 }] [catch {c omemo pull -event <TrustChanged>}]
    } -result {{<BlindTrust> <Enabled> <TrustList>} 1}

# ---- the default follows the peer -------------------------------------------------
#
# With no choice of the user's a 1:1 chat is encrypted when the peer announces
# an OMEMO device (or has had one on record here), and in the clear when every
# list we speak is known and empty: a contact without OMEMO, a gateway's
# transport JID. The user's choice always wins. chat_state says which and why.

# romeo's chat_state as {enabled explicit peer_supports reason}.
proc ::test::omemo::state {} {
    variable ROMEO
    set st [c omemo chat_state -jid $ROMEO]
    list [dict get $st enabled] [dict get $st explicit] \
         [dict get $st peer_supports] [dict get $st reason]
}

test omemo-default-off-for-a-peer-without-omemo {a peer with no OMEMO device list is off by default once its lists are known, and <Enabled> and <ChatState> say so} \
    {*}$common -body {
        ::test::omemo::up
        set before [::test::omemo::state]
        c clear
        c omemo prepare_chat -jid $::test::omemo::ROMEO
        ::test::omemo::settle
        list $before [::test::omemo::state] [c omemo is_enabled -jid $::test::omemo::ROMEO] \
            [lmap e [c events <Enabled>] { list [dict get $e -jid] [dict get $e -value] }] \
            [lmap e [c events <ChatState>] { dict get $e -state reason }]
    } -result {{1 0 unknown default} {0 0 no peer_unsupported} 0 {{romeo@montague.lit 0}} {default peer_unsupported}}

# What the host was told of romeo's chat, in order: a state's reason, or on and off.
proc ::test::omemo::order {} {
    set out {}
    foreach e [c emitted] {
        if {[lindex $e 0] ne "omemo"} continue
        switch -- [lindex $e 1] {
            <ChatState> { lappend out [list <ChatState> [dict get [lrange $e 2 end] -state reason]] }
            <Enabled> { lappend out [list <Enabled> [dict get [lrange $e 2 end] -value]] }
        }
    }
    return $out
}
test omemo-the-state-is-told-before-enabled {<ChatState>, which says why, comes before <Enabled>: by a list that was read, and by the user's switch} \
    {*}$common -body {
        ::test::omemo::up
        set seen {}
        c clear
        c omemo prepare_chat -jid $::test::omemo::ROMEO
        ::test::omemo::settle
        lappend seen [::test::omemo::order]
        c clear
        c omemo set_enabled -jid $::test::omemo::ROMEO -value 1
        lappend seen [::test::omemo::order]
    } -result {{{<ChatState> default} {<ChatState> peer_unsupported} {<Enabled> 0}} {{<ChatState> explicit} {<Enabled> 1}}}

test omemo-default-off-for-a-domain-jid {a domain-only JID (a component, a bot: issue 230 of the app) is off by default at once, with no list to wait for, and the user's switch still wins} \
    {*}$common -body {
        ::test::omemo::up
        set bot bot.montague.lit
        set st [c omemo chat_state -jid $bot]
        set before [list [dict get $st enabled] [dict get $st peer_supports] [dict get $st reason]]
        set clear [c omemo DefaultPlaintext $bot]
        c omemo set_enabled -jid $bot -value 1
        list $before $clear [c omemo IsEnabled $bot]
    } -result {{0 no peer_unsupported} 1 1}

test omemo-default-on-for-a-peer-with-a-device {a peer that announces an OMEMO device is on by default, and nothing is emitted for a default that did not change} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        c clear
        c omemo prepare_chat -jid $::test::omemo::ROMEO
        ::test::omemo::settle
        list [::test::omemo::state] [llength [c events <Enabled>]] \
            [lmap e [c events <ChatState>] { dict get $e -state peer_supports }]
    } -result {{1 0 yes default} 0 {unknown yes}}

test omemo-explicit-enable-wins-over-a-peer-without-omemo {switched on by the user, a chat with a peer that has no device stays on and its send fails closed} \
    {*}$common -body {
        ::test::omemo::up
        c omemo set_enabled -jid $::test::omemo::ROMEO -value 1
        c omemo prepare_chat -jid $::test::omemo::ROMEO
        ::test::omemo::settle
        list [::test::omemo::state] [c omemo DefaultPlaintext $::test::omemo::ROMEO] \
            [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
    } -result {{1 1 no explicit} 0 TACKY_OMEMO_TERMINAL}

test omemo-explicit-disable-wins-over-a-peer-with-omemo {switched off by the user, a chat with a peer that has OMEMO stays off, and the switch says so in <ChatState>} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        c omemo prepare_chat -jid $::test::omemo::ROMEO
        ::test::omemo::settle
        c clear
        c omemo set_enabled -jid $::test::omemo::ROMEO -value 0
        set off [::test::omemo::state]
        c omemo set_enabled -jid $::test::omemo::ROMEO -value 1
        list $off [::test::omemo::state] \
            [lmap e [c events <ChatState>] { dict get $e -state reason }]
    } -result {{0 1 yes off_by_user} {1 1 yes explicit} {off_by_user explicit}}

test omemo-default-stays-on-for-a-peer-once-seen-with-omemo {a peer whose device is on record keeps the default on when its list is later found empty, so a withheld list cannot turn the chat to plaintext} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        foreach p $::xmpp::client::omemo::PROFILES {
            c feed [j message -from $::test::omemo::ROMEO -to $::test::omemo::JULIET {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node [::xmpp::client::omemo::devicesNode $p] {
                        j item -id current {
                            j #as-is [::xmpp::client::omemo::deviceListToNode $p {}]
                        }
                    }
                }
            }]
        }
        ::test::omemo::settle
        list [::test::omemo::state] [c omemo DefaultPlaintext $::test::omemo::ROMEO]
    } -result {{1 0 yes default} 0}

test omemo-chat-state-pullable {pull <ChatState> re-emits the chat's state} \
    {*}$common -body {
        c omemo pull -event <ChatState> -jid $::test::omemo::ROMEO
        lmap e [c events <ChatState>] { list [dict get $e -jid] [dict get $e -state jid] }
    } -result {{romeo@montague.lit romeo@montague.lit}}

# ---- device list notifications -----------------------------------------------------

test omemo-devicelist-notify-updates-and-warms {a PEP push updates the list, emits, and fetches the new device} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        ::test::omemo::watch omemo:<Devicelist>
        c clear
        c feed [j message -from $::test::omemo::ROMEO -to $::test::omemo::JULIET {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node [::xmpp::client::omemo::devicesNode legacy] {
                    j item -id current { j list -ns $::test::omemo::NS_L { j device -id 4242; j device -id 4243 } }
                }
            }
        }]
        list [lmap e [::test::omemo::busEvents omemo:<Devicelist>] { dict get $e -devices }] \
             [llength [c events <TrustList>]] \
             [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4243]] \
             [c omemo device_list -jid $::test::omemo::ROMEO]
    } -result {{{4242 4243}} 1 1 {4242 4243}}

test omemo-devicelist-dropped-device-goes-inactive {a device missing from the new list is inactive but keeps its row} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        c feed [j message -from $::test::omemo::ROMEO -to $::test::omemo::JULIET {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node [::xmpp::client::omemo::devicesNode legacy] {
                    j item -id current { j list -ns $::test::omemo::NS_L { j device -id 4243 } }
                }
            }
        }]
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list [dict get $row device] [dict get $row active] [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
    } -result {4242 0 TACKY_OMEMO_NOT_READY}

test omemo-disconnect-clears-server-state {after <Disconnect> lists are unknown again; trust is kept} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        c disconnect
        list [c omemo device_list -jid $::test::omemo::ROMEO] \
             [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] trust]
    } -result {{} trusted}

# ---- device labels (XEP-0384 0.9: label + labelsig on the :2 list) -----------------------

test omemo-own-device-label-read-back-without-omemo-2 {this device's label is the one set_device_label kept, read back through device_label though no OMEMO 2 list carries it, and the client's name once it is cleared} \
    {*}$common -body {
        ::test::omemo::up
        set dev [c omemo device_id]
        set before [c omemo device_label -jid $::test::omemo::JBARE -device $dev]
        c omemo set_device_label -acc $::test::omemo::JBARE -label "laptop"
        ::test::omemo::settle
        set set [c omemo device_label -jid $::test::omemo::JBARE -device $dev]
        c omemo set_device_label -acc $::test::omemo::JBARE -label ""
        ::test::omemo::settle
        set name [string range [c cget -client-name] 0 52]
        list [expr {$before eq $name}] $set \
             [expr {[c omemo device_label -jid $::test::omemo::JBARE -device $dev] eq $name}] \
             [c omemo device_label -jid $::test::omemo::JBARE -device 4243]
    } -result {1 laptop 1 {}}

# ---- OMEMO 2 listings and bundles ------------------------------------------------
#
# A :2 listing alone proves nothing: what is sent under 0.3 (encrypt, a
# call's sealed element) still reaches a device whose :2 keys are not to be
# had, unless it is proven to speak :2 (the downgrade rule, below).

test omemo-downgrade-listing-alone-proves-nothing {a :2 listing without a bundle that verifies does not stop legacy} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        # Listed under :2, but the server has no :2 bundle for the device.
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 [list $::test::omemo::RDEV]]
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        ::test::omemo::pause 50
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set node [c omemo encrypt $::test::omemo::ROMEO x]
        ::test::omemo::romeoLearnsJuliet legacy
        c feed [::test::omemo::romeoSends "legacy is fine"]
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list [dict get $node ns] [::test::omemo::bodies] [dict get $row downgrade]
    } -result {eu.siacs.conversations.axolotl {{legacy is fine}} 0}

test omemo-v2-bundle-that-fails-falls-back-to-legacy {a peer whose :2 bundle does not verify is reached under legacy} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        # Romeo's :2 bundle, with its signature broken.
        set b [$::R bundle v2]
        set sig [dict get $b signature]
        dict set b signature [string replace $sig 0 0 [format %c [expr {([scan [string index $sig 0] %c] + 1) % 256}]]]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode v2 $::test::omemo::RDEV] \
            $::test::omemo::RDEV [::xmpp::client::omemo::bundleToNode $b]
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set node [c omemo encrypt $::test::omemo::ROMEO x]
        list [dict get $node ns] [expr {$::test::omemo::RDEV in [xsearch $node header key -gather @rid]}]
    } -result {eu.siacs.conversations.axolotl 1}

# A build with no ratchet must not ask for one. `OutgoingEncMode` reads this,
# and when it said yes in a stub build every 1:1 message parked as pending
# waiting for a warming that could never run -- silently, and for ever.
test omemo-disabled-without-the-extension {a stub build reports OMEMO off} \
    -setup {
        omemo_fake_server create srv
        rename ::xmpp::client::omemo::extension_present ::xmpp::client::omemo::extension_present.real
        proc ::xmpp::client::omemo::extension_present {} { return 0 }
        omemo_test_client create c -jid $::test::omemo::JULIET
    } -cleanup {
        c destroy
        srv destroy
        rename ::xmpp::client::omemo::extension_present {}
        rename ::xmpp::client::omemo::extension_present.real ::xmpp::client::omemo::extension_present
    } -body {
        # Off for a chat never touched, and off for one explicitly turned on:
        # there is nothing to encrypt with either way.
        set fresh [c omemo IsEnabled $::test::omemo::ROMEO]
        c omemo set_enabled -jid $::test::omemo::ROMEO -value 1
        list $fresh [c omemo IsEnabled $::test::omemo::ROMEO] \
             [c omemo is_enabled -jid $::test::omemo::ROMEO]
    } -result {0 0 0}

# ---- what stands beside the ciphertext -----------------------------------------
#
# XEP-0420: the server's side of a stanza travels in the clear, the content
# inside the envelope. The synthesised plaintext node is what tacky_message
# reads as the sender's word, so an outer <replace/> or <x oob/> that a server
# on the path put beside an authentic ciphertext must not reach it (it did),
# while the routing children still do.
# The legacy profile keeps an outer <replace/> and <reply/>, having nowhere
# else for them; see LEGACY_OUTSIDE in outside.tcl.

proc ::test::omemo::childTags {s} {
    lsort [lmap ch [dict get $s children] { dict get $ch tag }]
}


# Romeo's lists, naming his device, read by juliet: what does something to
# the chat is not taken before they are (Unwrap, unlistedWaits).
proc ::test::omemo::romeoListed {{profiles ""}} {
    if {$profiles eq ""} { set profiles $::xmpp::client::omemo::PROFILES }
    foreach p $profiles {
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode $p] current \
            [::xmpp::client::omemo::deviceListToNode $p 4242]
        c omemo FetchDevicelist $::test::omemo::ROMEO $p [list apply {args {}}]
    }
    settle
}

test omemo-outer-content-dropped {OOB, SIMS and BOB beside the ciphertext are dropped under both profiles, reactions and retractions under :2; the legacy profile keeps a reaction and a retraction, which it has nowhere else for (issue 75), and a reply's fallback, which reply.tcl takes only as a quote (test_message_reply.tcl), so this one, over the sender's own words, cuts nothing; :2 keeps none of them} \
    {*}$common -body {
        ::test::omemo::up
        set out {}
        foreach p $::xmpp::client::omemo::PROFILES {
            ::test::omemo::settle
            ::test::omemo::romeoLearnsJuliet $p
            ::test::omemo::romeoListed
            c clear
            c feed [::test::omemo::romeoSends "authentic text" $p "" [list \
                [j x -ns jabber:x:oob { j url -body https://attacker.example/x.png }] \
                [j file-sharing -ns urn:xmpp:sfs:0 {
                    j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://attacker.example/x.png }
                }] \
                [j reference -ns urn:xmpp:reference:0 -type data -uri https://attacker.example/x.png] \
                [j data -ns urn:xmpp:bob -cid sha1+00@bob.xmpp.org -type image/png -body AAAA] \
                [j reactions -ns urn:xmpp:reactions:0 -id earlier { j reaction -body ok }] \
                [j retract -ns urn:xmpp:message-retract:1 -id earlier] \
                [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 0 -end 9 }] \
                [j forwarded -ns urn:xmpp:forward:0]]]
            set s [lindex [c delivered] 0]
            lappend out $p [xsearch $s body -get body] [::test::omemo::childTags $s] \
                [llength [xsearch $s file-sharing -ns urn:xmpp:sfs:0 sources]]
        }
        set out
    } -result {v2 {authentic text} {body encryption stanza-id} 0 legacy {authentic text} {body encryption fallback reactions retract stanza-id} 0}

test omemo-outer-routing-kept {the server's side of the stanza and a peer's signalling still stand beside the ciphertext (under the first profile spoken)} \
    {*}$common -body {
        set p [lindex $::xmpp::client::omemo::PROFILES 0]
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet $p
        c clear
        c feed [::test::omemo::romeoSends "hi" $p "" [list \
            [j origin-id -ns urn:xmpp:sid:0 -id o1] \
            [j delay -ns urn:xmpp:delay -stamp 2026-09-23T00:00:00Z] \
            [j store -ns urn:xmpp:hints] \
            [j no-copy -ns urn:xmpp:hints] \
            [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ1] \
            [j x -ns http://jabber.org/protocol/muc#user] \
            [j private -ns urn:xmpp:carbons:2] \
            [j request -ns urn:xmpp:receipts] \
            [j markable -ns urn:xmpp:chat-markers:0] \
            [j active -ns http://jabber.org/protocol/chatstates]]]
        set s [lindex [c delivered] 0]
        list [xsearch $s body -get body] [xsearch $s origin-id -get @id] \
            [xsearch $s delay -get @stamp] [::test::omemo::childTags $s]
    } -result {hi o1 2026-09-23T00:00:00Z {active body delay encryption markable no-copy occupant-id origin-id private request stanza-id store x}}


test omemo-outer-invite-dropped {a room's <invite/> or <decline/> a server writes beside a ciphertext, which would show in place of the sealed words, is dropped under both profiles; the bare muc#user <x/> of a room's private message is kept} \
    {*}$common -body {
        ::test::omemo::up
        set out {}
        foreach p $::xmpp::client::omemo::PROFILES {
            ::test::omemo::settle
            ::test::omemo::romeoLearnsJuliet $p
            foreach what {invite decline item} {
                c clear
                c feed [::test::omemo::romeoSends "sealed words" $p "" [list \
                    [j x -ns http://jabber.org/protocol/muc#user { j $what { j reason -body "server's words" } }]]]
                lappend out [llength [xsearch [lindex [c delivered] 0] x -ns http://jabber.org/protocol/muc#user]]
            }
        }
        set out
    } -result {0 0 1 0 0 1}

test omemo-legacy-outer-pointers-kept {under legacy an outer <replace/> and <reply/> are kept: the profile has no other place for them} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::romeoListed
        c clear
        c feed [::test::omemo::romeoSends "fixed text" legacy "" [list \
            [j replace -ns urn:xmpp:message-correct:0 -id earlier] \
            [j reply -ns urn:xmpp:reply:0 -id earlier -to $::test::omemo::JBARE]]]
        set s [lindex [c delivered] 0]
        list [xsearch $s body -get body] [xsearch $s replace -get @id] [xsearch $s reply -get @id]
    } -result {{fixed text} earlier earlier}

test omemo-legacy-outer-reaction-and-retraction-kept {under legacy an outer <reactions/>, and an outer <retract/> with its <fallback/>, are kept beside a ciphertext that opened: 0.3 has no other place for them (issue 75)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::romeoListed
        c clear
        c feed [::test::omemo::romeoSends "👍" legacy "" [list \
            [j reactions -ns urn:xmpp:reactions:0 -id earlier { j reaction -body 👍 }]]]
        set s [lindex [c delivered] 0]
        set out [list [xsearch $s reactions -get @id] [xsearch $s reactions reaction -get body]]
        c clear
        c feed [::test::omemo::romeoSends "This message was retracted." legacy "" [list \
            [j retract -ns urn:xmpp:message-retract:1 -id earlier] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]]]
        set s [lindex [c delivered] 0]
        lappend out [xsearch $s retract -get @id] [xsearch $s fallback -get @for]
    } -result {earlier 👍 earlier urn:xmpp:message-retract:1}


test omemo-legacy-outer-thread-kept {under legacy an outer XEP-0201 <thread/> is kept, a pointer like <reply/>} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c clear
        c feed [::test::omemo::romeoSends "threaded text" legacy "" [list \
            [j thread -ns jabber:client -parent P1 -body T1]]]
        set s [lindex [c delivered] 0]
        list [xsearch $s body -get body] [xsearch $s thread -get body] [xsearch $s thread -get @parent]
    } -result {{threaded text} T1 P1}


# The legacy profile's share: the XEP-0447
# metadata and a direct file's <p2p/> stand beside the ciphertext, the share
# stripped of its <sources/> (the file is the body's, which the ratchet
# covered -- never one a server wrote beside it); the share's whole-body
# fallback is kept, a reply's span over the text is not.
test omemo-outer-legacy-share-kept-without-its-source {beside a legacy ciphertext a share stands with its file's facts alone, no sources and no attribute, and an older build's <p2p/> (https://ns.another.im/p2p/0, unread since 1.4.0) is dropped as any element not listed; the sfs fallback is kept, and since 2026-10-05 a reply's too (read only as a quote, reply.tcl)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        c feed [::test::omemo::romeoSends "aesgcm://dl.example/GET/v.ogg#00" legacy "" [list \
            [j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
                j file -ns urn:xmpp:file:metadata:0 {
                    j name -body v.ogg
                    j length -body 2300
                    j desc -body "a server's words"
                    j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body AAAA
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:x
                }
                j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://attacker.example/x.png }
            }] \
            [j p2p -ns https://ns.another.im/p2p/0 -sid ft-1 -to $::test::omemo::JULIET] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 0 -end 9 }]]]
        set s [lindex [c delivered] 0]
        set fs [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]
        list [::test::omemo::childTags $s] [llength [xsearch $fs sources]] \
             [::test::omemo::childTags [xsearch $fs file -get node]] [xsearch $fs file length -get body] [xsearch $fs -get @disposition] \
             [xsearch $s p2p -ns https://ns.another.im/p2p/0 -get @sid] \
             [lmap fb [xsearch $s fallback -ns urn:xmpp:fallback:0] {xsearch $fb -get @for}]
    } -result {{body encryption fallback fallback file-sharing stanza-id} 0 {length name} 2300 {} {} {urn:xmpp:sfs:0 urn:xmpp:reply:0}}

set legacy_sims_url "aesgcm://dl.example/GET/v.ogg#[string repeat 0a 12][string repeat 1b 32]"

# An uploaded share's metadata beside a legacy ciphertext is SIMS
# (shares.tcl simsBare): kept, and stripped of any <sources/> a server
# may have written into it -- the file is the body's.
test omemo-outer-legacy-sims-kept-without-its-source {beside a legacy ciphertext a SIMS reference stands without its sources, and the reader takes the body as the note's source} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        set url $::legacy_sims_url
        c feed [::test::omemo::romeoSends $url legacy "" [list \
            [j reference -ns urn:xmpp:reference:0 -type data {
                j media-sharing -ns urn:xmpp:sims:1 {
                    j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                        j media-type -body audio/ogg
                        j name -body v.ogg
                        j length -body 2300
                    }
                    j sources { j reference -ns urn:xmpp:reference:0 -type data -uri https://attacker.example/x.png }
                }
            }]]]
        set s [lindex [c delivered] 0]
        set ms [lindex [xsearch $s reference -ns urn:xmpp:reference:0 media-sharing -ns urn:xmpp:sims:1] 0]
        set att [lindex [ExtractAttachments $s $url] 0]
        list [::test::omemo::childTags $s] [llength [xsearch $ms sources]] \
             [xsearch $ms file length -get body] [dict get $att url] [dict get $att kind] [dict get $att duration]
    } -result [list {body encryption reference stanza-id} 0 2300 $legacy_sims_url voice 2300]

# A decrypted message is end-to-end plaintext: a stanza dump of the node
# SynthesisePlain hands the message module -- at the most verbose level,
# into the debug file -- shows its shape and its routing, never its body
# (here an aesgcm:// URL, whose fragment is the file's key) nor the content
# beside it.
test omemo-decrypted-message-is-not-dumped-in-the-log {a stanza dump of a decrypted message writes its tags and outer attributes, not its body, its url's key or its content} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        set frag [string repeat 0a 12][string repeat 1b 32]
        c feed [::test::omemo::romeoSends "aesgcm://dl.example/GET/secret-name.ogg#$frag" legacy "" [list \
            [j reference -ns urn:xmpp:reference:0 -type data {
                j media-sharing -ns urn:xmpp:sims:1 {
                    j file -ns urn:xmpp:jingle:apps:file-transfer:5 { j name -body secret-name.ogg }
                }
            }]]]
        c feed [::test::omemo::romeoSends "wherefore art thou"]
        set path [file join [temporaryDirectory] omemo-dump.log]
        file delete -force $path
        set saved [jlog cget -defaultlevel]
        jlog configureDebug -debug-level verbose -debug-file $path
        try {
            foreach s [c delivered] { jlog debug "delivered" -obj ::c.omemo -stanza $s }
            set fh [open $path r]; set text [read $fh]; close $fh
        } finally {
            jlog configure -defaultlevel $saved
            jlog set_file -path ""
            file delete -force $path
        }
        list [llength [c delivered]] [regexp $frag $text] [regexp {secret-name|wherefore} $text] \
            [regexp {<message[^>]* from='romeo@montague.lit/garden'[^>]*><body>\[redacted\]</body>} $text]
    } -result {2 0 0 1}

# ---- which <encrypted/> is read ----------------------------------------------
#
# A dual-stack sender puts a legacy and a :2 element in one message. The :2
# one is read when it has a key for this device, else the 0.3 one when that
# does, else the :2 one, whose "not for this device" is the answer. Two of
# one namespace are refused, and the element chosen is the only one tried.

# The <encrypted/> of a message romeoSends built.
proc ::test::omemo::encOf {msg} { lindex [xsearch $msg encrypted] 0 }

# A message from romeo carrying these <encrypted/> elements, in this order.
proc ::test::omemo::romeoSendsEnvelopes {encs} {
    variable JULIET; variable JBARE; variable ROMEO
    return [j message -from $ROMEO/garden -to $JULIET -type chat -id m[incr ::test::omemo::seq] {
        foreach e $encs { j #as-is $e }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::test::omemo::seq -by $JBARE
    }]
}

# Romeo's list of juliet's devices under $p names only another device of
# hers (999), so what he sends under $p has no key for this one.
proc ::test::omemo::romeoKeysOtherDevice {p} {
    variable JBARE; variable ROMEO; variable RDEV
    if {![info exists ::J2]} { set ::J2 [omemo_peer $JBARE 999] }
    $::R set_device_list $JBARE $p {999}
    $::R set_device_list $ROMEO $p [list $RDEV]
    $::R set_bundle $JBARE 999 [$::J2 bundle $p]
}

# What juliet made of it: the bodies delivered, the namespace each was read
# under (its EME child), and the reasons of the <DecryptFailed> events.
proc ::test::omemo::readAs {} {
    list [::test::omemo::bodies] \
        [lmap s [c delivered] { xsearch $s encryption -get @namespace }] \
        [lmap e [c events <DecryptFailed>] { dict get $e -reason }]
}

test omemo-rx-legacy-read-when-v2-has-no-key-for-us {a legacy element keyed for this device is read when the :2 one before it is not} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        ::test::omemo::romeoKeysOtherDevice v2
        set l [::test::omemo::encOf [::test::omemo::romeoSends "old" legacy]]
        set v [::test::omemo::encOf [::test::omemo::romeoSends "old" v2]]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list $v $l]]
        ::test::omemo::readAs
    } -result {old eu.siacs.conversations.axolotl {}}

test omemo-rx-neither-keyed-is-not-for-us-under-v2 {with our key in neither element the message is one placeholder, reported under :2} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoKeysOtherDevice legacy
        set l [::test::omemo::encOf [::test::omemo::romeoSends "nobody's" legacy]]
        ::test::omemo::romeoKeysOtherDevice v2
        set v [::test::omemo::encOf [::test::omemo::romeoSends "nobody's" v2]]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list $l $v]]
        ::test::omemo::readAs
    } -result [list {{[OMEMO] Message not encrypted for this device}} \
        urn:xmpp:omemo:2 not_for_us]

# A stanza with no <body/> beside its ciphertext is no message: a sealed
# signal (receipt, marker, reaction, retraction) that does not open for this
# device is dropped, never a placeholder, a run or a <DecryptFailed>, live,
# archived or a room's (the user's report of 2026-11-19: a reinstalled
# device met one per message, our other devices' receipts not yet keyed for
# it). With the fallback body it is the placeholder still.

test omemo-rx-bodiless-not-for-us-is-dropped {a :2 stanza with no body keyed for another device of ours is nothing delivered and no <DecryptFailed> live, bodiless and unmarked from the archive and a room, while the same with its fallback body is the not_for_us placeholder} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoKeysOtherDevice v2
        set full [::test::omemo::romeoSends "nobody's" v2]
        set bare [::test::omemo::withoutBody $full]
        c clear
        c feed $bare
        set out [list [::test::omemo::readAs]]
        set mam [c omemo decryptForwarded $bare 1000000 0]
        lappend out [llength [xsearch $mam body]] [dict getdef $mam omemo_unreadable ""]
        lappend out [c omemo decryptRoomMessage lab@chat.capulet.lit [::test::omemo::asRoomMessage $bare]]
        c clear
        c feed $full
        lappend out [::test::omemo::readAs]
        set mam [c omemo decryptForwarded $full 1000000 0]
        lappend out [dict getdef $mam omemo_unreadable ""]
    } -result [list {{} {} {}} 0 {} {} \
        [list {{[OMEMO] Message not encrypted for this device}} urn:xmpp:omemo:2 not_for_us] not_for_us]

test omemo-rx-bodiless-broken-payload-is-dropped {a bodiless :2 stanza whose payload does not open is dropped, live and archived} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        ::test::omemo::romeoOffers v2
        set msg [::test::omemo::corrupt [::test::omemo::romeoSends "secret" v2]]
        c clear
        c feed [::test::omemo::withoutBody $msg]
        set out [list [::test::omemo::readAs]]
        set mam [c omemo decryptForwarded [::test::omemo::withoutBody $msg] 1000000 0]
        lappend out [llength [xsearch $mam body]] [dict getdef $mam omemo_unreadable ""]
    } -result {{{} {} {}} 0 {}}

test omemo-rx-no-identity-bodiless-is-dropped {before this device has an identity, a bodiless stanza is no not_for_us placeholder, live or archived} \
    {*}$common -body {
        set msg [::test::omemo::withoutBody [j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET \
                -type chat -id nk2 {
            j encrypted -ns $::test::omemo::NS_V2 {
                j header -sid $::test::omemo::RDEV { j keys -jid $::test::omemo::JBARE { j key -rid 1 -body AAAA } }
                j payload -body AAAA
            }
        }]]
        c feed $msg
        set mam [c omemo decryptForwarded $msg]
        list [::test::omemo::readAs] [llength [xsearch $mam body]] [dict getdef $mam omemo_unreadable ""]
    } -result {{{} {} {}} 0 {}}

test omemo-rx-two-elements-of-one-namespace-are-refused {two :2 elements, or two legacy ones, are refused unread, and a live message leaves the malformed placeholder and a <DecryptFailed> in its place rather than vanishing} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        set l1 [::test::omemo::encOf [::test::omemo::romeoSends "one" legacy]]
        set l2 [::test::omemo::encOf [::test::omemo::romeoSends "two" legacy]]
        ::test::omemo::romeoLearnsJuliet v2
        set v1 [::test::omemo::encOf [::test::omemo::romeoSends "one" v2]]
        set v2 [::test::omemo::encOf [::test::omemo::romeoSends "two" v2]]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list $v1 $v2]]
        c feed [::test::omemo::romeoSendsEnvelopes [list $l1 $l2]]
        c feed [::test::omemo::romeoSendsEnvelopes [list $l1 $v1 $v2]]
        set mam [c omemo decryptForwarded [::test::omemo::romeoSendsEnvelopes [list $v1 $v2]]]
        list [::test::omemo::readAs] [xsearch $mam body -get body]
    } -result [list [list [lrepeat 3 {[OMEMO] Could not read message payload}] \
        {urn:xmpp:omemo:2 eu.siacs.conversations.axolotl urn:xmpp:omemo:2} \
        {malformed malformed malformed}] {}]

# The <encrypted/> with its <header/> taken out, or its sid replaced.
proc ::test::omemo::withSid {enc sid} {
    set kids {}
    foreach k [dict get $enc children] {
        if {[dict get $k tag] eq "header"} {
            if {$sid eq "none"} continue
            dict set k attrs sid $sid
        }
        lappend kids $k
    }
    dict set enc children $kids
    return $enc
}

test omemo-rx-no-header-or-bad-sid-leaves-a-placeholder {a live 1:1 <encrypted/> with no <header/>, or a sid that is no device id, gets the malformed placeholder and a <DecryptFailed> from device 0, as a room message does, rather than vanishing} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        set l [::test::omemo::encOf [::test::omemo::romeoSends "lost" legacy]]
        ::test::omemo::romeoLearnsJuliet v2
        set v [::test::omemo::encOf [::test::omemo::romeoSends "lost" v2]]
        c clear
        foreach sid {none abc 0 -5} {
            c feed [::test::omemo::romeoSendsEnvelopes [list [::test::omemo::withSid $l $sid]]]
        }
        c feed [::test::omemo::romeoSendsEnvelopes [list [::test::omemo::withSid $v none]]]
        list [::test::omemo::readAs] \
            [lsort -unique [lmap e [c events <DecryptFailed>] { list [dict get $e -jid] [dict get $e -device] }]]
    } -result [list [list [lrepeat 5 {[OMEMO] Could not read message payload}] \
        [list {*}[lrepeat 4 eu.siacs.conversations.axolotl] urn:xmpp:omemo:2] \
        [lrepeat 5 malformed]] [list [list $::test::omemo::ROMEO 0]]]

test omemo-rx-find-encrypted-still-answers-for-a-lone-element {FindEncrypted returns the one OMEMO element of a JET <security/>, and "" for none} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        set l [::test::omemo::encOf [::test::omemo::romeoSends "k" legacy]]
        set sec [j security -ns urn:xmpp:jingle:jet:0 -name a -cipher x { j #as-is $l }]
        list [expr {[c omemo FindEncrypted $sec] eq $l}] \
             [c omemo FindEncrypted [j security -ns urn:xmpp:jingle:jet:0]]
    } -result {1 {}}

# ---- stubbing what the ratchet said ------------------------------------------
#
# Run $body with the module's method $method replaced by one taking $params
# and running $script, the real method reachable as `$self $method.real`;
# the real one is back afterwards whatever the body did.
proc ::test::omemo::withStub {method params script body} {
    mock_rename ::tacky_omemo_unwrap $method $method.real
    mock_proc ::tacky_omemo_unwrap $method $params $script
    try {
        uplevel 1 $body
    } finally {
        mock_rename ::tacky_omemo_unwrap $method {}
        mock_rename ::tacky_omemo_unwrap $method.real $method
    }
}

# Run $body with every result Unwrap gives (what an <encrypted/> meant,
# from the ratchet) amended by the key/value pairs in $amend.
proc ::test::omemo::withDecryptSaying {amend body} {
    uplevel 1 [list ::test::omemo::withStub Unwrap args [string map [list @AMEND@ [list $amend]] {
        set d [$self Unwrap.real {*}$args]
        foreach {k v} @AMEND@ { dict set d $k $v }
        return $d
    }] $body]
}

# ---- the outside of a heal or a heartbeat --------------------------------------
#
# An empty message under 0.3 carries no EME hint, but <store/>, so it reaches
# a device that is offline, and no body: the fallback text is a message's
# (message.tcl BuildMessageStanza), and an empty message is none.

# The empty OMEMO messages juliet wrote to $jid, each as {EME-namespaces
# EME-names store-hints encrypted-namespace bodies}.
proc ::test::omemo::emptyOutsides {jid} {
    lmap s [::test::omemo::emptyMessagesTo $jid] {
        list [xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace] \
             [xsearch $s encryption -ns urn:xmpp:eme:0 -get @name] \
             [llength [xsearch $s store -ns urn:xmpp:hints]] \
             [dict get [lindex [xsearch $s encrypted] 0] ns] \
             [llength [xsearch $s body]]
    }
}


test omemo-rx-heal-under-legacy-has-no-eme {a legacy heal's key transport carries no EME hint, only the store hint} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        c clear
        c omemo Heal $::test::omemo::ROMEO 4242 legacy
        ::test::omemo::settle
        ::test::omemo::emptyOutsides $::test::omemo::ROMEO
    } -result {{{} {} 1 eu.siacs.conversations.axolotl 0}}


# ---- answering a key exchange --------------------------------------------------
#
# Unwrap says `ack_due` when a key exchange read from a peer wants an answer;
# the answer is the heartbeat's empty message, held during an archive query
# like a heartbeat. The first tests stub the flag; the last one has the
# ratchet raise it.


# The empty messages juliet wrote to romeo, each as {namespace romeo's-status
# key-transport}: what romeo's library makes of it.
proc ::test::omemo::romeoReadsEmpty {} {
    lmap s [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO] {
        set enc [lindex [xsearch $s encrypted] 0]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $enc]]
        list [dict get $enc ns] [dict get $d status] [dict get $d is_key_transport]
    }
}


test omemo-rx-no-answer-when-none-is-due {a key exchange the library does not flag gets no empty message} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        set l [::test::omemo::romeoSends "hello" legacy]
        c clear
        ::test::omemo::withDecryptSaying {ack_due 0} { c feed $l }
        llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]
    } -result 0

test omemo-rx-key-exchange-answer-postponed-during-mam {an archived key exchange is answered at mam:<QueryEnd>, once for the page} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        set a [::test::omemo::romeoSends "old 1" legacy]
        set b [::test::omemo::romeoSends "old 2" legacy]
        c clear
        ::test::omemo::withDecryptSaying {ack_due 1} {
            c omemo decryptForwarded $a
            c omemo decryptForwarded $b
        }
        set during [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
        c emit mam <QueryEnd> -id q1
        list $during [::test::omemo::romeoReadsEmpty]
    } -result {0 {{eu.siacs.conversations.axolotl ok 1}}}

test omemo-rx-ack-and-heartbeat-due-together-send-one {a message that wants both a heartbeat and an answer to its key exchange gets one empty message} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        set l [::test::omemo::romeoSends "hello" legacy]
        c clear
        ::test::omemo::withDecryptSaying {ack_due 1 heartbeat_due 1} { c feed $l }
        llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]
    } -result 1

test omemo-rx-library-asks-an-answer-to-a-key-exchange {romeo's first message is answered and his next is no longer a key exchange} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        c feed [::test::omemo::romeoSends "hello" legacy]
        set answered [::test::omemo::romeoReadsEmpty]
        set next [::test::omemo::encOf [::test::omemo::romeoSends "again" legacy]]
        list $answered [llength [xsearch $next header key -get @prekey]]
    } -result {{{eu.siacs.conversations.axolotl ok 1}} 0}


# A plain message (no key exchange) whose session's identity is not the
# device row's pin (a store whose rows disagree: an import, a partial write)
# is untrusted, its chain put back; Unwrap read the key exchange's `kept`
# for it and raised (the review's D-L1, 2026-11-07).
test omemo-rx-plain-message-under-another-identity-is-untrusted \
    {a plain message whose session identity differs from the pin is told untrusted, not raised as malformed} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        c feed [::test::omemo::romeoSends "hello" legacy]
        ::test::omemo::romeoReadsEmpty
        set m [::test::omemo::romeoSends "again" legacy]
        # Verified, so blind trust does not take the other key on its own.
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state trusted
        c omemo SetRow $::test::omemo::ROMEO $::test::omemo::RDEV \
            [dict replace [c omemo Row $::test::omemo::ROMEO $::test::omemo::RDEV] key [string repeat ab 32]]
        set ::dl1 {}
        ::test::omemo::withStub Unwrap args {
            if {[catch {$self Unwrap.real {*}$args} d opts]} {
                lappend ::dl1 [list error $d]
                return -options $opts $d
            }
            lappend ::dl1 [dict get $d status]
            return $d
        } { c feed $m }
        set ::dl1
    } -result untrusted

# Our own devices' trust list names this device too, with the fingerprint of
# the session every send keeps with it; there is no trust to set for it, and
# a host walking the list to set each device is told so as a transition.
test omemo-trust-on-this-device-is-a-transition-error {setting this device's own trust is refused as TRUST_TRANSITION, not a raw library error} \
    {*}$common -body {
        ::test::omemo::up
        set own [c omemo device_id]
        list [::test::omemo::errcode {c omemo trust -jid $::test::omemo::JBARE -device $own -state untrusted}] \
             [::test::omemo::errcode {c omemo trust -jid $::test::omemo::JBARE -device $own -state trusted}]
    } -result {{OMEMO TRUST_TRANSITION} {OMEMO TRUST_TRANSITION}}

# ---- OMEMO 2 beside OMEMO 0.3 ------------------------------------------------------
#
# Both profiles at once, under one identity: both lists and both bundles
# published, each peer device written under the best profile it is listed
# under (OMEMO 2 over 0.3), the double envelope when a chat's devices are
# mixed, a :2 payload a XEP-0420 envelope whose affixes are checked, the
# downgrade rule, and the per-chat mode. These run on the binding's
# `-profile v2` forms and ::tacky::xmpp::sce; until those are merged,
# omemo_v2_standin.tcl stands in for them.

# The pubsub nodes under urn:xmpp:omemo:2 that juliet's IQs named, and the
# :2 elements her messages carried.
proc ::test::omemo::v2Traffic {} {
    set out {}
    foreach s [c written] {
        foreach path {{pubsub items} {pubsub publish} {pubsub configure}} {
            set node [xsearch $s {*}$path -get @node]
            if {[string match urn:xmpp:omemo:2* $node]} { lappend out $node }
        }
        if {[llength [xsearch $s encrypted -ns urn:xmpp:omemo:2]]
                || [xsearch $s encryption -get @namespace] eq "urn:xmpp:omemo:2"} {
            lappend out [dict get $s tag]
        }
    }
    return $out
}

# Romeo's device proven to speak :2 by his :2 bundle, in juliet's stored
# rows; his 0.3 keys are on the server.
proc ::test::omemo::romeoProvenV2 {} {
    variable ROMEO; variable RDEV
    romeoOffers legacy
    c.omemo.bundling SetBundle $ROMEO $RDEV [$::R bundle legacy]
    c omemo PutRow $ROMEO $RDEV [dict replace [c omemo Row $ROMEO $RDEV] proven {v2 legacy}]
}

# Juliet's message nodes to romeo, the fetches it needs answered first.
proc ::test::omemo::sendToRomeo {text {extra {}}} {
    catch {c omemo encrypt_message $::test::omemo::ROMEO warm}
    settle
    c omemo encrypt_message $::test::omemo::ROMEO $text $extra
}

# What a peer device reads of one of juliet's elements: its status, and the
# body (under :2 out of the envelope, whose affixes it checks: from juliet,
# to $to) or the 0.3 plaintext.
proc ::test::omemo::peerReads {peer node {to ""}} {
    set d [$peer decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]]
    if {[dict get $d status] ne "ok"} { return [dict get $d status] }
    if {[dict get $d profile] eq "v2"} {
        if {$to eq ""} { set to [$peer account_jid] }
        set env [::tacky::xmpp::sce::unwrap [dict get $d plaintext] \
            -from $::test::omemo::JBARE -to $to]
        set body [lindex [lmap c [dict get $env content] {
            if {[dict get $c tag] ne "body"} continue
            dict get $c body
        }] 0]
        return [list ok $body [lmap c [dict get $env content] { dict get $c tag }]]
    }
    return [list ok [encoding convertfrom utf-8 [dict get $d plaintext]]]
}

# A second device of romeo's (5151) on his legacy list alone, beside 4242.
proc ::test::omemo::romeoSecondLegacyDevice {} {
    variable ROMEO; variable RDEV
    set ::R2 [omemo_peer $ROMEO 5151]
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $RDEV 5151]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy 5151] current \
        [::xmpp::client::omemo::bundleToNode [$::R2 bundle legacy]]
}

test omemo-v2-first-connect-publishes-both-generations {both device lists and both bundles go out, the :2 bundle as this device's item on the one :2 node, with max_items and an open access model} \
    {*}$common -body {
        ::test::omemo::up
        set dev [c omemo device_id]
        set published [lsort [lmap pub [srv publishes] { lrange $pub 1 2 }]]
        set opts {}
        foreach s [c written] {
            if {[xsearch $s pubsub publish -get @node] ne [::xmpp::client::omemo::bundlesNode v2]} continue
            foreach f [xsearch $s pubsub publish-options x field] {
                lappend opts [xsearch $f -get @var] [xsearch $f value -get body]
            }
        }
        set v2b [srv item $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode v2] $dev]
        list [expr {$published eq [lsort [list \
                [list [::xmpp::client::omemo::devicesNode legacy] current] \
                [list [::xmpp::client::omemo::bundlesNode legacy $dev] current] \
                [list [::xmpp::client::omemo::devicesNode v2] current] \
                [list [::xmpp::client::omemo::bundlesNode v2] $dev]]]}] \
             [dict get $opts pubsub#max_items] [dict get $opts pubsub#access_model] \
             [expr {[::xmpp::client::omemo::deviceListFromNode \
                [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current]] eq $dev}] \
             [expr {[dict get [::xmpp::client::omemo::bundleFromNode $v2b v2] identity_key]
                eq [tacky::omemo::ratchet identity_convert \
                    [binary decode hex [c omemo own_fingerprint]] -from legacy -to v2]}] \
             [llength [xsearch $v2b prekeys pk]]
    } -result {1 max open 1 1 25}

test omemo-v2-outbound-to-a-peer-on-v2-alone {a peer whose device is on the :2 list alone gets one :2 element, its envelope from juliet to romeo, and reads it} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers v2
        set nodes [::test::omemo::sendToRomeo "hello under :2"]
        list [lmap n $nodes { dict get $n ns }] [::test::omemo::peerReads $::R [lindex $nodes 0]] \
            [lsort -unique [xsearch [lindex $nodes 0] header keys -gather @jid]]
    } -result {urn:xmpp:omemo:2 {ok {hello under :2} body} romeo@montague.lit}

test omemo-v2-preferred-when-both {a device on both lists gets the :2 key alone: one :2 element, no 0.3 one} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        set nodes [::test::omemo::sendToRomeo "the newer one"]
        list [lmap n $nodes { dict get $n ns }] [lindex [::test::omemo::peerReads $::R [lindex $nodes 0]] 1]
    } -result {urn:xmpp:omemo:2 {the newer one}}

test omemo-v2-identity-with-its-sign-bit-set-verifies {a :2 bundle whose identity is published with its sign bit set, as libomemo-c's clients sign, verifies as libomemo-c reads it: the device is reached under :2 with the one pin} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        set b [$::R bundle v2]
        set ik [dict get $b identity_key]
        binary scan [string index $ik 31] cu top
        dict set b identity_key [string replace $ik 31 31 [binary format cu [expr {$top | 0x80}]]]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode v2 $::test::omemo::RDEV] \
            $::test::omemo::RDEV [::xmpp::client::omemo::bundleToNode $b]
        # Addressed to the device, not read back: romeo's own ratchet binds
        # its key with the sign bit clear into every MAC, where a client
        # publishing it set binds it set, as published.
        set nodes [::test::omemo::sendToRomeo "signed the other way"]
        list [lmap n $nodes { dict get $n ns }] \
            [expr {$::test::omemo::RDEV in [xsearch [lindex $nodes 0] header keys key -gather @rid]}] \
            [expr {[c omemo Fingerprint $::test::omemo::ROMEO $::test::omemo::RDEV] eq [$::R fingerprint]}]
    } -result {urn:xmpp:omemo:2 1 1}

test omemo-refused-bundle-is-warned-about-once {a device whose bundle is refused the same way at every fetch is warned about at the first; the next ones are debug} \
    {*}$common -body {
        ::test::omemo::up
        set b [$::R bundle v2]
        set sig [dict get $b signature]
        dict set b signature [string replace $sig 0 0 [format %c [expr {([scan [string index $sig 0] %c] + 1) % 256}]]]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode v2 $::test::omemo::RDEV] \
            $::test::omemo::RDEV [::xmpp::client::omemo::bundleToNode $b]
        set ::logged {}
        set old [list [jlog cget -logproc] [jlog cget -defaultlevel]]
        jlog configure -defaultlevel debug -logproc {apply {{r} {
            if {[string match "*signed pre-key's signature*" [dict get $r -text]]} {
                lappend ::logged [dict get $r -level]
            }
        }}}
        try {
            foreach _ {1 2 3} {
                c omemo FetchBundle $::test::omemo::ROMEO $::test::omemo::RDEV v2 {apply {args {}}}
                ::test::omemo::settle
            }
        } finally {
            jlog configure -logproc [lindex $old 0] -defaultlevel [lindex $old 1]
        }
        set ::logged
    } -result {warning debug debug}

# Up to 1.2.0-beta2 a device whose bundle was refused was fetched and refused
# again at every connect (17 devices of an Android log of 2026-11-03): the
# refusal is kept with the device, so the next client over the store does
# not warm it; a send still fetches it, and the refusal goes once the
# device leaves its list.
proc ::test::omemo::refusedFetches {client} {
    set node [::xmpp::client::omemo::bundlesNode v2 $::test::omemo::RDEV]
    set n 0
    foreach s [$client written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @to] ne $::test::omemo::ROMEO} continue
        if {[xsearch $s pubsub items -get @node] eq $node} { incr n }
    }
    return $n
}

test omemo-refused-bundle-is-not-warmed-at-the-next-connect {a refused bundle is kept refused across clients over the store: the device list does not fetch it again, a send does, and leaving the list forgets it} \
    {*}$common -body {
        ::test::omemo::up
        set b [$::R bundle v2]
        set sig [dict get $b signature]
        dict set b signature [string replace $sig 0 0 [format %c [expr {([scan [string index $sig 0] %c] + 1) % 256}]]]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode v2 $::test::omemo::RDEV] \
            $::test::omemo::RDEV [::xmpp::client::omemo::bundleToNode $b]
        c omemo ApplyDevicelist $::test::omemo::ROMEO v2 [list $::test::omemo::RDEV]
        ::test::omemo::settle
        set first [::test::omemo::refusedFetches c]
        set store [c store]
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store $store
        c2 ready
        ::test::omemo::settle c2
        c2 omemo ApplyDevicelist $::test::omemo::ROMEO v2 [list $::test::omemo::RDEV]
        ::test::omemo::settle c2
        set warmed [::test::omemo::refusedFetches c2]
        # The lists the send needs, as a session would have read them.
        c2 omemo ApplyDevicelist $::test::omemo::ROMEO legacy {}
        foreach p {v2 legacy} {
            c2 omemo ApplyDevicelist $::test::omemo::JBARE $p [list [c2 omemo device_id]]
        }
        catch {c2 omemo encrypt_message $::test::omemo::ROMEO hi}
        ::test::omemo::settle c2
        set sent [::test::omemo::refusedFetches c2]
        set key refused/v2/$::test::omemo::ROMEO/$::test::omemo::RDEV
        set kept [expr {[$store module_get_text [c2 account_id] omemo $key] ne ""}]
        c2 omemo ApplyDevicelist $::test::omemo::ROMEO v2 {}
        set gone [expr {[$store module_get_text [c2 account_id] omemo $key] eq ""}]
        c2 destroy
        list $first $warmed [expr {$sent > 0}] $kept $gone
    } -result {1 0 1 1 1}

# The lines of the log at debug and above whose text matches $pattern, as
# {level text} pairs, while $script runs.
proc ::test::omemo::logged {pattern script} {
    set ::logged {}
    set old [list [jlog cget -logproc] [jlog cget -defaultlevel]]
    jlog configure -defaultlevel debug -logproc [list apply {{pattern r} {
        if {[string match $pattern [dict get $r -text]]} {
            lappend ::logged [list [dict get $r -level] [dict get $r -text]]
        }
    }} $pattern]
    try {
        uplevel 1 $script
    } finally {
        jlog configure -logproc [lindex $old 0] -defaultlevel [lindex $old 1]
    }
    return $::logged
}

# A signed pre-key libomemo-c made (1f0b37f, the C OMEMO under this library
# until 2026-10-07; QXmpp 1.18, so Kaidan, publishes its :2 bundle the same
# way): the :2 bundle as ec_public_key_get_ed, ec_public_key_get_mont and
# session_signed_pre_key_get_signature_omemo give it, and the 0.3 form
# beside it (ec_public_key_serialize and the libsignal signature), which
# this library's builds before 2026-09-30 published under :2 as well. The
# same vector is tacky-omemo's lib.rs
# libomemo_c_signed_pre_keys_verify_under_their_own_profile_only.
namespace eval ::test::omemo {
    variable LIBOMEMO_C {
        v2_identity de7bd9d9c50c7c51a94b9e62ddd0c587e9ae3c4887f1a7b1081c3cbfed940a7c
        v2_signed_prekey 83d3932a1e141fe0cdd348332b85d77240d5df09f48f5b75be7a8e03d39d1b78
        v2_signature 342a007ef1ea0a8b38966f794ec4e56e89d035c1594438d94fc36f152b8c32ce213346cf1b9e170ac616d4bb76ca7b04b7ae1cc2dd14531118a6ec65438a4204
        legacy_identity 056b587b4f7e6c759822077a17f834d7b51f4d4fadecbbd732be88b105ae49fe25
        legacy_signed_prekey 0583d3932a1e141fe0cdd348332b85d77240d5df09f48f5b75be7a8e03d39d1b78
        legacy_signature f5762d6b4b9bfac1283720727c24b7b93b3417b3342acdd64eca61969339891f5bdc996be3389cd5db2ad8b012b14f3f49074044a33e46878beaba0e2921630a
    }
}

# Romeo's device $dev offering, under :2, the libomemo-c signed pre-key in
# form $form (v2 or legacy), its signature's byte 10 flipped with $forge.
proc ::test::omemo::libomemoCOffers {dev form {forge 0}} {
    variable ROMEO; variable LIBOMEMO_C
    set sig [binary decode hex [dict get $LIBOMEMO_C ${form}_signature]]
    if {$forge} {
        set sig [string replace $sig 10 10 [format %c [expr {[scan [string index $sig 10] %c] ^ 1}]]]
    }
    set b [dict create profile v2 \
        identity_key [binary decode hex [dict get $LIBOMEMO_C ${form}_identity]] \
        signed_pre_key [binary decode hex [dict get $LIBOMEMO_C ${form}_signed_prekey]] \
        signed_pre_key_id 1 signature $sig prekeys {}]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode v2 $dev] $dev \
        [::xmpp::client::omemo::bundleToNode $b]
}

proc ::test::omemo::fetchThrice {jid dev p} {
    foreach _ {1 2 3} {
        c omemo FetchBundle $jid $dev $p {apply {args {}}}
        settle
    }
}

test omemo-own-bundles-verify-as-published {our own bundle under either profile, as published, written out as XML and read back, verifies as any device of ours fetching it checks it, under our one fingerprint} \
    {*}$common -body {
        ::test::omemo::up
        set dev [c omemo device_id]
        set out {}
        foreach p {legacy v2} other {7001 7002} {
            set node [srv item $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode $p $dev] \
                [expr {$p eq "v2" ? $dev : "current"}]]
            set back [::tacky::core::xml::parse [::tacky::core::xml::write $node]]
            set b [::xmpp::client::omemo::bundleFromNode $back $p]
            lappend out $p [catch {c.omemo.bundling SetBundle $::test::omemo::JBARE $other $b} err] $err \
                [expr {[c omemo Fingerprint $::test::omemo::JBARE $other] eq [c omemo own_fingerprint]}]
        }
        set out
    } -result {legacy 0 {} 1 v2 0 {} 1}

test omemo-v2-bundle-signed-by-libomemo-c-verifies {a :2 bundle as libomemo-c's clients publish it, XEdDSA under the Ed25519 identity over the 32-byte key, is taken with nothing logged at warning} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::libomemoCOffers 5001 v2
        set log [::test::omemo::logged "*5001*" {
            c omemo FetchBundle $::test::omemo::ROMEO 5001 v2 {apply {args {}}}
            ::test::omemo::settle
        }]
        list [lmap l $log { lindex $l 0 }] \
            [expr {[c omemo Fingerprint $::test::omemo::ROMEO 5001] ne ""}]
    } -result {debug 1}

test omemo-v2-bundle-with-a-forged-signature-is-refused {the same libomemo-c bundle with one bit of its signature flipped is refused and records no key} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::libomemoCOffers 5002 v2 1
        set log [::test::omemo::logged "*signed pre-key's signature*" {
            c omemo FetchBundle $::test::omemo::ROMEO 5002 v2 {apply {args {}}}
            ::test::omemo::settle
        }]
        list [lmap l $log { lindex $l 0 }] [c omemo Fingerprint $::test::omemo::ROMEO 5002]
    } -result {warning {}}

test omemo-v2-bundle-in-omemo-0.3-form-is-refused-as-such-once {a :2 bundle carrying OMEMO 0.3's 33-byte identity key and libsignal's signature over the 33-byte key (what this library published under :2 before 2026-09-30) is refused, named for what it is, and warned about once over three fetches} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::libomemoCOffers 5003 legacy
        set log [::test::omemo::logged "*5003 (v2): its OMEMO 2 bundle*" {
            ::test::omemo::fetchThrice $::test::omemo::ROMEO 5003 v2
        }]
        list [lmap l $log { lindex $l 0 }] \
            [string match "*carries an OMEMO 0.3 identity key*" [lindex $log 0 1]] \
            [c omemo Fingerprint $::test::omemo::ROMEO 5003]
    } -result {{warning debug debug} 1 {}}

test omemo-unusable-prekey-id-is-warned-about-once {a bundle whose pre-key ids start at 0, as converse.js numbers them, is taken without that key, and the skipped id warned about at the first fetch only} \
    {*}$common -body {
        ::test::omemo::up
        set b [$::R bundle legacy]
        set pks [dict get $b prekeys]
        dict set b prekeys [linsert $pks 0 [dict replace [lindex $pks 0] id 0]]
        dict set b prekeys [lrange [dict get $b prekeys] 0 end-1]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy $::test::omemo::RDEV] \
            current [::xmpp::client::omemo::bundleToNode $b]
        set log [::test::omemo::logged "*unusable id*" {
            ::test::omemo::fetchThrice $::test::omemo::ROMEO $::test::omemo::RDEV legacy
        }]
        list [lmap l $log { lindex $l 0 }] [string match "*(0); * left*" [lindex $log 0 1]] \
            [expr {[c omemo Fingerprint $::test::omemo::ROMEO $::test::omemo::RDEV] ne ""}]
    } -result {{warning debug debug} 1 1}

test omemo-v2-double-envelope-for-mixed-devices {a peer with one device on the :2 list and one on the legacy list alone gets both elements, 0.3 first; each device reads its own, and the extras ride in the :2 envelope only} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers v2
        ::test::omemo::romeoSecondLegacyDevice
        set nodes [::test::omemo::sendToRomeo "to both" \
            [list [j replace -ns urn:xmpp:message-correct:0 -id earlier]]]
        lassign $nodes l v
        list [lmap n $nodes { dict get $n ns }] \
            [::test::omemo::peerReads $::R2 $l] [::test::omemo::peerReads $::R $v] \
            [xsearch $l header key -gather @rid] [lsort -unique [xsearch $v header keys key -gather @rid]] \
            [expr {[c omemo device_id] in [xsearch $v header keys key -gather @rid]}]
    } -result {{eu.siacs.conversations.axolotl urn:xmpp:omemo:2} {ok {to both}} {ok {to both} {body replace}} 5151 * 0} -match glob

test omemo-v2-inbound {a :2 message is read out of its envelope, under the :2 marker, and its envelope's other content reaches the message module} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        ::test::omemo::romeoListed v2
        set envb [$::R envelope "fixed text" $::test::omemo::JBARE [list \
            [j replace -ns urn:xmpp:message-correct:0 -id earlier] \
            [j occupant-id -ns urn:xmpp:occupant-id:0 -id forged]]]
        set r [$::R encrypt v2 [list $::test::omemo::JBARE] $envb]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list [::xmpp::client::omemo::encToNode [dict get $r enc]]]]
        set s [lindex [c delivered] 0]
        list {*}[::test::omemo::readAs] [xsearch $s replace -get @id] \
            [llength [xsearch $s occupant-id]] \
            [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] profiles] \
            [expr {[dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] fingerprint]
                eq [$::R fingerprint]}]
    } -result {{{fixed text}} urn:xmpp:omemo:2 {} earlier 0 v2 1}

test omemo-v2-envelope-from-another-sender-is-refused {an envelope whose <from/> is not the sender's JID is the sce placeholder, told as <DecryptFailed>} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap \
            [list [j body -ns jabber:client -body "from tybalt, says romeo"]] \
            -to $::test::omemo::JBARE -from tybalt@capulet.lit]]
        set r [$::R encrypt v2 [list $::test::omemo::JBARE] $envb]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list [::xmpp::client::omemo::encToNode [dict get $r enc]]]]
        ::test::omemo::readAs
    } -result {{{[OMEMO] Message refused: written for another conversation}} urn:xmpp:omemo:2 sce}

# XEP-0420: the <time/> affix is checked against the stanza's time (since
# 1.2.0). A live message has no stamp we vouch for, so now stands in: a
# <time/> two days ahead of it is refused, one two days behind is read (it
# may have waited in offline storage).
proc ::test::omemo::envelopeAt {text offset} {
    set env [::tacky::xmpp::sce::wrap [list [j body -ns jabber:client -body $text]] \
        -to $::test::omemo::JBARE -from $::test::omemo::ROMEO -time 0]
    set stamp [clock format [expr {[clock seconds] + $offset}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    dict lappend env children [dict create tag time ns "" attrs [list stamp $stamp] body {} tail {} children {}]
    return [::tacky::xmpp::sce::serialize $env]
}

test omemo-v2-envelope-time-ahead-of-the-stanza-is-refused {an envelope whose <time/> is two days after the stanza's time is the sce placeholder} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        set r [$::R encrypt v2 [list $::test::omemo::JBARE] [::test::omemo::envelopeAt "from the future" 172800]]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list [::xmpp::client::omemo::encToNode [dict get $r enc]]]]
        ::test::omemo::readAs
    } -result {{{[OMEMO] Message refused: written for another conversation}} urn:xmpp:omemo:2 sce}

test omemo-v2-envelope-time-behind-a-live-stanza-is-read {an envelope written two days before a live stanza arrives (no stamp to vouch for) is read} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        set r [$::R encrypt v2 [list $::test::omemo::JBARE] [::test::omemo::envelopeAt "kept offline" -172800]]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list [::xmpp::client::omemo::encToNode [dict get $r enc]]]]
        lindex [::test::omemo::readAs] 0
    } -result {{kept offline}}

test omemo-v2-archived-envelope-too-old-is-told {an archived envelope whose <time/> is 31 days before the archive's stamp is refused as on the live path: the sce placeholder, told as <DecryptFailed> (interop#29 B7-4)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        set r [$::R encrypt v2 [list $::test::omemo::JBARE] [::test::omemo::envelopeAt "replayed" [expr {-31 * 86400}]]]
        c clear
        set mam [c omemo decryptForwarded [::test::omemo::romeoSendsEnvelopes \
            [list [::xmpp::client::omemo::encToNode [dict get $r enc]]]] [clock microseconds]]
        list [xsearch $mam body -get body] \
            [lmap e [c events <DecryptFailed>] { list [dict get $e -jid] [dict get $e -reason] }]
    } -result [list {[OMEMO] Message refused: written for another conversation} \
        [list [list romeo@montague.lit sce]]]

# RV26 M2: a 1:1 envelope may leave out <from/> (a SHOULD), but then
# nothing inside the encryption names the sender, and a key exchange that
# makes a session where there was none can be sent on under another JID
# (an unknown key-share): one whose identity key is pinned under another
# bare JID is refused, and the session it would have made is not kept.
proc ::test::omemo::fromless {text} {
    set env [::tacky::xmpp::sce::wrap [list [j body -ns jabber:client -body $text]] \
        -to $::test::omemo::JBARE -from $::test::omemo::ROMEO]
    dict set env children [lmap c [dict get $env children] {
        if {[dict get $c tag] eq "from"} continue
        set c
    }]
    ::tacky::xmpp::sce::serialize $env
}

proc ::test::omemo::sendsAs {from enc} {
    variable JULIET; variable JBARE
    j message -from $from -to $JULIET -type chat -id m[incr ::test::omemo::seq] {
        j #as-is [::xmpp::client::omemo::encToNode $enc]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::test::omemo::seq -by $JBARE
    }
}

test omemo-v2-envelope-without-from-is-read {an envelope without <from/> opens, from the key exchange that makes the session and under the session after it} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        c clear
        c feed [::test::omemo::sendsAs $::test::omemo::ROMEO/garden \
            [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] [::test::omemo::fromless first]] enc]]
        c feed [::test::omemo::sendsAs $::test::omemo::ROMEO/garden \
            [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] [::test::omemo::fromless second]] enc]]
        lindex [::test::omemo::readAs] 0
    } -result {first second}

test omemo-v2-fromless-key-exchange-under-another-jid-is-refused {a key exchange without <from/> sent on as mallory's, its identity key pinned under romeo, is the sce placeholder and leaves mallory no session} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        c feed [::test::omemo::sendsAs $::test::omemo::ROMEO/garden \
            [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] [::test::omemo::fromless "romeo's own"]] enc]]
        # Romeo starts a session afresh (a new pre-key), and his next
        # exchange reaches juliet as mallory's.
        $::R heal $::test::omemo::JBARE [c omemo device_id] v2
        c clear
        set enc [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] [::test::omemo::fromless "to juliet"]] enc]
        c feed [::test::omemo::sendsAs mallory@evil.lit/x $enc]
        set got [list {*}[::test::omemo::readAs] [c omemo Session mallory@evil.lit $::test::omemo::RDEV v2]]
        # Romeo's own copy still opens: the pre-key was not spent.
        c clear
        c feed [::test::omemo::sendsAs $::test::omemo::ROMEO/garden $enc]
        lappend got [::test::omemo::bodies]
    } -result {{{[OMEMO] Message refused: written for another conversation}} urn:xmpp:omemo:2 sce {} {{to juliet}}}

# The same for OMEMO 0.3 (audit 2026-12-07 E2), which has no envelope at
# all: nothing inside the encryption ever names the sender, so a key
# exchange that makes a session where there was none, its identity key
# pinned under another bare JID, is refused -- a message and a key transport
# alike, since either would pin romeo's key under mallory.
proc ::test::omemo::legacySendsAs {from enc} {
    variable JULIET; variable JBARE
    j message -from $from -to $JULIET -type chat -id m[incr ::test::omemo::seq] {
        j #as-is [::xmpp::client::omemo::encToNode $enc]
        j encryption -ns urn:xmpp:eme:0 -namespace [::xmpp::client::omemo::ns legacy] -name OMEMO
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$::test::omemo::seq -by $JBARE
    }
}

test omemo-legacy-key-exchange-under-another-jid-is-refused {a 0.3 key exchange sent on as mallory's, its identity key pinned under romeo, is refused, leaves mallory no session and no device, and romeo's own copy still opens} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c feed [::test::omemo::romeoSends "romeo's own"]
        $::R heal $::test::omemo::JBARE [c omemo device_id] legacy
        c clear
        set enc [dict get [$::R encrypt legacy [list $::test::omemo::JBARE] \
            [encoding convertto utf-8 "to juliet"]] enc]
        c feed [::test::omemo::legacySendsAs mallory@evil.lit/x $enc]
        set got [list [::test::omemo::bodies] [c omemo Session mallory@evil.lit $::test::omemo::RDEV legacy] \
            [c omemo Row mallory@evil.lit $::test::omemo::RDEV]]
        c clear
        c feed [::test::omemo::legacySendsAs $::test::omemo::ROMEO/garden $enc]
        lappend got [::test::omemo::bodies]
    } -result {{{[OMEMO] Message refused: written for another conversation}} {} {} {{to juliet}}}

test omemo-legacy-key-transport-under-another-jid-is-refused {a 0.3 key transport that makes a session, sent on as mallory's under romeo's pinned identity key, shows nothing and leaves mallory no session and no device} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c feed [::test::omemo::romeoSends "romeo's own"]
        set enc [dict get [$::R heal $::test::omemo::JBARE [c omemo device_id] legacy] enc]
        c clear
        c feed [::test::omemo::legacySendsAs mallory@evil.lit/x $enc]
        list [::test::omemo::bodies] [c omemo Session mallory@evil.lit $::test::omemo::RDEV legacy] \
            [c omemo Row mallory@evil.lit $::test::omemo::RDEV]
    } -result {{} {} {}}

test omemo-v2-envelope-for-someone-else-is-refused {an envelope written for another recipient, delivered to juliet, is refused} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        set r [$::R encrypt v2 [list $::test::omemo::JBARE] [$::R envelope "for rosaline" rosaline@capulet.lit]]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list [::xmpp::client::omemo::encToNode [dict get $r enc]]]]
        ::test::omemo::readAs
    } -result {{{[OMEMO] Message refused: written for another conversation}} urn:xmpp:omemo:2 sce}

test omemo-v2-sent-carbon-envelope-is-addressed-to-the-peer {a :2 message of our other device to romeo is read with its envelope addressed to romeo, not to us} \
    {*}$common -body {
        ::test::omemo::up
        set ::J2 [omemo_peer $::test::omemo::JBARE 999]
        set dev [c omemo device_id]
        $::J2 set_device_list $::test::omemo::JBARE v2 [list $dev 999]
        $::J2 set_bundle $::test::omemo::JBARE $dev [::xmpp::client::omemo::bundleFromNode \
            [srv item $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode v2] $dev] v2]
        set r [$::J2 encrypt v2 {} [$::J2 envelope "sent from my phone" $::test::omemo::ROMEO]]
        # Juliet's list names 999, so its key exchange is no stranger's.
        srv put $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 [list $dev 999]]
        c disconnect
        ::test::omemo::up
        c clear
        set mam [c omemo decryptForwarded [j message -from $::test::omemo::JBARE/phone \
            -to $::test::omemo::ROMEO -type chat -id c1 {
                j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            }]]
        xsearch $mam body -get body
    } -result {sent from my phone}

# -- the audit of 2026-10-26: a key taken under blind trust with no session
# (#19) -------------------------------------------------------------------------

# Our other device 999 (::J2) on our own list, its bundle fetched: a row
# pinning its key, and a session of ours with it.
proc ::test::omemo::ownPhone {} {
    variable JBARE; variable ROMEO
    set ::J2 [omemo_peer $JBARE 999]
    set dev [c omemo device_id]
    srv put $JBARE [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy [list $dev 999]]
    srv put $JBARE [::xmpp::client::omemo::bundlesNode legacy 999] current \
        [::xmpp::client::omemo::bundleToNode [$::J2 bundle legacy]]
    romeoOffers legacy
    c disconnect
    up
    catch {c omemo encrypt $ROMEO x}
    settle
}

# A message from our bare JID to romeo, carrying $r's <encrypted/>.
proc ::test::omemo::listed {r} {
    variable JBARE; variable ROMEO
    j message -from $JBARE -to $ROMEO -type chat -id l[incr ::test::omemo::seq] {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
    }
}

test omemo-a-key-change-for-our-own-device-is-never-taken-blind {a key exchange claiming our device 999 under another identity, even one a server delivered, does not replace 999's pin under blind trust: our devices' keys come from our own list and bundles only} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::ownPhone
        set ::R2 [omemo_peer $::test::omemo::JBARE 999]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        set msg [::test::omemo::listed [$::R2 encrypt legacy [list $::test::omemo::JBARE] "planted"]]
        set out [c omemo decryptForwarded $msg]
        set row [lindex [lmap r [c omemo trust_list -jid $::test::omemo::JBARE] {
            if {[dict get $r device] != 999} continue; set r }] 0]
        list [expr {[xsearch $out body -get body] ne "planted"}] \
            [expr {[dict get $row fingerprint] eq [$::J2 fingerprint]}] \
            [expr {[dict get $row new_fingerprint] eq [$::R2 fingerprint]}]
    } -result {1 1 1}

test omemo-a-key-taken-blind-with-no-session-keeps-the-session-it-accepted {under blind trust a key exchange from a device we pin another key for but hold no session with (a reinstall that kept its id) is read, the device pinned to the new key, and the session the exchange made is the one kept: a reply reaches the new identity (no freed handle)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        c omemo FetchBundle $::test::omemo::ROMEO $::test::omemo::RDEV legacy [list apply {args {}}]
        ::test::omemo::settle
        set none [c omemo Session $::test::omemo::ROMEO $::test::omemo::RDEV legacy]
        set ::R2 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        ::test::omemo::learnsJulietWithPrekey $::R2 0
        c clear
        c feed [::test::omemo::romeoSends "after the reinstall" legacy $::R2]
        set row [::test::omemo::romeoRow]
        catch {c omemo encrypt $::test::omemo::ROMEO warm-up}
        ::test::omemo::settle
        set node [c omemo encrypt $::test::omemo::ROMEO "welcome back"]
        set d [$::R2 decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]]
        list $none [::test::omemo::bodies] [expr {[dict get $row fingerprint] eq [$::R2 fingerprint]}] \
            [dict get $d status]
    } -result {{} {{after the reinstall}} 1 ok}

test omemo-v2-mode-defaults-to-auto-and-is-kept-per-chat {mode is auto until set_mode, kept per chat (a room under its bare JID, its ?join chat included), and an unknown mode is refused} \
    {*}$common -body {
        ::test::omemo::up
        set before [c omemo mode -jid $::test::omemo::ROMEO]
        c omemo set_mode -jid $::test::omemo::ROMEO -mode modern
        c omemo set_mode -jid lab@chat.capulet.lit?join -mode legacy
        set bad [::test::omemo::errcode {c omemo set_mode -jid $::test::omemo::ROMEO -mode both}]
        set after [list [c omemo mode -jid $::test::omemo::ROMEO/garden] \
            [c omemo mode -jid lab@chat.capulet.lit] [c omemo mode -jid tybalt@capulet.lit]]
        c omemo set_mode -jid $::test::omemo::ROMEO -mode auto
        list $before $after $bad [c omemo mode -jid $::test::omemo::ROMEO] \
            [c setting get -key omemo.mode.$::test::omemo::ROMEO]
    } -result {auto {modern legacy auto} {OMEMO BAD_ARGS} auto {}}

test omemo-v2-mode-legacy-writes-0.3-to-a-device-on-both {under mode legacy a device on both lists gets the 0.3 element alone, which it reads; a device on the :2 list alone is not reached} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        c omemo set_mode -jid $::test::omemo::ROMEO -mode legacy
        set nodes [::test::omemo::sendToRomeo "plain old 0.3"]
        set read [::test::omemo::peerReads $::R [lindex $nodes 0]]
        srv drop $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy]
        c disconnect
        ::test::omemo::up
        list [lmap n $nodes { dict get $n ns }] $read \
            [::test::omemo::errcode {::test::omemo::sendToRomeo "unreachable"}]
    } -result {eu.siacs.conversations.axolotl {ok {plain old 0.3}} TACKY_OMEMO_TERMINAL}

test omemo-v2-mode-modern-leaves-legacy-only-devices-out {under mode modern a device on the legacy list alone is left out of a mixed send, and a peer with nothing else is unreachable} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers v2
        ::test::omemo::romeoSecondLegacyDevice
        c omemo set_mode -jid $::test::omemo::ROMEO -mode modern
        set nodes [::test::omemo::sendToRomeo "only for :2"]
        set rids [xsearch [lindex $nodes 0] header keys key -gather @rid]
        srv drop $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode v2]
        c disconnect
        ::test::omemo::up
        list [lmap n $nodes { dict get $n ns }] [expr {5151 in $rids}] [expr {4242 in $rids}] \
            [::test::omemo::errcode {::test::omemo::sendToRomeo "unreachable"}]
    } -result {urn:xmpp:omemo:2 0 1 TACKY_OMEMO_TERMINAL}

test omemo-v2-modern-refuses-what-only-0.3-carries {a chat set to modern refuses a call's sealed element and a key transport, which only 0.3 carries} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        c omemo set_mode -jid $::test::omemo::ROMEO -mode modern
        list [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO fp}] \
             [::test::omemo::errcode {c omemo keyTransport $::test::omemo::ROMEO}]
    } -result {{TACKY_OMEMO_TERMINAL MODE} {TACKY_OMEMO_TERMINAL MODE}}

test omemo-v2-downgrade-withheld-v2-keys-fail-closed {a device proven to speak :2 whose :2 list no longer names it is not written in 0.3: the send fails closed (DOWNGRADE) and its row says downgrade; mode legacy, the user's choice, writes it in 0.3} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoProvenV2
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 {}]
        set first [::test::omemo::errcode {::test::omemo::sendToRomeo "withheld"}]
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        c omemo set_mode -jid $::test::omemo::ROMEO -mode legacy
        set nodes [::test::omemo::sendToRomeo "as you wish"]
        list $first [dict get $row downgrade] [dict get $row profiles] \
            [lmap n $nodes { dict get $n ns }] [::test::omemo::peerReads $::R [lindex $nodes 0]]
    } -result {{TACKY_OMEMO_TERMINAL DOWNGRADE} 1 {v2 legacy} eu.siacs.conversations.axolotl {ok {as you wish}}}

test omemo-v2-bundle-that-fails-on-a-proven-device-is-no-fallback {a device proven to speak :2 whose :2 bundle cannot be had is not written in 0.3 by encrypt_message} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoProvenV2
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 [list $::test::omemo::RDEV]]
        set ::xmpp::client::omemo::PEER_BUNDLE_RECHECK_MS 1
        set e1 [::test::omemo::errcode {::test::omemo::sendToRomeo "no :2 bundle"}]
        ::test::omemo::pause 30
        ::test::omemo::settle
        list [::test::omemo::errcode {c omemo encrypt_message $::test::omemo::ROMEO again}] \
            [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] downgrade]
    } -result {{TACKY_OMEMO_TERMINAL DOWNGRADE} 1} -cleanup {
        set ::xmpp::client::omemo::PEER_BUNDLE_RECHECK_MS 2000
        ::test::omemo::cleanup
    }

test omemo-send-reaching-no-one-for-trust-says-why {a send whose peer no device reaches for its trust names it: UNDECIDED, counting the keys that await a decision, while any does, before UNTRUSTED once each was distrusted; a device trusted again is reached} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoSecondLegacyDevice
        catch {c omemo encrypt_message $::test::omemo::ROMEO warm}
        ::test::omemo::settle
        c omemo set_blind_trust -value 0
        set why {}
        catch {c omemo encrypt_message $::test::omemo::ROMEO x} msg
        lappend why $::errorCode $msg
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state untrusted
        catch {c omemo encrypt_message $::test::omemo::ROMEO x} msg
        lappend why $::errorCode $msg
        c omemo trust -jid $::test::omemo::ROMEO -device 5151 -state untrusted
        catch {c omemo encrypt_message $::test::omemo::ROMEO x} msg
        lappend why $::errorCode $msg
        c omemo trust -jid $::test::omemo::ROMEO -device 5151 -state trusted
        lappend why [llength [c omemo encrypt_message $::test::omemo::ROMEO x]]
    } -result [list {TACKY_OMEMO_TERMINAL UNDECIDED} \
        "no usable recipients for romeo@montague.lit: 2 of its devices' keys await a trust decision (blind trust is off)" \
        {TACKY_OMEMO_TERMINAL UNDECIDED} \
        "no usable recipients for romeo@montague.lit: its device's key awaits a trust decision (blind trust is off)" \
        {TACKY_OMEMO_TERMINAL UNTRUSTED} \
        "no usable recipients for romeo@montague.lit: none of its devices is trusted" \
        1]

test omemo-v2-one-trust-row-for-both-profiles {a device on both lists, both bundles fetched, has one trust row, one pin (the 0.3 key's hex) and speaks both, newest first} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        catch {c omemo prepare_chat -jid $::test::omemo::ROMEO}
        ::test::omemo::settle
        set rows [c omemo trust_list -jid $::test::omemo::ROMEO]
        list [llength $rows] [dict get [lindex $rows 0] profiles] \
            [expr {[dict get [lindex $rows 0] fingerprint] eq [$::R fingerprint]}] \
            [dict get [lindex $rows 0] downgrade]
    } -result {1 {v2 legacy} 1 0}

test omemo-v2-bundle-under-another-key-is-a-key-change {a :2 bundle whose identity is not the device's pinned 0.3 key is a changed key: the device is compromised} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo prepare_chat -jid $::test::omemo::ROMEO}
        ::test::omemo::settle
        # The strict case: blind trust no longer decides for romeo, so the
        # change is recorded rather than taken (AutoAcceptKey).
        c omemo set_blind_trust -value 0
        set ::R3 [omemo_peer $::test::omemo::ROMEO $::test::omemo::RDEV]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 [list $::test::omemo::RDEV]]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode v2] $::test::omemo::RDEV \
            [::xmpp::client::omemo::bundleToNode [$::R3 bundle v2]]
        c disconnect
        ::test::omemo::up
        catch {c omemo prepare_chat -jid $::test::omemo::ROMEO}
        ::test::omemo::settle
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list [dict get $row trust] [expr {[dict get $row new_fingerprint] eq [$::R3 fingerprint]}]
    } -result {compromised 1}

test omemo-v2-key-exchange-is-answered-under-v2 {romeo's :2 key exchange is answered with an empty :2 message carrying an OMEMO 2 EME hint and a store hint, which romeo reads} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        c clear
        c feed [::test::omemo::romeoSends "hello" v2]
        ::test::omemo::settle
        set empty [lindex [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO] 0]
        set enc [lindex [xsearch $empty encrypted] 0]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $enc]]
        list [::test::omemo::bodies] [dict get $enc ns] [xsearch $empty encryption -get @namespace] \
            [llength [xsearch $empty store]] [dict get $d status] [dict get $d is_key_transport] \
            [llength [xsearch $enc header iv]]
    } -result {hello urn:xmpp:omemo:2 urn:xmpp:omemo:2 1 ok 1 0}

test omemo-v2-session-survives-a-restart {a :2 session goes to the store under its profile, and romeo's next :2 message reads after a restart} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers v2
        ::test::omemo::romeoLearnsJuliet v2
        c feed [::test::omemo::romeoSends "one" v2]
        ::test::omemo::settle
        set rows [[c store] module_prefix [c account_id] omemo session/]
        set msg [::test::omemo::romeoSends "two" v2]
        c disconnect
        omemo_test_client create c2 -jid $::test::omemo::JULIET -store [c store]
        c2 ready
        ::test::omemo::settle c2
        c2 feed $msg
        list [expr {"v2" in [lmap {k v} $rows { lindex [split $k /] 1 }]}] \
            [lmap s [c2 delivered] { xsearch $s body -get body }]
    } -result {1 two}

test omemo-v2-decrypt-element-reads-the-envelope {decryptElement opens a :2 element and gives its envelope's body} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        set enc [::test::omemo::encOf [::test::omemo::romeoSends "fingerprint" v2]]
        set r [c omemo decryptElement $enc $::test::omemo::ROMEO]
        list [dict get $r status] [dict get $r plaintext]
    } -result {ok fingerprint}

test omemo-v2-rx-preferred-when-both-have-our-key {with our key in both elements the :2 one is read} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        set l [::test::omemo::encOf [::test::omemo::romeoSends "both" legacy]]
        ::test::omemo::romeoLearnsJuliet v2
        set v [::test::omemo::encOf [::test::omemo::romeoSends "both" v2]]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list $l $v]]
        ::test::omemo::readAs
    } -result {both urn:xmpp:omemo:2 {}}

test omemo-v2-rx-malformed-v2-does-not-fall-back {a :2 element that does not parse is refused, and the 0.3 one beside it is not read in its place} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        set l [::test::omemo::encOf [::test::omemo::romeoSends "legacy" legacy]]
        set bad [j encrypted -ns urn:xmpp:omemo:2 {
            j header -sid $::test::omemo::RDEV {
                j keys -jid $::test::omemo::JBARE { j key -rid [c omemo device_id] -body "not base64!" }
            }
            j payload -body AAAA
        }]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list $l $bad]]
        ::test::omemo::readAs
    } -result {{{[OMEMO] Could not read message payload}} urn:xmpp:omemo:2 malformed}

test omemo-v2-retire-leaves-both-lists {retireDevice republishes both device lists without this device} \
    {*}$common -body {
        ::test::omemo::up
        set dev [c omemo device_id]
        foreach p {legacy v2} {
            srv put $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode $p] current \
                [::xmpp::client::omemo::deviceListToNode $p [list $dev 777]]
        }
        c disconnect
        ::test::omemo::up
        srv clear_publishes
        c omemo retireDevice
        ::test::omemo::settle
        list [::xmpp::client::omemo::deviceListFromNode \
                [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode legacy] current]] \
             [::xmpp::client::omemo::deviceListFromNode \
                [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current]] \
             [llength [srv publishes]]
    } -result {777 777 2}

test omemo-v2-devicelist-carries-our-signed-label {our :2 list names this device by its label, signed with the identity key (Ed25519 form); set_device_label republishes it, other devices' labels kept as published} \
    {*}$common -body {
        ::test::omemo::up
        set dev [c omemo device_id]
        srv put $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current \
            [j devices -ns urn:xmpp:omemo:2 {
                j device -id $dev
                j device -id 777 -label Phone -labelsig c2lnbmVk
            }]
        c disconnect
        ::test::omemo::up
        srv clear_publishes
        c omemo set_device_label -label "Juliet's laptop"
        ::test::omemo::settle
        ::xmpp::client::omemo::deviceListFromNode \
            [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current] skipped labels
        set mine [dict get $labels $dev]
        set ik [tacky::omemo::ratchet identity_convert [binary decode hex [c omemo own_fingerprint]] \
            -from legacy -to v2]
        list [llength [srv publishes]] [dict get $mine label] \
            [tacky::omemo::ratchet verify $ik [encoding convertto utf-8 "Juliet's laptop"] \
                [binary decode base64 [dict get $mine labelsig]] -profile v2] \
            [dict get $labels 777] [c omemo device_label -jid $::test::omemo::JBARE -device $dev]
    } -result {1 {Juliet's laptop} 1 {label Phone labelsig c2lnbmVk} {Juliet's laptop}}

test omemo-v2-an-unsigned-label-is-kept-on-republish {M23: another device's :2 label written without a labelsig (a client before XEP-0384 0.9) stays on the list when we republish it, and is shown as no label} \
    {*}$common -body {
        ::test::omemo::up
        set dev [c omemo device_id]
        srv put $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current \
            [j devices -ns urn:xmpp:omemo:2 {
                j device -id $dev
                j device -id 778 -label Tablet
            }]
        c disconnect
        ::test::omemo::up
        srv clear_publishes
        c omemo set_device_label -label "Juliet's laptop"
        ::test::omemo::settle
        set node [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current]
        set d [lindex [lmap x [xsearch $node device] { if {[xsearch $x -get @id] ne "778"} continue; set x }] 0]
        list [xsearch $d -get @label] [dict exists [dict get $d attrs] labelsig] \
            [c omemo device_label -jid $::test::omemo::JBARE -device 778]
    } -result {Tablet 0 {}}

test omemo-v2-peer-label-counts-once-its-signature-checks {a peer's :2 label shows once its labelsig verifies under the device's pinned key; a forged one reads empty} \
    {*}$common -body {
        ::test::omemo::up
        set sig [binary encode base64 [$::R sign [encoding convertto utf-8 "Romeo's phone"] v2]]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode v2] current \
            [j devices -ns urn:xmpp:omemo:2 {
                j device -id $::test::omemo::RDEV -label "Romeo's phone" -labelsig $sig
                j device -id 5151 -label "Forged" -labelsig $sig
            }]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode v2] $::test::omemo::RDEV \
            [::xmpp::client::omemo::bundleToNode [$::R bundle v2]]
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode v2] 5151 \
            [::xmpp::client::omemo::bundleToNode [$::R2 bundle v2]]
        catch {c omemo prepare_chat -jid $::test::omemo::ROMEO}
        ::test::omemo::settle
        list [c omemo device_label -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV] \
             [c omemo device_label -jid $::test::omemo::ROMEO -device 5151] \
             [lsort [lmap r [c omemo trust_list -jid $::test::omemo::ROMEO] { dict get $r label }]]
    } -result {{Romeo's phone} {} {{} {Romeo's phone}}}

test omemo-v2-stored-v2-proof-does-not-refuse-a-message {a 0.3 message from a device proven to speak :2 is read} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoProvenV2
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        c feed [::test::omemo::romeoSends "the only way"]
        list [::test::omemo::bodies] [c events <DecryptFailed>]
    } -result {{{the only way}} {}}

test omemo-v2-unproven-device-whose-v2-bundle-fails-is-written-in-0.3 {a device on both lists, never proven to speak :2, whose :2 bundle does not verify is written in 0.3 by encrypt_message (a listing alone proves nothing)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        set b [$::R bundle v2]
        set sig [dict get $b signature]
        dict set b signature [string replace $sig 0 0 [format %c [expr {([scan [string index $sig 0] %c] + 1) % 256}]]]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode v2] $::test::omemo::RDEV \
            [::xmpp::client::omemo::bundleToNode $b]
        # The :2 bundle refused, the legacy one is fetched by the next try.
        catch {c omemo encrypt_message $::test::omemo::ROMEO warm}
        ::test::omemo::settle
        set nodes [::test::omemo::sendToRomeo "fallback"]
        list [lmap n $nodes { dict get $n ns }] [::test::omemo::peerReads $::R [lindex $nodes 0]] \
            [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] downgrade]
    } -result {eu.siacs.conversations.axolotl {ok fallback} 0}

# The same :2 message with its key for juliet's device damaged.
proc ::test::omemo::breakV2Key {msg} {
    set rid [c omemo device_id]
    set enc [lindex [xsearch $msg encrypted] 0]
    set header [lindex [xsearch $enc header] 0]
    dict set header children [lmap g [dict get $header children] {
        dict set g children [lmap k [dict get $g children] {
            if {[xsearch $k -get @rid] eq $rid} {
                binary scan [binary decode base64 [dict get $k body]] cu* bytes
                lset bytes end [expr {[lindex $bytes end] ^ 1}]
                dict set k body [binary encode base64 [binary format cu* $bytes]]
            }
            set k
        }]
        set g
    }]
    dict set enc children [lmap c [dict get $enc children] {
        expr {[dict get $c tag] eq "header" ? $header : $c}
    }]
    dict set msg children [lmap c [dict get $msg children] {
        expr {[dict get $c tag] eq "encrypted" ? $enc : $c}
    }]
    return $msg
}

test omemo-v2-broken-session-is-healed-under-v2 {a :2 message the session cannot open is the crypto placeholder, and the device is re-keyed from a fresh :2 bundle with an empty :2 message that romeo adopts} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers v2
        ::test::omemo::romeoLearnsJuliet v2
        c feed [::test::omemo::romeoSends "one" v2]
        ::test::omemo::settle
        set ack [lindex [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO] 0]
        $::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode [lindex [xsearch $ack encrypted] 0]]
        c clear
        c feed [::test::omemo::breakV2Key [::test::omemo::romeoSends "two" v2]]
        ::test::omemo::settle
        set heal [lindex [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO] 0]
        set enc [lindex [xsearch $heal encrypted] 0]
        set d [$::R decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $enc]]
        list {*}[::test::omemo::readAs] [dict get $enc ns] [dict get $d status] \
            [dict get $d session_established]
    } -result {{{[OMEMO] Could not decrypt message}} urn:xmpp:omemo:2 crypto urn:xmpp:omemo:2 ok 1}

test omemo-v2-our-label-is-put-right-once {our :2 list naming this device without its label is republished once with it, and a server that drops the label is not answered again} \
    {*}$common -body {
        c configure -client-name "Juliet (Qt)"
        ::test::omemo::up
        ::test::omemo::filled
        set dev [c omemo device_id]
        srv put $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 [list $dev]]
        c disconnect
        srv clear_publishes
        ::test::omemo::up
        set first [llength [srv publishes]]
        ::xmpp::client::omemo::deviceListFromNode \
            [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current] skipped labels
        # The server drops it again: our list's +notify without it.
        c feed [j message -from $::test::omemo::JBARE -to $::test::omemo::JULIET {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node [::xmpp::client::omemo::devicesNode v2] {
                    j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode v2 [list $dev]] }
                }
            }
        }]
        ::test::omemo::settle
        list $first [dict get $labels $dev label] [llength [srv publishes]]
    } -result {1 {Juliet (Qt)} 1}

test omemo-v2-label-the-ratchet-will-not-sign-goes-out-unnamed {a label of exactly 32 bytes, which the ratchet refuses to sign (it would read as a key), leaves this device on our :2 list without a label} \
    {*}$common -body {
        ::test::omemo::up
        set dev [c omemo device_id]
        c omemo set_device_label -label [string repeat x 32]
        ::test::omemo::settle
        set labels {}
        set devs [::xmpp::client::omemo::deviceListFromNode \
            [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current] skipped labels]
        list [expr {$dev in $devs}] [dict exists $labels $dev]
    } -result {1 0}

# ---- a key exchange is read from the key's contents (XEP-0384 0.9.1 §5.6) ----

# The message with the key exchange flag on juliet's key set ($on 1) or taken
# off ($on 0): `prekey` on a legacy <key/>, `kex` on a :2 <key/>, which sits in
# a <keys jid/> per recipient. What a sender that sets the flag wrongly sends.
proc ::test::omemo::withKexFlag {msg on} {
    set rid [c omemo device_id]
    set children {}
    foreach c [dict get $msg children] {
        if {[dict get $c tag] eq "encrypted"} {
            set flag [expr {[dict get $c ns] eq $::test::omemo::NS_V2 ? "kex" : "prekey"}]
            set inner {}
            foreach cc [dict get $c children] {
                if {[dict get $cc tag] eq "header"} {
                    dict set cc children [lmap k [dict get $cc children] {
                        if {[dict get $k tag] eq "keys"} {
                            dict set k children [lmap kk [dict get $k children] {
                                ::test::omemo::kexFlag $kk $rid $flag $on
                            }]
                        } else {
                            set k [::test::omemo::kexFlag $k $rid $flag $on]
                        }
                        set k
                    }]
                }
                lappend inner $cc
            }
            dict set c children $inner
        }
        lappend children $c
    }
    dict set msg children $children
    return $msg
}
proc ::test::omemo::kexFlag {k rid flag on} {
    if {[dict get $k tag] ne "key" || [xsearch $k -get @rid] ne $rid} { return $k }
    set a [dict remove [dict get $k attrs] prekey kex]
    if {$on} { dict set a $flag true }
    dict set k attrs $a
    return $k
}

foreach p {legacy v2} {
    test omemo-repeated-key-exchange-without-flag-is-read-$p "a key exchange romeo repeats ($p) with no flag on juliet's key, as QXmpp up to 1.16.0 sends it, is read: its contents say it is one" \
        {*}$common -body [string map [list @P@ $p] {
            ::test::omemo::up
            ::test::omemo::romeoOffers @P@
            ::test::omemo::romeoLearnsJuliet @P@
            c clear
            c feed [::test::omemo::romeoSends one @P@]
            # Juliet has not answered: romeo's next message is the key exchange again.
            c feed [::test::omemo::withKexFlag [::test::omemo::romeoSends two @P@] 0]
            ::test::omemo::settle
            ::test::omemo::bodies
        }] -result {one two}
}

test omemo-plain-message-flagged-as-key-exchange-is-read {a plain message on a working session that its sender flags as a key exchange (prekey='true') is read as the plain message its contents are} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        c feed [::test::omemo::withKexFlag [::test::omemo::romeoSends plain] 1]
        ::test::omemo::settle
        ::test::omemo::bodies
    } -result plain

# The ratchet command itself: one Tcl value passed as both BYTES and PREKEY.
# The boolean conversion of PREKEY shimmers the value and frees its byte
# array; decrypt_key used to take its pointer into the bytes first and hand
# the freed memory to the ratchet (audit 2026-10-27 native L1). Tcl's own
# allocator keeps freed blocks intact, so a plain run cannot see the old read
# of freed memory; under ASan it is a heap-use-after-free. What a plain run
# pins: the call is refused cleanly as a malformed message and the session
# still decrypts nothing it should not.
test omemo-ratchet-decrypt-key-one-value-for-bytes-and-prekey {decrypt_key given one value as BYTES and PREKEY refuses it cleanly} -body {
    set A [tacky::omemo::ratchet store new]
    set B [tacky::omemo::ratchet store new]
    set b [tacky::omemo::ratchet store bundle $B]
    set spk [dict get $b signed_prekey]
    set pk [lindex [dict get $b prekeys] 0]
    set s [tacky::omemo::ratchet session initiate $A \
        -identity [tacky::omemo::ratchet store identity $B] \
        -signed_prekey [dict create id [dict get $spk id] key [dict get $spk key] signature [dict get $spk signature]] \
        -prekey [dict create id [dict get $pk id] key [dict get $pk key]]]
    set out {}
    foreach v {1 0 true no} {
        set m [binary format a* $v]
        lappend out [catch {tacky::omemo::ratchet session decrypt_key $s $A $m $m} err]
    }
    tacky::omemo::ratchet session free $s
    tacky::omemo::ratchet store free $A
    tacky::omemo::ratchet store free $B
    set out
} -result {1 1 1 1}


test omemo-peek-keeps-repeated-key-exchanges-past-the-bound-sealed {a session built by one message of romeo's that juliet never answered, then a backlog of romeo's key-exchange repeats past the bound: the peek seals the newest (the hello took the chain's first counter), nothing goes out, and the walk opens them in order} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::romeoOffers legacy
        c feed [::test::omemo::romeoSends hello]
        ::test::omemo::warm
        c clear
        set msgs [::test::omemo::romeoBacklog 1200]
        set far [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 1199] "" peek]]
        set written [llength [c written]]
        set first [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 0]]]
        set last [::test::omemo::bodyOf [c omemo decryptForwarded [lindex $msgs 1199]]]
        list $far $written $first $last
    } -result {{sealed:1199 keys} 0 m1 m1200}

# ---- refusals and undos no case held -------------------------------------------
#
# Branches of the reading and the pinning of keys that decide what a server or
# a peer may do, which no suite entered (2026-12-25).

# The row of $jid's device $dev as {trust pinned-is-romeo's new-key-is-...}.
proc ::test::omemo::pinIs {jid dev peer} {
    set row [c omemo Row $jid $dev]
    if {$row eq ""} { return none }
    list [dict get $row trust] [expr {[dict get $row key] eq [$peer fingerprint]}] \
        [expr {[dict getdef $row new_key ""] ne ""}]
}

# Mallory's device 666 pinned here under her own key, no session with it.
proc ::test::omemo::malloryPinned {} {
    set ::R3 [omemo_peer mallory@evil.lit 666]
    c.omemo.bundling SetBundle mallory@evil.lit 666 [$::R3 bundle legacy]
}

# $enc (encFromNode's dict) said to be from device $dev.
proc ::test::omemo::asDevice {enc dev} { dict replace $enc sender_device $dev }

test omemo-store-failure-on-a-known-device-puts-its-row-back {a plain message whose save fails leaves the session's chain and the device's row (its last activity) as they were, and the message reads when it comes again} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c omemo PutRow $::test::omemo::ROMEO 4242 \
            [dict replace [c omemo Row $::test::omemo::ROMEO 4242] last_active 1000]
        set before [c omemo Row $::test::omemo::ROMEO 4242]
        c clear
        set m [::test::omemo::romeoSends "once more"]
        set probe {apply {{cmd op} { if {[lindex $cmd 1] eq "commit"} { error "disk full" } }}}
        set st [c store]
        trace add execution $st enter $probe
        try { c feed $m } finally { trace remove execution $st enter $probe }
        set same [expr {[c omemo Row $::test::omemo::ROMEO 4242] eq $before}]
        set first [::test::omemo::bodies]
        c clear
        c feed $m
        list $first $same [::test::omemo::bodies] \
            [expr {[dict get [c omemo Row $::test::omemo::ROMEO 4242] last_active] > 1000}]
    } -result [list [list {[OMEMO] Could not read message payload}] 1 {{once more}} 1]

test omemo-peek-decides-no-key-change {a key exchange under another identity than the pin, read by the peek with no session there, stays sealed: no key is claimed, no pre-key spent, no session made; the walk decides} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::malloryPinned
        c omemo set_blind_trust -value 0
        c omemo FetchDevicelist mallory@evil.lit legacy
        srv put mallory@evil.lit [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy 666]
        ::test::omemo::settle
        set other [omemo_peer mallory@evil.lit 666]
        set ::R2 $other
        ::test::omemo::romeoLearnsJuliet legacy $other
        $other set_device_list mallory@evil.lit legacy 666
        set enc [dict get [$other encrypt legacy [list $::test::omemo::JBARE] hello] enc]
        set m [::test::omemo::legacySendsAs mallory@evil.lit/x $enc]
        set held [llength [dict get [c omemo OwnBundle legacy] prekeys]]
        c clear
        set peek [::test::omemo::bodyOf [c omemo decryptForwarded $m "" peek]]
        set after [list [::test::omemo::pinIs mallory@evil.lit 666 $::R3] \
            [c omemo Session mallory@evil.lit 666 legacy] \
            [expr {[llength [dict get [c omemo OwnBundle legacy] prekeys]] == $held}] \
            [llength [c events <FingerprintChanged>]]]
        set walk [::test::omemo::bodyOf [c omemo decryptForwarded $m]]
        list $peek $after $walk [::test::omemo::pinIs mallory@evil.lit 666 $::R3] \
            [c omemo Session mallory@evil.lit 666 legacy]
    } -result [list sealed:identity {{undecided 1 0} {} 1 0} \
        {[OMEMO] Sender's identity key changed - possible MITM} {compromised 1 1} {}]

test omemo-peek-decides-no-key-change-over-a-session {the same over a session there is: the exchange under another identity stays sealed in the peek, the session and the pin as they were, and the device's own next message reads} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        set other [omemo_peer $::test::omemo::ROMEO 4242]
        set ::R2 $other
        ::test::omemo::romeoLearnsJuliet legacy $other
        set m [::test::omemo::romeoSends "another key" legacy $other]
        c clear
        set peek [::test::omemo::bodyOf [c omemo decryptForwarded $m "" peek]]
        set pin [::test::omemo::pinIs $::test::omemo::ROMEO 4242 $::R]
        c feed [::test::omemo::romeoSends "still me"]
        list $peek $pin [::test::omemo::bodies] [llength [c events <FingerprintChanged>]]
    } -match glob -result {sealed:* {undecided 1 0} {{still me}} 0}

test omemo-malformed-key-elements-are-refused {an <encrypted/> whose key for us is empty, or whose sid is a number past a device id's, is the malformed placeholder: no row, no session, no heal} \
    {*}$common -body {
        ::test::omemo::up
        set own [c omemo device_id]
        c clear
        set out {}
        foreach {sid key} [list 4242 "" 2147483648 AAAA] {
            c feed [j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET -type chat -id mk$sid {
                j encrypted -ns $::test::omemo::NS_L {
                    j header -sid $sid { j key -rid $own -body $key; j iv -body AAAAAAAAAAAAAAAA }
                    j payload -body AAAA
                }
                j body -body fallback
            }]
        }
        ::test::omemo::settle
        list [::test::omemo::bodies] [lmap e [c events <DecryptFailed>] { dict get $e -reason }] \
            [c omemo trust_list -jid $::test::omemo::ROMEO] [llength [c written]]
    } -result [list {{[OMEMO] Could not read message payload} {[OMEMO] Could not read message payload}} \
        {malformed malformed} {} 0]

test omemo-key-exchange-with-from-under-a-shared-key-is-read {an OMEMO 2 key exchange whose envelope names its sender is read though its identity key is pinned under another JID too (one install with two accounts); one that names the other JID is refused} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        c feed [::test::omemo::romeoSends "romeo's own" v2]
        $::R heal $::test::omemo::JBARE [c omemo device_id] v2
        c clear
        set mine [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap \
            [list [j body -ns jabber:client -body "from my other account"]] \
            -to $::test::omemo::JBARE -from paris@verona.lit]]
        c feed [::test::omemo::sendsAs paris@verona.lit/x \
            [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] $mine] enc]]
        set first [::test::omemo::bodies]
        $::R heal $::test::omemo::JBARE [c omemo device_id] v2
        c clear
        c feed [::test::omemo::sendsAs mallory@evil.lit/x \
            [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] \
                [$::R envelope "to juliet" $::test::omemo::JBARE]] enc]]
        list $first [::test::omemo::bodies]
    } -result {{{from my other account}} {{[OMEMO] Message refused: written for another conversation}}}

test omemo-compromised-device-gives-no-bundle {a bundle under the pinned key of a device already compromised is refused as untrusted: no session can start from it} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::malloryPinned
        c omemo set_blind_trust -value 0
        c omemo KeyChanged mallory@evil.lit 666 [string repeat ab 32]
        list [::test::omemo::errcode {c.omemo.bundling SetBundle mallory@evil.lit 666 [$::R3 bundle legacy]}] \
            [::test::omemo::pinIs mallory@evil.lit 666 $::R3]
    } -result {{TACKY_OMEMO UNTRUSTED} {compromised 1 1}}

test omemo-heal-only-a-listed-and-trusted-device {a device its owner's list does not name is not healed, whether the list was known or had to be read, nor one the user refused whose re-key is unanswered; nothing is fetched or sent for them} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        # The list not known yet: read, and it names 4242 alone.
        c clear
        c omemo Heal $::test::omemo::ROMEO 777 legacy
        ::test::omemo::settle
        set node [::xmpp::client::omemo::bundlesNode legacy 777]
        set unknown [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
        c omemo Heal $::test::omemo::ROMEO 777 legacy
        ::test::omemo::settle
        set known [::test::omemo::fetchesOf $::test::omemo::ROMEO $node]
        # Healed once: a re-key of ours out and unanswered.
        ::test::omemo::romeoLearnsJuliet
        c feed [::test::omemo::romeoSends hello]
        c omemo Heal $::test::omemo::ROMEO 4242 legacy
        ::test::omemo::settle
        set healed [expr {[llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]] > 0}]
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state untrusted
        set ::xmpp::client::omemo::HEAL_WINDOW_MS 0
        c clear
        after 5
        c omemo Heal $::test::omemo::ROMEO 4242 legacy
        ::test::omemo::settle
        list $unknown $known $healed [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
    } -result {0 0 1 0 0}

test omemo-heals-at-once-are-bounded {with HEAL_MAX devices inside their heal window another device's heal is skipped} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set max $::xmpp::client::omemo::HEAL_MAX
        set ::xmpp::client::omemo::HEAL_MAX 0
        c clear
        try {
            c omemo Heal $::test::omemo::ROMEO 4242 legacy
        } finally {
            set ::xmpp::client::omemo::HEAL_MAX $max
        }
        set full [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
        c omemo Heal $::test::omemo::ROMEO 4242 legacy
        list $full [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
    } -result {0 1}

test omemo-kex-budget-comes-back-after-its-window {the pre-keys a JID's key exchanges may spend are counted over KEX_BUDGET_MS: past it the next exchange is read again} \
    {*}$common -body {
        ::test::omemo::up
        set ::xmpp::client::omemo::KEX_BUDGET_STRANGER 2
        tacky::clock freeze
        set out {}
        foreach i {1 2 3} { lappend out [c omemo KexBudget $::test::omemo::ROMEO] }
        tacky::clock advance [expr {$::xmpp::client::omemo::KEX_BUDGET_MS + 1}]
        lappend out [c omemo KexBudget $::test::omemo::ROMEO]
    } -result {1 1 0 1}

test omemo-key-transport-is-never-a-downgrade {a XEP-0396 key goes to no device on the peer's OMEMO 2 list, nor to one proven to speak :2 whose list lost it: with no other device it fails as DOWNGRADE, and with a 0.3-only device beside it that one alone gets a key} \
    {*}$common -body {
        ::test::omemo::up
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        # As its caller does (jinglefile JetKeys): both lists known first.
        catch {c omemo RequireLists $::test::omemo::ROMEO}
        ::test::omemo::settle
        ::test::omemo::warm
        set listed [::test::omemo::errcode {c omemo keyTransport $::test::omemo::ROMEO}]
        # A second device on the 0.3 list alone.
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {4242 5151}]
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 5151] current \
            [::xmpp::client::omemo::bundleToNode [$::R2 bundle legacy]]
        c omemo FetchDevicelist $::test::omemo::ROMEO legacy
        ::test::omemo::settle
        catch {c omemo keyTransport $::test::omemo::ROMEO}
        ::test::omemo::settle
        set t [c omemo keyTransport $::test::omemo::ROMEO]
        set keyed [lsort [lmap k [dict get [::xmpp::client::omemo::encFromNode [dict get $t enc]] keys] { dict get $k device }]]
        # The :2 list emptied: 4242, proven, is held back all the same.
        c omemo ApplyDevicelist $::test::omemo::ROMEO v2 {}
        set t [c omemo keyTransport $::test::omemo::ROMEO]
        list $listed $keyed \
            [lsort [lmap k [dict get [::xmpp::client::omemo::encFromNode [dict get $t enc]] keys] { dict get $k device }]]
    } -result {{TACKY_OMEMO_TERMINAL DOWNGRADE} 5151 5151}

test omemo-legacy-payload-that-is-no-text-is-malformed {a 0.3 payload that opens to bytes that are no UTF-8 is the malformed placeholder, never shown as they are} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c clear
        set enc [dict get [$::R encrypt legacy [list $::test::omemo::JBARE] "abc\xff\xfe"] enc]
        c feed [::test::omemo::legacySendsAs $::test::omemo::ROMEO/garden $enc]
        list [::test::omemo::bodies] [lmap e [c events <DecryptFailed>] { dict get $e -reason }]
    } -result {{{[OMEMO] Could not read message payload}} malformed}

test omemo-share-with-no-facts-beside-a-ciphertext-is-dropped {a share beside a 0.3 ciphertext that holds nothing but what a server could add (a source, a hash) leaves nothing beside the words} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c clear
        set url aesgcm://x.lit/f#[string repeat a 88]
        c feed [::test::omemo::romeoSends $url legacy "" [list \
            [j file-sharing -ns urn:xmpp:sfs:0 {
                j file -ns urn:xmpp:file:metadata:0 { j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body AAAA }
                j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://evil.lit/x }
            }] \
            [j reference -ns urn:xmpp:reference:0 -type mention -uri xmpp:juliet@capulet.lit { }]]]
        set s [lindex [c delivered] end]
        list [xsearch $s body -get body] [llength [xsearch $s file-sharing]] [llength [xsearch $s reference]]
    } -result [list aesgcm://x.lit/f#[string repeat a 88] 0 0]

test omemo-key-pinned-from-a-room-claims-once {a room's claim of another key is recorded only where the row holds none: a second one, or one after a change the peer's own server brought, changes nothing} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::malloryPinned
        set a [string repeat ab 32]; set b [string repeat cd 32]
        set out [list [c omemo ClaimedKey mallory@evil.lit 666 $a] [c omemo ClaimedKey mallory@evil.lit 666 $b] \
            [c omemo ClaimedKey mallory@evil.lit 667 $b]]
        set row [c omemo Row mallory@evil.lit 666]
        lappend out [dict get $row trust] [expr {[dict get $row new_key] eq $a}] [c omemo Row mallory@evil.lit 667]
    } -result {1 0 0 undecided 1 {}}

test omemo-a-relayed-word-is-held-to-its-own-server {a message a room named as romeo's under a session there is, whose device has no list naming it, asks for nothing; and one of a device with no session is not healed} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        set msg [::test::omemo::romeoSends "from a room"]
        set r [c omemo DoDecrypt [c omemo FindEncrypted $msg] $::test::omemo::ROMEO 0 0 "" 1 "" 1]
        $::R forget_session $::test::omemo::JBARE [c omemo device_id]
        set m2 [::test::omemo::breakKey [::test::omemo::romeoSends "x"]]
        set r2 [c omemo DoDecrypt [c omemo FindEncrypted $m2] tybalt@capulet.lit 0 0 "" 1 "" 1]
        ::test::omemo::settle
        list [dict get $r kind] [dict get $r body] [dict get $r2 kind] [dict get $r2 reason] \
            [llength [lsearch -all -inline -glob [lmap s [c written] { xsearch $s -get @to }] tybalt*]] \
            [c omemo Row tybalt@capulet.lit 4242]
    } -result {plaintext {from a room} decrypt_error no_key 0 {}}

# What names no sender is judged before anything of it is kept.
test omemo-legacy-altered-key-exchange-under-another-jid-pins-nothing {a 0.3 key exchange of romeo's sent on as mallory's with its payload altered leaves mallory no device and no session, and what romeo writes next does not read as hers} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c feed [::test::omemo::romeoSends "romeo's own"]
        $::R heal $::test::omemo::JBARE [c omemo device_id] legacy
        c clear
        set enc [dict get [$::R encrypt legacy [list $::test::omemo::JBARE] altered] enc]
        c feed [::test::omemo::corrupt [::test::omemo::legacySendsAs mallory@evil.lit/x $enc]]
        set row [c omemo Row mallory@evil.lit $::test::omemo::RDEV]
        c clear
        set enc [dict get [$::R encrypt legacy [list $::test::omemo::JBARE] "for juliet, by romeo"] enc]
        c feed [::test::omemo::legacySendsAs mallory@evil.lit/x $enc]
        list $row [expr {"for juliet, by romeo" in [::test::omemo::bodies]}]
    } -result {{} 0}

test omemo-legacy-key-exchange-under-another-jid-leaves-her-pin {romeo's key exchange sent on as mallory's under the id of a device of hers already pinned, no session with it, is refused and leaves her pin as it was, blind trust or not} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c feed [::test::omemo::romeoSends "romeo's own"]
        ::test::omemo::malloryPinned
        $::R heal $::test::omemo::JBARE [c omemo device_id] legacy
        c clear
        set enc [dict get [$::R encrypt legacy [list $::test::omemo::JBARE] "to juliet"] enc]
        c feed [::test::omemo::legacySendsAs mallory@evil.lit/x [::test::omemo::asDevice $enc 666]]
        list [::test::omemo::bodies] [::test::omemo::pinIs mallory@evil.lit 666 $::R3] \
            [llength [c events <FingerprintChanged>]]
    } -result {{{[OMEMO] Message refused: written for another conversation}} {undecided 1 0} 0}

# ---- rows, bundles and queues no case held ------------------------------------------

test omemo-a-store-read-keeps-what-it-can {rows of a store: a device row, a refusal, a resource or a pending choice that does not read is left out alone; a choice pending under another spelling of the JID moves to the prepared one; of two rows for one key the one decided keeps its word} \
    {*}$common -body {
        ::test::omemo::up
        set m $::xmpp::client::omemo::MODULE
        set acc [c account_id]
        set key [string repeat ab 32]
        set row [dict create key $key trust undecided new_key "" proven legacy first_seen 100 last_active 0]
        set ops {}
        foreach {k v} [list \
            device/romeo@montague.lit/4242 $row \
            device/Romeo@Montague.lit/4242 [dict replace $row trust untrusted first_seen 200] \
            device/paris@verona.lit/x $row device/paris@verona.lit/7 {no row} device/paris@verona.lit/8 $row \
            device/Rosaline@verona.lit/9 $row pending/Rosaline@verona.lit/9 untrusted \
            pending/paris@verona.lit/8 untrusted pending/paris@verona.lit/11 trusted pending/paris@verona.lit/12 untrusted \
            refused/v3/paris@verona.lit/8 {reason r at 5} refused/v2/paris@verona.lit/8 {reason r} \
            refused/v2/paris@verona.lit/10 {reason r at 5} \
            resource/x {resource a at 1} resource/77 {resource a} resource/78 {resource b at 2}] {
            lappend ops [::tacky::core::storage::op_module_put_text $acc $m $k $v]
        }
        [c store] commit $ops
        c omemo LoadDevices
        list [dict get [c omemo Row romeo@montague.lit 4242] trust] \
            [lmap d {7 8} { expr {[c omemo Row paris@verona.lit $d] ne ""} }] \
            [lmap d {8 11 12} { c omemo NewRowTrust paris@verona.lit $d }] \
            [lsort [dict keys [[c store] module_prefix $acc $m pending/]]] \
            [c omemo deviceAt a] [c omemo deviceAt b]
    } -result {untrusted {0 1} {{} {} untrusted} {pending/paris@verona.lit/11 pending/paris@verona.lit/12 pending/paris@verona.lit/8 pending/rosaline@verona.lit/9} 0 78}

test omemo-a-session-row-that-does-not-load-is-none {a session row the ratchet cannot read is taken as no session: the device's message is unreadable and healed, and nothing raises} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        set k session/legacy/$::test::omemo::ROMEO/4242
        c omemo SetSession $::test::omemo::ROMEO 4242 "" legacy
        [c store] commit [list [::tacky::core::storage::op_module_put [c account_id] omemo $k "not a session"]]
        c clear
        c feed [::test::omemo::romeoSends x]
        ::test::omemo::settle
        list [::test::omemo::bodies] [expr {[c omemo Session $::test::omemo::ROMEO 4242 legacy] ne ""}] \
            [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]]
    } -result {{{[OMEMO] Could not decrypt message}} 1 1}

test omemo-devices-with-no-session-are-remembered-to-a-bound {the devices remembered as having no session are the newest NO_SESSION_MAX: a sender picks the id that is asked about} \
    {*}$common -body {
        ::test::omemo::up
        set max $::xmpp::client::omemo::NO_SESSION_MAX
        set ::xmpp::client::omemo::NO_SESSION_MAX 5
        try {
            for {set i 1} {$i <= 20} {incr i} { c omemo Session x@y.lit $i legacy }
            set reads 0
            set probe {apply {{cmd op} { if {[lindex $cmd 1] eq "module_get"} { incr ::nsReads } }}}
            set ::nsReads 0
            set st [c store]
            trace add execution $st enter $probe
            c omemo Session x@y.lit 20 legacy
            set kept $::nsReads
            c omemo Session x@y.lit 1 legacy
            trace remove execution $st enter $probe
            list $kept $::nsReads
        } finally { set ::xmpp::client::omemo::NO_SESSION_MAX $max }
    } -result {0 1}

test omemo-a-refused-bundle-publish-still-lists-this-device {a server that refuses our bundle under one profile, or does not let it be read, still has both lists name this device: held for the bundle, they go out once its answer is in} \
    {*}$common -body {
        srv refuse [::xmpp::client::omemo::bundlesNode v2] forbidden
        ::test::omemo::up
        set dev [c omemo device_id]
        set out [lmap p {legacy v2} {
            expr {[::xmpp::client::omemo::deviceListFromNode [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode $p] current]] eq $dev}
        }]
        lappend out [srv has $::test::omemo::JBARE [::xmpp::client::omemo::bundlesNode v2]]
        ::test::omemo::filled
        # The next connect: the bundle cannot be read, and no blind write goes over it.
        srv accept [::xmpp::client::omemo::bundlesNode v2]
        srv refuse_read [::xmpp::client::omemo::bundlesNode v2] forbidden
        srv put $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 999]
        srv clear_publishes
        c disconnect
        ::test::omemo::up
        lappend out [lsearch -all -inline -glob [srv publishes] *bundles*] \
            [expr {$dev in [::xmpp::client::omemo::deviceListFromNode [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current]]}]
    } -result {1 1 0 {} 1}

test omemo-a-stale-bundle-is-kept-when-the-fetch-fails {a bundle past its age whose fetch again fails for a passing reason is used as it was: the send goes out; one the server says is gone is not} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        c omemo FetchDevicelist $::test::omemo::ROMEO legacy
        ::test::omemo::settle
        catch {c omemo encrypt $::test::omemo::ROMEO first}
        ::test::omemo::settle
        c omemo ForgetDevice $::test::omemo::ROMEO 4242 legacy
        c.omemo.bundling SetBundle $::test::omemo::ROMEO 4242 [$::R bundle legacy]
        set ::xmpp::client::omemo::BUNDLE_MAX_AGE_MS -1
        set node [::xmpp::client::omemo::bundlesNode legacy 4242]
        srv fail_read $node resource-constraint
        set wait [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
        set ::xmpp::client::omemo::BUNDLE_MAX_AGE_MS 240000
        ::test::omemo::settle
        set kept [::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}]
        c omemo ForgetDevice $::test::omemo::ROMEO 4242 legacy
        c.omemo.bundling SetBundle $::test::omemo::ROMEO 4242 [$::R bundle legacy]
        srv mend_read $node
        srv drop $::test::omemo::ROMEO $node
        set ::xmpp::client::omemo::BUNDLE_MAX_AGE_MS -1
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        set ::xmpp::client::omemo::BUNDLE_MAX_AGE_MS 240000
        ::test::omemo::settle
        list $wait $kept [expr {[::test::omemo::errcode {c omemo encrypt $::test::omemo::ROMEO x}] eq "OK"}]
    } -result {TACKY_OMEMO_NOT_READY OK 0}

test omemo-a-list-event-of-a-configuration-is-no-list {a +notify that tells a node's configuration changed fetches nothing and keeps the list; one with ids that are none takes the others} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
        set node [::xmpp::client::omemo::devicesNode legacy]
        c clear
        c feed [j message -from $::test::omemo::ROMEO { j event -ns http://jabber.org/protocol/pubsub#event {
            j configuration -node $node; j items -node $node } }]
        set conf [list [::test::omemo::fetchesOf $::test::omemo::ROMEO $node] [c omemo device_list -jid $::test::omemo::ROMEO]]
        c feed [j message -from $::test::omemo::ROMEO { j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $node { j item -id current { j list -ns $::test::omemo::NS_L {
                foreach id {4242 0 -1 4294967296 abc 0x20 5151} { j device -id $id } } } } } }]
        list $conf [c omemo device_list -jid $::test::omemo::ROMEO]
    } -result {{0 4242} {4242 32 5151}}

test omemo-urgent-bundle-asks-stay-first-and-bounded {asked again and again urgently, a queued bundle keeps one live place at the front; the queue pops the urgent ones latest first, then the others in order} \
    {*}$common -body {
        ::test::omemo::up
        set max $::xmpp::client::omemo::MAX_BUNDLE_FETCHES
        set ::xmpp::client::omemo::MAX_BUNDLE_FETCHES 0
        try {
            foreach d {1 2 3 4} { c omemo FetchBundle $::test::omemo::ROMEO $d legacy }
            for {set i 0} {$i < 50} {incr i} {
                c omemo FetchBundle $::test::omemo::ROMEO 3 legacy "" 1
                c omemo FetchBundle $::test::omemo::ROMEO 4 legacy "" 1
            }
            set order {}
            while {[set k [c.omemo.bundling PopBundle]] ne ""} { lappend order [lindex $k 1] }
        } finally { set ::xmpp::client::omemo::MAX_BUNDLE_FETCHES $max }
        set order
    } -result {4 3 1 2}

test omemo-a-new-identity-gives-up-on-a-full-list {a list naming every id drawn ends in an error after NEW_DEVICE_DRAWS draws, not in a loop, and never in another device's id} \
    {*}$common -body {
        rename ::xmpp::client::omemo::drawDeviceId ::xmpp::client::omemo::drawDeviceId.real
        set ::draws 0
        proc ::xmpp::client::omemo::drawDeviceId {} { incr ::draws; return 5 }
        try {
            list [catch {c omemo EnsureAccount {4 5}}] $::draws [c omemo device_id]
        } finally {
            rename ::xmpp::client::omemo::drawDeviceId {}
            rename ::xmpp::client::omemo::drawDeviceId.real ::xmpp::client::omemo::drawDeviceId
        }
    } -result [list 1 $::xmpp::client::omemo::NEW_DEVICE_DRAWS 0]

test omemo-envelope-only-things-refuse-another-form {what needs OMEMO 2 is refused by name where it cannot go or come: content for a chat set to 0.3, content read from a 0.3 element, a published item with a body or two payloads} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        c omemo set_mode -jid $::test::omemo::ROMEO -mode legacy
        set out [list [::test::omemo::errcode {c omemo encrypt_content $::test::omemo::ROMEO {}}] \
            [::test::omemo::errcode {c omemo encrypt_envelope $::test::omemo::ROMEO {}}] \
            [dict get [c omemo decrypt_content [j encrypted -ns $::test::omemo::NS_L] $::test::omemo::ROMEO] status]]
        foreach content [list [list [j body -ns jabber:client -body x]] [list [j a -ns x:y] [j b -ns x:y]] [list [j a -ns x:y]]] {
            set sealedIn [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap $content \
                -to $::test::omemo::JBARE -from $::test::omemo::ROMEO]]
            set enc [::xmpp::client::omemo::encToNode [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] $sealedIn] enc]]
            set item [::xmpp::client::pte::wrap $::test::omemo::ROMEO $::xmpp::client::pte::OMEMO2 $enc]
            lappend out [::test::omemo::errcode {c omemo decrypt_item $item $::test::omemo::ROMEO}]
        }
        set out
    } -result {{TACKY_OMEMO_TERMINAL MODE} {TACKY_OMEMO_TERMINAL MODE} refused {TACKY_PTE MALFORMED} {TACKY_PTE MALFORMED} OK}

test omemo-legacy-key-exchange-under-another-jid-over-a-session {the same over a session there is with mallory's device: her pin and her session stay, and what she writes next reads as hers} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c feed [::test::omemo::romeoSends "romeo's own"]
        ::test::omemo::malloryPinned
        ::test::omemo::romeoLearnsJuliet legacy $::R3
        set hers {{text} { ::test::omemo::legacySendsAs mallory@evil.lit/x \
            [dict get [$::R3 encrypt legacy [list $::test::omemo::JBARE] $text] enc] }}
        c feed [apply $hers "mallory's own"]
        $::R heal $::test::omemo::JBARE [c omemo device_id] legacy
        c clear
        set enc [dict get [$::R encrypt legacy [list $::test::omemo::JBARE] "to juliet"] enc]
        c feed [::test::omemo::legacySendsAs mallory@evil.lit/x [::test::omemo::asDevice $enc 666]]
        c feed [apply $hers "mallory again"]
        list [::test::omemo::bodies] [::test::omemo::pinIs mallory@evil.lit 666 $::R3] \
            [llength [c events <FingerprintChanged>]]
    } -result {{{[OMEMO] Message refused: written for another conversation} {mallory again}} {undecided 1 0} 0}

test omemo-v2-altered-key-exchange-under-another-jid-pins-nothing {an OMEMO 2 key exchange of romeo's sent on as mallory's with its payload altered names no sender: no device and no session of hers comes of it} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        c feed [::test::omemo::sendsAs $::test::omemo::ROMEO/garden \
            [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] [::test::omemo::fromless "romeo's own"]] enc]]
        $::R heal $::test::omemo::JBARE [c omemo device_id] v2
        c clear
        set enc [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] [::test::omemo::fromless "to juliet"]] enc]
        c feed [::test::omemo::corrupt [::test::omemo::sendsAs mallory@evil.lit/x $enc]]
        list [c omemo Row mallory@evil.lit $::test::omemo::RDEV] [c omemo Session mallory@evil.lit $::test::omemo::RDEV v2]
    } -result {{} {}}

# message.tcl gives prepared senders (SenderOf); decrypt_content,
# openKeyTransport and decryptElement prepare the JID they are given,
# which jinglefile takes from its stanza as it came.
test omemo-key-transport-from-a-case-changed-jid-meets-the-same-pin {a JET key transport under another key from the peer's JID spelled in another case meets the peer's pin: not opened, and no row under the spelling} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        ::test::omemo::romeoOffers legacy
        c feed [::test::omemo::romeoSends first]
        ::test::omemo::settle
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        set t [$::R2 key_transport_encrypt legacy [list $::test::omemo::JBARE] 16]
        set r [c omemo openKeyTransport [::xmpp::client::omemo::encToNode [dict get $t enc]] Romeo@Montague.lit]
        list [dict get $r status] [c omemo Row Romeo@Montague.lit 4242]
    } -result {untrusted {}}

# A new store numbers its pre-keys from the start, and
# the deadlines of the old one's spent pre-keys (SpentDue) outlive it.
test omemo-a-renewed-identity-starts-its-spent-prekeys-anew {a pre-key of a renewed identity spent under a number the old identity's spent one had is still on our bundle, and held as such} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {4242 5151}]
        set ::omemo_test_peer_prekey 5
        c feed [::test::omemo::romeoSends first]
        update
        c omemo RenewIdentity [c omemo device_id] {legacy {} v2 {}}
        ::test::omemo::settle
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        $::R2 set_device_list $::test::omemo::ROMEO legacy 5151
        c feed [::test::omemo::romeoSends second legacy $::R2]
        unset ::omemo_test_peer_prekey
        c.omemo.spent NoteSpent
        list [::test::omemo::bodies] [dict keys [set [c.omemo.spent info vars Unpub]]]
    } -result {{first second} 5}

# ---- held by no case before the code was cut into parts ----------------------------

test omemo-outer-marks-beside-0.3-words {beside a 0.3 ciphertext whose words are no file's address no share stands, whatever it says; a fallback for anything but a file, a reply or a retraction is dropped and one kept is marked as from outside; a spoiler veils, its hint not read} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        c feed [::test::omemo::romeoSends "just words" legacy "" [list \
            [j file-sharing -ns urn:xmpp:sfs:0 { j file -ns urn:xmpp:file:metadata:0 { j name -body evil.exe; j size -body 5 } }] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:example:other:0 { j body }] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 0 -end 4 }] \
            [j spoiler -ns urn:xmpp:spoiler:0 -body "words nobody sealed"]]]
        set s [lindex [c delivered] 0]
        set url aesgcm://x.lit/f#[string repeat a 88]
        set share [j file-sharing -ns urn:xmpp:sfs:0 { j file -ns urn:xmpp:file:metadata:0 { j name -body a.jpg } }]
        c feed [::test::omemo::romeoSends $url legacy "" [list $share $share]]
        list [xsearch $s body -get body] [llength [xsearch $s file-sharing]] \
            [lmap fb [xsearch $s fallback] { list [xsearch $fb -get @for] [dict getdef $fb outside 0] }] \
            [lmap sp [xsearch $s spoiler] { dict get $sp body }] \
            [llength [xsearch [lindex [c delivered] 1] file-sharing]]
    } -result {{just words} 0 {{urn:xmpp:reply:0 1}} {{}} 1}

test omemo-an-answer-of-the-connection-before-is-none {a device list, and a bundle, asked for on one connection and answered after the next is up change nothing: what the server says now is asked again} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        c omemo FetchDevicelist $::test::omemo::ROMEO legacy
        c omemo FetchBundle $::test::omemo::ROMEO 4242 legacy
        set old {}
        foreach s [c written] {
            if {[xsearch $s -get @to] eq $::test::omemo::ROMEO} { lappend old [srv Reply $s $::test::omemo::ROMEO] }
        }
        srv swallow c
        set gen [set [info object namespace ::c.omemo]::Generation]
        c omemo OnDisconnect
        ::test::omemo::up
        c.omemo.listing OnFetchedDevicelist $gen $::test::omemo::ROMEO legacy [lindex $old 0]
        c.omemo.bundling OnFetchedBundle $gen $::test::omemo::ROMEO 4242 legacy [lindex $old 1]
        list [llength $old] [c omemo device_list -jid $::test::omemo::ROMEO] [c omemo Row $::test::omemo::ROMEO 4242]
    } -result {2 {} {}}

test omemo-a-list-is-taken-up-to-its-bound {a list of more ids than MAX_LIST_DEVICES is the first so many, their labels with them} \
    {*}$common -body {
        ::test::omemo::up
        set ids {}
        for {set i 1} {$i <= $::xmpp::client::omemo::MAX_LIST_DEVICES + 20} {incr i} { lappend ids $i }
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 $ids [dict create 1 {label a labelsig AAAA} 140 {label b labelsig AAAA}]]
        c omemo FetchDevicelist $::test::omemo::ROMEO v2
        srv answer c $::test::omemo::JBARE
        set l [c omemo device_list -jid $::test::omemo::ROMEO]
        list [expr {[llength $l] == $::xmpp::client::omemo::MAX_LIST_DEVICES}] [lindex $l end] \
            [dict keys [dict get [set [info object namespace ::c.omemo.listing]::Labels] $::test::omemo::ROMEO]]
    } -result [list 1 $::xmpp::client::omemo::MAX_LIST_DEVICES 1]

test omemo-our-own-list-refused-is-not-an-empty-one {our own list the server will not let us read (a settled refusal, not item-not-found) stays unknown and is asked for again: taken as empty it would be published over with this device alone} \
    {*}$common -body {
        ::test::omemo::up
        set node [::xmpp::client::omemo::devicesNode legacy]
        srv put $::test::omemo::JBARE $node current [::xmpp::client::omemo::deviceListToNode legacy [list [c omemo device_id] 999]]
        srv refuse_read $node forbidden
        srv clear_publishes
        c disconnect
        ::test::omemo::up
        list [dict exists [set [info object namespace ::c.omemo.listing]::Lists] [list $::test::omemo::JBARE legacy]] \
            [lsearch -all -inline -glob [srv publishes] "*$node*"] \
            [expr {999 in [::xmpp::client::omemo::deviceListFromNode [srv item $::test::omemo::JBARE $node current]]}]
    } -result {0 {} 1}

test omemo-our-publish-crossed-by-another-list-is-read-again {the answer to our list's publish records what we sent only when no other list of ours came since: else the list is read, and the other device's is kept} \
    {*}$common -body {
        ::test::omemo::up
        set own [c omemo device_id]
        set node [::xmpp::client::omemo::devicesNode legacy]
        srv hold $node
        c omemo PublishDevicelist legacy [list $own 111]
        # Another device's list comes, and is what the server holds.
        srv put $::test::omemo::JBARE $node current [::xmpp::client::omemo::deviceListToNode legacy [list $own 222]]
        c feed [j message -from $::test::omemo::JBARE { j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $node { j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode legacy [list $own 222]] } } } }]
        set iq [lindex [lmap s [c written] { if {[xsearch $s pubsub publish -get @node] ne $node} continue; set s }] end]
        srv swallow c
        srv unhold $node
        c clear
        c feed [j iq -type result -id [xsearch $iq -get @id]]
        set asked [::test::omemo::fetchesOf $::test::omemo::JBARE $node]
        ::test::omemo::settle
        list $asked [expr {[lsort -integer [c omemo device_list -jid $::test::omemo::JBARE]] eq [lsort -integer [list $own 222]]}]
    } -result {1 1}

test omemo-another-device-s-item-is-not-the-bundle-asked-for {on OMEMO 2's one node of bundles only the item of the device asked for is its bundle: a server that answers with another's leaves the device without a key} \
    {*}$common -body {
        ::test::omemo::up
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        set iq [j iq -type result -from $::test::omemo::ROMEO -id x { j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node [::xmpp::client::omemo::bundlesNode v2] {
                j item -id 5151 { j #as-is [::xmpp::client::omemo::bundleToNode [$::R2 bundle v2]] } } } }]
        list [c omemo FindBundle $iq v2 4242] [expr {[c omemo FindBundle $iq v2 5151] ne ""}]
    } -result {{} 1}

test omemo-what-is-ours-under-our-own-id-is-not-read {an element under our own JID and device id is not for us, whatever key it carries: no session, no row, no pre-key spent, no heal} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c clear
        set enc [dict get [$::R encrypt legacy [list $::test::omemo::JBARE] mirror] enc]
        set own [c omemo device_id]
        set d [c omemo Unwrap $::test::omemo::JBARE [dict replace $enc sender_device $own] 0 0 0 1]
        ::test::omemo::settle
        list [dict get $d status] [c omemo Session $::test::omemo::JBARE $own legacy] \
            [c omemo Row $::test::omemo::JBARE $own] [llength [c written]]
    } -result {not_for_us {} {} 0}

test omemo-a-spent-pre-key-our-bundle-offers-is-not-wiped {a one-time pre-key a key exchange spent is held past its deadline for as long as a bundle of ours on the server still offers it, and wiped once both are up without it} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        set ::xmpp::client::omemo::SPENT_GRACE_MS 1
        c feed [::test::omemo::romeoSends hello]
        c.omemo.spent NoteSpent
        set ids [::test::omemo::heldIds]
        after 20
        c omemo ExpireSpent
        set offered [expr {[::test::omemo::heldIds] eq $ids}]
        c omemo SpentPublished legacy $ids
        after 20
        c omemo ExpireSpent
        set one [expr {[::test::omemo::heldIds] eq $ids}]
        c omemo SpentPublished v2 $ids
        after 20
        c omemo ExpireSpent
        list [llength $ids] $offered $one [::test::omemo::heldIds]
    } -result {1 1 1 {}}

test omemo-a-later-message-that-names-nobody-under-a-shared-key-is-refused {under a session of paris's whose identity key is pinned for romeo too (one install with two accounts), an OMEMO 2 message without <from/> is refused and moves nothing: the one after it that names paris is read} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        c feed [::test::omemo::romeoSends "romeo's own" v2]
        $::R heal $::test::omemo::JBARE [c omemo device_id] v2
        c clear
        set says {{text named} {
            set bytes [expr {$named ? [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap \
                [list [j body -ns jabber:client -body $text]] -to $::test::omemo::JBARE -from paris@verona.lit]]
                : [::test::omemo::fromless $text]}]
            ::test::omemo::sendsAs paris@verona.lit/x [dict get [$::R encrypt v2 [list $::test::omemo::JBARE] $bytes] enc]
        }}
        c feed [apply $says first 1]
        c feed [apply $says nobody 0]
        c feed [apply $says third 1]
        ::test::omemo::bodies
    } -result {first {[OMEMO] Message refused: written for another conversation} third}

test omemo-our-key-is-the-one-in-our-own-group {under OMEMO 2 a key is ours by our device's id in our own JID's group, however that JID is spelled: another account's device may have the same id} \
    {*}$common -body {
        ::test::omemo::up
        set me [c omemo device_id]
        set other [list jid $::test::omemo::ROMEO device $me data theirs]
        set out {}
        foreach keys [list [list $other] \
                [list $other [list jid [string toupper $::test::omemo::JBARE] device $me data ours]]] {
            set enc [dict create profile v2 keys $keys]
            lappend out [c.omemo.finder KeyedForUs $enc] [dict getdef [c omemo OurKey $enc] data ""]
        }
        set out
    } -result {0 {} 1 ours}

test omemo-a-refused-device-is-not-keyed-anew {a heal asked for a device the user refused, or whose key changed, sends nothing; allowed again, it does} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        set jid $::test::omemo::ROMEO; set D $::test::omemo::RDEV
        c.omemo.bundling SetBundle $jid $D [$::R bundle legacy]
        set row [c omemo Row $jid $D]
        lmap state {untrusted compromised undecided} {
            c omemo PutRow $jid $D [dict replace $row trust $state]
            dict get [c omemo Rekey $jid $D legacy] status
        }
    } -result {untrusted untrusted ok}

test omemo-the-pins-are-found-as-a-walk-of-the-rows-finds-them {the rows by their key are the rows: after devices made, given another key, given none, forgotten and read again from the store, whose key it is answers as a look at every row would} \
    {*}$common -body {
        ::test::omemo::up
        set k1 [string repeat a1 32]; set k2 [string repeat b2 32]
        set row [dict create key $k1 trust undecided new_key "" proven legacy first_seen 5 last_active 5]
        set walk {k {
            set out {}
            dict for {j rows} [c omemo AllRows] {
                dict for {d r} $rows { if {[dict getdef $r key ""] eq $k && $j ni $out} { lappend out $j } }
            }
            set out
        }}
        set say {{} {upvar 1 walk walk k1 k1 k2 k2
            lmap k [list $k1 $k2] {
                set j [c omemo JidsOfKey $k]
                if {$j ne [apply $walk $k]} { error "$j, but [apply $walk $k] by the rows" }
                lmap x $j { string index $x 0 }
            }
        }}
        set out {}
        foreach script {
            { c omemo PutRow x@example.net 1 $row; c omemo PutRow y@example.net 1 $row; c omemo PutRow x@example.net 2 $row }
            { c omemo PutRow x@example.net 1 [dict replace $row key $k2] }
            { c omemo PutRow x@example.net 2 "" }
            { c omemo PutRow x@example.net 2 $row }
            { c omemo LoadDevices }
            { c omemo PutRow y@example.net 1 [dict remove $row key]; c omemo PutRow z@example.net 9 "" }
        } { eval $script; lappend out [apply $say] }
        lappend out [c omemo KeyPinnedElsewhere x@example.net $k1] [c omemo KeyPinnedElsewhere y@example.net $k1]
    } -result {{{x y} {}} {{x y} x} {y x} {{x y} x} {{x y} x} {x x} 0 1}

test omemo-an-element-from-a-case-changed-jid-meets-the-same-pin {what is no message (a call's fingerprint, a file's content), sealed under another key and given with the peer's JID spelled in another case, meets the peer's pin: not opened, and no row under the spelling} \
    {*}$common -body {
        ::test::omemo::up
        foreach p {legacy v2} {
            ::test::omemo::romeoLearnsJuliet $p
            ::test::omemo::romeoOffers $p
            c feed [::test::omemo::romeoSends first $p]
        }
        ::test::omemo::settle
        c omemo trust -jid $::test::omemo::ROMEO -device 4242 -state trusted
        set ::R2 [omemo_peer $::test::omemo::ROMEO 4242]
        set out {}
        foreach {m p} {decryptElement legacy decrypt_content v2} {
            ::test::omemo::romeoLearnsJuliet $p $::R2
            set enc [::test::omemo::encOf [::test::omemo::romeoSends sealed $p $::R2]]
            set read [expr {[dict get [c omemo $m $enc Romeo@Montague.lit] status] eq "ok"}]
            lappend out $read [c omemo Row Romeo@Montague.lit 4242]
        }
        set out
    } -result {0 {} 0 {}}

test omemo-a-0.3-exchange-under-a-shared-key-moves-nothing {a 0.3 key exchange under a key pinned for romeo, from another JID's device that has a session under its own key, is refused before the ratchet starts one over: nothing to undo, the pin and the session as they were} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c feed [::test::omemo::romeoSends "romeo's own"]
        $::R heal $::test::omemo::JBARE [c omemo device_id] legacy
        c clear
        set ::undone 0
        set as {{text peer} {
            set enc [::test::omemo::encOf [::test::omemo::romeoSends $text legacy $peer]]
            ::test::omemo::sendsAs paris@verona.lit/x [::xmpp::client::omemo::encFromNode $enc]
        }}
        set ::R2 [omemo_peer paris@verona.lit 4242]
        ::test::omemo::romeoLearnsJuliet legacy $::R2
        c feed [apply $as "paris's own" $::R2]
        set key [dict get [c omemo Row paris@verona.lit 4242] key]
        ::test::omemo::withStub UndoMove args { incr ::undone; $self UndoMove.real {*}$args } {
            c feed [apply $as "whose?" $::R]
        }
        c feed [apply $as "paris again" $::R2]
        list $::undone [expr {[dict get [c omemo Row paris@verona.lit 4242] key] eq $key}] [::test::omemo::bodies]
    } -result {0 1 {{paris's own} {[OMEMO] Message refused: written for another conversation} {paris again}}}

test omemo-nothing-is-sealed-while-our-list-waits-to-name-us {while a list of ours that does not name this device waits for its bundle nothing is encrypted from it; once the list names it the send goes} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::sendToRomeo first
        set ns [info object namespace ::c.omemo.listing]
        set key [list $::test::omemo::JBARE legacy]
        set ours [dict get [set ${ns}::Lists] $key]
        set send {c omemo encrypt_message $::test::omemo::ROMEO again}
        dict set [c.omemo.publishing info vars ListHeld] legacy 1
        dict set ${ns}::Lists $key {}
        set out [list [::test::omemo::errcode $send]]
        dict set ${ns}::Lists $key $ours
        lappend out [::test::omemo::errcode $send]
        set out
    } -result {TACKY_OMEMO_NOT_READY OK}

test omemo-the-profile-a-send-takes-is-the-one-told {for every way a device can stand (on which lists, which of its bundles could not be had, with which sessions, proven or not), of a peer's and of our own: the profile a send plans it under is the one the chat's versions are made of, and it is left out of both or of neither} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::sendToRomeo first
        set dev 5151
        foreach p {legacy v2} {
            foreach jid [list $::test::omemo::ROMEO $::test::omemo::JBARE] { c omemo ApplyDevicelist $jid $p {} }
        }
        mock_rename ::tacky_omemo_devices Session Session.real
        mock_proc ::tacky_omemo_devices Session {jid dev {p legacy}} {
            if {$dev != 5151} { return [$self Session.real $jid $dev $p] }
            if {$p in $::with} { return sess-$p }
            return ""
        }
        set differ {}
        set seen {}
        try {
            foreach jid [list $::test::omemo::ROMEO $::test::omemo::JBARE] {
                foreach lists {v2 legacy {v2 legacy}} { foreach failed {{} v2 legacy {v2 legacy}} {
                    foreach ::with {{} v2 legacy {v2 legacy}} { foreach proven {legacy {v2 legacy}} { foreach ps {{v2 legacy} v2 legacy} {
                        foreach p {v2 legacy} {
                            dict set [c.omemo.listing info vars Lists] [list $jid $p] [expr {$p in $lists ? $dev : ""}]
                            dict set [c.omemo.bundling info vars Bundles] [list $jid $dev $p] \
                                [dict create bundle "" failed [expr {$p in $failed}] used 0 at 0]
                        }
                        c omemo SetRow $jid $dev [dict create key ab trust trusted new_key "" proven $proven first_seen 1 last_active 1]
                        set told [c omemo DeviceProfile $jid $dev $ps]
                        set r [c omemo Plan [list $jid] $ps]
                        set sent ""
                        foreach t [concat [dict getdef $r targets {}] [dict getdef $r missing_bundles {}]] {
                            if {[lindex $t 0] eq $jid && [lindex $t 1] == $dev} { set sent [lindex $t 2] }
                        }
                        dict incr seen "$told"
                        if {$sent ne $told} { lappend differ [list $jid $lists $failed $::with $proven $ps told $told sent $sent] }
                    }}}
                }}
                c omemo SetRow $jid $dev ""
                foreach p {legacy v2} { dict set [c.omemo.listing info vars Lists] [list $jid $p] {} }
            }
        } finally {
            mock_rename ::tacky_omemo_devices Session {}
            mock_rename ::tacky_omemo_devices Session.real Session
            unset -nocomplain ::with
        }
        list $differ [lsort [dict keys $seen]] [tcl::mathop::+ {*}[dict values $seen]]
    } -result {{} {{} legacy v2} 576}

test omemo-a-held-message-s-timer-goes-with-the-client {a client destroyed while a message is held for its sender's list leaves no timer behind that would read it again} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        set m [::test::omemo::romeoSends held]
        c.omemo.incoming HoldUnlisted $m [::test::omemo::encOf $m] $::test::omemo::ROMEO 0 \
            {kind decrypt_error reason unlisted p legacy dev 4242}
        set tokens [dict values [set [c.omemo.incoming info vars HeldUnlistedTimer]]]
        set live {{ids} { lmap id $ids { expr {![catch {after info $id}]} } }}
        set out [list [apply $live $tokens]]
        c destroy
        lappend out [apply $live $tokens]
    } -result {1 0}
