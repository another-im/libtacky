# A benchmark, not a suite: the CPU an account catch-up spends per archived
# stanza, against the in-process peer (mock_conn), no server. Named bench_*,
# so `run.tcl` never picks it up by itself; run it by name:
#
#   docker/run.sh bash -c 'cd /src && tclsh9.0 tests/run.tcl -v bench_catchup_page.tcl'
#
# Knobs: BENCH_N (1000) results of the account archive per round,
# BENCH_ROOMS (4) rooms of BENCH_ROOM_N (250) results each, BENCH_HISTORY
# (20000) older rows stored first, BENCH_REPS (3) rounds, each with fresh
# ids. The account's mix is a desktop's after a night away, plain (no
# OMEMO, whose decryption tacky-omemo's own benchmarks time): messages from
# ten peers asking receipts and markers, our other device's receipts,
# markers and replies, the peers' receipts and markers for those, reactions
# and corrections. Round 0's rooms are a first join (the newest page
# alone); the later rounds walk every room forward as a reconnect does, so
# compare those. BENCH_PROF=1 prints the CPU by method (exclusive of the
# methods it called, the wrapping's own cost included) and the store's
# statements by text, BENCH_PRIM=1 the calls and time of jid, xsearch and
# the node writer (and of the procs BENCH_PRIM_PROCS names, comma-separated),
# BENCH_SHAPES=1 xsearch's calls by their arguments.
# Figures go to stderr as `bench: ...` lines; nothing is asserted about
# time (ROBOTS.md).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::bench::page {
    variable ME user@test.example.com
    proc env {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }
    proc say {args} { puts stderr "bench: [join $args]" }
    proc cpu {} {
        set f [open /proc/self/stat]
        set s [read $f]
        close $f
        set s [string range $s [expr {[string last ")" $s] + 2}] end]
        expr {([lindex $s 11] + [lindex $s 12]) * 10}
    }
    proc stamp {us} {
        clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%S -gmt 1
    }

    # The result node of archive id $sid at $us wrapping $msg.
    proc result {sid us msg} {
        j result -ns urn:xmpp:mam:2 -id $sid {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [stamp $us]
                j #as-is $msg
            }
        }
    }

    # The account archive's mix, $n results from $us0 on, ids under $tag.
    proc accountPage {tag n us0} {
        variable ME
        set out {}
        set mine {}
        set theirs {}
        for {set i 0} {$i < $n} {incr i} {
            set us [expr {$us0 + $i * 1000000}]
            set peer peer[expr {$i % 10}]@test.example.com
            set sid $tag-s$i
            set r [expr {$i % 20}]
            if {$r < 8 || [llength $theirs] == 0} {
                # A peer's message, asking a receipt and a marker.
                set id $tag-p$i
                lappend theirs [list $peer $id]
                set m [j message -from $peer/phone -to $ME -type chat -id $id -xml:lang en {
                    j body -body "line $i from $peer: [string repeat x [expr {20 + $i % 60}]]"
                    j request -ns urn:xmpp:receipts
                    j markable -ns urn:xmpp:chat-markers:0
                    j origin-id -ns urn:xmpp:sid:0 -id $id
                    j stanza-id -ns urn:xmpp:sid:0 -by $ME -id $sid
                }]
            } elseif {$r < 12} {
                # Our other device's receipt and marker for one of them.
                lassign [lindex $theirs end] p id
                set m [j message -from $ME/desk -to $p/phone -type chat -id $tag-r$i {
                    j received -ns urn:xmpp:receipts -id $id
                    j received -ns urn:xmpp:chat-markers:0 -id $id
                    j store -ns urn:xmpp:hints
                    j stanza-id -ns urn:xmpp:sid:0 -by $ME -id $sid
                }]
            } elseif {$r < 14} {
                # A reply of ours from the other device.
                lassign [lindex $theirs end] p id
                set oid $tag-o$i
                lappend mine [list $p $oid]
                set m [j message -from $ME/desk -to $p -type chat -id $oid {
                    j body -body "a reply of ours $i"
                    j request -ns urn:xmpp:receipts
                    j markable -ns urn:xmpp:chat-markers:0
                    j origin-id -ns urn:xmpp:sid:0 -id $oid
                    j stanza-id -ns urn:xmpp:sid:0 -by $ME -id $sid
                }]
            } elseif {$r < 16 && [llength $mine]} {
                # The peer's receipt and marker for it.
                lassign [lindex $mine end] p oid
                set m [j message -from $p/phone -to $ME/desk -type chat -id $tag-m$i {
                    j received -ns urn:xmpp:receipts -id $oid
                    j displayed -ns urn:xmpp:chat-markers:0 -id $oid
                    j store -ns urn:xmpp:hints
                    j stanza-id -ns urn:xmpp:sid:0 -by $ME -id $sid
                }]
            } elseif {$r == 16} {
                # Our <displayed/> from the other device.
                lassign [lindex $theirs end] p id
                set m [j message -from $ME/desk -to $p -type chat -id $tag-d$i {
                    j displayed -ns urn:xmpp:chat-markers:0 -id $id
                    j store -ns urn:xmpp:hints
                    j stanza-id -ns urn:xmpp:sid:0 -by $ME -id $sid
                }]
            } elseif {$r == 17} {
                lassign [lindex $theirs end] p id
                set m [j message -from $p/phone -to $ME -type chat -id $tag-x$i {
                    j reactions -ns urn:xmpp:reactions:0 -id $id {
                        j reaction -body "👍"
                    }
                    j store -ns urn:xmpp:hints
                    j stanza-id -ns urn:xmpp:sid:0 -by $ME -id $sid
                }]
            } else {
                lassign [lindex $theirs end] p id
                set m [j message -from $p/phone -to $ME -type chat -id $tag-e$i {
                    j body -body "corrected $i"
                    j replace -ns urn:xmpp:message-correct:0 -id $id
                    j stanza-id -ns urn:xmpp:sid:0 -by $ME -id $sid
                }]
            }
            lappend out [result $sid $us $m]
        }
        return $out
    }

    proc roomPage {tag room n us0} {
        variable ME
        set out {}
        for {set i 0} {$i < $n} {incr i} {
            set us [expr {$us0 + $i * 1000000}]
            set nick nick[expr {$i % 7}]
            set sid $tag-$i
            set m [j message -from $room/$nick -to $ME/res -type groupchat -id $tag-g$i {
                j body -body "room line $i by $nick: [string repeat y [expr {10 + $i % 50}]]"
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$nick
                j origin-id -ns urn:xmpp:sid:0 -id $tag-g$i
                j stanza-id -ns urn:xmpp:sid:0 -by $room -id $sid
            }]
            lappend out [result $sid $us $m]
        }
        return $out
    }


    # BENCH_PROF=1: the CPU by method, exclusive of the wrapped methods it
    # called, and every SQL statement by its text, over the timed rounds.
    variable rec 0
    proc wrapProf {} {
        variable stack {}
        set cmds {}
        foreach ns [namespace children ::] {
            if {[string match ::tacky_* $ns] || $ns in {::iq ::conn ::jlog_type}} {
                lappend cmds {*}[info commands ${ns}::Snit_method*]
            }
        }
        foreach c $cmds {
            if {[string match *__prof $c]} continue
            set label [string trimleft [namespace qualifiers $c] :]::[string range [namespace tail $c] 11 end]
            rename $c ${c}__prof
            proc $c args [string map [list @O@ [list ${c}__prof] @L@ [list $label]] {
                if {!$::bench::page::rec} { tailcall @O@ {*}$args }
                set t0 [clock microseconds]
                lappend ::bench::page::stack 0
                set c [catch {uplevel 1 [list @O@ {*}$args]} r o]
                set el [expr {[clock microseconds] - $t0}]
                set inner [lindex $::bench::page::stack end]
                set ::bench::page::stack [lrange $::bench::page::stack 0 end-1]
                if {[llength $::bench::page::stack]} {
                    lset ::bench::page::stack end [expr {[lindex $::bench::page::stack end] + $el}]
                }
                incr ::bench::page::self(@L@) [expr {$el - $inner}]
                incr ::bench::page::incl(@L@) $el
                incr ::bench::page::calls(@L@)
                dict incr o -level
                return -options $o $r
            }]
        }
        # The store's statements, timed by text.
        foreach v [$::_client message messagestore info vars db] {
            set db [set $v]
        }
        set cmd [namespace which -command $db]
        rename $cmd ${cmd}__prof
        proc $cmd {sub args} [string map [list @O@ [list ${cmd}__prof]] {
            if {!$::bench::page::rec || $sub ni {eval onecolumn exists}} { tailcall @O@ $sub {*}$args }
            set t0 [clock microseconds]
            set c [catch {uplevel 1 [list @O@ $sub {*}$args]} r o]
            set el [expr {[clock microseconds] - $t0}]
            set k [string range [regsub -all {\s+} [string trim [lindex $args 0]] " "] 0 110]
            incr ::bench::page::sql($k) $el
            incr ::bench::page::sqln($k)
            if {[llength $::bench::page::stack]} {
                lset ::bench::page::stack end [expr {[lindex $::bench::page::stack end] + $el}]
            }
            dict incr o -level
            return -options $o $r
        }]
    }
    # BENCH_PRIM=1: the calls and time of the primitives every module
    # leans on (jid, xsearch, the node writer), by subcommand.
    proc wrapPrim {} {
        set prims {::jid {lindex $args 0} ::xsearch {return xsearch} ::tacky::core::xml::write {return write}}
        foreach p [split [env BENCH_PRIM_PROCS ""] ,] {
            lappend prims ::$p [list return $p]
        }
        foreach {cmd key} $prims {
            rename $cmd ${cmd}__prim
            proc $cmd args [string map [list @O@ [list ${cmd}__prim] @K@ $key] {
                if {!$::bench::page::rec} { tailcall @O@ {*}$args }
                set k [apply {{args} {@K@}} {*}$args]
                set t0 [clock microseconds]
                set c [catch {uplevel 1 [list @O@ {*}$args]} r o]
                incr ::bench::page::prim($k) [expr {[clock microseconds] - $t0}]
                incr ::bench::page::primn($k)
                dict incr o -level
                return -options $o $r
            }]
        }
    }
    proc wrapShapes {} {
        rename ::xsearch ::xsearch__shape
        proc ::xsearch {node args} {
            if {$::bench::page::rec} { incr ::bench::page::shape($args) }
            tailcall ::xsearch__shape $node {*}$args
        }
    }
    proc primReport {} {
        if {[array exists ::bench::page::shape]} {
            set i 0
            foreach k [lsort -command {apply {{a b} { expr {$::bench::page::shape($b) - $::bench::page::shape($a)}}}} [array names ::bench::page::shape]] {
                if {[incr i] > 60} break
                say [format "  shape %7d  %s" $::bench::page::shape($k) $k]
            }
        }
        foreach k [lsort -command {apply {{a b} { expr {$::bench::page::prim($b) - $::bench::page::prim($a)}}}} [array names ::bench::page::prim]] {
            say [format "  prim %-14s %8.1f ms %7d calls" $k [expr {$::bench::page::prim($k) / 1e3}] $::bench::page::primn($k)]
        }
    }
    proc profReport {} {
        set top [env BENCH_TOP 50]
        set tot 0
        foreach k [array names ::bench::page::self] { incr tot $::bench::page::self($k) }
        set sqlt 0
        foreach k [array names ::bench::page::sql] { incr sqlt $::bench::page::sql($k) }
        say [format "-- exclusive, wrapped methods %.0f ms, sql %.0f ms" [expr {$tot / 1e3}] [expr {$sqlt / 1e3}]]
        set i 0
        foreach k [lsort -command {apply {{a b} { expr {$::bench::page::self($b) - $::bench::page::self($a)}}}} [array names ::bench::page::self]] {
            if {[incr i] > $top} break
            say [format "  %8.1f ms excl %8.1f ms incl %7d  %s" [expr {$::bench::page::self($k) / 1e3}] [expr {$::bench::page::incl($k) / 1e3}] $::bench::page::calls($k) $k]
        }
        say "-- sql by text"
        set i 0
        foreach k [lsort -command {apply {{a b} { expr {$::bench::page::sql($b) - $::bench::page::sql($a)}}}} [array names ::bench::page::sql]] {
            if {[incr i] > 25} break
            say [format "  %8.1f ms %6d  %s" [expr {$::bench::page::sql($k) / 1e3}] $::bench::page::sqln($k) $k]
        }
    }

    # The newest MAM query IQ written to $to ("" the account's).
    proc lastQuery {to} {
        set found ""
        foreach stanza [$::_client conn get_written] {
            if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""
                    && [xsearch $stanza -get @to] eq $to} {
                set found $stanza
            }
        }
        return $found
    }

    # Answer the query $iq with $results and a <fin/>.
    proc answer {iq results complete} {
        variable ME
        set iqId [dict get $iq attrs id]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        set to [xsearch $iq -get @to]
        set archive [expr {$to ne "" ? $to : $ME}]
        foreach rn $results {
            dict set rn attrs queryid $qid
            $::_client conn feed [j message -from $archive -to $ME/res { j #as-is $rn }]
        }
        set first [xsearch [lindex $results 0] -get @id]
        set last [xsearch [lindex $results end] -get @id]
        set fa [list -type result -id $iqId]
        if {$to ne ""} { lappend fa -from $to }
        $::_client conn feed [j iq {*}$fa {
            j fin -ns urn:xmpp:mam:2 -complete $complete {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body $first
                    j last -body $last
                }
            }
        }]
    }

    # Walk $results as a forward walk of pages of 250 to $to.
    proc walk {to results} {
        set pages {}
        for {set i 0} {$i < [llength $results]} {incr i 250} {
            lappend pages [lrange $results $i [expr {$i + 249}]]
        }
        set k 0
        foreach p $pages {
            incr k
            answer [lastQuery $to] $p [expr {$k == [llength $pages] ? "true" : "false"}]
        }
    }
}

