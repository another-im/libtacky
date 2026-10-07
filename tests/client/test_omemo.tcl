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

package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness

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
# ::R2) is torn down here too, which is why no test carries its own -cleanup:
# tcltest keeps only the last -cleanup given, and a per-test one would replace
# this, not add to it.
proc ::test::omemo::cleanup {} {
    foreach v {::R ::J2 ::R2} {
        if {[info exists $v]} { catch {[set $v] destroy} }
    }
    catch {c2 destroy}
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::R ::J2 ::R2 ::got
    set ::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS 10000
    set ::xmpp::client::omemo::NEW_DEVICE_RETRY_MS 5000
    set ::xmpp::client::omemo::LIST_RETRY_MS 5000
    set ::xmpp::client::omemo::HEAL_WINDOW_MS 60000
    set ::xmpp::client::omemo::PROVISIONAL_MAX 8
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
    # A profile not spoken (:2) has no bundle of hers on the server, and
    # romeo writes to it with no session at all (omemo_test_peer).
    if {$p ni $::xmpp::client::omemo::PROFILES} return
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
    set r [$acct encrypt $p [list $JBARE] [encoding convertto utf-8 $text]]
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
            prekeys [expr {[llength [xsearch [srv item $::test::omemo::JBARE \
                [::xmpp::client::omemo::bundlesNode legacy $d] current] prekeys preKeyPublic]] == 100}]
    } -result {before 0 nonzero 1 width 1 fp 1 identity 1 prekeys 1}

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
        srv clear_publishes
        c disconnect
        ::test::omemo::up
        srv publishes
    } -result {}

test omemo-stale-bundle-is-republished {a bundle on the server that differs from ours is replaced} \
    {*}$common -body {
        ::test::omemo::up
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
             [catch {c omemo SetBundle stranger@example.com 7 $back}]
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

test omemo-notify-features-registered {caps advertises +notify for both device list nodes, the legacy one alone while :2 is off} \
    {*}$common -body {
        lsort [c features]
    } -result eu.siacs.conversations.axolotl.devicelist+notify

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

test omemo-encrypt-includes-own-other-devices {our other devices are recipients too} \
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
        # The sender's own key (its session with itself) rides beside them.
        set rids [lsort -integer [xsearch $node header key -gather @rid]]
        set mine [expr {$dev in $rids}]
        set rids [lsearch -all -inline -not -integer $rids $dev]
        list $rids [dict get $d status] self $mine
    } -result {{999 4242} ok self 1}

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
            if {[xsearch $s pubsub items -get @node] eq [::xmpp::client::omemo::devicesNode legacy]
                    && [xsearch $s -get @type] eq "get"} {
                incr fetches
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
                expr {[lindex $pub 1] eq [::xmpp::client::omemo::bundlesNode legacy $dev] ? "bundle" : "list"}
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
            decrypted [dict get $s decrypted] fp [expr {[dict get $s sender_fp] eq [$::R fingerprint]}] \
            sid [xsearch $s stanza-id -get @id] eme [dict get $eme attrs namespace] \
            bodies [llength [xsearch $s body]] from [xsearch $s -get @from] \
            session [dict keys $rows] \
            trustlist [llength [c events <TrustList>]] \
            row [dict get [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0] trust]
    } -result {n 1 body {hi juliet} decrypted 1 fp 1 sid sid-1 eme eu.siacs.conversations.axolotl bodies 1 from romeo@montague.lit/garden session session/legacy/romeo@montague.lit/4242 trustlist 1 row undecided}

test omemo-inbound-consumed-prekey-republishes {a key exchange consumes a pre-key, and the bundle is republished once (the :2 one too, while :2 is on)} \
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
    } -result {1 0}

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

test omemo-eme-archived-openpgp-is-a-notice {an archived OpenPGP message is the same notice, its stanza-id kept} \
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
    } -result {{[OpenPGP for XMPP] This message is encrypted with OpenPGP for XMPP, which this client cannot read.} unreadable:urn:xmpp:openpgp:0 s1 0 0 1}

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

