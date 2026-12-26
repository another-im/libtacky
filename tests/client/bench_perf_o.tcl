# Benchmarks of round O of the performance audit (2026-11-22): the OMEMO
# module's bookkeeping (omemo.tcl). tests/client/perfbench.tcl says how
# they run; each case runs against an account whose store is a file on
# disk under a raw key (SQLCipher), its identity made against
# omemo_fake_server, what the server sends fed to the mock connection or,
# for one module's share alone, put on the client's bus.
#
#   docker/run.sh bash -c 'cd /src/tests/client && PERF_SIZE=small tclsh9.0 bench_perf_o.tcl'
set here [file dirname [file normalize [info script]]]
if {[catch {package require tacky::testhelpers}]} {
    set root [file dirname [file dirname $here]]
    lappend auto_path [file join $root tacky] \
        {*}[lsort [glob -nocomplain -type d [file join $root _build ext *]]] \
        [file join $root tests client] [file join $root tests driver]
    package require tcltest
    package require tacky::testhelpers
}
package require tacky::omemoharness
source [file join $here perfbench.tcl]

namespace eval ::bencho {
    variable env {}
    variable path ""
    variable JBARE user@test.example.com
    variable ROOM lab@chat.test.example.com
    variable MEMBERS {}
    variable answered
    array set answered {}
    # 1: the fake server's replies wait in `queue` for `trickle`, which
    # feeds them one per turn of the event loop.
    variable trickle 0
    variable queue {}

    tacky::type probe {
        option -client -default ""
        method written {} { return [$options(-client) conn get_written] }
        method feed {stanza} {
            if {$::bencho::trickle} {
                lappend ::bencho::queue $stanza
            } else {
                $options(-client) conn feed $stanza
            }
        }
        method clear {} { $options(-client) conn clear }
    }