set ::bench::page::common [tacky_env -mock conn -account $::bench::page::ME]

test bench-catchup-page {the account and its rooms catch up a night's archive, timed} \
    {*}$::bench::page::common \
    -body {
        namespace eval ::bench::page {
            set N [env BENCH_N 1000]
            set NR [env BENCH_ROOMS 4]
            set RN [env BENCH_ROOM_N 250]
            set H [env BENCH_HISTORY 20000]
            set REPS [env BENCH_REPS 3]
            tacky setting set -key messages_from_strangers -value 1
            set base [expr {[clock microseconds] - 90 * 86400 * 1000000}]
            set batch {}
            for {set i 0} {$i < $H} {incr i} {
                set chat peer[expr {$i % 10}]@test.example.com
                lappend by($chat) [dict create timestamp [expr {$base + $i * 1000000}] \
                    chat_jid $chat from_jid $chat/phone body "history $i" \
                    server_id hist$i own_id "" origin_id hist-o$i raw_xml ""]
                if {[llength $by($chat)] >= 500} {
                    $::_client message messagestore store $by($chat)
                    set by($chat) {}
                }
            }
            foreach c [array names by] { if {[llength $by($c)]} { $::_client message messagestore store $by($c) } }
            set us [expr {[clock microseconds] - 30 * 86400 * 1000000}]
            set rooms {}
            for {set r 0} {$r < $NR} {incr r} { lappend rooms room$r@muc.test.example.com }
            if {[env BENCH_PROF 0]} { wrapProf }
            if {[env BENCH_PRIM 0]} { wrapPrim }
            if {[env BENCH_SHAPES 0]} { wrapShapes }
            for {set rep 0} {$rep < $REPS} {incr rep} {
                set acct [accountPage a$rep $N $us]
                set us [expr {$us + $N * 1000000}]
                foreach room $rooms {
                    set rp($room) [roomPage r$rep-$room $room $RN $us]
                }
                set us [expr {$us + $RN * 1000000}]
                if {$rep > 0} { $::_client conn fire_disconnect bench }
                set rec [expr {$rep > 0}]
                set c0 [cpu]; set t0 [clock microseconds]
                $::_client conn configure -bound-jid $ME/res
                $::_client conn fire_ready 0
                walk "" $acct
                set c1 [cpu]; set t1 [clock microseconds]
                foreach room $rooms {
                    $::_client muc join -jid $room -nick me
                    $::_client conn feed [j presence -from $room/me {
                        j x -ns http://jabber.org/protocol/muc#user {
                            j item -role participant -affiliation member
                            j status -code 110
                        }
                    }]
                    walk $room $rp($room)
                }
                set c2 [cpu]; set t2 [clock microseconds]
                say [format "round %d: account %d results %.0f ms cpu (%.1f us each), rooms %d results %.0f ms cpu (%.1f us each); wall %.0f + %.0f ms" \
                    $rep $N [expr {$c1 - $c0}] [expr {($c1 - $c0) * 1000.0 / $N}] \
                    [expr {$NR * $RN}] [expr {$c2 - $c1}] [expr {($c2 - $c1) * 1000.0 / max(1, $NR * $RN)}] \
                    [expr {($t1 - $t0) / 1000.0}] [expr {($t2 - $t1) / 1000.0}]]
            }
            set rec 0
            if {[env BENCH_PROF 0]} { profReport }
            if {[env BENCH_PRIM 0] || [env BENCH_SHAPES 0]} { primReport }
        }
        expr 1
    } -result 1