test omemo-inbound-bad-sid-dropped {a header without a numeric sid is claimed and dropped} \
    {*}$common -body {
        ::test::omemo::up
        set bad [j message -from $::test::omemo::ROMEO -type chat {
            j encrypted -ns $::test::omemo::NS_L { j header -sid abc { j key -rid 1 -body AAAA } }
        }]
        list [c omemo OnMessage $bad] [llength [c delivered]]
    } -result {1 0}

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

test omemo-mam-decrypts-forwarded {decryptForwarded yields a plaintext stanza that keeps stanza-id} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        set plain [c omemo decryptForwarded [::test::omemo::romeoSends "from the archive"]]
        list [xsearch $plain body -get body] [dict get $plain decrypted] [xsearch $plain stanza-id -get @id] \
            [expr {[dict get $plain sender_fp] eq [$::R fingerprint]}]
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

# A new account's first walk (tacky_message FirstWalkLive): its archive was
# written before this device had keys, so what this device cannot read is
# no row at all -- "" from decryptForwarded -- and wants no repair.
proc ::test::omemo::notForUs {body} {
    j message -from $::test::omemo::ROMEO/garden -to $::test::omemo::JULIET -type chat {
        j encrypted -ns $::test::omemo::NS_L {
            j header -sid 4242 { j key -rid 31337 -body AAAA; j iv -body AAAAAAAAAAAAAAAA }
            j payload -body AAAA
        }
        j body -body $body
    }
}

test omemo-first-walk-drops-what-is-not-for-us \
    {an archived message for other devices: no placeholder in a first walk, the placeholder otherwise} \
    {*}$common -body {
        ::test::omemo::up
        set skipped [c omemo decryptForwarded [::test::omemo::notForUs x] 1000000 1]
        set shown [c omemo decryptForwarded [::test::omemo::notForUs x] 1000000 0]
        list [expr {$skipped eq ""}] \
             [expr {[xsearch $shown body -get body] eq [dict get $::xmpp::client::omemo::DECRYPT_FAILED not_for_us]}]
    } -result {1 1}

test omemo-first-walk-reads-what-it-can {a first walk still reads a message that is ours} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        set plain [c omemo decryptForwarded [::test::omemo::romeoSends "from the archive"] 1000000 1]
        list [xsearch $plain body -get body] [dict get $plain decrypted]
    } -result {{from the archive} 1}

test omemo-first-walk-no-heal {a broken archived message in a first walk is dropped and never healed} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::acknowledged
        c clear
        set r [c omemo decryptForwarded [::test::omemo::breakKey [::test::omemo::romeoSends a]] 1000000 1]
        ::test::omemo::settle
        c emit mam <QueryEnd> -id q1
        ::test::omemo::settle
        list [expr {$r eq ""}] [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242]]
    } -result {1 0}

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

test omemo-heartbeat-after-53-unanswered {juliet sends romeo's device an empty message after 53 of his without a reply} \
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
# logged in -- has no key yet, and trusting it was refused until a message
# had gone both ways (the user: "after new device logged in, manual trust of
# new OMEMO identity was not working"). Now the bundle is fetched there and
# then, and the choice applied when it lands.
test omemo-trust-before-the-key-arrives {trusting a listed device whose key is not in yet fetches it and applies the trust} \
    {*}$common -body {
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omemo::RDEV]]
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set before [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        ::test::omemo::romeoOffers legacy
        c clear
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state trusted
        ::test::omemo::settle
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list [dict get $before fingerprint] [dict get $row trust] [dict get $row verified] \
            [expr {[dict get $row fingerprint] ne ""}] \
            [lmap e [c events <TrustChanged>] { dict get $e -state }]
    } -result {{} trusted 1 1 trusted}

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

