# XEP-0450 Automatic Trust Management over XEP-0434 trust messages against
# a real server, with auto trust on by default (since 1.4.0-rc2): alice and
# bob, both on this build, neither touching set_auto_trust. Bob verifies
# alice's device A1 by hand (so his blind trust for alice ends) and A1
# verifies bob's B1; alice then adds a device A2 and verifies it on A1
# through verify/0. A1's trust message tells bob A2's key: bob's B1 takes A2
# as trusted and verified with no step of his own, his next message to
# alice is encrypted for A2, and A2 reads it.
#
# Then: bob away during the verification, the trust message read by his
# catch-up; a refusal (alice refuses her device A3 on A1) reaching bob;
# bob with auto trust turned off, nothing applied; and a trust message from
# a device bob has not authenticated held, not applied, until he does.
#
# A1 and bob are accounts of `tacky`; A2 and A3 are libtacky clients of
# alice beside it, each with a store of its own. One account pair per case
# (atmaliceN, atmbobN, tests/servers/_lib.sh), on no other suite's lists.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::omemo_atm_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable Seq 0
    variable Twins {}
    variable Synced {}
    variable Tags {}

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

    proc setup {} {
        variable Synced
        variable Tags
        set Synced {}
        set Tags {}
        server_tacky
        lappend Tags [tacky listen omemo <TrustSynced> [list apply {{ev} {
            lappend ::test::omemo_atm_int::Synced [list [dict get $ev -acc] [dict get $ev -jid] [dict get $ev -device_ids]]
        }}]]
    }

    proc cleanup {} {
        variable Twins
        variable Tags
        foreach t $Tags { catch {tacky unlisten $t} }
        set Tags {}
        foreach t $Twins {
            lassign $t c dir
            catch {$c omemo retireDevice}
            catch {$c destroy}
            catch {file delete -force $dir}
        }
        set Twins {}
        server_tacky_destroy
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

    # alice (A1, an account of tacky) and bob up; each has the other's
    # device; when $mutual, bob verifies A1 and A1 verifies B1 by hand
    # (omemo trust, not blind). Answers {devA1 devB1}.
    proc pair {alice bob {mutual 1} {bobOff 0}} {
        set devA1 [up $alice]
        set devB1 [up $bob]
        set A1 [tacky client $alice]
        set B1 [tacky client $bob]
        if {$bobOff} { tacky omemo set_auto_trust -acc $bob -enabled 0 }
        known $B1 $alice $devA1
        known $A1 $bob $devB1
        tacky omemo trust -acc $alice -jid $bob -device $devB1 -state trusted
        if {$mutual} { tacky omemo trust -acc $bob -jid $alice -device $devA1 -state trusted }
        list $devA1 $devB1
    }

    # The trust messages bob holds from devices not authenticated yet, as
    # {from dev xml}.
    proc postponed {c} {
        set kept [$c.omemo.trustsending AtmText postponed]
        if {[catch {llength $kept}]} { return {} }
        lmap e $kept { lrange $e 0 2 }
    }

    # Whether any held trust message from $jid/$dev names key $k (raw).
    proc holds {c jid dev k} {
        set b64 [binary encode base64 $k]
        foreach e [postponed $c] {
            lassign $e f d xml
            if {$f eq $jid && $d == $dev && [string first $b64 $xml] >= 0} { return 1 }
        }
        return 0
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

    # The devices the last OMEMO chat message written was keyed for.
    proc onWritten {dir xml args} {
        variable Keyed
        if {[string match out* $dir] && [string match "<message*<encrypted*" $xml]} {
            set Keyed [lmap {- rid} [regexp -all -inline {<key[^>]*\srid=['"](\d+)} $xml] { set rid }]
        }
    }

    proc synced {acc jid} {
        variable Synced
        lsort -unique [join [lmap e $Synced {
            if {[lindex $e 0] ne $acc || [lindex $e 1] ne $jid} continue
            lindex $e 2
        }]]
    }

    set common {
        -constraints withServer
        -setup { ::test::omemo_atm_int::setup }
        -cleanup { ::test::omemo_atm_int::cleanup }
    }

    test omemo-atm-int-a-new-device-verified-by-alice-is-trusted-by-bob \
        {auto trust on by default on both; bob verified A1 (his blind trust for alice ends) and A1 bob's device; alice adds A2 and verifies it on A1 by verify/0: bob's device takes A2 as trusted and verified from A1's trust message, with <TrustSynced>, and bob's next message reaches A2 encrypted, with no step of bob's} \
        {*}$common \
        -body {
            set alice atmalice1@example.local
            set bob atmbob1@example.local
            lassign [pair $alice $bob] devA1 devB1
            set B1 [tacky client $bob]
            set defaults [list [[tacky client $alice] omemo auto_trust] [[tacky client $bob] omemo auto_trust]]
            set A2 [twin $alice]
            set devA2 [$A2 omemo device_id]
            known $B1 $alice $devA2
            set before [row $B1 $alice $devA2]
            set own [verifyOwn [tacky client $alice] $A2]
            set atBob [becomes $B1 $alice $devA2 {trusted 1}]
            list defaults $defaults before $before own $own bob $atBob \
                synced [expr {$devA2 in [synced $bob $alice]}] \
                a2 [reaches $bob $alice $A2 "to every device of alice"]
        } -result {defaults {1 1} before {undecided 0} own {{trusted 1} {trusted 1}} bob {trusted 1} synced 1 a2 {omemo {to every device of alice}}}

    # notOpenfire: Openfire 5.1.2 archives only messages with a
    # <body/> (its monitoring plugin's ArchiveInterceptor) and its
    # rig's offline store is off (with_openfire.sh), so the bodiless
    # trust message (XEP-0450) never reaches a session that was away.
    test omemo-atm-int-bob-away-reads-it-on-his-catch-up \
        {bob is offline while alice verifies A2 on A1; once he is back his catch-up reads A1's trust message: A2 trusted and verified, and his message reaches A2} \
        {*}$common -constraints {withServer notPlainOpenfire} \
        -body {
            set alice atmalice2@example.local
            set bob atmbob2@example.local
            lassign [pair $alice $bob] devA1 devB1
            set B1 [tacky client $bob]
            tacky account disable -acc $bob
            settle 1000
            set A2 [twin $alice]
            set devA2 [$A2 omemo device_id]
            set own [verifyOwn [tacky client $alice] $A2]
            settle 3000
            tacky account enable -acc $bob
            wait_events [list [list message <CatchupDone> -acc $bob -jid ""]] 30000
            set B1 [tacky client $bob]
            set atBob [becomes $B1 $alice $devA2 {trusted 1}]
            list own $own bob $atBob a2 [reaches $bob $alice $A2 "after the catch-up"]
        } -result {own {{trusted 1} {trusted 1}} bob {trusted 1} a2 {omemo {after the catch-up}}}

    test omemo-atm-int-a-refusal-reaches-bob \
        {alice refuses her device A3 on A1 (untrusted): A1's distrust reaches bob (XEP-0450 §4.3.1), whose device takes A3 as untrusted with no step of his} \
        {*}$common \
        -body {
            set alice atmalice3@example.local
            set bob atmbob3@example.local
            lassign [pair $alice $bob] devA1 devB1
            set A1 [tacky client $alice]
            set B1 [tacky client $bob]
            set A3 [twin $alice]
            set devA3 [$A3 omemo device_id]
            known $A1 $alice $devA3
            known $B1 $alice $devA3
            set before [row $B1 $alice $devA3]
            tacky omemo trust -acc $alice -jid $alice -device $devA3 -state untrusted
            set atBob [becomes $B1 $alice $devA3 {untrusted 0}]
            list before $before a1 [row $A1 $alice $devA3] bob $atBob \
                synced [expr {$devA3 in [synced $bob $alice]}]
        } -result {before {undecided 0} a1 {untrusted 0} bob {untrusted 0} synced 1}

    test omemo-atm-int-bob-with-auto-trust-off-applies-nothing \
        {bob turned auto trust off: A1's trust message for A2 changes nothing at his device (A2 stays undecided, nothing held, no <TrustSynced>), and his message is keyed for A1, not for A2} \
        {*}$common \
        -body {
            set alice atmalice4@example.local
            set bob atmbob4@example.local
            lassign [pair $alice $bob 1 1] devA1 devB1
            set B1 [tacky client $bob]
            set A2 [twin $alice]
            set devA2 [$A2 omemo device_id]
            known $B1 $alice $devA2
            set own [verifyOwn [tacky client $alice] $A2]
            settle 8000
            prepare $B1 $alice
            # What the message is keyed for, read off the wire: A2 may come
            # by its text all the same, from A1, which verified it and hands
            # it what it cannot read (history/0).
            variable Keyed {}
            $B1 conn configure -onconsole [list [namespace current]::onWritten]
            $B1 conn console 1
            tacky message send -acc $bob -chat $alice -body "not for A2"
            waitUntil {[llength $Keyed]}
            $B1 conn console 0
            list auto [[tacky client $bob] omemo auto_trust] own $own bob [row $B1 $alice $devA2] \
                held [llength [postponed $B1]] synced [synced $bob $alice] \
                a1 [expr {$devA1 in $Keyed}] a2 [expr {$devA2 in $Keyed}]
        } -result {auto 0 own {{trusted 1} {trusted 1}} bob {undecided 0} held 0 synced {} a1 1 a2 0}

    test omemo-atm-int-a-message-from-an-unauthenticated-device-is-held \
        {bob has not verified A1 (blind trust only): A1's trust message for A2 is held at bob, not applied (A2 not verified there); once bob verifies A1 it is applied} \
        {*}$common \
        -body {
            set alice atmalice5@example.local
            set bob atmbob5@example.local
            lassign [pair $alice $bob 0] devA1 devB1
            set B1 [tacky client $bob]
            set A2 [twin $alice]
            set devA2 [$A2 omemo device_id]
            known $B1 $alice $devA2
            set own [verifyOwn [tacky client $alice] $A2]
            set k [key $A2]
            waitUntil {[holds $B1 $alice $devA1 $k]} 30000
            set held [lindex [row $B1 $alice $devA2] 1]
            set a1 [row $B1 $alice $devA1]
            tacky omemo trust -acc $bob -jid $alice -device $devA1 -state trusted
            set after [becomes $B1 $alice $devA2 {trusted 1}]
            list own $own held 1 verified $held a1 [lindex $a1 1] after $after \
                left [holds $B1 $alice $devA1 $k]
        } -result {own {{trusted 1} {trusted 1}} held 1 verified 0 a1 0 after {trusted 1} left 0}
}

cleanupTests
