# A contact flooding us with OMEMO key exchanges, on a real server with
# ejabberd's default c2s shaper (tester's report, 2026-12-08). The contact
# (A) heals its sessions with us (V) without end, each heal a fresh key
# exchange that spends one of V's one-time pre-keys. Until the fix V put
# both of its bundles up again for each one, some 17 KB, and the server
# read V at 3000 B/s: everything V wrote waited behind the republishes, its
# messages ~30 s and more. Now V republishes at most once in
# REPUBLISH_MIN_MS and takes KEX_BUDGET exchanges of A's in KEX_BUDGET_MS,
# so V's message right after the flood is not held up.
#
# Meant for the shaped rig (the shaped case runs only when it is set):
#
#   XMPP_C2S_RATE=3000 XMPP_C2S_BURST=20000 \
#     tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh \
#     tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration \
#     integration/test_omemo_flood.tcl
#
# V and A are kexfloodv and kexflooda, accounts no other suite signs in to.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::omemo_flood_int {
    variable HOST example.local
    variable V kexfloodv@example.local
    variable A kexflooda@example.local
    variable TIMEOUT 30000

    proc env {k} { expr {[info exists ::env($k)] ? $::env($k) : ""} }
    ::tcltest::testConstraint c2sShaped [expr {[env XMPP_C2S_RATE] ne "" && [env XMPP_C2S_RATE] <= 4000}]

    proc pause {ms} {
        after $ms [list set [namespace current]::tick 1]
        vwait [namespace current]::tick
    }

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
        set seen [expect_events [list [list conn <State> -acc $acc -state connected] \
            [list message <CatchupDone> -acc $acc -jid ""]]]
        tacky account enable -acc $acc
        wait_expected $seen $TIMEOUT
        until {wait_call tacky omemo device_id -acc $acc} 0
    }

    proc prepare {acc jid} {
        set ::test::omemo_flood_int::prep 0
        [tacky client $acc] omemo prepare_chat -jid $jid -command \
            {apply {args { set ::test::omemo_flood_int::prep 1 }}}
        wait_var ::test::omemo_flood_int::prep 30000
    }

    # ms from V's send of $body to A's <New> of it, or -1 past $ms.
    proc arrival {body {ms 120000}} {
        variable V
        variable A
        set ::test::omemo_flood_int::got 0
        set ::test::omemo_flood_int::text ""
        set tag [tacky listen message <New> -acc $A -jid $V [list apply {{body ev} {
            if {![dict exists $ev -message] || [dict get $ev -message is_outgoing]} return
            # Read or not: what is measured is when it came, not whether
            # the session survived the flood.
            if {!$::test::omemo_flood_int::got} {
                set ::test::omemo_flood_int::got [clock milliseconds]
                set ::test::omemo_flood_int::text [::test::helpers::msgText [dict get $ev -message]]
            }
        }} $body]]
        set t0 [clock milliseconds]
        tacky message send -acc $V -chat $A -body $body
        set end [expr {$t0 + $ms}]
        while {!$::test::omemo_flood_int::got && [clock milliseconds] < $end} { pause 100 }
        tacky unlisten $tag
        if {!$::test::omemo_flood_int::got} { return -1 }
        expr {$::test::omemo_flood_int::got - $t0}
    }
}

test omemo-flood-int-our-sends-not-held-up {a contact's forty heals in ten seconds, each a fresh key exchange on one of our pre-keys: our message right after reaches it within two seconds (3.8 s before the fix, 0.4 s after), not behind a republish per exchange} \
    -constraints {withServer c2sShaped} \
    -setup { server_tacky } -cleanup { server_tacky_destroy } -body {
    namespace eval ::test::omemo_flood_int {
        up $V kexfloodv kexfloodvpass
        up $A kexflooda kexfloodapass
        server_befriend $V $A
        prepare $A $V
        prepare $V $A
        set quiet [arrival "before the flood"]
        for {set i 0} {$i < 40} {incr i} {
            catch {tacky omemo reset_sessions -acc $A -jid $V}
            pause 250
        }
        set flooded [arrival "after the flood"]
        # What V's module counted (a probe, for the log; none before the fix).
        set c [tacky client $V]
        catch {
            puts stderr "KEXFLOOD-INT V took [llength [dict getdef [set [$c.omemo.alive info vars KexSpent]] $A {}]]\
                of A's key exchanges, [set [$c.omemo.publishing info vars SpentSince]] pre-keys spent since its last\
                republish; A read: \"$::test::omemo_flood_int::text\""
        }
        puts stderr "KEXFLOOD-INT quiet ${quiet} ms, after 40 heals ${flooded} ms\
            (c2s rate [env XMPP_C2S_RATE] B/s, burst [env XMPP_C2S_BURST])"
        list [expr {$quiet >= 0}] [expr {$flooded >= 0 && $flooded < 2000}]
    }
} -result {1 1}

cleanupTests
