# A benchmark, not a suite: what a large room costs the client, phase by
# phase, against the in-process peer (mock_conn), no server. By name:
#
#   docker/run.sh bash -c 'cd /src && tclsh9.0 tests/run.tcl -v bench_room.tcl'
#
# Phases, each on the same room of ROOM_N (500) occupants, none of them us:
#   join      the join's presences and ours, as they are read
#   idle      what the join left for the turn's end (told, stored, asked)
#   rejoin    the same join on a fresh stream, idle included: everybody known
#   flood     FLOOD_N (ROOM_N) presences of a changed <show/>, idle included
#   flap      ROOM_N/2 occupants leave with no status code and come back
#             within the grace (a split and healed s2s link)
#   people    one `people` call, as a host makes on <PeopleChanged>
#   leave     half of them leave for good, a turn of the loop after each
# ROOM_KIND says what the room is: `private` (members-only, addresses
# shown, occupant ids: every occupant a member), `anon` (the usual public
# room: occupant ids, no addresses) or `open` (addresses shown to all).
# BENCH_KEYED=1 keeps the store in an encrypted file, as an account has it.
# ROOM_ICNT names a Tcl extension whose `icnt` answers the user-mode
# instructions so far (perf_event_open): figures are then in instructions,
# steady on a loaded machine, not in microseconds of wall time.
# ROOM_PROF=PHASE prints that phase's cost by method (exclusive of what it
# called), ROOM_TOP (25) of them.
# Figures go to stderr as `bench: ...` lines; nothing is asserted about time.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::bench::room {
    variable ROOM big@muc.test.example.com
    variable ME user@test.example.com
    variable rec 0
    variable stack {}
    proc env {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }
    proc say {args} { puts stderr "bench: [join $args]" }

    variable kind [env ROOM_KIND private]
    if {[env ROOM_ICNT ""] ne ""} {
        load [env ROOM_ICNT ""] Icnt
        variable unit "k instr"
        proc now {} { icnt }
    } else {
        variable unit us
        proc now {} { clock microseconds }
    }

    proc features {} {
        variable kind
        set f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2}
        if {$kind eq "private"} { lappend f muc_membersonly }
        if {$kind ne "anon"} { lappend f muc_nonanonymous }
        return $f
    }

    # Occupant $i's presence as a room sends it: caps, a photo's hash, an id.
    proc presence {i args} {
        variable ROOM
        variable kind
        set opts [dict merge {type "" show "" codes {}} $args]
        set item [list -role [expr {[dict get $opts type] eq "" ? "participant" : "none"}] \
            -affiliation [expr {$kind eq "private" ? "member" : "none"}]]
        if {$kind ne "anon"} { lappend item -jid u$i@example.com/r }
        set attrs [list -from $ROOM/nick$i]
        if {[dict get $opts type] ne ""} { lappend attrs -type [dict get $opts type] }
        j presence {*}$attrs {
            if {[dict get $opts show] ne ""} { j show -body [dict get $opts show] }
            j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.com -ver v[expr {$i % 9}]
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ$i
            j x -ns http://jabber.org/protocol/muc#user {
                j item {*}$item
                foreach c [dict get $opts codes] { j status -code $c }
            }
        }
    }

    proc ourPresence {} {
        variable ROOM
        variable ME
        j presence -from $ROOM/me {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -jid $ME/res
                j status -code 110
            }
        }
    }

    # The room asked what it is, answered; and the lists of its members.
    proc answers {} {
        variable ROOM
        variable n
        foreach st [c.conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $ROOM} continue
            set id [xsearch $st -get @id]
            set affil [xsearch $st query -ns http://jabber.org/protocol/muc#admin item -get @affiliation]
            if {$affil ne ""} {
                c.conn feed [j iq -type result -from $ROOM -id $id {
                    j query -ns http://jabber.org/protocol/muc#admin {
                        if {$affil eq "member"} {
                            for {set i 0} {$i < $n} {incr i} { j item -affiliation member -jid u$i@example.com }
                        }
                    }
                }]
            } elseif {[xsearch $st query -ns http://jabber.org/protocol/disco#info -get @node] eq ""
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
                c.conn feed [j iq -type result -from $ROOM -id $id {
                    j query -ns http://jabber.org/protocol/disco#info {
                        j identity -category conference -type text
                        foreach f [features] { j feature -var $f }
                    }
                }]
            }
        }
        c.conn clear
    }

    proc phase {name count body} {
        variable rec
        variable unit
        set rec [expr {[env ROOM_PROF ""] eq $name}]
        set t0 [now]
        uplevel 1 $body
        set el [expr {[now] - $t0}]
        set rec 0
        if {$unit ne "us"} { set el [expr {$el / 1000.0}] }
        say [format "%-8s %6d  %10.0f %s  %8.1f each" $name $count $el $unit [expr {double($el) / $count}]]
    }

    proc wrap {} {
        foreach ns [namespace children ::] {
            if {![string match ::tacky_* $ns] || ![info object isa class $ns]} continue
            foreach m [mock_methods $ns] {
                if {[catch {info class definition $ns $m} def] || [string match *upvar* $def]
                        || [string match *uplevel* $def]} continue
                mock_wrap $ns $m {
                    if {!$::bench::room::rec} { tailcall @O@ {*}$args }
                    set __k @L@
                    set __t0 [::bench::room::now]
                    lappend ::bench::room::stack 0
                    set __c [catch {@O@ {*}$args} __r __o]
                    set __el [expr {[::bench::room::now] - $__t0}]
                    set __inner [lindex $::bench::room::stack end]
                    set ::bench::room::stack [lrange $::bench::room::stack 0 end-1]
                    if {[llength $::bench::room::stack]} {
                        lset ::bench::room::stack end [expr {[lindex $::bench::room::stack end] + $__el}]
                    }
                    incr ::bench::room::self($__k) [expr {$__el - $__inner}]
                    incr ::bench::room::incl($__k) $__el
                    incr ::bench::room::calls($__k)
                    dict incr __o -level
                    return -options $__o $__r
                }
            }
        }
    }

    proc report {} {
        variable self
        variable incl
        variable calls
        set total 0
        set rows [lmap {k v} [array get self] { incr total $v; list $k $v }]
        foreach r [lrange [lsort -integer -decreasing -index 1 $rows] 0 [env ROOM_TOP 25]-1] {
            lassign $r k v
            say [format "  %-42s %5.1f %%  incl %5.1f %%  %7d calls" $k \
                [expr {100.0 * $v / $total}] [expr {100.0 * $incl($k) / $total}] $calls($k)]
        }
    }
}

