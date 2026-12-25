# A benchmark, not a suite: what Megolm costs one device, on the mock
# connection and megolm_fixture.tcl, no server. By name:
#
#   docker/run.sh bash -c 'cd /src && tclsh9.0 tests/run.tcl -v bench_megolm.tcl'
#
# MEGOLM_ROOMS (2 50 500): the rooms' members, us included, each other one
# with two devices of its own keys. For each: a line of ours that shares the
# key, the next lines of ours, a member's lines read. Then to-device messages
# read (an empty table of those seen, a full one), and a session read to its
# 1,000th message and past the 4,096th.
# MEGOLM_ICNT names a Tcl extension whose `icnt` answers the user-mode
# instructions so far: figures are then in instructions, steady on a loaded
# machine. MEGOLM_PROF=1 adds each phase's cost by method.
# Figures go to stderr as `bench: ...` lines; nothing is asserted about time.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::megolmfixture

namespace eval ::bench::megolm {
    proc env {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }
    variable prof [env MEGOLM_PROF 0]
    if {[env MEGOLM_ICNT ""] ne ""} {
        load [env MEGOLM_ICNT ""] Icnt
        proc now {} { icnt }
    } else {
        proc now {} { return 0 }
    }
    variable stack {}
    array set calls {}
    array set incl {}
    array set self {}
    proc enter {l} { variable stack; lappend stack [list $l [now] 0] }
    proc leave {} {
        variable stack
        variable calls
        variable incl
        variable self
        lassign [lindex $stack end] l i0 kids
        set stack [lrange $stack 0 end-1]
        set d [expr {[now] - $i0}]
        incr calls($l)
        incr incl($l) $d
        incr self($l) [expr {$d - $kids}]
        if {[llength $stack]} { lset stack end 2 [expr {[lindex $stack end 2] + $d}] }
    }
    # SCRIPT, doing N of a thing: its cost each.
    proc measure {name n script} {
        variable prof
        foreach a {calls incl self} { array unset ::bench::megolm::$a }
        set i0 [now]
        set t0 [clock microseconds]
        uplevel 1 $script
        set i1 [now]
        set t1 [clock microseconds]
        puts stderr [format "bench: %-44s n=%-5d %9.0f k instr each %8.2f ms wall each" $name $n \
            [expr {($i1 - $i0) / 1000.0 / $n}] [expr {($t1 - $t0) / 1000.0 / $n}]]
        if {!$prof} return
        variable calls
        variable incl
        variable self
        set l {}
        foreach k [array names self] { lappend l [list $k $calls($k) $incl($k) $self($k)] }
        foreach e [lrange [lsort -integer -decreasing -index 3 $l] 0 17] {
            lassign $e k c i s
            puts stderr [format "bench:    %-40s %8.1f calls %9.0f incl %9.0f self" $k [expr {double($c) / $n}] \
                [expr {$i / 1000.0 / $n}] [expr {$s / 1000.0 / $n}]]
        }
    }
    if {$prof} {
        foreach t {::tacky_matrix ::tacky_muc} {
            foreach m [mock_methods $t] {
                if {[catch {info class definition $t $m} d] || [string match *uplevel* $d] || [string match *upvar* $d]} continue
                mock_wrap $t $m {
                    ::bench::megolm::enter @L@
                    try { {*}@O@ {*}$args } finally { ::bench::megolm::leave }
                }
            }
        }
    }

