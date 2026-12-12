# Interactive verification of an own device (verify.tcl,
# https://ns.another.im/verify/0) against a real server: two devices of one
# account find each other through caps, are reminded of each other as
# undecided, and verify each other over iqs between their two full JIDs,
# sealed, through the server's routing.
#
# The verify account (vfdev, tests/servers/_lib.sh), which no other suite
# uses. Device A is the `tacky` account, a store on disk; device B a second
# libtacky client of vfdev beside it with a store of its own.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::verify_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable ME vfdev@example.local
    variable NS https://ns.another.im/verify/0
    variable B ""
    variable Seq 0
    variable Sessions {}
    variable Undecided {}
    variable Tags {}
    variable TwinDir ""

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    # Another session of vfdev outside tacky's account table.
    proc twin {name resource} {
        variable HOST
        set dir [file tempdir tacky-v-twin]
        set [namespace current]::TwinDir $dir
        set c [tacky_client [namespace current]::$name -username vfdev \
            -password vfdevpass -host $HOST -resource $resource -owner ::tacky \
            -cache-dir [file join $dir cache] -data-dir [file join $dir data] \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    proc setup {} {
        variable ME
        variable TIMEOUT
        variable Sessions
        variable Undecided
        variable Tags
        set Sessions {}
        set Undecided {}
        set Tags {}
        server_tacky
        tacky account add -acc $ME -password vfdevpass -domain example.local -username vfdev
        tacky account enable -acc $ME
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        waitUntil {[[tacky client $ME] omemo device_id] != 0}
        # Both devices' events come here: -own_device tells whose they are.
        lappend Tags [tacky listen verify <Session> [list apply {{ev} {
            lappend ::test::verify_int::Sessions [dict remove $ev -acc]
        }}]]
        lappend Tags [tacky listen verify <Undecided> [list apply {{ev} {
            lappend ::test::verify_int::Undecided [lmap r [dict get $ev -devices] { dict get $r device }]
        }}]]
    }

    proc cleanup {} {
        variable B
        variable Tags
        foreach t $Tags { catch {tacky unlisten $t} }
        set Tags {}
        if {$B ne ""} { catch {$B omemo retireDevice}; catch {$B destroy} }
        set B ""
        server_tacky_destroy
        variable TwinDir
        if {$TwinDir ne ""} { catch {file delete -force $TwinDir} }
        set TwinDir ""
    }

    # Whether client $c pinned a key for our device $dev (asking for its
    # bundle when not) and holds its seal key.
    proc knows {c dev} {
        variable ME
        set h [$c omemo handle]
        if {[$c omemo Fingerprint $ME $dev] eq ""} {
            foreach p [$c omemo ListedProfiles $ME $dev] { catch {$c omemo FetchBundle $ME $dev $p} }
            return 0
        }
        expr {[$c pte_seal VerifiedKey $h $dev] ne ""}
    }

    # Whether client $c sees our resource $full advertising verify/0.
    proc speaks {c full} {
        variable ME
        variable NS
        set entry [dict getdef [$c presence resources -jid $ME] [jid resource $full] {}]
        expr {$NS in [dict getdef [dict getdef $entry client {}] features {}]}
    }

    # B signs in beside A; each knows the other's keys and sees it speak this.
    proc second {A} {
        variable B
        set B [twin devb devb-[clock microseconds]]
        waitUntil {[$B omemo device_id] != 0}
        set devA [$A omemo device_id]
        set devB [$B omemo device_id]
        waitUntil {[knows $B $devA] && [knows $A $devB]} 45000
        waitUntil {[speaks $B [$A cget -jid]] && [speaks $A [$B cget -jid]]}
        return $B
    }

    # The last <Session> client $c (by its device id) said of session $sid.
    proc last {c sid} {
        variable Sessions
        set dev [$c omemo device_id]
        set out ""
        foreach e $Sessions {
            if {[dict get $e -own_device] == $dev && [dict get $e -sid] eq $sid} { set out $e }
        }
        return $out
    }

    proc state {c sid} {
        set e [last $c $sid]
        expr {$e eq "" ? "" : [dict get $e -state]}
    }

    proc trust {c dev} {
        variable ME
        foreach row [$c omemo trust_list -jid $ME] {
            if {[dict get $row device] == $dev} { return [list [dict get $row trust] [dict get $row verified]] }
        }
        return ""
    }

    # Whether history/0 on client $c counts our device $dev among those it
    # asks and answers (history devices), with no further question.
    proc holds {c dev} {
        expr {$dev in [lmap d [$c history devices] { dict get $d device }]}
    }

    set common {
        -constraints withServer
        -setup { ::test::verify_int::setup }
        -cleanup { ::test::verify_int::cleanup }
    }

    test verify-int-undecided-device-is-told-when-it-comes-online \
        {A, which never decided about B, names B in <Undecided> once B is online and speaks verify/0; B names A the same way} \
        {*}$common \
        -body {
            variable ME
            set A [tacky client $ME]
            set B [second $A]
            set devA [$A omemo device_id]
            set devB [$B omemo device_id]
            waitUntil {[lsearch -exact [join $::test::verify_int::Undecided] $devB] >= 0
                && [lsearch -exact [join $::test::verify_int::Undecided] $devA] >= 0} 30000
            set rows [lmap r [$A verify undecided] { list [dict get $r device] [dict get $r online] }]
            list [expr {[list $devB 1] in $rows}]
        } -result 1

    test verify-int-both-confirm-and-both-are-verified \
        {A starts with B; B opens its session by itself as responder; both show the same eight emoji; once both users confirm each trusts the other, verified, mutual, and history/0 counts the other device on both with nobody asked} \
        {*}$common \
        -body {
            variable ME
            set A [tacky client $ME]
            set B [second $A]
            set devA [$A omemo device_id]
            set devB [$B omemo device_id]
            set sid [dict get [$A verify start -device $devB] sid]
            waitUntil {[state $A $sid] eq "ready" && [state $B $sid] eq "ready"} 30000
            set first [lindex [lmap e $::test::verify_int::Sessions {
                if {[dict get $e -own_device] != $devB} continue; set e }] 0]
            set ea [dict get [last $A $sid] -emoji]
            set eb [dict get [last $B $sid] -emoji]
            $A verify confirm -sid $sid
            settle 1500
            set half [list [trust $A $devB] [trust $B $devA]]
            set histHalf [list [holds $A $devB] [holds $B $devA]]
            $B verify confirm -sid $sid
            waitUntil {[state $A $sid] eq "done" && [state $B $sid] eq "done"} 30000
            list responder [dict get $first -role] same [expr {$ea eq $eb}] n [llength $ea] half $half \
                a [trust $A $devB] b [trust $B $devA] \
                mutual [dict get [last $A $sid] -mutual] [dict get [last $B $sid] -mutual] \
                undecided [expr {$devB in [lmap r [$A verify undecided] { dict get $r device }]}] \
                [expr {$devA in [lmap r [$B verify undecided] { dict get $r device }]}] \
                history $histHalf [holds $A $devB] [holds $B $devA]
        } -result {responder responder same 1 n 8 half {{undecided 0} {undecided 0}} a {trusted 1} b {trusted 1} mutual 1 1 undecided 0 0 history {0 0} 1 1}

    test verify-int-a-mismatch-ends-both \
        {B's user says the emoji differ: both sessions end cancelled mismatch and neither device is trusted} \
        {*}$common \
        -body {
            variable ME
            set A [tacky client $ME]
            set B [second $A]
            set devA [$A omemo device_id]
            set devB [$B omemo device_id]
            set sid [dict get [$A verify start -device $devB] sid]
            waitUntil {[state $A $sid] eq "ready" && [state $B $sid] eq "ready"} 30000
            $B verify cancel -sid $sid -reason mismatch
            waitUntil {[state $A $sid] eq "cancelled"} 30000
            list [dict get [last $A $sid] -reason] [dict get [last $A $sid] -by] \
                [dict get [last $B $sid] -reason] [dict get [last $B $sid] -by] \
                [trust $A $devB] [trust $B $devA]
        } -result {mismatch peer mismatch self {undecided 0} {undecided 0}}
}

cleanupTests
