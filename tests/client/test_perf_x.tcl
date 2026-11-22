# Algorithmic costs of the Matrix module's state lookups and key backup,
# the MUC service's sessions and occupant ids, the component's event queue
# and the chatmail MIME reader (the perf audit's X findings). Each test
# counts what the old code did once per row, session or byte -- keys a
# `dict keys` walked, session entries fetched, occupant ids, queue slices, Tcl
# commands -- and checks the answers are what they were; nothing here
# times anything (ROBOTS.md).
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::olm
package require tacky::xmpp::matrix
package require tacky::xmpp::chatmail
package require tacky::xmpp::component
package require tacky::xmpp::mucservice
package require tacky::xmpp::mucservice::mem
package require tacky::fakepeer

testConstraint olmBinding [expr {!$::tacky::olm::standin::active}]

# ---- shared by X01, X02 and X06: the Matrix state ---------------------------------

namespace eval ::perfx {
    variable scanned 0
    proc onKeys {cmd op} {
        variable scanned
        if {![catch {dict size [lindex $cmd 1]} n]} { incr scanned $n }
    }
    # SCRIPT's result and how many keys the `dict keys` it ran walked.
    proc scanned {script} {
        variable scanned 0
        trace add execution ::tcl::dict::keys enter ::perfx::onKeys
        try {
            set r [uplevel 1 $script]
        } finally {
            trace remove execution ::tcl::dict::keys enter ::perfx::onKeys
        }
        list $r $scanned
    }
    # The answer the old Keys gave, by a glob over the whole state: the
    # pattern with its namespace's first letter bracketed, which the
    # indexes do not serve.
    proc globbed {cl pattern} {
        $cl matrix Keys \[[string index $pattern 0]\][string range $pattern 1 end]
    }
    # A state of N device rows (one each of N users), N Olm sessions and N
    # inbound Megolm sessions beside the rows a test adds.
    proc fill {cl n} {
        set ops {}
        for {set i 0} {$i < $n} {incr i} {
            lappend ops [$cl matrix PutOp device/@u$i:x.org/D$i \
                [dict create ed25519 E$i curve25519 C$i trust unverified verified_by ""]]
            lappend ops [$cl matrix PutOp user/@u$i:x.org [dict create verified 0]]
            lappend ops [$cl matrix PutOp olm/C$i/s$i [dict create last_used $i]]
            lappend ops [$cl matrix PutOp megolm_in/!r$i:x.org/S$i [dict create first_index 0]]
        }
        [$cl store] commit $ops
    }
}

set ::mxg::common [::mxg::makeEnv]

# X01 ---- the Matrix state's lookups -----------------------------------------------

test perf-x01-a-users-devices-and-a-rooms-trust-are-read-off-an-index-not-a-glob-over-the-state \
    {with 3000 users' devices, sessions and rooms in the state, DevicesOf, the Olm sessions of a curve, a room's Megolm sessions and ChatTrust walk only their own rows (a glob over every row before), and every pattern answers what the glob answers: device ids with slashes, an empty one, rows taken out} \
    {*}$::mxg::common -body {
        ::perfx::fill c 3000
        set ops {}
        foreach {dev trust} {B verified A unverified a/b blocked "" unverified} {
            lappend ops [c matrix PutOp device/@ann:x.org/$dev \
                [dict create ed25519 E-$dev curve25519 C-$dev trust $trust verified_by ""]]
        }
        lappend ops [c matrix PutOp device/@ann:x.org/a [dict create ed25519 x curve25519 y trust verified verified_by ""]]
        lappend ops [c matrix PutOp room/!big:x.org [dict create jid big@mx.example encrypted 1 \
            members [dict create @ann:x.org join @u1:x.org join @u2:x.org join]]]
        [c store] commit $ops
        set out {}
        foreach s {
            {c matrix DevicesOf @ann:x.org}
            {c matrix Keys olm/C7/*}
            {c matrix Keys megolm_in/!r9:x.org/*}
            {c matrix ChatTrust !big:x.org}
            {c matrix Attention !big:x.org}
        } {
            lassign [::perfx::scanned $s] r n
            lappend out [expr {$n < 100}]
        }
        lappend out [lmap {d v} [c matrix DevicesOf @ann:x.org] { set d }] [c matrix ChatTrust !big:x.org]
        set same 1
        foreach p {device/@ann:x.org/* device/@ann:x.org/a/* device/* olm/* olm/C7/* megolm_in/!r9:x.org/*
                user/* room/* device/@nobody:x.org/* device//* nope/*} {
            if {[c matrix Keys $p] ne [::perfx::globbed c $p]} { set same 0; lappend out $p }
        }
        [c store] commit [list [c matrix DelOp device/@ann:x.org/B] [c matrix DelOp device/@ann:x.org/a/b] \
            [c matrix DelOp olm/C7/s7]]
        foreach p {device/@ann:x.org/* device/@ann:x.org/a/* olm/C7/* olm/*} {
            if {[c matrix Keys $p] ne [::perfx::globbed c $p]} { set same 0; lappend out $p }
        }
        lappend out $same [c matrix Keys device/@ann:x.org/*]
    } -result {1 1 1 1 1 {{} A B a b} mixed 1 {device/@ann:x.org/ device/@ann:x.org/A device/@ann:x.org/a}}

cleanupTests