    # A member no client plays: its bare JID, two devices, their items.
    proc member {i} {
        set bare u$i@montague.lit
        set out [dict create bare $bare devs {}]
        foreach r {a b} {
            set acc [::tacky::olm account new]
            set id [::tacky::olm account identity $acc]
            set mx [::mgx::G user_id $bare]
            set dev [::mgx::G device_id $bare $r [dict get $id ed25519]]
            ::tacky::olm account generate_fallback_key $acc
            set keys [::mgx::M jtext [::mgx::M device_keys $acc $mx $dev]]
            set fb [::mgx::M jtext [::mgx::M fallback_key_json $acc $mx $dev]]
            dict set ::mgx::Pep $bare $::mgx::NS $dev [j item -id $dev {
                j device -ns $::mgx::NS -id $dev { j keys -body $keys; j fallback -body $fb }
            }]
            dict set out devs $r [dict create acc $acc dev $dev mx $mx curve [dict get $id curve25519] ed [dict get $id ed25519]]
        }
        return $out
    }
    # A to-device message of TYPE CONTENT from device D (of BARE) to c, on
    # the Olm session H (made from c's fallback key when "").
    proc olm {bare d hVar type content} {
        upvar 1 $hVar h
        set own [c matrix own_keys]
        if {$h eq ""} {
            set fb [::mgx::M jparse [c matrix FallbackText]]
            set key [::mgx::M jval $fb [lindex [::mgx::M jkeys $fb] 0] key]
            set h [::tacky::olm session outbound [dict get $d acc] [dict get $own curve25519] $key]
        }
        set plain [::mgx::M olm_wrap [dict get $d mx] [dict get $d ed] [dict get $own mxid] [dict get $own ed25519] $type $content]
        set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
        set body [::mgx::M jtext [::mgx::M olm_event [dict get $d curve] [dict get $own curve25519] [dict get $enc type] [dict get $enc body]]]
        j message -from $bare/a -to $::mgx::JULIET -type chat -id t[incr ::bench::megolm::n] {
            j to-device -ns $::mgx::NS -type m.room.encrypted -txn t$::bench::megolm::n {
                j device -id [::mgx::dev c] -body $body
            }
        }
    }
    variable n 0
    # A line of device D's group session G in ROOM, under the nick NICK.
    proc line {d g room roomId nick} {
        set oid l[incr ::bench::megolm::n]
        set c [::mgx::M jobj msgtype [::mgx::M jstr m.text] body [::mgx::M jstr [string repeat "word " 16]] \
            net.process-one.xmpp-id [::mgx::M jstr $oid]]
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mgx::M megolm_wrap $roomId m.room.message $c]]]
        set ev [::mgx::M jtext [::mgx::M megolm_event [dict get $d curve] [dict get $d dev] [::tacky::olm group id $g] $ct]]
        j message -from $room/$nick -to [::mgx::full c] -type groupchat -id $oid {
            j body -body "Encrypted message"
            j event -ns $::mgx::NS -type m.room.encrypted -body $ev
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j stanza-id -ns urn:xmpp:sid:0 -id s$oid -by $room
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick
        }
    }
}

set ::bench::common [::mgx::makeEnv]

foreach size [::bench::megolm::env MEGOLM_ROOMS {2 50 500}] {
    test bench-room-$size {} {*}$::bench::common -body {
        ::mgx::up c
        set members [dict create $::mgx::JULIET owner]
        set us {}
        set k 0
        for {set i 1} {$i < $size} {incr i} {
            lappend us [::bench::megolm::member $i]
            dict set members u$i@montague.lit member
        }
        set room $::mgx::ROOM
        ::mgx::room $room $members
        ::mgx::join c $room
        foreach u $us {
            set nick n[incr k]
            c conn feed [::mgx::occPresence $room $nick [dict get $u bare]/a member]
        }
        ::mgx::pump
        c matrix set_encrypted -jid $room
        ::mgx::pump 2000
        # The pump is the peer's cost: what is measured is run by hand.
        set go {
            for {set r 0} {$r < 60} {incr r} {
                update
                set w [c conn get_written]
                c conn clear
                foreach s $w {
                    if {[dict get $s tag] eq "iq"} { ::mgx::iq c $s }
                }
                if {![llength $w]} break
            }
        }
        # The longest the event loop stood still meanwhile, by a timer of 1 ms.
        set ::bench::last [clock microseconds]
        set ::bench::stall 0
        proc ::bench::beat {} {
            set now [clock microseconds]
            set ::bench::stall [expr {max($::bench::stall, $now - $::bench::last)}]
            set ::bench::last $now
            set ::bench::timer [after 1 ::bench::beat]
        }
        ::bench::beat
        set ::bench::gone 0
        ::bench::megolm::measure "room $size: our line that shares the key" 1 {
            c message send -chat $room?join -body "first"
            while {!$::bench::gone} {
                vwait ::bench::last
                set w [c conn get_written]
                c conn clear
                # The peer's part in slices too, so its cost is no stop of ours.
                foreach s $w {
                    if {[dict get $s tag] eq "iq"} { after 0 [list ::mgx::iq c $s] }
                    if {[dict get $s tag] eq "message" && [xsearch $s event -get node] ne ""} { set ::bench::gone 1 }
                }
            }
        }
        after cancel $::bench::timer
        puts stderr [format "bench: room %d: the longest stop of the loop %19.1f ms" $size [expr {$::bench::stall / 1000.0}]]
        eval $go
        set n 20
        ::bench::megolm::measure "room $size: our next lines" $n {
            for {set i 0} {$i < $n} {incr i} { c message send -chat $room?join -body "line $i"; update; c conn clear }
        }
        set u [lindex $us 0]
        set d [dict get $u devs a]
        set g [::tacky::olm group new]
        set id [c matrix RoomOf $room]
        set h ""
        c conn feed [::bench::megolm::olm [dict get $u bare] $d h m.room_key \
            [::mgx::M room_key $id [::tacky::olm group id $g] [::tacky::olm group session_key $g]]]
        update
        set ls {}
        for {set i 0} {$i < 100} {incr i} { lappend ls [::bench::megolm::line $d $g $room $id n1] }
        ::bench::megolm::measure "room $size: a member's lines read" 100 {
            foreach s $ls { c conn feed $s; update }
        }
        set rows [llength [::mgx::rows c $room?join]]
        # The same lines in the clear, for what is not Megolm's.
        set ls {}
        for {set i 0} {$i < 100} {incr i} {
            lappend ls [j message -from $room/n1 -to [::mgx::full c] -type groupchat -id p$i {
                j body -body [string repeat "word " 16]
                j origin-id -ns urn:xmpp:sid:0 -id p$i
                j stanza-id -ns urn:xmpp:sid:0 -id sp$i -by $room
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-n1
            }]
        }
        ::bench::megolm::measure "room $size: the same in the clear" 100 {
            foreach s $ls { c conn feed $s; update }
        }
        set rows
    } -result 121
}

