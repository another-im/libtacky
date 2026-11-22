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

# The lookups as they were (b6a88d6f), over MOD's keys by a glob.
namespace eval ::perfx::old {
    proc devicesOf {mod mxid} {
        set out {}
        foreach k [$mod Keys \[d\]evice/$mxid/*] { lappend out [lindex [split $k /] end] [$mod Get $k] }
        return $out
    }
    proc deviceByCurve {mod mxid curve} {
        foreach {dev d} [devicesOf $mod $mxid] {
            if {[dict get $d curve25519] eq $curve} { return [list $dev $d] }
        }
        return {}
    }
    proc senderUntrusted {mod fp} {
        if {$fp eq ""} { return 0 }
        foreach k [$mod Keys {[d]evice/*}] {
            set d [$mod Get $k]
            if {[dict get $d ed25519] ne $fp} continue
            if {[dict get $d trust] eq "blocked"} { return 1 }
            set mxid [join [lrange [split $k /] 1 end-1] /]
            if {[dict get $d trust] ne "verified" && [dict getdef [$mod Get user/$mxid] verified 0]} { return 1 }
            return 0
        }
        return 0
    }
    proc roomOfSession {mod sid} {
        foreach k [$mod Keys {[m]egolm_in/*}] {
            if {[string range $k end-[string length $sid] end] eq "/$sid"} {
                return [string range $k 10 end-[expr {[string length $sid] + 1}]]
            }
        }
        return ""
    }
}

test perf-x01-b-a-new-module-over-the-same-store-answers-as-the-glob-from-the-indexes-load-built \
    {the state of the tests above (slashes in device and session ids, an empty device id, a shared ed25519 key, rows taken out) read back by a new module: Keys, DevicesOf, senderUntrusted, DeviceByCurve and RoomOfSession answer what the glob over every row answers, and still walk only their own rows} \
    {*}$::mxg::common -body {
        ::perfx::fill c 3000
        set ops {}
        foreach {dev trust} {B verified A unverified a/b blocked "" unverified} {
            lappend ops [c matrix PutOp device/@ann:x.org/$dev \
                [dict create ed25519 E-$dev curve25519 C-$dev trust $trust verified_by ""]]
        }
        lappend ops [c matrix PutOp device/@ann:x.org/a [dict create ed25519 SHARED curve25519 CC trust verified verified_by ""]] \
            [c matrix PutOp device/@zed:x.org/Z [dict create ed25519 SHARED curve25519 CZ trust blocked verified_by ""]] \
            [c matrix PutOp device/@amy:x.org/P [dict create ed25519 EP curve25519 CC trust verified verified_by ""]] \
            [c matrix PutOp user/@amy:x.org [dict create verified 1]] \
            [c matrix PutOp megolm_in/!w:x.org/ab/cd+ef [dict create first_index 0]] \
            [c matrix PutOp megolm_in/!v:x.org/cd+ef [dict create first_index 0]] \
            [c matrix PutOp olm/C-B/x/y [dict create last_used 0]]
        [c store] commit $ops
        [c store] commit [list [c matrix DelOp device/@ann:x.org/B] [c matrix DelOp megolm_in/!r9:x.org/S9] \
            [c matrix DelOp olm/C7/s7]]
        # A new module over the same store, as a restart builds it.
        c matrix destroy
        set m [tacky_matrix c.matrix2 -client c]
        set bad {}
        foreach p {device/* device/@ann:x.org/* device/@ann:x.org/a/* device//* olm/* olm/C-B/* olm/C-B/x/*
                olm/C7/* megolm_in/* megolm_in/!w:x.org/* megolm_in/!w:x.org/ab/* megolm_in/!r9:x.org/* user/* nope/*} {
            if {[$m Keys $p] ne [$m Keys \[[string index $p 0]\][string range $p 1 end]]} { lappend bad $p }
        }
        foreach u {@ann:x.org @amy:x.org @zed:x.org @u5:x.org @nobody:x.org} {
            if {[$m DevicesOf $u] ne [::perfx::old::devicesOf $m $u]} { lappend bad devices $u }
            foreach cv {CC CZ C-a/b C-B C5 none} {
                if {[$m DeviceByCurve $u $cv] ne [::perfx::old::deviceByCurve $m $u $cv]} { lappend bad curve $u $cv }
            }
        }
        foreach fp {SHARED EP E-a/b E-B E-A E5 none ""} {
            if {[$m senderUntrusted x $fp] ne [::perfx::old::senderUntrusted $m $fp]} { lappend bad trust $fp }
        }
        foreach sid {cd+ef ab/cd+ef S9 S17 w:x.org/ab/cd+ef none ""} {
            if {[$m RoomOfSession $sid] ne [::perfx::old::roomOfSession $m $sid]} { lappend bad room $sid }
        }
        set walks {}
        foreach s {
            {$m DevicesOf @ann:x.org} {$m Keys olm/C5/*} {$m DeviceByCurve @amy:x.org CC}
            {$m senderUntrusted x SHARED} {$m RoomOfSession S17}
        } {
            lappend walks [expr {[lindex [::perfx::scanned $s] 1] < 100}]
        }
        list $bad $walks [$m RoomOfSession cd+ef] [$m senderUntrusted x SHARED]
    } -cleanup [concat {catch {c.matrix2 destroy};} [dict get $::mxg::common -cleanup]] \
    -result {{} {1 1 1 1 1} !v:x.org 0}

# X02 ---- the reverse lookups ------------------------------------------------------

test perf-x02-a-rows-sender-trust-a-curve-and-a-sessions-room-are-found-without-walking-every-row \
    {senderUntrusted, DeviceByCurve and RoomOfSession over a state of 3000 users find their row through an index; two devices of one ed25519 key: the first in key order decides, as the walk had it; a session id with slashes finds its room} \
    {*}$::mxg::common -body {
        ::perfx::fill c 3000
        [c store] commit [list \
            [c matrix PutOp device/@zed:x.org/Z [dict create ed25519 SHARED curve25519 CZ trust blocked verified_by ""]] \
            [c matrix PutOp device/@amy:x.org/Y [dict create ed25519 SHARED curve25519 CY trust unverified verified_by ""]] \
            [c matrix PutOp user/@amy:x.org [dict create verified 1]] \
            [c matrix PutOp device/@amy:x.org/Q [dict create ed25519 EQ curve25519 CC trust verified verified_by ""]] \
            [c matrix PutOp device/@amy:x.org/P [dict create ed25519 EP curve25519 CC trust verified verified_by ""]] \
            [c matrix PutOp megolm_in/!w:x.org/ab/cd+ef [dict create first_index 0]]]
        set out {}
        foreach {s want} {
            {c matrix senderUntrusted x SHARED} 1
            {c matrix senderUntrusted x EQ} 0
            {c matrix senderUntrusted x nobody} 0
            {c matrix DeviceByCurve @amy:x.org CC} {P}
            {c matrix DeviceByCurve @zed:x.org CC} {}
            {c matrix RoomOfSession ab/cd+ef} !w:x.org
            {c matrix RoomOfSession cd+ef} !w:x.org/ab
            {c matrix RoomOfSession S17} !r17:x.org
            {c matrix RoomOfSession none} {}
        } {
            lassign [::perfx::scanned $s] r n
            lappend out [expr {[lindex $r 0] eq $want && $n < 100}]
        }
        # The shared key's first row in key order is @amy's: unverified on a
        # verified user. Blocked, @zed's would have answered the same; trust
        # it and the answer turns.
        c matrix Put device/@amy:x.org/Y [dict create ed25519 SHARED curve25519 CY trust verified verified_by ""]
        lappend out [c matrix senderUntrusted x SHARED]
        c matrix Del device/@amy:x.org/Y
        lappend out [c matrix senderUntrusted x SHARED]
    } -result {1 1 1 1 1 1 1 1 1 0 1}

# A forwarded room key's sender as OnRoomKey and OnMegolm name it: the
# first user whose device has both keys, over USERS.
proc ::perfx::sender {users curve ed} {
    foreach u $users {
        set f [c matrix DeviceByCurve $u $curve]
        if {[llength $f] && [dict get [lindex $f 1] ed25519] eq $ed} { return [list $u [lindex $f 0]] }
    }
    return {}
}

test perf-x02-b-a-forwarded-keys-sender-is-the-one-every-user-row-would-name \
    {over 3000 users, the sender of a curve25519/ed25519 pair found among the few users UsersByCurve names is the one the walk over every user/ row found (a DeviceByCurve, a glob over the state, per user): an mxid with a "/" (whose devices a shorter mxid's glob also takes in), an mxid with a glob character, a key two users' devices share, unknown keys} \
    {*}$::mxg::common -body {
        ::perfx::fill c 3000
        set ops {}
        foreach {key val} {
            user/@a {verified 0}
            user/@a/b:x.org {verified 0}
            device/@a/b:x.org/D {ed25519 EX curve25519 CX trust unverified verified_by ""}
            user/@c/d:x.org {verified 0}
            device/@c/d:x.org/E {ed25519 EY curve25519 CY trust unverified verified_by ""}
            user/@g*:x.org {verified 0}
            device/@gz:x.org/G {ed25519 EG curve25519 CG trust unverified verified_by ""}
            user/@p:x.org {verified 0}
            device/@p:x.org/P {ed25519 E5 curve25519 C5 trust unverified verified_by ""}
        } { lappend ops [c matrix PutOp $key $val] }
        [c store] commit $ops
        set all [lmap uk [c matrix Keys {[u]ser/*}] { string range $uk 5 end }]
        set out {}
        foreach {curve ed} {CX EX CY EY CG EG C5 E5 C5 EP C17 E17 CX EY none none} {
            set old [::perfx::sender $all $curve $ed]
            set users [c matrix UsersByCurve $curve]
            lappend out [expr {[::perfx::sender $users $curve $ed] eq $old && [llength $users] <= 3}]
        }
        lappend out [::perfx::sender [c matrix UsersByCurve CX] CX EX] [::perfx::sender [c matrix UsersByCurve CY] CY EY] \
            [::perfx::sender [c matrix UsersByCurve CG] CG EG]
    } -result {1 1 1 1 1 1 1 1 {@a D} {@c/d:x.org E} {@g*:x.org G}}

# X06 ---- the key backup -----------------------------------------------------------

proc ::mxg::bk_sessions {} {
    set n 0
    dict for {room ss} [dict getdef $::mxg::BkKeys $::mxg::BkCur {}] { incr n [dict size $ss] }
    return $n
}

test perf-x06-a-backup-pump-with-every-session-up-looks-at-none-of-them \
    {with 2000 more sessions all marked on the backup, a pump looks at none of them (it checked every one each time) and the status counts them without a walk; a new session still goes up} \
    {*}[::mxg::makeEnv {} {set ::mxg::BackupOn 1}] -constraints olmBinding -body {
        ::mxg::up c
        ::mxg::pump
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "hello"
        ::mxg::pump
        set B [set [lindex [c.matrix info vars Backup] 0]]
        set v [dict get [c matrix backup_status] version]
        set mops {}
        set bops {}
        for {set i 0} {$i < 2000} {incr i} {
            lappend mops [c matrix PutOp megolm_in/!f$i:x.org/F$i [dict create first_index 0]]
            lappend bops [$B PutOp up/!f$i:x.org/F$i [dict create v $v first 0]]
        }
        [c store] commit $mops
        [c store] commit $bops
        set ::perfx::isUp 0
        trace add execution ::tacky_matrixbackup::Snit_methodIsUp enter {apply {args { incr ::perfx::isUp }}}
        $B Pump
        trace remove execution ::tacky_matrixbackup::Snit_methodIsUp enter {apply {args { incr ::perfx::isUp }}}
        set looked $::perfx::isUp
        lassign [::perfx::scanned {c matrix backup_status}] st n
        set before [::mxg::bk_sessions]
        c message send -chat $::mxg::BOBJID -body "a new session"
        ::mxg::pump
        list [expr {$looked < 10}] [expr {$n < 100}] [dict get $st total] [dict get $st backed_up] \
            [expr {[::mxg::bk_sessions] - $before}] \
            [expr {[dict get [c matrix backup_status] backed_up] == [dict get [c matrix backup_status] total]}]
    } -result {1 1 2001 2001 1 1}

# ---- shared by X03 and X04: the MUC service's rig ----------------------------------

# The rig of mucservice_rig.tcl, in a namespace of its own (its global
# `iq` would shadow the client's).
namespace eval ::perfx::muc {
    variable D muc.example.test
    variable ROOM r1@muc.example.test
    variable H ""
    variable M ""
    proc onEvent {h ev} {}
    proc settle {ms} {
        set ::perfx::muc::settled 0
        after $ms {set ::perfx::muc::settled 1}
        vwait ::perfx::muc::settled
    }
    proc up {} {
        variable D
        variable ROOM
        variable H
        variable M
        fakepeer create ::perfx::muc::peer -domain $D -component-secret s3cret
        set H [tacky::xmpp::component new -domain $D -secret s3cret -host 127.0.0.1 \
            -port [peer port] -command ::perfx::muc::onEvent -backoff {50}]
        set M [tacky::xmpp::mucservice::mem new]
        tacky::xmpp::mucservice::mem room $M $ROOM {name "Room One"}
        tacky::xmpp::mucservice::mem member $M $ROOM owner@example.test owner
        tacky::xmpp::mucservice serve $H [tacky::xmpp::mucservice::mem backend $M]
        tacky::xmpp::component connect $H
        peer wait ready 2000
        settle 50
        peer forget
    }
    proc cleanup {} {
        variable H
        variable M
        catch {tacky::xmpp::mucservice unserve $H}
        catch {tacky::xmpp::component destroy $H}
        catch {peer destroy}
        catch {tacky::xmpp::mucservice::mem destroy $M}
    }
    proc xml {s} { peer send-xml $s }
    proc gather {{ms 250}} {
        set out {}
        while 1 {
            set e [peer wait stanza $ms]
            if {$e eq ""} break
            lappend out [lindex $e 1]
        }
        return $out
    }
}

namespace eval ::perfx {
    # N users in room r1, each with one session.
    proc crowd {n} {
        for {set i 0} {$i < $n} {incr i} {
            muc::xml "<presence from='u$i@example.test/r' to='$muc::ROOM/U$i' id='j$i'><x xmlns='http://jabber.org/protocol/muc'/></presence>"
        }
        muc::gather 400
    }
}

# X03 ---- an occupant's sessions -------------------------------------------------

namespace eval ::perfx {
    variable walked 0
    proc onRGet {cmd code result op} {
        variable walked
        if {[lindex $cmd 2] eq "sessions"} { incr walked [dict size $result] }
    }
    # The session entries SCRIPT fetched whole (RGet K sessions).
    proc walked {script} {
        variable walked 0
        trace add execution ::tacky::xmpp::mucservice::RGet leave ::perfx::onRGet
        try {
            uplevel 1 $script
        } finally {
            trace remove execution ::tacky::xmpp::mucservice::RGet leave ::perfx::onRGet
        }
        return $walked
    }
}

test perf-x03-a-status-change-walks-the-sessions-once-not-once-per-session \
    {30 occupants of one session each: the presence of one the backend gave no JID goes to all 30 as before (its session's JID where the room shows it), fetching the room's sessions about once a receiver (each receiver's presence fetched them all and walked them to the occupant's first session); a leave and a kick take its sessions out of the index too} \
    -cleanup ::perfx::muc::cleanup -body {
        namespace upvar ::perfx::muc H H ROOM ROOM
        ::perfx::muc::up
        ::perfx::crowd 30
        set k [::tacky::xmpp::mucservice::K $H $ROOM ""]
        # An occupant the backend names no JID for (the memory backend
        # names one): its sessions say it.
        ::tacky::xmpp::mucservice::RSet $k [list occ u28@example.test jid] ""
        set n [::perfx::walked {
            foreach to [::tacky::xmpp::mucservice::Sessions $k] {
                lappend ps [::tacky::xmpp::mucservice::OccPresence $H $k u28@example.test $to]
            }
        }]
        set jids [lsort -unique [lmap p $ps { xsearch $p x item -get @jid }]]
        ::perfx::muc::xml "<presence from='u28@example.test/r' to='$ROOM/U28' type='unavailable'/>"
        ::perfx::muc::gather
        set kicked [::tacky::xmpp::mucservice::MidOf $k u4@example.test/r]
        ::tacky::xmpp::mucservice::Remove $H $k u4@example.test 307
        list [expr {$n <= 2 * 30}] [llength $ps] $jids \
            [tacky::xmpp::mucservice sessions $H $ROOM -mid u28@example.test] \
            [tacky::xmpp::mucservice sessions $H $ROOM -mid u4@example.test] $kicked \
            [tacky::xmpp::mucservice sessions $H $ROOM -mid u5@example.test] \
            [llength [tacky::xmpp::mucservice sessions $H $ROOM]]
    } -result {1 30 {{} u28@example.test/r} {} {} u4@example.test u5@example.test/r 28}

# X04 ---- occupant ids ------------------------------------------------------------

namespace eval ::perfx {
    variable oids 0
    proc onOid {args} { variable oids; incr oids }
    # How many occupant ids SCRIPT asked for.
    proc oids {script} {
        variable oids 0
        trace add execution ::tacky::xmpp::mucservice::OccupantId enter ::perfx::onOid
        try {
            uplevel 1 $script
        } finally {
            trace remove execution ::tacky::xmpp::mucservice::OccupantId enter ::perfx::onOid
        }
        return $oids
    }
}

test perf-x04-a-message-with-no-mention-asks-no-occupant-id \
    {in a room of 30, the mentions of five groupchat messages with none ask no occupant id (each asked the room's every id); a mention by occupant id still names its member, in a message reflected as before} \
    -cleanup ::perfx::muc::cleanup -body {
        namespace upvar ::perfx::muc H H ROOM ROOM M M
        ::perfx::muc::up
        ::perfx::crowd 30
        set k [::tacky::xmpp::mucservice::K $H $ROOM ""]
        set id0 [tacky::xmpp::mucservice occupant_id $H $ROOM u7@example.test]
        set n [::perfx::oids {
            for {set i 0} {$i < 5} {incr i} {
                set node [::tacky::core::xml::parse "<message xmlns='jabber:component:accept' type='groupchat' from='u1@example.test/r' to='$ROOM' id='m$i'><body>hi $i</body></message>"]
                lappend none [::tacky::xmpp::mucservice::Mentions $H $k $node]
            }
        }]
        ::perfx::muc::xml "<message type='groupchat' from='u2@example.test/r' to='$ROOM' id='m9'><body>U7!</body><mention xmlns='urn:xmpp:mentions:0' occupantid='$id0'/></message>"
        ::perfx::muc::gather
        ::perfx::muc::settle 50
        set ms [lindex [lindex [tacky::xmpp::mucservice::mem calls $M reflected] end] end]
        list $n $none [llength [tacky::xmpp::mucservice::mem calls $M reflected]] \
            [lmap m $ms { list [dict get $m kind] [dict getdef $m mid ""] }]
    } -result {0 {{} {} {} {} {}} 1 {{user u7@example.test}}}

# X05 ---- the component's event queue ----------------------------------------------

namespace eval ::perfx {
    variable slices 0
    proc onLrange {cmd op} {
        variable slices
        if {![catch {llength [lindex $cmd 1]} n] && $n > 100} { incr slices }
    }
}

test perf-x05-a-burst-of-events-is-delivered-without-slicing-the-queue-per-event \
    {1000 events queued, each of the first 1000 delivered queuing one more: all 2000 reach the handler in order, the queue sliced a few times (it was sliced, and its rest copied, per event)} \
    -body {
        set ::perfx::seen {}
        set ::perfx::n 0
        set H [tacky::xmpp::component new -domain x.example.test -secret s -host 127.0.0.1 -port 1 \
            -command {apply {{h ev} {
                if {[dict getdef $ev type ""] ne "perf"} return
                lappend ::perfx::seen [dict get $ev i]
                if {[incr ::perfx::n] <= 1000} {
                    ::tacky::xmpp::component::Emit $h [dict create type perf i [expr {999 + $::perfx::n}]]
                }
                if {$::perfx::n == 2000} { set ::perfx::done 1 }
            }}}]
        for {set i 0} {$i < 1000} {incr i} {
            ::tacky::xmpp::component::Emit $H [dict create type perf i $i]
        }
        set ::perfx::slices 0
        trace add execution ::lrange enter ::perfx::onLrange
        after 5000 {set ::perfx::done 0}
        vwait ::perfx::done
        trace remove execution ::lrange enter ::perfx::onLrange
        tacky::xmpp::component destroy $H
        set inOrder 1
        for {set i 0} {$i < 2000} {incr i} {
            if {[lindex $::perfx::seen $i] != $i} { set inOrder 0; break }
        }
        list [llength $::perfx::seen] $inOrder [expr {$::perfx::slices < 50}]
    } -result {2000 1 1}

# X10 ---- the MIME reader ----------------------------------------------------------

# The readers as they were (b6a88d6f), to hold the new ones to.
namespace eval ::perfx::old {
    proc QpDecode {bytes} {
        set out ""
        foreach line [split [string map {"\r\n" "\n"} $bytes] "\n"] {
            set soft 0
            set line [string trimright $line " \t"]
            if {[string index $line end] eq "="} {
                set soft 1
                set line [string range $line 0 end-1]
            }
            set n [string length $line]
            for {set i 0} {$i < $n} {incr i} {
                set c [string index $line $i]
                if {$c eq "=" && $i + 2 < $n + 1 && [string is xdigit -strict [string range $line [expr {$i+1}] [expr {$i+2}]]]} {
                    append out [binary decode hex [string range $line [expr {$i+1}] [expr {$i+2}]]]
                    incr i 2
                } else {
                    append out $c
                }
            }
            if {!$soft} { append out "\r\n" }
        }
        if {[string range $out end-1 end] eq "\r\n"} { set out [string range $out 0 end-2] }
        return $out
    }
    proc SplitParts {body boundary} {
        set lines [split $body "\n"]
        set parts {}
        set cur {}
        set in 0
        set delim "--$boundary"
        foreach line $lines {
            set l [string trimright $line "\r \t"]
            if {$l eq "$delim--"} {
                if {$in} { lappend parts [join $cur "\n"] }
                set in 0
                set cur {}
                break
            }
            if {$l eq $delim} {
                if {$in} { lappend parts [join $cur "\n"] }
                set in 1
                set cur {}
                continue
            }
            if {$in} { lappend cur $line }
        }
        if {$in && [llength $cur]} { lappend parts [join $cur "\n"] }
        lmap p $parts { regsub {\r?\n?$} $p "" }
    }
    # A random string of N pieces drawn from PIECES.
    proc random {pieces n} {
        set s ""
        for {set i 0} {$i < $n} {incr i} {
            append s [lindex $pieces [expr {int(rand() * [llength $pieces])}]]
        }
        return $s
    }
}

test perf-x10-quoted-printable-and-multipart-read-as-before-on-random-input \
    {3000 random bodies each (soft breaks, escapes cut short, "=" at line ends, CRLF and LF, delimiter lines with padding, near-delimiters, a close, none, an unterminated part): QpDecode and SplitParts answer what the old readers answered} \
    -body {
        expr {srand(20261122)}
        set M ::tacky::xmpp::chatmail::mime
        set qp {a b = =3D =3 =4g =A0 =0d =\n =\r\n " " \t \r \n \r\n x== =F}
        set mp {a " " \t \r \n \r\n --B --B-- --Bx -- B - "\n--B\n" "\r\n--B\r\n" "\n--B  \t\r\n" "\n--B--\n" "--B\r" x}
        set bad {}
        for {set i 0} {$i < 3000} {incr i} {
            set s [::perfx::old::random $qp [expr {int(rand() * 30)}]]
            if {[${M}::QpDecode $s] ne [::perfx::old::QpDecode $s]} { lappend bad qp $s }
            set s [::perfx::old::random $mp [expr {int(rand() * 30)}]]
            if {[${M}::SplitParts $s B] ne [::perfx::old::SplitParts $s B]} { lappend bad mp $s }
        }
        set bad
    } -result {}

test perf-x10-a-long-body-is-read-by-its-escapes-and-delimiters-not-by-its-bytes \
    {a quoted-printable body of 3000 lines of 70 characters takes Tcl commands by its lines, not its characters; a multipart body of three parts over 3000 lines takes them by its delimiter lines (it split and joined every line); both answer as the old readers} \
    -body {
        set M ::tacky::xmpp::chatmail::mime
        set line [string repeat "abcdefghij" 7]
        set body [string repeat "$line=3D\r\n" 3000]
        set c0 [info cmdcount]
        set q [${M}::QpDecode $body]
        set qn [expr {[info cmdcount] - $c0}]
        set part [string repeat "$line\r\n" 1000]
        set mp "preamble\r\n--B\r\n$part--B\r\n$part--B\r\n$part--B--\r\nepilogue"
        set c0 [info cmdcount]
        set parts [${M}::SplitParts $mp B]
        set pn [expr {[info cmdcount] - $c0}]
        list [expr {$qn < 3000 * 50}] [expr {$q eq [::perfx::old::QpDecode $body]}] \
            [expr {$pn < 500}] [llength $parts] [expr {$parts eq [::perfx::old::SplitParts $mp B]}]
    } -result {1 1 1 3 1}

cleanupTests