# A device listed before its bundle is there -- a device that has only just
# logged in -- has no key yet, and trusting it was refused until a message
# had gone both ways (the user: "after new device logged in, manual trust of
# new OMEMO identity was not working"). Now the bundle is fetched there and
# then, and the choice applied when it lands.
test omemo-trust-before-the-key-arrives {trusting a listed device whose key is not in yet fetches it and applies the trust} \
    {*}$common -body {
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omemo::RDEV]]
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set before [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        ::test::omemo::romeoOffers legacy
        c clear
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state trusted
        ::test::omemo::settle
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list [dict get $before fingerprint] [dict get $row trust] [dict get $row verified] \
            [expr {[dict get $row fingerprint] ne ""}] \
            [lmap e [c events <TrustChanged>] { dict get $e -state }]
    } -result {{} trusted 1 1 trusted}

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

# A device listed before its bundle is there -- a device that has only just
# logged in -- has no key yet, and trusting it was refused until a message
# had gone both ways (the user: "after new device logged in, manual trust of
# new OMEMO identity was not working"). Now the bundle is fetched there and
# then, and the choice applied when it lands.
test omemo-trust-before-the-key-arrives {trusting a listed device whose key is not in yet fetches it and applies the trust} \
    {*}$common -body {
        ::test::omemo::up
        srv put $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omemo::RDEV]]
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set before [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        ::test::omemo::romeoOffers legacy
        c clear
        c omemo trust -jid $::test::omemo::ROMEO -device $::test::omemo::RDEV -state trusted
        ::test::omemo::settle
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list [dict get $before fingerprint] [dict get $row trust] [dict get $row verified] \
            [expr {[dict get $row fingerprint] ne ""}] \
            [lmap e [c events <TrustChanged>] { dict get $e -state }]
    } -result {{} trusted 1 1 trusted}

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
    } -result {TACKY_OMEMO_TERMINAL encrypted}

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
               untrusted_send TACKY_OMEMO_TERMINAL bundle_fetches 0 trusted_rids 1}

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
    } -result {1 0 0 TACKY_OMEMO_TERMINAL encrypted 0}

test omemo-identity-change-is-compromised-and-sticky {a changed identity key flips the device to compromised until accepted} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set oldFp [$::R fingerprint]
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
        c omemo FetchBundle $::test::omemo::ROMEO 4242 legacy [list apply {args {}}]
        ::test::omemo::settle
        set node [c omemo encrypt $::test::omemo::ROMEO "new key"]
        $::R2 set_device_list $::test::omemo::ROMEO legacy {4242}
        set d [$::R2 decrypt $::test::omemo::JBARE [::xmpp::client::omemo::encFromNode $node]]
        list [dict get $row trust] [expr {[dict get $row fingerprint] eq $oldFp}] \
             [expr {[dict get $row new_fingerprint] eq [$::R2 fingerprint]}] \
             $fpEvents $states $refused $blocked $after [dict get $d status]
    } \
    -result {compromised 1 1 1 {compromised undecided} {OMEMO TRUST_TRANSITION} TACKY_OMEMO_TERMINAL undecided ok}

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

