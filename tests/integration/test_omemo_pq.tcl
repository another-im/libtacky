# PQ-OMEMO2 (profile pq, monocles' urn:monocles:omemo-pq:1) between two
# libtacky accounts on a real server: their PQ-OMEMO2 device lists and
# bundles on PEP (an item of some 80 KB: 32 ML-KEM-1024 pre-keys and the
# hybrid identity), a chat set to pq both ways (the first message a key
# exchange with its <pq-auth/>, the reply on the session), each side's pin of
# the other's post-quantum identity, and the hybrid fingerprints agreeing.
# The accounts (pqa, pqb) are this suite's alone. Under a build whose
# ratchet has no PQ-OMEMO2 yet the test harness's stand-in
# (tests/client/omemo_pq_standin.tcl) speaks it, so the wire, the servers'
# PEP and the module are exercised all the same.
# protocols: omemo

package require tcltest
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::omemoharness

namespace import ::tcltest::*

namespace eval ::test::omemo_pq_int {
    variable HOST    "example.local"
    variable TIMEOUT 15000
    variable A "pqa@example.local"
    variable B "pqb@example.local"
    variable NS_PUBSUB "http://jabber.org/protocol/pubsub"
    variable _counter 0

    proc setup {} {
        variable HOST; variable A; variable B
        tacky account add -acc $A -password pqapass -domain $HOST -username pqa
        tacky account add -acc $B -password pqbpass -domain $HOST -username pqb
        tacky account enable -acc $A
        tacky account enable -acc $B
        wait_events {
            {conn <State> -acc pqa@example.local -state connected}
            {conn <State> -acc pqb@example.local -state connected}
            {message <CatchupDone> -acc pqa@example.local}
            {message <CatchupDone> -acc pqb@example.local}
        }
        foreach acc [list $A $B] {
            set c [tacky client $acc]
            if {[pollUntil { ownBundle $c $acc }] eq ""} {
                error "$acc's PQ-OMEMO2 bundle never reached PEP"
            }
        }
        foreach {from to} [list $A $B $B $A] {
            tacky omemo set_enabled -acc $from -jid $to -value 1
            tacky omemo set_mode -acc $from -jid $to -mode pq
        }
    }

    proc iqCall {client args} {
        variable TIMEOUT
        set var [namespace current]::_iq_[incr [namespace current]::_counter]
        set $var ""
        $client iq request {*}$args -command [list apply {{v stanza} { set $v [list reply $stanza] }} $var]
        wait_var $var $TIMEOUT
        return [lindex [set $var] 1]
    }

    proc pollUntil {script} {
        variable TIMEOUT
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while {[clock milliseconds] < $deadline} {
            set v [uplevel 1 $script]
            if {$v ne "" && $v ne "0"} { return $v }
            set [namespace current]::_tick 0
            after 200 [list set [namespace current]::_tick 1]
            vwait [namespace current]::_tick
        }
        return ""
    }

    # $owner's PQ-OMEMO2 bundle of device $dev as $client reads it, as
    # bundleFromNode's dict, "" for none.
    proc fetchBundle {client owner dev} {
        variable NS_PUBSUB
        set to [expr {$owner eq [jid bare [$client cget -jid]] ? {} : [list -to $owner]}]
        set reply [iqCall $client -type get {*}$to -payload [j pubsub -ns $NS_PUBSUB {
            j items -node [::xmpp::client::omemo::bundlesNode pq] { j item -id $dev }
        }]]
        set b [lindex [xsearch $reply pubsub items item bundle] 0]
        if {$b eq "" || [catch {::xmpp::client::omemo::bundleFromNode $b pq} parsed]} { return "" }
        dict set parsed rev [xsearch $b -get @rev]
        return $parsed
    }

    proc ownBundle {client acc} {
        set dev [$client omemo device_id]
        if {$dev eq "" || $dev == 0} { return 0 }
        expr {[fetchBundle $client $acc $dev] ne ""}
    }

    proc awaitNew {acc from script} {
        variable TIMEOUT
        set var [namespace current]::_await_[incr [namespace current]::_counter]
        set $var ""
        set tag [tacky listen message <New> -acc $acc -jid $from [list apply {{var argsL} {
            if {[dict exists $argsL -message] && [dict get $argsL -message is_outgoing]} return
            set $var $argsL
        }} $var]]
        uplevel 1 $script
        try {
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $tag
        }
        return [dict get [set $var] -message]
    }

    set common [concat {-constraints withServer} \
        [tacky_env -backend-args [server_args backend] \
            -extra-setup { ::test::omemo_pq_int::setup }]]

    test omemo-pq-int-bundle-on-pep {each account's PQ-OMEMO2 bundle is on its PEP as a peer reads it: rev 4, 32 one-time KEM keys, both transcript signatures verifying} \
        {*}$common -body {
            set a [tacky client $::test::omemo_pq_int::A]
            set b [tacky client $::test::omemo_pq_int::B]
            set bundle [::test::omemo_pq_int::fetchBundle $b $::test::omemo_pq_int::A [$a omemo device_id]]
            list [dict get $bundle rev] [llength [dict get $bundle kem_prekeys]] \
                [tacky::omemo::ratchet pq bundle_verify [::xmpp::client::omemo::pqRatchetBundle $bundle]]
        } -result {4 32 1}

    test omemo-pq-int-chat-both-ways {a chat set to pq: a's first message (a key exchange with its <pq-auth/>) and b's reply are read as PQ-OMEMO2, and each side has pinned the other's post-quantum identity, its hybrid fingerprint the one the other shows as its own} \
        {*}$common -body {
            set A $::test::omemo_pq_int::A
            set B $::test::omemo_pq_int::B
            set m1 [::test::omemo_pq_int::awaitNew $B $A {
                tacky message send -acc $A -chat $B -body "post-quantum hello"
            }]
            set m2 [::test::omemo_pq_int::awaitNew $A $B {
                tacky message send -acc $B -chat $A -body "and back"
            }]
            set a [tacky client $A]
            set b [tacky client $B]
            set rowA [lsearch -inline -index 1 [lmap r [tacky omemo trust_list -acc $B -jid $A] {
                list [dict get $r pq_fingerprint] [dict get $r device] [dict get $r pq_pin] }] [$a omemo device_id]]
            set rowB [lsearch -inline -index 1 [lmap r [tacky omemo trust_list -acc $A -jid $B] {
                list [dict get $r pq_fingerprint] [dict get $r device] [dict get $r pq_pin] }] [$b omemo device_id]]
            list [string trimright [::test::helpers::msgText $m1]] [dict get $m1 encryption] \
                [dict get $m1 omemo_profiles] \
                [string trimright [::test::helpers::msgText $m2]] [dict get $m2 omemo_profiles] \
                [expr {[lindex $rowA 0] eq [tacky omemo own_hybrid_fingerprint -acc $A]}] [lindex $rowA 2] \
                [expr {[lindex $rowB 0] eq [tacky omemo own_hybrid_fingerprint -acc $B]}] [lindex $rowB 2]
        } -result {{post-quantum hello} omemo pq {and back} pq 1 pinned 1 pinned}
}

cleanupTests
