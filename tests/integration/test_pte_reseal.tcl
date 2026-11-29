# A device of the account that joins later gets the account's synced state
# (pte_seal.tcl, sealing again for a new recipient) against a real server.
# Device A (a store on disk, so it outlives its process as a phone does)
# pins a chat and writes two entries of the sync store (a draft and a
# message pin, as a host keeps them); device B, a fresh store of
# the same account, comes up and can read none of them, since they were
# sealed before its key was published; A, back up, finds B's key and seals
# every item again to it with the stamp it had; B, back up, reads the two
# entries (signer rule `usable`) but not the pinned chats list,
# read only when signed by a device of ours the user verified (chatpins-0);
# once the user verifies A on B, B reads that too. The second case has a
# device of ours verified on A, so blind trust no longer covers B there:
# nothing is sealed to B until the user verifies it on A, and then
# everything is. Each case has an account of its own that no
# other suite signs in to (search1a, search2a); the chat is with its
# partner account, which stays offline.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::pte_reseal_int {

    variable HOST "example.local"
    variable TIMEOUT 30000
    variable NS_SYNC https://ns.another.im/sync/0
    variable NS_PUBSUB http://jabber.org/protocol/pubsub

    proc device {dir} {
        server_tacky -transient 0 -config-dir $dir \
            -data-dir [file join $dir data] -cache-dir [file join $dir cache]
        # One device online at a time here: no other to wait out.
        set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    }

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

    # Sign $acc ($user, password ${user}pass) in on the device in $dir; its
    # OMEMO device id once the identity is made, after its seal key had time
    # to go up.
    proc up {dir acc user {add 1}} {
        variable HOST
        variable TIMEOUT
        device $dir
        if {$add} {
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        }
        tacky account enable -acc $acc
        wait_events [list [list conn <State> -acc $acc -state connected]] $TIMEOUT
        set dev [until {wait_call tacky omemo device_id -acc $acc} 0]
        pause 2000
        return $dev
    }

    # The device ids the store's bucket holding $chat's draft entry is
    # sealed to on the server.
    proc draftRids {acc chat} {
        variable NS_SYNC
        variable NS_PUBSUB
        set var [namespace current]::answer
        set $var ""
        set bid [::tacky_sync::BidOf shared draft/$chat]
        [tacky client $acc] iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NS_SYNC { j item -id $bid }
        }] -command [list set $var]
        wait_var $var 10000
        set out {}
        xsearch [set $var] pubsub items item encrypted sealed key -script k {
            lappend out [xsearch $k -get @rid]
        }
        lsort -integer $out
    }

    # Whether our own device $dev's key is in on this device.
    proc keyIn {acc dev} {
        foreach r [wait_call tacky omemo trust_list -acc $acc -jid $acc] {
            if {[dict get $r device] == $dev && [dict get $r fingerprint] ne ""} { return 1 }
        }
        return 0
    }

    # What this device holds of the three: {chat pinned, the draft entry,
    # whether the pins entry is there}.
    proc state {acc chat} {
        set d [wait_call tacky sync get -acc $acc -ns shared -key draft/$chat]
        set p [wait_call tacky sync get -acc $acc -ns shared -key pins/$chat]
        list [expr {$chat in [[tacky client $acc] chatlist Pins]}] \
            [dict get $d value] [dict get $p exists]
    }

    # A's three changes, in the chat with $chat.
    proc changes {acc chat} {
        # A row for the chat, which pinning it needs.
        wait_call tacky message send -acc $acc -chat $chat -body "pin me"
        pause 1000
        wait_call tacky sync set -acc $acc -ns shared -key pins/$chat -value {[{"id":"m1","at":1}]}
        wait_call tacky chatlist pin -acc $acc -jid $chat
        wait_call tacky sync set -acc $acc -ns shared -key draft/$chat -value "draft from A"
        pause 2000
    }

    # On B, which has not verified A: the draft and the message pin come in,
    # the pinned chats list (signed by A) is still not applied a while after;
    # the user verifies A on B and it is. That state, then the one after.
    proc unverified {acc chat devA} {
        until {
            set s [state $acc $chat]
            expr {[lrange $s 1 2] eq {{draft from A} 1} ? $s : ""}
        }
        pause 3000
        set s [state $acc $chat]
        until {keyIn $acc $devA} 0
        wait_call tacky omemo trust -acc $acc -jid $acc -device $devA -state trusted
        set after [until {
            set v [state $acc $chat]
            expr {$v eq {1 {draft from A} 1} ? $v : ""}
        }]
        list $s $after
    }

    test pte-reseal-int-new-device-gets-pins-and-drafts \
        {a chat pinned and two store entries written on device A before device B existed reach B once A has been online after B: A seals them again to B; the pinned chat only once the user verifies A on B} \
        -constraints withServer \
        -setup {
            set ::test::pte_reseal_int::A [file tempdir tacky-reseal-a]
            set ::test::pte_reseal_int::B [file tempdir tacky-reseal-b]
        } -cleanup {
            ::test::pte_reseal_int::cleanup
            catch {file delete -force $::test::pte_reseal_int::A $::test::pte_reseal_int::B}
        } -body {
            variable A
            variable B
            set acc search1a@example.local
            set chat search1b@example.local
            set devA [up $A $acc search1a]
            changes $acc $chat
            set onA [state $acc $chat]
            cleanup

            set devB [up $B $acc search1a]
            set before [state $acc $chat]
            cleanup

            up $A $acc search1a 0
            set sealed [until {expr {$devB in [draftRids $acc $chat]}} 0]
            cleanup

            up $B $acc search1a 0
            lassign [unverified $acc $chat $devA] unverified after
            list $onA $before $sealed $unverified $after
        } -result {{1 {draft from A} 1} {0 {} 0} 1 {0 {draft from A} 1} {1 {draft from A} 1}}

    test pte-reseal-int-verified-account-waits-for-the-new-device \
        {with a device of ours verified on A, nothing is sealed to the new device B until the user verifies B on A; then the pins and the draft reach B, the pinned chat once the user verifies A on B} \
        -constraints withServer \
        -setup {
            set ::test::pte_reseal_int::A [file tempdir tacky-reseal-a]
            set ::test::pte_reseal_int::B [file tempdir tacky-reseal-b]
            set ::test::pte_reseal_int::C [file tempdir tacky-reseal-c]
        } -cleanup {
            ::test::pte_reseal_int::cleanup
            catch {file delete -force $::test::pte_reseal_int::A $::test::pte_reseal_int::B \
                $::test::pte_reseal_int::C}
        } -body {
            variable A
            variable B
            variable C
            set acc search2a@example.local
            set chat search2b@example.local
            set devC [up $C $acc search2a]
            cleanup

            set devA [up $A $acc search2a]
            until {keyIn $acc $devC} 0
            wait_call tacky omemo trust -acc $acc -jid $acc -device $devC -state trusted
            changes $acc $chat
            cleanup

            set devB [up $B $acc search2a]
            set before [state $acc $chat]
            cleanup

            up $A $acc search2a 0
            until {keyIn $acc $devB} 0
            pause 3000
            set unverified [expr {$devB in [draftRids $acc $chat]}]
            wait_call tacky omemo trust -acc $acc -jid $acc -device $devB -state trusted
            set sealed [until {expr {$devB in [draftRids $acc $chat]}} 0]
            cleanup

            up $B $acc search2a 0
            lassign [unverified $acc $chat $devA] unverifiedA after
            list $before $unverified $sealed $unverifiedA $after
        } -result {{0 {} 0} 0 1 {0 {draft from A} 1} {1 {draft from A} 1}}
}