test omemo-accept-identity-pins-the-key-shown {accept_identity with the fingerprint the user was shown is refused when the device has claimed another key since, changing nothing, and pins the key shown otherwise (written in any case, with spaces)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::warm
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

test omemo-key-exchange-from-an-unlisted-device-is-not-read {a key exchange from a device the sender's known list does not name is not read: the placeholder and a <DecryptFailed>, no row and no session for it, and the list asked for again} \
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
    } -result {{{[OMEMO] Message from a device the sender does not list}} unlisted 4242 {} 1}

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

test omemo-provisional-devices-are-bounded {while a sender's list is unknown no more than PROVISIONAL_MAX of its devices are made known by key exchanges; the next is not read} \
    {*}$common -body {
        set ::xmpp::client::omemo::PROVISIONAL_MAX 1
        ::test::omemo::up
        srv mute [::xmpp::client::omemo::devicesNode legacy]
        ::test::omemo::learnsJulietWithPrekey $::R 0
        set ::R2 [omemo_peer $::test::omemo::ROMEO 5151]
        ::test::omemo::learnsJulietWithPrekey $::R2 1
        $::R2 set_device_list $::test::omemo::ROMEO legacy {5151}
        c feed [::test::omemo::romeoSends one]
        c feed [::test::omemo::romeoSends two legacy $::R2]
        ::test::omemo::settle
        list [::test::omemo::bodies] [::test::omemo::romeoDevices]
    } -result {{one {[OMEMO] Message from a device the sender does not list}} 4242}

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
        c feed $msg
        ::test::omemo::settle
        list [::test::omemo::bodies] \
            [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::bundlesNode legacy 5151]] \
            [dict keys [set [c omemo info vars HealAt]]]
    } -result {{{[OMEMO] Could not decrypt message}} 0 {}}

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
        dict keys [set [c omemo info vars HealAt]]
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
        dict set [c omemo info vars HealAt] [list $::test::omemo::ROMEO 4242 legacy] \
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
    } -result {{1 0 unknown default} {0 0 no peer_unsupported} 0 {{romeo@montague.lit 0}} peer_unsupported}

test omemo-default-on-for-a-peer-with-a-device {a peer that announces an OMEMO device is on by default, and nothing is emitted for a default that did not change} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        c clear
        c omemo prepare_chat -jid $::test::omemo::ROMEO
        ::test::omemo::settle
        list [::test::omemo::state] [llength [c events <Enabled>]] \
            [lmap e [c events <ChatState>] { dict get $e -state peer_supports }]
    } -result {{1 0 yes default} 0 yes}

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
# OMEMO 2 is not spoken: a peer's :2 list or bundle, verified or not, is
# neither fetched nor taken for anything, and a send goes out under 0.3.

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
# on the path put beside an authentic ciphertext must not reach it -- it did
# (reviews/2026-09-23/tcl-tacky.md H1) -- while the routing children still do.
# The legacy profile keeps an outer <replace/> and <reply/>, having nowhere
# else for them; see LEGACY_OUTSIDE in omemo.tcl.

proc ::test::omemo::childTags {s} {
    lsort [lmap ch [dict get $s children] { dict get $ch tag }]
}


test omemo-outer-content-dropped {OOB, SIMS, BOB, reactions and retractions beside the ciphertext are dropped under both profiles (legacy alone while :2 is off); the legacy profile keeps the share, without its sources, and a reply's fallback, which reply.tcl takes only as a quote (test_message_reply.tcl), so this one, over the sender's own words, cuts nothing; :2 keeps neither} \
    {*}$common -body {
        ::test::omemo::up
        set out {}
        foreach p $::xmpp::client::omemo::PROFILES {
            ::test::omemo::settle
            ::test::omemo::romeoLearnsJuliet $p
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
    } -result {legacy {authentic text} {body encryption fallback file-sharing stanza-id} 0}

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


test omemo-legacy-outer-pointers-kept {under legacy an outer <replace/> and <reply/> are kept: the profile has no other place for them} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet
        c clear
        c feed [::test::omemo::romeoSends "fixed text" legacy "" [list \
            [j replace -ns urn:xmpp:message-correct:0 -id earlier] \
            [j reply -ns urn:xmpp:reply:0 -id earlier -to $::test::omemo::JBARE]]]
        set s [lindex [c delivered] 0]
        list [xsearch $s body -get body] [xsearch $s replace -get @id] [xsearch $s reply -get @id]
    } -result {{fixed text} earlier earlier}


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