test bench-to-device {} {*}$::bench::common -body {
    ::mgx::up c
    set u [::bench::megolm::member 1]
    set d [dict get $u devs a]
    set h ""
    c conn feed [::bench::megolm::olm [dict get $u bare] $d h m.dummy [::mgx::M jobj]]
    ::mgx::pump
    foreach full {0 1} {
        if {$full} {
            set seen {}
            for {set i 0} {$i < 4096} {incr i} { dict set seen [format %032x [expr {$i * 7919}]] 1 }
            c matrix Put tdseen $seen
        }
        set ss {}
        for {set i 0} {$i < 50} {incr i} {
            set g [::tacky::olm group new]
            lappend ss [::bench::megolm::olm [dict get $u bare] $d h m.room_key \
                [::mgx::M room_key !x:montague.lit [::tacky::olm group id $g] [::tacky::olm group session_key $g]]]
        }
        ::bench::megolm::measure "a room key read, [expr {$full ? {4,096 marks kept} : {few marks kept}}]" 50 {
            foreach s $ss { c conn feed $s; update }
        }
    }
    c matrix KeyCount megolm_in
} -result 100

test bench-long-session {} {*}$::bench::common -body {
    ::mgx::up c
    set k megolm_in/!x:y/s
    foreach have {10 100 1000 4096} {
        set seen {}
        for {set i 0} {$i < $have} {incr i} { dict set seen $i "\$[expr {1766000000000000 + $i}]" }
        c matrix Put $k [dict create pickle [string repeat A 400] seen $seen]
        ::bench::megolm::measure "an index noted, $have noted before" 10 {
            for {set i 0} {$i < 10} {incr i} { c matrix NoteSeen $k [expr {$have + $i}] "\$1766000000$i" }
        }
    }
} -result {}

# A sign-in: every contact's keys read again (each one's node is told), 100 of
# them, each in 10 of 50 rooms of 20.
test bench-sign-in {} {*}$::bench::common -body {
    ::mgx::up c
    set me [::mgx::mxid c]
    set us {}
    for {set i 0} {$i < 100} {incr i} { lappend us [::bench::megolm::member $i] }
    for {set r 0} {$r < 50} {incr r} {
        set members [dict create $me join]
        for {set k 0} {$k < 20} {incr k} { dict set members [dict get [lindex $us [expr {($r * 20 + $k) % 100}]] devs a mx] join }
        c matrix Put room/!r$r:x [dict create jid r$r@rooms.capulet.lit native 1 direct 0 encrypted 1 algorithm "" members $members]
    }
    set answers [lmap u $us {
        set bare [dict get $u bare]
        list [dict get $u devs a mx] $bare [j iq -type result -from $bare {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::mgx::NS { dict for {id item} [dict get $::mgx::Pep $bare $::mgx::NS] { j #as-is $item } }
            }
        }]
    }]
    foreach what {first unchanged} {
        set ::_emitted {}
        ::bench::megolm::measure "a contact's keys read, $what" 100 {
            foreach a $answers { c matrix OnNativeItems {*}[lrange $a 0 1] list ok [lindex $a 2]; update }
        }
        puts stderr "bench:    <Members> told: [llength [::mgx::events matrix <Members>]]"
    }
    ::bench::megolm::measure "the walk for a contact's rooms" 100 {
        foreach a $answers { c matrix RoomsOf [lindex $a 0] }
    }
    ::bench::megolm::measure "a room's members told to the host (20)" 50 {
        for {set r 0} {$r < 50} {incr r} { c matrix members -jid r$r@rooms.capulet.lit }
    }
    c matrix KeyCount device
} -result 201

cleanupTests
