# The workspaces (tags) list (https://ns.another.im/tags/0, tags.tcl) between
# two devices of one account through a real server: a workspace made on one
# device shows on the other, and since 1.3.0-rc3 two devices' lists are
# merged per tag, so a workspace made on device A while device B was away
# outlives a change B made before its read of the node came back (the
# tester's "workspaces just get dismissed after being turned off and on"),
# and a workspace removed on one device goes on the other and stays gone.
#
# Device A is the `tacky` backend, device B a second backend (::tacky2) on
# the same account with a transient store and so an OMEMO identity of its
# own, as test_omemo2_interop.tcl makes it. The list is read only when
# signed by a device the user verified (-signer verified), so each device
# verifies the other first. One account per case, no other suite signs in
# to (tagsdev1..3; tests/servers/_lib.sh).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::tags_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable Seq 0

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    # $script true within $ms; else an error saying what both devices'
    # lists held then (a failure on a loaded rig says which side lagged).
    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        set held {}
        foreach b {tacky ::tacky2} {
            if {[info commands $b] ne "" && ![catch {names $b} n]} { lappend held "$b {$n}" }
        }
        error "never true within ${ms} ms: $script (held: [join $held {, }])"
    }

    # Whether client $c seals to own device $dev now: its seal key in and
    # verified, the device trusted (pte_seal SealRecipients). A list sealed
    # before that is unreadable on $dev until a reseal, which a loaded rig
    # can delay past a wait.
    proc sealsTo {c dev} {
        expr {$dev in [$c pte_seal RecipientIds]}
    }

    # Whether own device $dev's key is in on client $c.
    proc keyIn {c acc dev} {
        foreach r [$c omemo trust_list -jid $acc] {
            if {[dict get $r device] == $dev && [dict get $r fingerprint] ne ""} { return 1 }
        }
        return 0
    }

    # The custom workspaces' names on backend $b, in order.
    proc names {b} {
        lmap t [$b tags list] {
            if {[dict get $t id] in {all unread groupchats}} continue
            dict get $t name
        }
    }

    # Both devices of $user up and verified on each other: {A's client, B's}.
    proc up {user} {
        variable HOST
        variable TIMEOUT
        set acc $user@$HOST
        set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
        server_tacky
        tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        tacky account enable -acc $acc
        wait_events [list [list conn <State> -acc $acc -state connected]] $TIMEOUT
        set a [tacky client $acc]
        waitUntil {[$a omemo device_id] ne "" && [$a omemo device_id] != 0}
        tacky_type create ::tacky2 -transient 1 \
            -media-backend remote {*}[server_args backend]
        ::tacky2 account add -acc $acc -password ${user}pass -domain $HOST -username $user
        ::tacky2 account enable -acc $acc
        set b [::tacky2 client $acc]
        waitUntil {[$b omemo device_id] ne "" && [$b omemo device_id] != 0}
        set devA [$a omemo device_id]
        set devB [$b omemo device_id]
        waitUntil {[keyIn $a $acc $devB] && [keyIn $b $acc $devA]}
        wait_call tacky omemo trust -acc $acc -jid $acc -device $devB -state trusted
        wait_call ::tacky2 omemo trust -acc $acc -jid $acc -device $devA -state trusted
        waitUntil {[sealsTo $a $devB] && [sealsTo $b $devA]}
        settle 2000
        return [list $a $b]
    }

    proc cleanup {} {
        if {[info commands ::tacky2] ne ""} { catch {::tacky2 destroy} }
        server_tacky_destroy
    }

    set common {
        -constraints withServer
        -cleanup { ::test::tags_int::cleanup }
    }

    test tags-int-a-workspace-shows-on-the-other-device \
        {a workspace made on device A shows on device B, both online, and one B renames goes back to A} \
        {*}$common -body {
            up tagsdev1
            set id [dict get [tacky tags set -name Work -filter {unread 1}] id]
            waitUntil {[names ::tacky2] eq {Work}}
            ::tacky2 tags set -id $id -name Office -filter {unread 1}
            waitUntil {[names tacky] eq {Office}}
            list [names tacky] [names ::tacky2]
        } -result {Office Office}

    test tags-int-a-change-made-away-keeps-the-other-devices-workspace \
        {device B goes offline; A makes Work; B, offline and so newer, makes Home; once B is back both devices hold Work and Home: the lists are merged, neither taken whole} \
        {*}$common -body {
            variable HOST
            set acc tagsdev2@$HOST
            lassign [up tagsdev2] a b
            ::tacky2 account disable -acc $acc
            waitUntil {[catch {::tacky2 client $acc} c] || $c eq "" || ![$c conn isReady]}
            tacky tags set -name Work -filter {}
            settle 1500
            ::tacky2 tags set -name Home -filter {}
            ::tacky2 account enable -acc $acc
            waitUntil {[lsort [names ::tacky2]] eq {Home Work} && [lsort [names tacky]] eq {Home Work}}
            # Settled: no device drops either a while later.
            settle 3000
            list [lsort [names tacky]] [lsort [names ::tacky2]]
        } -result {{Home Work} {Home Work}}

    test tags-int-a-removal-travels-and-stays \
        {a workspace removed on device A goes on B and is not brought back by B's next change} \
        {*}$common -body {
            lassign [up tagsdev3] a b
            set work [dict get [tacky tags set -name Work -filter {}] id]
            tacky tags set -name Keep -filter {}
            waitUntil {[names ::tacky2] eq {Work Keep}}
            tacky tags remove -id $work
            waitUntil {[names ::tacky2] eq {Keep}}
            ::tacky2 tags set -name More -filter {}
            waitUntil {[names tacky] eq {Keep More}}
            settle 3000
            list [names tacky] [names ::tacky2]
        } -result {{Keep More} {Keep More}}
}
