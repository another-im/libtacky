# Benchmarks of worker X's findings of the performance audit of 2026-11-22
# (perfbench.tcl): the Matrix module's state lookups and reverse lookups,
# the MUC service's sessions and occupant ids, the component's event
# queue, the Matrix key backup's pump and the chatmail MIME reader. Run
# directly, from tests/client:
#
#   PERF_SIZE=small tclsh9.0 bench_perf_x.tcl
#
# The account's store is a file on disk under a raw key (SQLCipher), as a
# real one is, under _build/perf_x/.

set ::px_here [file dirname [file normalize [info script]]]
set ::px_root [file dirname [file dirname $::px_here]]
foreach d [list [file join $::px_root tacky] \
        {*}[lsort [glob -nocomplain -type d [file join $::px_root _build ext *]]] \
        $::px_here [file join $::px_root tests driver]] {
    lappend auto_path $d
}
cd $::px_here
source [file join $::px_here perfbench.tcl]
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::xmpp::component
package require tacky::xmpp::mucservice
package require tacky::xmpp::chatmail

set ::px_work [file join $::px_root _build perf_x [pid]-[clock microseconds]]

# The client, made once on first use: an account whose store is on disk.
proc px_client {} {
    if {[info exists ::_client] && $::_client ne ""} { return $::_client }
    file mkdir $::px_work
    set env [tacky_env -mock conn -backend-client [list \
        -host test.example.com -username user -password pass -resource res \
        -store-path [file join $::px_work store.aps] -rawkey [::tacky::crypto::random 32] \
        -data-dir [file join $::px_work data]] \
        -extra-setup {set ::_client c}]
    uplevel #0 [dict get $env -setup]
    return $::_client
}

# ---- shared by X01 and X02 -----------------------------------------------------

# A Matrix state of N users: each a user row, one device, one Olm session
# and one inbound Megolm session (4N rows), written in one transaction,
# and a room of the first M of them.
proc px_matrix {c n m} {
    set ops {}
    for {set i 0} {$i < $n} {incr i} {
        lappend ops [$c matrix PutOp device/@u$i:x.org/D$i \
            [dict create ed25519 E$i curve25519 C$i trust unverified verified_by ""]]
        lappend ops [$c matrix PutOp user/@u$i:x.org [dict create verified 0]]
        lappend ops [$c matrix PutOp olm/C$i/s$i [dict create last_used $i]]
        lappend ops [$c matrix PutOp megolm_in/!r$i:x.org/S$i [dict create first_index 0]]
    }
    set members [dict create]
    for {set i 0} {$i < $m} {incr i} { dict set members @u$i:x.org join }
    lappend ops [$c matrix PutOp room/!big:x.org [dict create jid big@mx.example encrypted 1 members $members]]
    [$c store] commit $ops
}

# X01 ---------------------------------------------------------------------

perf::case X01 "Matrix ChatTrust of one room (DevicesOf per member, as a send's plan) -- N = Matrix users in the state (state rows = 4xN, room members = N/10)" \
    {small 500 big 12500 insane 250000} {
    set c [px_client]
    px_matrix $c $n [expr {$n / 10}]
} {
    $c matrix ChatTrust !big:x.org
}

# The module's state read back as an account's start does (Load): the
# rows, and the indexes built over them where the tree has them.
perf::case X01b "matrix module load -- N = state rows (N/4 users of 4 rows each)" \
    {small 2000 big 50000 insane 1000000} {
    set c [px_client]
    if {[incr ::px_rows($n)] == 1} { px_matrix $c [expr {$n / 4}] 1 }
    # As a new module's: nothing read yet.
    foreach v {St Ns Sub Ed Curve Sfx JidRoom} {
        foreach var [c.matrix info vars $v] { if {[namespace tail $var] eq $v} { set $var {} } }
    }
} {
    c.matrix Load
}

# X02 ---------------------------------------------------------------------

perf::case X02 "Matrix senderUntrusted and RoomOfSession, 50 lookups each -- N = Matrix users in the state (state rows = 4xN)" \
    {small 500 big 12500 insane 250000} {
    set c [px_client]
    px_matrix $c $n 1
    expr {srand(7)}
    set picks [lmap i [lrepeat 50 0] { expr {int(rand() * $n)} }]
} {
    foreach i $picks {
        $c matrix senderUntrusted x E$i
        $c matrix RoomOfSession S$i
    }
}

# ---- shared by X03 and X04: a served MUC room ----------------------------------