# The legacy profile's share (reviews/2026-09-28/tacky.md M1): the XEP-0447
# metadata and a direct file's <p2p/> stand beside the ciphertext, the share
# stripped of its <sources/> (the file is the body's, which the ratchet
# covered -- never one a server wrote beside it); the share's whole-body
# fallback is kept, a reply's span over the text is not.
test omemo-outer-legacy-share-kept-without-its-source {beside a legacy ciphertext a share and a <p2p/> stand, the share without its sources; the sfs fallback is kept, and since 2026-10-05 a reply's too (read only as a quote, reply.tcl)} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        c feed [::test::omemo::romeoSends "aesgcm://dl.example/GET/v.ogg#00" legacy "" [list \
            [j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
                j file -ns urn:xmpp:file:metadata:0 {
                    j name -body v.ogg
                    j length -body 2300
                }
                j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://attacker.example/x.png }
            }] \
            [j p2p -ns urn:tacky:p2p:0 -sid ft-1 -to $::test::omemo::JULIET] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 0 -end 9 }]]]
        set s [lindex [c delivered] 0]
        set fs [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]
        list [::test::omemo::childTags $s] [llength [xsearch $fs sources]] \
             [xsearch $fs file length -get body] [xsearch $fs -get @disposition] \
             [xsearch $s p2p -ns urn:tacky:p2p:0 -get @sid] \
             [lmap fb [xsearch $s fallback -ns urn:xmpp:fallback:0] {xsearch $fb -get @for}]
    } -result {{body encryption fallback fallback file-sharing p2p stanza-id} 0 2300 inline ft-1 {urn:xmpp:sfs:0 urn:xmpp:reply:0}}

set legacy_sims_url "aesgcm://dl.example/GET/v.ogg#[string repeat 0a 12][string repeat 1b 32]"

# An uploaded share's metadata beside a legacy ciphertext is SIMS
# (message.tcl LegacySimsNode): kept, and stripped of any <sources/> a server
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

# ---- which <encrypted/> is read (reports/OMEMO_issues.md §6) ------------------
#
# A dual-stack sender puts a legacy and a :2 element in one message. The 0.3
# one is read, the profile spoken here; a :2 one alone reads as not keyed for
# this device. Two of one namespace are refused, and the element chosen is
# the only one tried.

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

test omemo-rx-neither-keyed-is-not-for-us-under-v2 {with our key in neither element the message is one placeholder, reported under :2 (under legacy while :2 is off)} \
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
        eu.siacs.conversations.axolotl not_for_us]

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
# Run $body with the module's method $method replaced by a proc taking
# $params after snit's own four (type selfns win self) and running $script,
# the real method reachable as ::tacky_omemo::Snit_method$method.real; the
# real one is back afterwards whatever the body did.
proc ::test::omemo::withStub {method params script body} {
    set m ::tacky_omemo::Snit_method$method
    rename $m $m.real
    proc $m [list type selfns win self {*}$params] $script
    try {
        uplevel 1 $body
    } finally {
        rename $m {}
        rename $m.real $m
    }
}

# Run $body with every result Unwrap gives (what an <encrypted/> meant,
# from the ratchet) amended by the key/value pairs in $amend.
proc ::test::omemo::withDecryptSaying {amend body} {
    uplevel 1 [list ::test::omemo::withStub Unwrap args [string map [list @AMEND@ [list $amend]] {
        set d [::tacky_omemo::Snit_methodUnwrap.real $type $selfns $win $self {*}$args]
        foreach {k v} @AMEND@ { dict set d $k $v }
        return $d
    }] $body]
}

# ---- the outside of a heal or a heartbeat (reports/OMEMO_issues.md §8) --------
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


# ---- answering a key exchange (reports/OMEMO_issues.md §8) --------------------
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

# ---- OMEMO 0.3 alone ---------------------------------------------------------------
#
# The user's ruling of 2026-10-01: OMEMO 0.3 alone, both ways. Nothing under
# urn:xmpp:omemo:2 is published, fetched or subscribed to; a 1:1 message is
# one 0.3 element; a :2 element that comes in is never unwrapped, and alone
# it reads as a message not encrypted for this device; and a device once
# proven to speak :2 (a proof kept with its row, from an earlier version) is
# written and read in 0.3 like any other.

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
# rows, as an earlier version of this client would have left it; his 0.3
# keys are on the server.
proc ::test::omemo::romeoProvenV2 {} {
    variable ROMEO; variable RDEV
    romeoOffers legacy
    c omemo SetBundle $ROMEO $RDEV [$::R bundle legacy]
    c omemo PutRow $ROMEO $RDEV [dict replace [c omemo Row $ROMEO $RDEV] proven {v2 legacy}]
}