    # An account `c` on a store on disk, under a raw key; $before runs
    # before it connects (rows the module reads at their first use), then
    # its OMEMO identity is made.
    proc up {{before ""}} {
        variable env
        variable path
        variable MEMBERS
        set MEMBERS {}
        array unset ::bencho::answered *
        set path /tmp/bench-perf-o-[pid]-[clock microseconds].aps
        set env [tacky_env -mock conn -backend-client [list \
            -host test.example.com -username user -password pass -resource res \
            -store-path $path -rawkey [::tacky::crypto::random 32]]]
        uplevel #0 [dict get $env -setup]
        catch {::srv destroy}
        catch {::bencho::pr destroy}
        omemo_fake_server create ::srv
        probe create ::bencho::pr -client c
        if {$before ne ""} { uplevel #0 $before }
        c conn configure -bound-jid user@test.example.com/res
        c conn fire_ready 0
        settle
    }
    proc down {} {
        variable env
        variable path
        catch {::bencho::pr destroy}
        catch {::srv destroy}
        catch {uplevel #0 [dict get $env -cleanup]}
        foreach f [glob -nocomplain $path*] { catch {file delete $f} }
    }

    # The room's affiliation lists, from MEMBERS.
    proc answerAdmin {} {
        variable answered; variable MEMBERS; variable ROOM
        set n 0
        foreach s [c conn get_written] {
            if {[dict get $s tag] ne "iq"} continue
            set id [xsearch $s -get @id]
            if {[info exists answered($id)]} continue
            set q [lindex [xsearch $s query -ns http://jabber.org/protocol/muc#admin] 0]
            if {$q eq "" || [xsearch $s -get @type] ne "get"} continue
            set answered($id) 1
            incr n
            set want [xsearch $q item -get @affiliation]
            c conn feed [j iq -type result -id $id -from $ROOM {
                j query -ns http://jabber.org/protocol/muc#admin {
                    foreach {jid affil} $MEMBERS {
                        if {$affil eq $want} { j item -affiliation $affil -jid $jid }
                    }
                }
            }]
        }
        return $n
    }

    # The room's service: no gateway.
    proc answerService {} {
        variable ROOM; variable answered
        set domain [jid domain $ROOM]
        set n 0
        foreach st [c conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $domain
                    || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
            set id [xsearch $st -get @id]
            if {[info exists answered($id)]} continue
            set answered($id) 1
            incr n
            c conn feed [j iq -type result -from $domain -id $id {
                j query -ns http://jabber.org/protocol/disco#info { j identity -category conference -type text }
            }]
        }
        return $n
    }

    # The server's answers; a reply whose handling fails counts as one
    # answered (a trust list of tens of thousands of decisions is too big
    # a stanza to publish back: the sync at login refuses it, not ours to
    # time).
    proc answerAll {} {
        variable JBARE
        if {[catch {srv answer ::bencho::pr $JBARE} n]} { set n 1 }
        expr {$n + [answerAdmin] + [answerService]}
    }

    proc settle {} {
        for {set i 0} {$i < 20} {incr i} {
            update
            if {[answerAll] == 0} {
                update
                if {[answerAll] == 0} return
            }
        }
    }

    # As settle, the server's replies fed one at a time with the event loop
    # run after each: every reply read on its own.
    proc trickle {} {
        variable trickle 1
        variable queue {}
        try {
            for {set i 0} {$i < 1000} {incr i} {
                set n [answerAll]
                update
                if {![llength $queue]} {
                    if {$n == 0} return
                    continue
                }
                set q $queue
                set queue {}
                foreach r $q {
                    c conn feed $r
                    update
                }
            }
        } finally {
            set trickle 0
        }
    }

    proc presence {nick real affil {self 0}} {
        variable ROOM
        j presence -from $ROOM/$nick {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick
            j x -ns http://jabber.org/protocol/muc#user {
                if {$real ne ""} {
                    j item -role participant -affiliation $affil -jid $real
                } else {
                    j item -role participant -affiliation $affil
                }
                if {$self} { j status -code 110 }
            }
        }
    }

    # Join ROOM: its disco#info says $features.
    proc enter {features} {
        variable ROOM
        c muc join -jid $ROOM -nick me
        set q ""
        foreach st [c conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $ROOM
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
                set q $st
            }
        }
        c conn feed [j iq -type result -from $ROOM -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Lab
                foreach f $features { j feature -var $f }
            }
        }]
    }

    variable PRIVATE {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous
        urn:xmpp:occupant-id:0 urn:xmpp:sid:0}
    variable PUBLIC {http://jabber.org/protocol/muc muc_open muc_semianonymous urn:xmpp:sid:0}

    # Rows of module $m put in the store in one commit: {key value ...}.
    proc rows {m kv} {
        set acc [c account_id]
        set ops {}
        foreach {k v} $kv {
            lappend ops [::tacky::core::storage::op_module_put_text $acc $m $k $v]
        }
        [c store] commit $ops
    }
}

# O01: joining a private room of n members, three devices each: their
# presences, the member list, each member's device lists fetched and
# answered; what OMEMO tells of the room (its trust list and status) on
# the way.
perf::case O01 {join a private room, its trust list and status told on the way -- N = room members (3 devices each)} \
    {small 20 big 300 insane 3000} {
    ::bencho::up
    set ::bencho::MEMBERS [list $::bencho::JBARE owner]
    for {set i 0} {$i < $n} {incr i} {
        set jid m$i@verona.lit
        lappend ::bencho::MEMBERS $jid member
        srv put $jid [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list 1$i 2$i 3$i]]
    }
    set ::bencho::occ {}
    for {set i 0} {$i < $n} {incr i} {
        lappend ::bencho::occ [::bencho::presence m$i m$i@verona.lit/r member]
    }
} {
    ::bencho::enter $::bencho::PRIVATE
    foreach p $::bencho::occ { c conn feed $p }
    c conn feed [::bencho::presence me user@test.example.com/res owner 1]
    ::bencho::settle
} {
    ::bencho::down
}

# O01w: the same join at its worst for the idle flush: the event loop runs
# after every presence and every reply of the server (its device lists),
# as when each arrives in a read of its own, so no two arrivals share a
# flush. O01 feeds them all and runs the loop once: its best case, one
# flush.
perf::case O01w {join a private room, the loop run after every arrival -- N = room members (3 devices each)} \
    {small 20 big 300 insane 3000} {
    ::bencho::up
    set ::bencho::MEMBERS [list $::bencho::JBARE owner]
    for {set i 0} {$i < $n} {incr i} {
        set jid m$i@verona.lit
        lappend ::bencho::MEMBERS $jid member
        srv put $jid [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list 1$i 2$i 3$i]]
    }
    set ::bencho::occ {}
    for {set i 0} {$i < $n} {incr i} {
        lappend ::bencho::occ [::bencho::presence m$i m$i@verona.lit/r member]
    }
} {
    ::bencho::enter $::bencho::PRIVATE
    foreach p $::bencho::occ {
        c conn feed $p
        update
    }
    c conn feed [::bencho::presence me user@test.example.com/res owner 1]
    update
    ::bencho::trickle
} {
    ::bencho::down
}