set ::bench::room::extra {}
if {[::bench::room::env BENCH_KEYED 0]} {
    set ::bench::room::path /tmp/bench-room-[pid].aps
    foreach f [glob -nocomplain $::bench::room::path*] { file delete $f }
    set ::bench::room::extra [list -store-path $::bench::room::path -rawkey [::tacky::crypto::random 32]]
}

test bench-room {a large room, phase by phase, timed} \
    {*}[tacky_env -mock conn -backend-client [list -host test.example.com \
        -username user -password pass -resource res {*}$::bench::room::extra] \
        -bound-jid user@test.example.com/res \
        -extra-cleanup {
            if {[info exists ::bench::room::path]} {
                foreach f [glob -nocomplain $::bench::room::path*] { catch {file delete $f} }
            }
        }] \
    -body {
        namespace eval ::bench::room {
            set n [env ROOM_N 500]
            set fl [env FLOOD_N $n]
            update
            c.conn clear
            say "room of $n, $kind[expr {[env BENCH_KEYED 0] ? {, on disk} : {}}]"
            set in [lmap i [lseq $n] { presence $i }]
            set away [lmap i [lseq $fl] { presence [expr {$i % $n}] show [lindex {away dnd xa} [expr {$i / $n % 3}]] }]
            set half [expr {$n / 2}]
            set out [lmap i [lseq $half] { presence $i type unavailable }]
            if {[env ROOM_PROF ""] ne ""} { wrap }
            proc enter {} {
                variable ROOM
                c muc join -jid $ROOM -nick me
                answers
            }
            enter
            phase join $n {
                foreach p $in { c.conn feed $p }
                c.conn feed [ourPresence]
            }
            phase idle $n { update; answers; update }
            c.conn clear
            c.conn fire_ready 0
            update
            if {![c muc is_joined -jid $ROOM]} { enter }
            phase rejoin $n {
                foreach p $in { c.conn feed $p }
                c.conn feed [ourPresence]
                update; answers; update
            }
            phase flood $fl { foreach p $away { c.conn feed $p }; update }
            phase flap $half {
                foreach p $out { c.conn feed $p }
                foreach p [lrange $in 0 $half-1] { c.conn feed $p }
                update
            }
            phase people 1 { c muc people -jid $ROOM }
            phase leave $half { foreach p $out { c.conn feed $p; update } }
            say "occupants at the end: [llength [c muc occupants -jid $ROOM]]"
            if {[env ROOM_PROF ""] ne ""} { report }
        }
        expr 1
    } -result 1