test omemo-legacy-only-no-v2-on-the-wire {with :2 off a connect and a send to a peer on both stacks publish, fetch and send nothing under urn:xmpp:omemo:2} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        catch {c omemo encrypt_message $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set nodes [c omemo encrypt_message $::test::omemo::ROMEO "only 0.3"]
        set dev [c omemo device_id]
        set published [lsort [lmap pub [srv publishes] { lindex $pub 1 }]]
        list [::test::omemo::v2Traffic] \
             [expr {$published eq [lsort [list [::xmpp::client::omemo::devicesNode legacy] \
                [::xmpp::client::omemo::bundlesNode legacy $dev]]]}] \
             [lsort [c features]] [lmap n $nodes { dict get $n ns }]
    } -result {{} 1 eu.siacs.conversations.axolotl.devicelist+notify eu.siacs.conversations.axolotl}

test omemo-legacy-only-one-element-for-a-peer-on-both-stacks {with :2 off a peer on both stacks gets one 0.3 element, which it reads} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        catch {c omemo encrypt_message $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set nodes [c omemo encrypt_message $::test::omemo::ROMEO "hello in 0.3"]
        set d [$::R decrypt $::test::omemo::JBARE \
            [::xmpp::client::omemo::encFromNode [lindex $nodes 0]]]
        list [llength $nodes] [dict get [lindex $nodes 0] ns] [dict get $d status] \
             [encoding convertfrom utf-8 [dict get $d plaintext]] \
             [::test::omemo::fetchesOf $::test::omemo::ROMEO [::xmpp::client::omemo::devicesNode v2]]
    } -result {1 eu.siacs.conversations.axolotl ok {hello in 0.3} 0}

test omemo-legacy-only-peer-on-v2-alone-is-terminal {with :2 off a peer whose devices are on the :2 list alone has no device to send to} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers v2
        set first [::test::omemo::errcode {c omemo encrypt_message $::test::omemo::ROMEO x}]
        ::test::omemo::settle
        list $first [::test::omemo::errcode {c omemo encrypt_message $::test::omemo::ROMEO x}] \
             [::test::omemo::v2Traffic]
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_TERMINAL {}}

test omemo-legacy-only-retire-leaves-the-legacy-list {with :2 off retireDevice republishes the legacy list without this device and leaves the :2 one alone} \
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
             [expr {[::xmpp::client::omemo::deviceListFromNode \
                [srv item $::test::omemo::JBARE [::xmpp::client::omemo::devicesNode v2] current]] eq [list $dev 777]}] \
             [llength [srv publishes]]
    } -result {777 1 1}

test omemo-legacy-only-device-label-publishes-nothing {with :2 off a device label is kept in the settings and no list is published for it} \
    {*}$common -body {
        ::test::omemo::up
        srv clear_publishes
        c clear
        c omemo set_device_label -acc $::test::omemo::JBARE -label "laptop"
        ::test::omemo::settle
        list [c setting get -key omemo.device_label] [srv publishes] [::test::omemo::v2Traffic]
    } -result {laptop {} {}}

test omemo-legacy-only-v2-message-is-not-decrypted {with :2 off a message carrying a :2 element alone, keyed for this device, never reaches the library and reads as not encrypted for this device} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        set msg [::test::omemo::romeoSends "for :2 readers" v2]
        c clear
        set ::got 0
        ::test::omemo::withStub Unwrap args {
            incr ::got
            ::tacky_omemo::Snit_methodUnwrap.real $type $selfns $win $self {*}$args
        } {
            c feed $msg
            set mam [c omemo decryptForwarded $msg]
        }
        ::test::omemo::settle
        list {*}[::test::omemo::readAs] [xsearch $mam body -get body] $::got \
            [c omemo Devices $::test::omemo::ROMEO] \
            [llength [::test::omemo::emptyMessagesTo $::test::omemo::ROMEO]] \
            [::test::omemo::v2Traffic]
    } -result {{{[OMEMO] Message not encrypted for this device}} urn:xmpp:omemo:2 not_for_us {[OMEMO] Message not encrypted for this device} 0 {} 0 {}}

