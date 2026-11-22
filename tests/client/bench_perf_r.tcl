# Benchmarks of round R of the performance audit (2026-11-22): rooms
# (muc.tcl) and MIX channels (mix.tcl). tests/client/perfbench.tcl says how
# they run; each case runs against an account whose store is a file on
# disk under a raw key (SQLCipher), the room traffic fed to the mock
# connection as the server would send it.
#
#   docker/run.sh bash -c 'cd /src/tests/client && PERF_SIZE=small tclsh9.0 bench_perf_r.tcl'
set here [file dirname [file normalize [info script]]]
if {[catch {package require tacky::testhelpers}]} {
    set root [file dirname [file dirname $here]]
    lappend auto_path [file join $root tacky] \
        {*}[lsort [glob -nocomplain -type d [file join $root _build ext *]]] \
        [file join $root tests client] [file join $root tests driver]
    package require tcltest
    package require tacky::testhelpers
}
source [file join $here perfbench.tcl]

# Shared by every case below (R01..R04).
namespace eval ::benchr {
    variable env {}
    variable path ""

    # An account `c` on a store on disk, under a raw key.
    proc up {} {
        variable env
        variable path
        set path /tmp/bench-perf-r-[pid]-[clock microseconds].aps
        set env [tacky_env -mock conn -backend-client [list \
            -host test.example.com -username user -password pass -resource res \
            -store-path $path -rawkey [::tacky::crypto::random 32]]]
        uplevel #0 [dict get $env -setup]
    }
    proc down {} {
        variable env
        variable path
        catch {uplevel #0 [dict get $env -cleanup]}
        foreach f [glob -nocomplain $path*] { catch {file delete $f} }
    }

    proc presence {room nick args} {
        set o [dict merge {role participant affiliation none jid "" self 0 show "" type ""} $args]
        set attrs [list -from $room/$nick]
        if {[dict get $o type] ne ""} { lappend attrs -type [dict get $o type] }
        set item [list -role [dict get $o role] -affiliation [dict get $o affiliation]]
        if {[dict get $o jid] ne ""} { lappend item -jid [dict get $o jid] }
        j presence {*}$attrs {
            if {[dict get $o show] ne ""} { j show -body [dict get $o show] }
            j x -ns http://jabber.org/protocol/muc#user {
                j item {*}$item
                if {[dict get $o self]} { j status -code 110 }
            }
        }
    }

    # Join $room as `me`, a participant and member: the join, its
    # disco#info, our self-presence.
    proc enter {room} {
        c muc join -jid $room -nick me
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
                set q $st
            }
        }
        c.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j feature -var http://jabber.org/protocol/muc
                j feature -var urn:xmpp:occupant-id:0
            }
        }]
        c.conn feed [presence $room me affiliation member self 1]
        c.conn clear
    }

    # $n occupants put straight into a joined room's state (the setup of a
    # case that times something else than their coming in), as ParseItem
    # makes them.
    proc fill {room n} {
        upvar #0 [lindex [c.muc info vars Rooms] 0] R
        set roles {participant participant participant visitor moderator}
        set heads {Ann bob Cat dan Émile zoë}
        set occs [dict get $R($room) occupants]
        dict set R($room) occupants {}
        for {set i 0} {$i < $n} {incr i} {
            set nick [lindex $heads [expr {$i % 6}]][expr {($i * 7919) % ($n + 1)}]_$i
            dict set occs $nick [dict create nick $nick jid u$i@example.com/r \
                role [lindex $roles [expr {$i % 5}]] affiliation none show "" status "" \
                occupant_id id$i hats {}]
        }
        dict set R($room) occupants $occs
    }
}

# R01
perf::case R01 {our status change reflected by every room we are in -- N = occupants per room (rooms = 10 at small, 100 at big and insane)} \
    {small 50 big 2000 insane 10000} {
    benchr::up
    set rooms {}
    for {set r 0} {$r < ($n <= 50 ? 10 : 100)} {incr r} {
        set room room$r@muc.example.com
        benchr::enter $room
        benchr::fill $room $n
        lappend rooms $room
    }
    set refl [lmap room $rooms {
        benchr::presence $room me affiliation member self 1 show away
    }]
    if {$n <= 50} { set perf::reps 20 }
} {
    foreach p $refl { c.conn feed $p }
} {
    benchr::down
}

# R02
perf::case R02 {a room's flood: N occupants come in, then half of them (members) leave -- N = occupants in the one room} \
    {small 300 big 10000 insane 100000} {
    benchr::up
    set keepMax $::tacky_muc::MaxOccupants
    set ::tacky_muc::MaxOccupants [expr {max($keepMax, 2 * $n)}]
    set room flood@muc.example.com
    benchr::enter $room
    set ins {}
    set outs {}
    for {set i 0} {$i < $n} {incr i} {
        lappend ins [benchr::presence $room o$i affiliation member jid u$i@example.com/r]
        if {$i % 2} {
            lappend outs [benchr::presence $room o$i affiliation member \
                jid u$i@example.com/r type unavailable]
        }
    }
} {
    foreach p $ins { c.conn feed $p }
    foreach p $outs { c.conn feed $p }
} {
    set ::tacky_muc::MaxOccupants $keepMax
    benchr::down
}

# R03
perf::case R03 {a MIX channel's flood: N participants join (an event each) and come online -- N = participants in the one channel} \
    {small 300 big 5000 insane 50000} {
    benchr::up
    set keep [list $::tacky_mix::MaxParticipants $::tacky_mix::MaxOnline]
    set ::tacky_mix::MaxParticipants [expr {max($::tacky_mix::MaxParticipants, $n)}]
    set ::tacky_mix::MaxOnline [expr {max($::tacky_mix::MaxOnline, $n)}]
    set ch coven@mix.example.com
    set events {}
    set pres {}
    for {set i 0} {$i < $n} {incr i} {
        lappend events [j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mix:nodes:participants {
                j item -id $i {
                    j participant -ns urn:xmpp:mix:core:1 {
                        j nick -body n$i
                        j jid -body p$i@example.com
                    }
                }
            }
        }]
        lappend pres [dict create participant $i channel $ch resource r \
            jid p$i@example.com/r nick n$i type available show "" status ""]
    }
} {
    foreach e $events { c.mix OnNodeEvent $ch $e }
    foreach p $pres { c.mix NotePresence $ch $p }
} {
    lassign $keep ::tacky_mix::MaxParticipants ::tacky_mix::MaxOnline
    benchr::down
}

# R04
perf::case R04 {people of a room -- N = occupants in the room (no absent)} \
    {small 300 big 10000 insane 100000} {
    benchr::up
    set room big@muc.example.com
    benchr::enter $room
    benchr::fill $room $n
    if {$n <= 300} { set perf::reps 10 }
} {
    c muc people -jid $room
} {
    benchr::down
}