# A MUC service on a component that never connects (nothing is sent), its
# room r1 holding N occupants of one session each, written into the
# room's state as joins leave it.
proc px_room {n} {
    set H [tacky::xmpp::component new -domain muc.example.test -secret s -host 127.0.0.1 -port 1 \
        -command {apply {args {}}}]
    tacky::xmpp::mucservice serve $H {apply {args {}}}
    set k [::tacky::xmpp::mucservice::K $H r1@muc.example.test ""]
    set setSession [expr {[llength [info commands ::tacky::xmpp::mucservice::SessionSet]]
        ? "::tacky::xmpp::mucservice::SessionSet" : ""}]
    for {set i 0} {$i < $n} {incr i} {
        # No JID from the backend: a presence names the occupant's session.
        ::tacky::xmpp::mucservice::RSet $k [list occ u$i@example.test] [dict create nick U$i jid "" \
            affiliation none role participant hats {} last 0 virtual 0 show "" status "" protected 0 seesjids ""]
        ::tacky::xmpp::mucservice::RSet $k [list nicks u$i] u$i@example.test
        set s [dict create mid u$i@example.test nick U$i]
        if {$setSession ne ""} {
            $setSession $k u$i@example.test/r $s
        } else {
            ::tacky::xmpp::mucservice::RSet $k [list sessions u$i@example.test/r] $s
        }
    }
    list $H $k
}

# X03 -------------------------------------------------------------------------

perf::case X03 "MUC service: the last-joined occupant's presence broadcast to the room -- N = sessions in the room (one per occupant)" \
    {small 50 big 2000 insane 20000} {
    lassign [px_room $n] H k
} {
    ::tacky::xmpp::mucservice::Broadcast $H $k u[expr {$n - 1}]@example.test
}

# X04 -------------------------------------------------------------------------

perf::case X04 "MUC service: the mentions of 100 reflected groupchat messages -- N = occupants in the room" \
    {small 50 big 2000 insane 20000} {
    lassign [px_room $n] H k
    set node [::tacky::core::xml::parse "<message xmlns='jabber:component:accept' type='groupchat' from='u1@example.test/r' to='r1@muc.example.test' id='m1'><body>hello there</body></message>"]
} {
    for {set i 0} {$i < 100} {incr i} { ::tacky::xmpp::mucservice::Mentions $H $k $node }
}

# X05 ---------------------------------------------------------------------

perf::case X05 "component: an event burst, each of the first N delivered queuing one more -- N = events queued (2xN delivered)" \
    {small 100 big 10000 insane 200000} {
    set H [tacky::xmpp::component new -domain x.example.test -secret s -host 127.0.0.1 -port 1 \
        -command [list apply {{n h ev} {
            if {[dict getdef $ev type ""] ne "perf"} return
            if {[incr ::px_n] <= $n} { ::tacky::xmpp::component::Emit $h [dict create type perf] }
            if {$::px_n == 2 * $n} { set ::px_done 1 }
        }} $n]]
    set ::px_n 0
} {
    for {set i 0} {$i < $n} {incr i} { ::tacky::xmpp::component::Emit $H [dict create type perf] }
    vwait ::px_done
}

# X06 ---------------------------------------------------------------------

perf::case X06 "Matrix key backup: a second pump and the status, every session already up -- N = inbound Megolm sessions (and up markers)" \
    {small 2000 big 50000 insane 500000} {
    set c [px_client]
    set ops {}
    for {set i 0} {$i < $n} {incr i} {
        lappend ops [$c matrix PutOp megolm_in/!r[expr {$i % 500}]:x.org/S$i [dict create first_index 0]]
    }
    [$c store] commit $ops
    set B [set [lindex [c.matrix info vars Backup] 0]]
    set ops [list [$B PutOp backup [dict create version 1 public PUB secret "" off 0]]]
    for {set i 0} {$i < $n} {incr i} {
        lappend ops [$B PutOp up/!r[expr {$i % 500}]:x.org/S$i [dict create v 1 first 0]]
    }
    [$c store] commit $ops
    c matrix SetA registered 1
    set [lindex [$B info vars Live] 0] 1
    set [lindex [$B info vars State] 0] ready
    # The pump after start-up, which looks at every session once.
    $B Pump
} {
    $B Pump
    $B Status
}

# X10 ---------------------------------------------------------------------

perf::case X10 "chatmail MIME: parse of a multipart message of 3 quoted-printable parts -- N = message size in MiB" \
    {small 1 big 16 insane 256} {
    set line "[string repeat "abcdefghij" 7]=3D"
    set part [string repeat "$line\r\n" [expr {($n << 20) / 3 / 75}]]
    set head "Content-Type: text/plain\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
    set msg "Content-Type: multipart/mixed; boundary=\"B\"\r\n\r\npreamble\r\n"
    for {set i 0} {$i < 3} {incr i} { append msg "--B\r\n$head$part" }
    append msg "--B--\r\n"
    set ::tacky::xmpp::chatmail::mime::MAX_BYTES [expr {[string length $msg] + 1}]
} {
    ::tacky::xmpp::chatmail::mime::parse $msg
}