test omemo-legacy-only-v2-element-of-a-call-is-not-opened {with :2 off decryptElement and openKeyTransport answer a :2 element as one with no key for this device (a decrypt_error, a not_for_us key transport), and the peer gets no row} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        set enc [::test::omemo::encOf [::test::omemo::romeoSends "fingerprint" v2]]
        set r [$::R key_transport_encrypt v2 [list $::test::omemo::JBARE] 16]
        set kt [::xmpp::client::omemo::encToNode [dict get $r enc]]
        list [dict get [c omemo decryptElement $enc $::test::omemo::ROMEO] status] \
             [dict get [c omemo openKeyTransport $kt $::test::omemo::ROMEO] status] \
             [c omemo Devices $::test::omemo::ROMEO]
    } -result {decrypt_error not_for_us {}}

test omemo-legacy-only-double-envelope-is-read-through-legacy {with :2 off a peer's double envelope is read through its 0.3 element, even with our key in the :2 one} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet legacy
        set l [::test::omemo::encOf [::test::omemo::romeoSends "both" legacy]]
        ::test::omemo::romeoLearnsJuliet v2
        set v [::test::omemo::encOf [::test::omemo::romeoSends "both" v2]]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list $v $l]]
        ::test::omemo::readAs
    } -result {both eu.siacs.conversations.axolotl {}}

test omemo-legacy-only-v2-key-alone-is-not-for-us {with :2 off a double envelope keyed for this device in its :2 element alone reads as not for this device, under 0.3} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoLearnsJuliet v2
        ::test::omemo::romeoKeysOtherDevice legacy
        set l [::test::omemo::encOf [::test::omemo::romeoSends "both" legacy]]
        set v [::test::omemo::encOf [::test::omemo::romeoSends "both" v2]]
        c clear
        c feed [::test::omemo::romeoSendsEnvelopes [list $l $v]]
        ::test::omemo::readAs
    } -result {{{[OMEMO] Message not encrypted for this device}} eu.siacs.conversations.axolotl not_for_us}

test omemo-legacy-only-stored-v2-proof-does-not-block-a-send {with :2 off a device proven to speak :2 in the stored rows is sent 0.3, key transports included, and its row reads 0.3 with no downgrade} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoProvenV2
        catch {c omemo encrypt_message $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set nodes [c omemo encrypt_message $::test::omemo::ROMEO "still reachable"]
        set d [$::R decrypt $::test::omemo::JBARE \
            [::xmpp::client::omemo::encFromNode [lindex $nodes 0]]]
        set kt [c omemo keyTransport $::test::omemo::ROMEO]
        set row [lindex [c omemo trust_list -jid $::test::omemo::ROMEO] 0]
        list [lmap n $nodes { dict get $n ns }] [encoding convertfrom utf-8 [dict get $d plaintext]] \
             [dict get [dict get $kt enc] ns] [dict get $row profiles] [dict get $row downgrade]
    } -result {eu.siacs.conversations.axolotl {still reachable} eu.siacs.conversations.axolotl legacy 0}

test omemo-legacy-only-stored-v2-proof-does-not-refuse-a-message {with :2 off a 0.3 message from a device proven to speak :2 in the stored rows is read} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoProvenV2
        ::test::omemo::romeoLearnsJuliet legacy
        c clear
        c feed [::test::omemo::romeoSends "the only way"]
        list [::test::omemo::bodies] [c events <DecryptFailed>]
    } -result {{{the only way}} {}}
