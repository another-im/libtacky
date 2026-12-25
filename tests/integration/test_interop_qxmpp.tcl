# Automatic Trust Management (XEP-0450, trust messages of XEP-0434) and the
# Trust Message URI with another implementation: QXmpp's OMEMO 2 and ATM
# (QXmppOmemoManager, QXmppAtmManager: what Kaidan runs on), run only by
# tests/interop/qxmpp/run.sh, which starts QXmpp devices as this suite asks
# (a req-N file, answered by ack-N; tests/interop/qxmpp/qx-atm.cpp has the
# commands). Without QXMPP_INTEROP every case skips (`qxmppRig`), so the
# rigs' runs pass over it.
#
# alice is libtacky's (A1 an account of `tacky`, A2 a client beside it), bob
# QXmpp's (B1, B2); in the last cases alice has a device of each. The first
# trust between the two is always by the Trust Message URI, scanned both
# ways, so each case also reads the other's code. The accounts are
# test_omemo_atm.tcl's.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

::tcltest::testConstraint qxmppRig [expr {[info exists ::env(QXMPP_INTEROP)]}]

namespace eval ::test::interop_qxmpp {
    variable HOST example.local
    variable TIMEOUT 30000
    variable Seq 0
    variable Twins {}
    variable Req 0

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 200
        }
        error "never true within ${ms} ms: $script"
    }

    proc user {jid} { lindex [split $jid @] 0 }

    proc up {acc} {
        variable HOST
        variable TIMEOUT
        set u [user $acc]
        tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u
        tacky account enable -acc $acc
        wait_events [list [list message <CatchupDone> -acc $acc -jid ""]] $TIMEOUT
        waitUntil {[[tacky client $acc] omemo device_id] != 0}
        return [[tacky client $acc] omemo device_id]
    }

    proc up {acc} {
        variable HOST
        variable TIMEOUT
        set u [user $acc]
        tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u
        tacky account enable -acc $acc
        wait_events [list [list message <CatchupDone> -acc $acc -jid ""]] $TIMEOUT
        waitUntil {[[tacky client $acc] omemo device_id] != 0}
        return [[tacky client $acc] omemo device_id]
    }

    # Another device of $jid, outside tacky's account table, with a store
    # of its own.
    proc twin {jid} {
        variable HOST
        variable Twins
        set u [user $jid]
        set dir [file tempdir tacky-atm-twin]
        set name [namespace current]::twin[incr [namespace current]::Seq]
        set c [tacky_client $name -username $u -password ${u}pass -host $HOST \
            -resource twin-[clock microseconds] -owner ::tacky \
            -cache-dir [file join $dir cache] -data-dir [file join $dir data] \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        lappend Twins [list $c $dir]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        waitUntil {[$c omemo device_id] != 0}
        return $c
    }

    # $c's devices of $jid fetched again (lists and bundles).
    proc prepare {c jid} {
        set v [namespace current]::_prep[incr [namespace current]::Seq]
        set $v 0
        $c omemo prepare_chat -jid $jid -command [list apply {{v args} { set $v 1 }} $v]
        catch {wait_var $v 30000}
    }

    # $jid's device $dev as client $c has it: {trust verified}, "" unknown.
    proc row {c jid dev} {
        foreach r [$c omemo trust_list -jid $jid] {
            if {[dict get $r device] == $dev} {
                return [list [dict get $r trust] [dict getdef $r verified 0]]
            }
        }
        return ""
    }

    # Until client $c holds $jid's device $dev with its key in, fetching
    # $jid's devices again every 2 s (no roster, no +notify).
    proc known {c jid dev} {
        set deadline [expr {[clock milliseconds] + 45000}]
        set again 0
        while {[clock milliseconds] < $deadline} {
            if {[$c omemo Fingerprint $jid $dev] ne ""} return
            if {[clock milliseconds] >= $again} {
                prepare $c $jid
                set again [expr {[clock milliseconds] + 2000}]
            }
            settle 200
        }
        error "$jid's device $dev never came in"
    }

    # Until client $c shows $jid's device $dev as $want, fetching $jid's
    # devices again every 2 s (a key a trust message named waits for its
    # device to come): the last row seen.
    proc becomes {c jid dev want {ms 45000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        set again 0
        while {[clock milliseconds] < $deadline} {
            set v [row $c $jid $dev]
            if {$v eq $want} { return $v }
            if {[clock milliseconds] >= $again} {
                prepare $c $jid
                set again [expr {[clock milliseconds] + 2000}]
            }
            settle 200
        }
        return [row $c $jid $dev]
    }

    # Whether client $c sees its account's resource $full advertising
    # verify/0.
    proc speaks {c full} {
        set entry [dict getdef [$c presence resources -jid [jid bare $full]] [jid resource $full] {}]
        expr {"https://ns.another.im/verify/0" in [dict getdef [dict getdef $entry client {}] features {}]}
    }

    # The state of verify session $sid on client $c, from its own word.
    proc vstate {c sid} {
        foreach s [$c verify sessions] {
            if {[dict get $s sid] eq $sid} { return [dict get $s state] }
        }
        return ""
    }

    # alice's devices $a and $b (clients) verify each other by verify/0.
    proc verifyOwn {a b} {
        set alice [jid bare [$a cget -jid]]
        known $a $alice [$b omemo device_id]
        known $b $alice [$a omemo device_id]
        waitUntil {[speaks $a [$b cget -jid]] && [speaks $b [$a cget -jid]]}
        # Each has the other's seal key (drafts-keys/0), published after its
        # OMEMO list: without it a start is `manual`, never ready, and a
        # request is not opened (asked again only 20 s later).
        waitUntil {[$a pte_seal VerifiedKey [$a omemo handle] [$b omemo device_id]] ne ""
            && [$b pte_seal VerifiedKey [$b omemo handle] [$a omemo device_id]] ne ""}
        set sid [dict get [$a verify start -device [$b omemo device_id]] sid]
        waitUntil {[vstate $a $sid] eq "ready" && [vstate $b $sid] eq "ready"}
        $a verify confirm -sid $sid
        $b verify confirm -sid $sid
        waitUntil {[vstate $a $sid] eq "done" && [vstate $b $sid] eq "done"}
        list [row $a $alice [$b omemo device_id]] [row $b $alice [$a omemo device_id]]
    }

    proc key {c} { dict get [$c omemo OwnBundle v2] identity_key }

    # bob writes $body to alice; once twin $a2 has it: {encryption text},
    # or "" after 30 s.
    proc reaches {bob alice a2 body} {
        tacky message send -acc $bob -chat $alice -body $body
        set deadline [expr {[clock milliseconds] + 30000}]
        while {[clock milliseconds] < $deadline} {
            foreach m [dict get [$a2 message messagestore get latest $bob 50] messages] {
                if {[::test::helpers::msgText $m] eq $body} {
                    return [list [dict getdef $m encryption ""] [::test::helpers::msgText $m]]
                }
            }
            settle 200
        }
        return ""
    }

    # bob writes $body to alice; once twin $a2 has it: {encryption text},
    # or "" after 30 s.
    proc reaches {bob alice a2 body} {
        tacky message send -acc $bob -chat $alice -body $body
        set deadline [expr {[clock milliseconds] + 30000}]
        while {[clock milliseconds] < $deadline} {
            foreach m [dict get [$a2 message messagestore get latest $bob 50] messages] {
                if {[::test::helpers::msgText $m] eq $body} {
                    return [list [dict getdef $m encryption ""] [::test::helpers::msgText $m]]
                }
            }
            settle 200
        }
        return ""
    }

    # One command to the QXmpp devices (qx-atm.cpp); its answer's lines.
    proc qx {args} {
        variable Req
        set dir $::env(QXMPP_INTEROP)
        set n [format %d-%04d [pid] [incr Req]]
        set f [open $dir/w-$n w]
        fconfigure $f -encoding utf-8
        puts $f [join $args \t]
        close $f
        file rename $dir/w-$n $dir/req-$n
        waitUntil {[file exists [set [namespace current]::_ack $::env(QXMPP_INTEROP)/ack-[format %d-%04d [pid] [set [namespace current]::Req]]]]} 40000
        set f [open $dir/ack-$n]
        fconfigure $f -encoding utf-8
        set lines [split [read $f] \n]
        close $f
        if {[lindex $lines 0] ne "ok"} { error "qx $args: $lines" }
        lrange $lines 1 end
    }

    # What QXmpp's device NAME holds of JID's key K (raw): its level, "" for
    # a key it does not know; asked until it is WANT.
    proc level {name jid k} {
        set hex [binary encode hex $k]
        foreach l [qx keys $name $jid] {
            lassign [split $l \t] h level
            if {$h eq $hex} { return $level }
        }
        return ""
    }
    proc levelBecomes {name jid k want {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline && [set v [level $name $jid $k]] ne $want} { settle 300 }
        return $v
    }

    # The device of JID whose key is K as client C knows it, fetched until
    # it is there.
    proc deviceOf {c jid k} {
        set hex [binary encode hex $k]
        for {set i 0} {$i < 20} {incr i} {
            foreach r [$c omemo trust_list -jid $jid] {
                if {[dict getdef [$c omemo Row $jid [dict get $r device]] key_v2 ""] eq $hex} { return [dict get $r device] }
            }
            prepare $c $jid
            settle 500
        }
        error "$jid's device with the key $hex never came in"
    }

    # A QXmpp device NAME of JID up; its key, raw.
    proc qxup {name jid} {
        binary decode hex [lindex [qx up $name $jid [user $jid]pass "QXmpp $name"] 0]
    }

    # Client C (JID's) and QXmpp's device NAME (of QJID) verify each other by
    # the two Trust Message URIs. QXmpp's device as C knows it.
    proc scanBoth {c jid name qjid k} {
        set dev [deviceOf $c $qjid $k]
        qx watch $name $jid
        qx scan $name [$c omemo trust_uri]
        $c omemo apply_trust_uri -uri [lindex [qx uri $name $qjid] 0]
        return $dev
    }

    proc setup {} { server_tacky }
    proc cleanup {} {
        variable Twins
        foreach t $Twins {
            lassign $t c dir
            catch {$c omemo retireDevice}
            catch {$c destroy}
            catch {file delete -force $dir}
        }
        set Twins {}
        server_tacky_destroy
    }

    set common {
        -constraints {withServer qxmppRig}
        -setup { ::test::interop_qxmpp::setup }
        -cleanup { ::test::interop_qxmpp::cleanup }
    }

    test qxmpp-ours-verified-theirs-learns-it \
        {A1 and bob's QXmpp device verify each other by their Trust Message URIs, each reading the other's; alice verifies her new device A2 on A1, and QXmpp takes A2's key as authenticated from A1's trust message with no step of bob's; bob's next message reaches A2} \
        {*}$common -body {
            set alice atmalice1@example.local
            set bob atmbob1@example.local
            set devA1 [up $alice]
            set A1 [tacky client $alice]
            set kB [qxup b1 $bob]
            set devB [scanBoth $A1 $alice b1 $bob $kB]
            set out [list scanned [row $A1 $bob $devB] [levelBecomes b1 $alice [key $A1] authenticated]]
            set A2 [twin $alice]
            set own [verifyOwn $A1 $A2]
            lappend out own $own learned [levelBecomes b1 $alice [key $A2] authenticated]
            qx send b1 $alice "to every device of alice"
            waitUntil {[llength [lmap m [dict get [$A2 message messagestore get latest $bob 50] messages] {
                if {[::test::helpers::msgText $m] ne "to every device of alice"} continue
                set m }]]}
            tacky message send -acc $alice -chat $bob -body "and back"
            waitUntil {"$alice\tomemo2\tand back" in [qx got b1]}
            lappend out both ways
        } -result {scanned {trusted 1} authenticated own {{trusted 1} {trusted 1}} learned authenticated both ways}

    test qxmpp-theirs-verified-ours-learns-it \
        {bob's two QXmpp devices authenticate each other: A1, which verified the first, takes the second as trusted and verified from its trust message} \
        {*}$common -body {
            set alice atmalice2@example.local
            set bob atmbob2@example.local
            up $alice
            set A1 [tacky client $alice]
            set kB [qxup c1 $bob]
            scanBoth $A1 $alice c1 $bob $kB
            set k2 [qxup c2 $bob]
            set dev2 [deviceOf $A1 $bob $k2]
            set before [lindex [row $A1 $bob $dev2] 1]
            qx watch c1 $bob
            qx trust c1 $bob [binary encode hex $k2]
            list before $before after [becomes $A1 $bob $dev2 {trusted 1}]
        } -result {before 0 after {trusted 1}}

    test qxmpp-a-refusal-of-ours-reaches-theirs \
        {alice refuses her device A3 on A1: QXmpp takes its key as distrusted from A1's trust message} \
        {*}$common -body {
            set alice atmalice3@example.local
            set bob atmbob3@example.local
            up $alice
            set A1 [tacky client $alice]
            set kB [qxup d1 $bob]
            scanBoth $A1 $alice d1 $bob $kB
            set A3 [twin $alice]
            known $A1 $alice [$A3 omemo device_id]
            tacky omemo trust -acc $alice -jid $alice -device [$A3 omemo device_id] -state untrusted
            levelBecomes d1 $alice [key $A3] distrusted
        } -result distrusted

    test qxmpp-a-refusal-of-theirs-reaches-ours \
        {bob refuses his second QXmpp device on the first: A1 takes it as untrusted} \
        {*}$common -body {
            set alice atmalice4@example.local
            set bob atmbob4@example.local
            up $alice
            set A1 [tacky client $alice]
            set kB [qxup e1 $bob]
            scanBoth $A1 $alice e1 $bob $kB
            set k2 [qxup e2 $bob]
            set dev2 [deviceOf $A1 $bob $k2]
            qx watch e1 $bob
            qx distrust e1 $bob [binary encode hex $k2]
            becomes $A1 $bob $dev2 {untrusted 0} 30000
        } -result {untrusted 0}

    test qxmpp-one-account-on-both \
        {alice's A1 and a QXmpp device of hers verify each other: a contact A1 verifies is authenticated at the QXmpp device, one the QXmpp device authenticates is verified at A1, and a refusal goes both ways} \
        {*}$common -body {
            set alice atmalice5@example.local
            set bob atmbob5@example.local
            up $alice
            set A1 [tacky client $alice]
            set devB [up $bob]
            set B1 [tacky client $bob]
            set B2 [twin $bob]
            set B3 [twin $bob]
            set B4 [twin $bob]
            set kQ [qxup q1 $alice]
            set devQ [scanBoth $A1 $alice q1 $alice $kQ]
            set out [list own [row $A1 $alice $devQ] [level q1 $alice [key $A1]]]
            qx watch q1 $bob
            foreach c [list $B1 $B2 $B3 $B4] { known $A1 $bob [$c omemo device_id] }
            tacky omemo trust -acc $alice -jid $bob -device $devB -state trusted
            lappend out ours [levelBecomes q1 $bob [key $B1] authenticated]
            qx trust q1 $bob [binary encode hex [key $B2]]
            lappend out theirs [becomes $A1 $bob [$B2 omemo device_id] {trusted 1}]
            tacky omemo trust -acc $alice -jid $bob -device [$B3 omemo device_id] -state untrusted
            lappend out [levelBecomes q1 $bob [key $B3] distrusted]
            qx distrust q1 $bob [binary encode hex [key $B4]]
            lappend out [becomes $A1 $bob [$B4 omemo device_id] {untrusted 0}]
        } -result {own {trusted 1} authenticated ours authenticated theirs {trusted 1} distrusted {untrusted 0}}

    test qxmpp-held-until-the-sender-is-verified \
        {a trust message from a device not verified yet changes nothing and is taken once it is, at QXmpp from A1 and at A1 from QXmpp} \
        {*}$common -body {
            set alice atmalice1@example.local
            set bob atmbob2@example.local
            up $alice
            set A1 [tacky client $alice]
            set kB [qxup f1 $bob]
            set devB [deviceOf $A1 $bob $kB]
            qx watch f1 $alice
            # A1 verified bob's device, bob not A1's: A1's word is held there.
            $A1 omemo apply_trust_uri -uri [lindex [qx uri f1 $bob] 0]
            set A2 [twin $alice]
            verifyOwn $A1 $A2
            settle 4000
            set held [level f1 $alice [key $A2]]
            qx scan f1 [$A1 omemo trust_uri -jid $alice]
            set out [list held [expr {$held ne "authenticated"}] [levelBecomes f1 $alice [key $A2] authenticated]]
        } -result {held 1 authenticated}
}

cleanupTests
