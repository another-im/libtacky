# The new-device prompt at a cold start against a real server (anotherim-js,
# 2026-11-07: "the key verification request that is already verified on
# other devices - still being shown (and then closed itself) after cold
# startup of other client"). Account A has two devices, each a store on
# disk so it outlives its process as a phone does: A1 and A2, each having
# verified the other. A's contact B has a device both of A's know, with
# blind trust off on both, so it waits for the user on each. A1 verifies
# B's device while A2 is away; A1's decision reaches A2 through the
# account's sync store, its verified tier (https://ns.another.im/sync/0#verified;
# https://ns.another.im/omemo-trust/0 until 1.3.10). A2 starts again
# and, as the app does, pulls the waiting devices (omemo pull -event
# <NewDevice>) as soon as its account says connected: B's device must not
# be told, since the start's own read of the tier decides it.
#
# A and B are trustpa and trustpb, accounts no other suite signs in to.
#
# The second case (interop C42): A1 verifies B's device, then moves it to
# blind trust (the app's "Accepted"), then verifies it again; A2, started
# after each step, must show each: verified, trusted but not verified,
# verified. Its accounts are trustda and trustdb.
#
# The third: A1 trusts B's device blind (the prompt's "Trust blind"), never
# having verified it; A2, started after, shows it trusted but not verified
# and does not ask about it. Its accounts are trustba and trustbb.
#
# Then the store's verified tier itself: a decision on A1 reaching A2 as
# A1's entry (trustva, trustvb); an own device nobody decided about
# pushing nothing A2 takes (trustua, trustub); and the move of a list A1
# put on the old node the 1.3.10 way into A2's store (trustma, trustmb).
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::omemo_trust_start_int {

    variable HOST example.local
    variable A trustpa@example.local
    variable B trustpb@example.local
    variable TIMEOUT 30000

    proc device {dir} {
        server_tacky -transient 0 -config-dir $dir \
            -data-dir [file join $dir data] -cache-dir [file join $dir cache]
    }

    # The process gone, its devices left on their lists (no retire).
    proc cleanup {} {
        catch {tacky destroy}
    }

    proc pause {ms} {
        after $ms [list set [namespace current]::tick 1]
        vwait [namespace current]::tick
    }

    # Poll $script until it answers something other than $old.
    proc until {script {old ""} {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            set v [uplevel 1 $script]
            if {$v ne $old} { return $v }
            pause 200
        }
        error "never changed from \"$old\": $script"
    }

    proc up {acc user pass} {
        variable HOST
        variable TIMEOUT
        if {$acc ni [tacky account list]} {
            tacky account add -acc $acc -password $pass -domain $HOST -username $user
        }
        set seen [expect_events [list [list conn <State> -acc $acc -state connected]]]
        tacky account enable -acc $acc
        wait_expected $seen $TIMEOUT
        until {wait_call tacky omemo device_id -acc $acc} 0
    }

    # $acc's devices of $jid fetched (lists and bundles, our own included).
    proc prepare {acc jid} {
        set ::test::omemo_trust_start_int::prep 0
        [tacky client $acc] omemo prepare_chat -jid $jid -command \
            {apply {args { set ::test::omemo_trust_start_int::prep 1 }}}
        wait_var ::test::omemo_trust_start_int::prep 30000
    }

    # $jid's device $dev as $acc's trust_list has it: {trust verified}.
    proc row {acc jid dev} {
        foreach r [wait_call tacky omemo trust_list -acc $acc -jid $jid] {
            if {[dict get $r device] == $dev} {
                return [list [dict get $r trust] [dict get $r verified]]
            }
        }
        return ""
    }

    # Once $jid's device $dev has its key in at $acc: its fingerprint.
    # $jid's device list is fetched again every 2 s while $dev is not on
    # it: the fetch of `prepare` may have come before $dev published its
    # list (`up` waits only for the device id), and a contact who is not in
    # the roster sends no +notify of the list.
    proc untilRow {acc jid dev} {
        set deadline [expr {[clock milliseconds] + 30000}]
        set again [expr {[clock milliseconds] + 2000}]
        while {[clock milliseconds] < $deadline} {
            foreach r [wait_call tacky omemo trust_list -acc $acc -jid $jid] {
                if {[dict get $r device] == $dev && [dict get $r fingerprint] ne ""} {
                    return [dict get $r fingerprint]
                }
            }
            if {[clock milliseconds] >= $again} {
                prepare $acc $jid
                set again [expr {[clock milliseconds] + 2000}]
            }
            pause 200
        }
        error "$jid's device $dev never came in at $acc"
    }

    # $acc verifies its own other device $dev and waits until the pass that
    # seals its synced items again for $dev is done (pte_seal's
    # reseal_covered names $dev). What $acc put up before it trusted $dev
    # (its sync store's buckets and head, with blind trust off) is sealed
    # without $dev; $dev cannot open it and holds its own changes to those
    # items back for two minutes (sync-0.md section 4), so $acc must not
    # leave before the pass, which starts 0.5 to 5 s after the trust
    # (RESEAL_JITTER_MS).
    proc trustOwn {acc dev} {
        [tacky client $acc] omemo SetTrust -jid $acc -device $dev -state trusted
        until { expr {$dev in [[tacky client $acc] pte_seal Covered]} } 0
    }

    # $ms, for the trust messages, and until all $acc put into its synced
    # store is on the server: a slow server refuses the first write (another
    # device's came between), and what is not up is not there for A2.
    # No longer than 20 s: what another device sealed without $acc's holds a
    # write back for two minutes, and a case may be about that.
    proc gone_up {acc ms} {
        pause $ms
        catch {until { expr {[[[tacky client $acc] sync tier verified] ready] && [[tacky client $acc] sync quiet]} } 0 20000}
    }

    test omemo-trust-start-int-decided-elsewhere-not-asked \
        {a device verified on our other device while this one was away is not told as <NewDevice> by the pull at this device's start, and is trusted here by that start; one still undecided everywhere is told} \
        -constraints {withServer} \
        -setup {
            set ::test::omemo_trust_start_int::D1 [file tempdir tacky-tstart-1]
            set ::test::omemo_trust_start_int::D2 [file tempdir tacky-tstart-2]
        } -cleanup {
            ::test::omemo_trust_start_int::cleanup
            catch {file delete -force $::test::omemo_trust_start_int::D1 $::test::omemo_trust_start_int::D2}
        } -body {
            variable A
            variable B
            variable D1
            variable D2
            # A1 and B: B's device known to A1, undecided (blind trust off).
            device $D1
            set devA1 [up $A trustpa trustpapass]
            set devB [up $B trustpb trustpbpass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            gone_up $A 2000
            cleanup

            # A2: verifies A1, and knows B's device and a second one, B2,
            # both undecided.
            device $D2
            set devA2 [up $A trustpa trustpapass]
            set devB2 [up $B trustpb trustpbpass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            untilRow $A $B $devB2
            untilRow $A $A $devA1
            trustOwn $A $devA1
            set beforeA2 [row $A $B $devB]
            gone_up $A 3000
            cleanup

            # A1: verifies A2, then B's device; the decision goes up sealed
            # to A2.
            device $D1
            up $A trustpa trustpapass
            prepare $A $B
            untilRow $A $A $devA2
            trustOwn $A $devA2
            tacky omemo trust -acc $A -jid $B -device $devB -state trusted
            set onA1 [row $A $B $devB]
            gone_up $A 4000
            cleanup

            # A2 cold: the pull at connected, as the app's.
            device $D2
            set ::test::omemo_trust_start_int::log {}
            set t0 [clock milliseconds]
            tacky listen omemo <NewDevice> -acc $A [list apply {{t0 ev} {
                lappend ::test::omemo_trust_start_int::log [list [expr {[clock milliseconds] - $t0}] \
                    NewDevice [dict get $ev -jid] [dict get $ev -device]]
            }} $t0]
            tacky listen omemo <TrustList> -acc $A [list apply {{t0 ev} {
                set decided {}
                foreach r [dict get $ev -trustList] {
                    if {[dict get $r trust] ne "undecided"} { lappend decided [dict get $r device] }
                }
                lappend ::test::omemo_trust_start_int::log [list [expr {[clock milliseconds] - $t0}] \
                    TrustList [dict get $ev -jid] $decided]
            }} $t0]
            tacky listen conn <State> -acc $A -state connected [list apply {{t0 ev} {
                lappend ::test::omemo_trust_start_int::log [list [expr {[clock milliseconds] - $t0}] connected]
                tacky omemo pull -acc [dict get $ev -acc] -event <NewDevice>
            }} $t0]
            set savedLog [jlog cget -logproc]
            set savedLevel [jlog cget -defaultlevel]
            jlog configure -defaultlevel debug -logproc [list apply {{t0 r} {
                set text [dict get $r -text]
                if {[string match "*another device of ours*" $text] || [string match "pte_seal*" $text] || [string match "*Ready*" $text]} {
                    lappend ::test::omemo_trust_start_int::log [list [expr {[clock milliseconds] - $t0}] log $text]
                }
            }} $t0]
            tacky account enable -acc $A
            pause 10000
            jlog configure -logproc $savedLog -defaultlevel $savedLevel
            set log $::test::omemo_trust_start_int::log
            puts "omemo-trust-start log (A2=$devA2 A1=$devA1 B=$devB B2=$devB2): [join $log "\n  "]"
            set asked {}
            foreach e $log {
                if {[lindex $e 1] eq "NewDevice" && [lindex $e 2] eq $B} {
                    lappend asked [expr {[lindex $e 3] == $devB ? "B" : [lindex $e 3] == $devB2 ? "B2" : "?"}]
                }
            }
            list $beforeA2 $onA1 $asked [row $A $B $devB] [row $A $B $devB2]
        } -result {{undecided 0} {trusted 1} B2 {trusted 1} {undecided 0}}

    # Once $jid's device $dev at $acc is $want ({trust verified}).
    proc untilIs {acc jid dev want} {
        set deadline [expr {[clock milliseconds] + 30000}]
        while {[clock milliseconds] < $deadline} {
            set v [row $acc $jid $dev]
            if {$v eq $want} { return $v }
            pause 200
        }
        return [row $acc $jid $dev]
    }

    # $A's device in $D1 decides about $B's device ($args to omemo trust), then goes; A2
    # comes up and reads it: what A2's row shows once it is $want, or
    # after 30 s.
    proc step {A B D1 D2 dev want args} {
        set user [lindex [split $A @] 0]
        device $D1
        up $A $user ${user}pass
        tacky omemo trust -acc $A -jid $B -device $dev {*}$args
        set here [row $A $B $dev]
        gone_up $A 3000
        cleanup
        device $D2
        up $A $user ${user}pass
        set there [untilIs $A $B $dev $want]
        cleanup
        list $here $there
    }

    test omemo-trust-start-int-verification-taken-back-and-again \
        {a device verified on A1, then trusted blind there, then verified again: A2 shows each step, verified, trusted but not verified, verified (Verified, Accepted, Verified used to leave A2 verified throughout and send nothing at the third step)} \
        -constraints {withServer} \
        -setup {
            set ::test::omemo_trust_start_int::D1 [file tempdir tacky-tback-1]
            set ::test::omemo_trust_start_int::D2 [file tempdir tacky-tback-2]
        } -cleanup {
            ::test::omemo_trust_start_int::cleanup
            catch {file delete -force $::test::omemo_trust_start_int::D1 $::test::omemo_trust_start_int::D2}
        } -body {
            variable D1
            variable D2
            set A trustda@example.local
            set B trustdb@example.local
            # A1 and B: B's device known to A1.
            device $D1
            set devA1 [up $A trustda trustdapass]
            set devB [up $B trustdb trustdbpass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            gone_up $A 2000
            cleanup
            # A2: knows B's device and A1, verifies A1.
            device $D2
            set devA2 [up $A trustda trustdapass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            untilRow $A $A $devA1
            trustOwn $A $devA1
            gone_up $A 2000
            cleanup
            # A1 verifies A2, so A2's lists are read there too.
            device $D1
            up $A trustda trustdapass
            prepare $A $B
            untilRow $A $A $devA2
            trustOwn $A $devA2
            gone_up $A 2000
            cleanup
            set out {}
            lappend out [step $A $B $D1 $D2 $devB {trusted 1} -state trusted]
            lappend out [step $A $B $D1 $D2 $devB {trusted 0} -state trusted -blind 1]
            lappend out [step $A $B $D1 $D2 $devB {trusted 1} -state trusted]
            set out
        } -result {{{trusted 1} {trusted 1}} {{trusted 0} {trusted 0}} {{trusted 1} {trusted 1}}}

    test omemo-trust-start-int-blind-trust-elsewhere \
        {a device trusted blind on A1 (the new-device prompt's "Trust blind"), never verified, is trusted but not verified on A2 after its start, and not told there as <NewDevice>} \
        -constraints {withServer} \
        -setup {
            set ::test::omemo_trust_start_int::D1 [file tempdir tacky-tblind-1]
            set ::test::omemo_trust_start_int::D2 [file tempdir tacky-tblind-2]
        } -cleanup {
            ::test::omemo_trust_start_int::cleanup
            catch {file delete -force $::test::omemo_trust_start_int::D1 $::test::omemo_trust_start_int::D2}
        } -body {
            variable D1
            variable D2
            set A trustba@example.local
            set B trustbb@example.local
            # A1 and B: B's device known to A1, undecided (blind trust off).
            device $D1
            set devA1 [up $A trustba trustbapass]
            set devB [up $B trustbb trustbbpass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            gone_up $A 2000
            cleanup
            # A2: knows B's device and A1, verifies A1.
            device $D2
            set devA2 [up $A trustba trustbapass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            untilRow $A $A $devA1
            trustOwn $A $devA1
            set before [row $A $B $devB]
            gone_up $A 2000
            cleanup
            # A1 verifies A2, so its list is read there.
            device $D1
            up $A trustba trustbapass
            prepare $A $B
            untilRow $A $A $devA2
            trustOwn $A $devA2
            gone_up $A 2000
            cleanup
            # A1 trusts B's device blind; A2 starts, its pull at connected.
            device $D1
            up $A trustba trustbapass
            tacky omemo trust -acc $A -jid $B -device $devB -state trusted -blind 1
            set onA1 [row $A $B $devB]
            gone_up $A 3000
            cleanup
            device $D2
            set ::test::omemo_trust_start_int::asked {}
            tacky listen omemo <NewDevice> -acc $A -jid $B {apply {{ev} {
                lappend ::test::omemo_trust_start_int::asked [dict get $ev -device]
            }}}
            tacky listen conn <State> -acc $A -state connected {apply {{ev} {
                tacky omemo pull -acc [dict get $ev -acc] -event <NewDevice>
            }}}
            up $A trustba trustbapass
            set there [untilIs $A $B $devB {trusted 0}]
            pause 2000
            set asked $::test::omemo_trust_start_int::asked
            cleanup
            list $before $onA1 $there $asked
        } -result {{undecided 0} {trusted 0} {trusted 0} {}}

    # -- the store's verified tier (1.4.0) -------------------------------------

    # $acc's entry for a decision about $jid's device $dev in its verified
    # tier: {dev D state S}, "" for none.
    proc entryOn {acc jid dev} {
        set e [[[tacky client $acc] sync tier verified] own_get omemo-trust/$jid/$dev]
        if {$e eq "" || [dict get $e del]} { return "" }
        list dev [dict get $e dev] state [dict get [::tacky::core::json::parse [dict get $e value]] state]
    }

    # Once $acc's verified tier has read this session.
    proc untilTier {acc} {
        until {[[tacky client $acc] sync tier verified] ready} 0
    }

    test omemo-trust-start-int-verified-through-the-verified-tier \
        {two own devices that trust each other: a contact's device verified on A1 is verified on A2 through the entry A1 put in https://ns.another.im/sync/0#verified, A1's own} \
        -constraints {withServer} \
        -setup {
            set ::test::omemo_trust_start_int::D1 [file tempdir tacky-tvt-1]
            set ::test::omemo_trust_start_int::D2 [file tempdir tacky-tvt-2]
        } -cleanup {
            ::test::omemo_trust_start_int::cleanup
            catch {file delete -force $::test::omemo_trust_start_int::D1 $::test::omemo_trust_start_int::D2}
        } -body {
            variable D1
            variable D2
            set A trustva@example.local
            set B trustvb@example.local
            device $D1
            set devA1 [up $A trustva trustvapass]
            set devB [up $B trustvb trustvbpass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            gone_up $A 2000
            cleanup
            device $D2
            set devA2 [up $A trustva trustvapass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            untilRow $A $A $devA1
            trustOwn $A $devA1
            gone_up $A 2000
            cleanup
            device $D1
            up $A trustva trustvapass
            prepare $A $B
            untilRow $A $A $devA2
            trustOwn $A $devA2
            tacky omemo trust -acc $A -jid $B -device $devB -state trusted
            set onA1 [list [row $A $B $devB] [entryOn $A $B $devB]]
            gone_up $A 3000
            cleanup
            device $D2
            up $A trustva trustvapass
            set there [untilIs $A $B $devB {trusted 1}]
            # A1's trust message (XEP-0450), from the archive, may be first.
            set entry [until { entryOn $A $B $devB }]
            cleanup
            list $onA1 $there [expr {$entry eq [list dev $devA1 state trusted]}]
        } -match glob -result {{{trusted 1} {dev * state trusted}} {trusted 1} 1}

    test omemo-trust-start-int-a-device-nobody-decided-about-pushes-nothing \
        {an own device A2 knows only under blind trust (nobody decided about it there) verifies a contact's device: its entry on the verified tier is not taken on A2, where the device stays undecided} \
        -constraints {withServer} \
        -setup {
            set ::test::omemo_trust_start_int::D1 [file tempdir tacky-tun-1]
            set ::test::omemo_trust_start_int::D2 [file tempdir tacky-tun-2]
        } -cleanup {
            ::test::omemo_trust_start_int::cleanup
            catch {file delete -force $::test::omemo_trust_start_int::D1 $::test::omemo_trust_start_int::D2}
        } -body {
            variable D1
            variable D2
            set A trustua@example.local
            set B trustub@example.local
            device $D1
            set devA1 [up $A trustua trustuapass]
            set devB [up $B trustub trustubpass]
            prepare $A $B
            untilRow $A $B $devB
            gone_up $A 2000
            cleanup
            # A2 knows A1 and B's device; nobody decides about A1 there.
            device $D2
            set devA2 [up $A trustua trustuapass]
            prepare $A $B
            untilRow $A $B $devB
            untilRow $A $A $devA1
            set before [list [row $A $B $devB] [row $A $A $devA1]]
            gone_up $A 2000
            cleanup
            device $D1
            up $A trustua trustuapass
            prepare $A $B
            untilRow $A $A $devA2
            tacky omemo trust -acc $A -jid $B -device $devB -state trusted
            set onA1 [row $A $B $devB]
            gone_up $A 3000
            cleanup
            device $D2
            up $A trustua trustuapass
            untilTier $A
            pause 3000
            set there [list [row $A $B $devB] [entryOn $A $B $devB] [row $A $A $devA1]]
            cleanup
            list $before $onA1 $there
        } -result {{{undecided 0} {undecided 0}} {trusted 1} {{undecided 0} {} {undecided 0}}}

    test omemo-trust-start-int-the-move-from-a-list-written-the-1.3.10-way \
        {A1 puts a decision on https://ns.another.im/omemo-trust/0 as 1.3.10 did (sealed, signed, the whole list); A2, a device of ours that has not moved yet, reads that node once at its next session: the contact's device is verified there, and its entry lands in A2's verified tier at the decision's stamp} \
        -constraints {withServer} \
        -setup {
            set ::test::omemo_trust_start_int::D1 [file tempdir tacky-tmv-1]
            set ::test::omemo_trust_start_int::D2 [file tempdir tacky-tmv-2]
        } -cleanup {
            ::test::omemo_trust_start_int::cleanup
            catch {file delete -force $::test::omemo_trust_start_int::D1 $::test::omemo_trust_start_int::D2}
        } -body {
            variable D1
            variable D2
            set A trustma@example.local
            set B trustmb@example.local
            set NS_OT https://ns.another.im/omemo-trust/0
            device $D1
            set devA1 [up $A trustma trustmapass]
            set devB [up $B trustmb trustmbpass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            gone_up $A 2000
            cleanup
            device $D2
            set devA2 [up $A trustma trustmapass]
            tacky omemo set_blind_trust -acc $A -value 0
            prepare $A $B
            untilRow $A $B $devB
            untilRow $A $A $devA1
            trustOwn $A $devA1
            pause 2000
            # A2 goes as a device of 1.3.10 that held a list, not moved: it
            # may not start as a moved one, which deletes such a node
            # unread (sync-0.md 7.5).
            set before [row $A $B $devB]
            foreach {k v} {sync_moved:omemo-trust "" sync_old_deleted:omemo-trust "" sync_old_read:omemo-trust "" omemo.trust_sync_ts 1} {
                [tacky client $A] setting set -key $k -value $v
            }
            cleanup
            # A1: trusts A2, then publishes the old list by hand.
            device $D1
            up $A trustma trustmapass
            prepare $A $B
            untilRow $A $A $devA2
            trustOwn $A $devA2
            set fp [untilRow $A $B $devB]
            set ts [expr {[clock microseconds] - 1000000}]
            set xml "<decisions xmlns='$NS_OT'><device jid='$B' id='$devB' fp='$fp' state='trusted' ts='$ts'/></decisions>"
            set c [tacky client $A]
            set sealed [$c pte_seal sealFor "OMEMO trust decisions" $NS_OT current $ts $xml]
            set ::test::omemo_trust_start_int::pub ""
            $c pubsub publishPrivate $NS_OT [j item -id current { j #as-is $sealed }] \
                [::xmpp::client::pte_seal::privateOptions 1] \
                {apply {{st} { set ::test::omemo_trust_start_int::pub [xsearch $st -get @type] }}}
            wait_var ::test::omemo_trust_start_int::pub 30000
            set published $::test::omemo_trust_start_int::pub
            gone_up $A 1000
            cleanup
            # A2's first start after the update.
            device $D2
            up $A trustma trustmapass
            set c [tacky client $A]
            set there [untilIs $A $B $devB {trusted 1}]
            set e [[$c sync tier verified] own_get omemo-trust/$B/$devB]
            set moved [until {$c sync moved omemo-trust} 0]
            cleanup
            list $published $before $there [expr {[dict get $e ts] == $ts}] [expr {[dict get $e dev] == $devA2}] $moved
        } -result {result {undecided 0} {trusted 1} 1 1 1}
}