# O02: n trust decisions synced (about n other JIDs' devices), then a
# login's worth of device lists: 200 contacts, both profiles each, each a
# change (CompactDecisions judges the contact's, dropping none: a
# verification is kept for good), and a retry of each contact's waiting
# one.
perf::case O02 {200 contacts' device lists (both profiles) at login -- N = stored trust decisions about other JIDs} \
    {small 500 big 20000 insane 300000} {
    ::bencho::up [string map [list @N@ $n] {
        set fp [string repeat ab 32]
        set kv {}
        for {set i 0} {$i < @N@} {incr i} {
            lappend kv [list other$i@verona.lit 1] [dict create fp $fp state trusted ts [expr {1000 + $i}] done 1]
        }
        for {set k 0} {$k < 200} {incr k} {
            lappend kv [list contact$k@verona.lit 9] [dict create fp $fp state trusted ts 5000 done 0]
        }
        ::bencho::rows $::xmpp::client::omemo::DECISION_MODULE $kv
    }]
} {
    for {set k 0} {$k < 200} {incr k} {
        c omemo ApplyDevicelist contact$k@verona.lit legacy [list 1 2]
        c omemo ApplyDevicelist contact$k@verona.lit v2 [list 3]
        c omemo RetryDecisions contact$k@verona.lit
    }
} {
    ::bencho::down
}

# O03: n presences of a public room's occupants (no OMEMO there), handed
# to OMEMO's handler of muc:<Presence> as muc tells them: its share alone.
perf::case O03 {OMEMO's handling of a public room's occupant presences -- N = presences} \
    {small 500 big 20000 insane 200000} {
    ::bencho::up
    ::bencho::enter $::bencho::PUBLIC
    c conn feed [::bencho::presence me user@test.example.com/res none 1]
    ::bencho::settle
} {
    for {set i 0} {$i < $n} {incr i} {
        c omemo OnMucPresence -jid $::bencho::ROOM \
            -occupant [dict create nick p$i jid p$i@verona.lit/r occupant_id occ$i]
    }
} {
    ::bencho::down
}

# O04: n devices with messages keyed to them unanswered (the `unheard`
# row), then 2,000 keys written (a send's per device).
perf::case O04 {2000 message keys counted as unheard -- N = devices with an unheard count already} \
    {small 50 big 3000 insane 50000} {
    ::bencho::up [string map [list @N@ $n] {
        set u {}
        set now [clock seconds]
        for {set i 0} {$i < @N@} {incr i} {
            dict set u [list other$i@verona.lit 1] [dict create n 1 since $now]
        }
        ::bencho::rows $::xmpp::client::omemo::MODULE [list unheard $u]
    }]
} {
    for {set i 0} {$i < 2000} {incr i} {
        c omemo NoteWritten other[expr {$i % $n}]@verona.lit 1
    }
} {
    ::bencho::down
}

# O05: n bundle fetches queued, each asked for again urgently (a send
# waiting on it), then each completed in turn (the queue drained).
perf::case O05 {bundle fetches queued, each asked again urgently, then drained -- N = fetches in the queue} \
    {small 50 big 3000 insane 50000} {
    ::bencho::up
} {
    for {set i 0} {$i < $n} {incr i} { c omemo FetchBundle q$i@verona.lit 1 legacy }
    for {set i 0} {$i < $n} {incr i} { c omemo FetchBundle q$i@verona.lit 1 legacy {} 1 }
    for {set i [expr {$n - 1}]} {$i >= 0} {incr i -1} {
        c.omemo.bundling TakeBundleWaiters [list q$i@verona.lit 1 legacy]
    }
} {
    ::bencho::down
}
