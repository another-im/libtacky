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
# BENCH_SHAPES=1 xsearch's calls by their arguments. BENCH_SORT=incl
# sorts BENCH_PROF's methods by their inclusive time. BENCH_KEYED=1 runs
# on an encrypted store on disk (below), as a real account does.
# BENCH_DUP=1 walks each round's account results a second time after it,
# every one then a duplicate of a stored row (what the walk meets where the
# catch-up's newest page stored rows first), and prints their cost.
# BENCH_MIX=dump has the account archive mirror the console dump of
# 2026-10-30 instead, OMEMO really encrypted to this device by in-process
# peers (omemo_harness.tcl) and its keys answered by the PEP stand-in: per
# 25 results 7 OMEMO messages of ours from our other device (a double
# envelope, the :2 one keyed besides to BENCH_STALE (10) own devices that
# published once and never answered, a key exchange each on every
# message), 3 body-less :2 heartbeats of that device to this one, 8
# <displayed/> and 2 receipts of ours, 2 OMEMO messages from two peers and
# 3 plain ones; BENCH_ROOMS defaults to 0 there.
# Figures go to stderr as `bench: ...` lines; nothing is asserted about
# time (ROBOTS.md).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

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

    # ---- BENCH_MIX=dump --------------------------------------------------

    # omemo_fake_server's view of the client's connection (as
    # test_omemo_client.tcl's probe).
    snit::type probeType {
        option -client -default ""
        method written {} { return [$options(-client) conn get_written] }
        method feed {stanza} { $options(-client) conn feed $stanza }
        method clear {} { $options(-client) conn clear }
    }

    variable OWN2 777
    variable PEERDEV {peer0@test.example.com 5000 peer1@test.example.com 5001}

    # Answer what the client asked of PEP until a round answers nothing.
    proc settleOmemo {} {
        variable ME
        for {set i 0} {$i < 20} {incr i} {
            update
            if {[srv answer probe $ME] == 0} {
                update
                if {[srv answer probe $ME] == 0} return
            }
        }
    }

    proc publishPeer {h jid dev devs} {
        foreach p {legacy v2} {
            srv put $jid [::xmpp::client::omemo::devicesNode $p] current \
                [::xmpp::client::omemo::deviceListToNode $p $devs]
            srv put $jid [::xmpp::client::omemo::bundlesNode $p $dev] \
                [expr {$p eq "v2" ? $dev : "current"}] \
                [::xmpp::client::omemo::bundleToNode [$h bundle $p]]
        }
    }

    # Peer $h learns this device's bundle under $p from what it published.
    proc learnUs {h p} {
        variable ME
        set dev [$::_client omemo device_id]
        set bundle [srv item $ME [::xmpp::client::omemo::bundlesNode $p $dev] \
                        [expr {$p eq "v2" ? $dev : "current"}]]
        if {$bundle eq ""} { error "no $p bundle of ours published" }
        $h set_bundle $ME $dev [::xmpp::client::omemo::bundleFromNode $bundle $p]
    }

    # What the client wrote to peer $h's account (heartbeats, acks) read by
    # $h, so its sessions with this device are no key exchanges any more.
    proc peerReads {h} {
        foreach s [$::_client conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            set to [xsearch $s -get @to]
            if {$to eq "" || [jid bare $to] ne [$h account_jid]} continue
            foreach e [xsearch $s encrypted] {
                if {![catch {::xmpp::client::omemo::encFromNode $e} enc]} {
                    catch {$h decrypt [jid bare [$::_client cget -jid]] $enc}
                }
            }
        }
    }

    # The devices: ours up and published, our other device (Js2), the
    # stale own ones (bundles on PEP, on our lists, never answering), two
    # peers with OMEMO; every session made live first, as a day of use
    # leaves them.
    proc dumpSetup {} {
        variable ME
        variable OWN2
        variable PEERDEV
        variable peers
        variable stale
        omemo_fake_server create ::srv
        ::bench::page::probeType create ::probe -client $::_client
        $::_client conn configure -bound-jid $ME/res
        $::_client conn fire_ready 0
        settleOmemo
        set dev [$::_client omemo device_id]
        set nstale [env BENCH_STALE 10]
        set stale {}
        set J2 [omemo_peer $ME $OWN2]
        for {set i 0} {$i < $nstale} {incr i} {
            set sd [expr {9001 + $i}]
            set h [omemo_peer $ME $sd]
            foreach p {legacy v2} {
                srv put $ME [::xmpp::client::omemo::bundlesNode $p $sd] \
                    [expr {$p eq "v2" ? $sd : "current"}] \
                    [::xmpp::client::omemo::bundleToNode [$h bundle $p]]
                $J2 set_bundle $ME $sd [::xmpp::client::omemo::bundleFromNode \
                    [srv item $ME [::xmpp::client::omemo::bundlesNode $p $sd] \
                        [expr {$p eq "v2" ? $sd : "current"}]] $p]
            }
            $h destroy
            lappend stale $sd
        }
        publishPeer $J2 $ME $OWN2 [list $dev $OWN2 {*}$stale]
        set peers [dict create]
        foreach {pj pd} $PEERDEV {
            set h [omemo_peer $pj $pd]
            publishPeer $h $pj $pd [list $pd]
            dict set peers $pj $h
            foreach p {legacy v2} {
                $h set_device_list $pj $p [list $pd]
                $h set_device_list $ME $p [list $dev]
                learnUs $h $p
            }
        }
        foreach p {legacy v2} {
            $::_client omemo FetchDevicelist $ME $p [list apply {args {}}]
            foreach {pj pd} $PEERDEV {
                $::_client omemo FetchDevicelist $pj $p [list apply {args {}}]
            }
        }
        settleOmemo
        # Js2 keys this device and the stale ones under :2; under 0.3 only
        # the peers (its 0.3 list of ours has none we can read, as in the dump).
        $J2 set_device_list $ME v2 [list $dev {*}$stale]
        $J2 set_device_list $ME legacy {}
        learnUs $J2 v2
        foreach {pj pd} $PEERDEV {
            foreach p {legacy v2} {
                $J2 set_device_list $pj $p [list $pd]
                $J2 set_bundle $pj $pd [::xmpp::client::omemo::bundleFromNode \
                    [srv item $pj [::xmpp::client::omemo::bundlesNode $p $pd] \
                        [expr {$p eq "v2" ? $pd : "current"}]] $p]
            }
        }
        set ::bench::page::J2 $J2
        # Live, once: Js2's message and each peer's, the key exchanges this
        # device answers; the answers read back by them.
        set n 0
        foreach m [list [ownOmemo live 0 peer0@test.example.com "hello"] \
                [peerOmemo live 1 peer0@test.example.com "hi"] \
                [peerOmemo live 2 peer1@test.example.com "hi"]] {
            $::_client conn feed $m
        }
        settleOmemo
        after 50 {set ::bench::page::_w 1}; vwait ::bench::page::_w
        update
        peerReads $J2
        dict for {pj h} $peers { peerReads $h }
        $::_client conn clear
        say "dump: our device $dev, Js2 $OWN2, [llength $stale] stale own devices"
    }

    # Our other device's OMEMO message to $peer: a double envelope as a
    # dual-stack client writes it.
    proc ownOmemo {tag i peer text} {
        variable ME
        set J2 $::bench::page::J2
        set id $tag-j$i
        set l [$J2 encrypt legacy [list $peer] [encoding convertto utf-8 $text]]
        set v [$J2 encrypt v2 [list $peer] [encoding convertto utf-8 [$J2 envelope $text $peer]]]
        j message -from $ME/js2 -to $peer -type chat -id $id -xml:lang en {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $l enc]]
            j #as-is [::xmpp::client::omemo::encToNode [dict get $v enc]]
            j encryption -ns urn:xmpp:eme:0 -name OMEMO -namespace urn:xmpp:omemo:2
            j store -ns urn:xmpp:hints
            j request -ns urn:xmpp:receipts
            j markable -ns urn:xmpp:chat-markers:0
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        }
    }

    proc peerOmemo {tag i peer text} {
        variable ME
        variable peers
        set h [dict get $peers $peer]
        set id $tag-c$i
        set v [$h encrypt v2 [list $ME] [encoding convertto utf-8 [$h envelope $text $ME]]]
        j message -from $peer/phone -to $ME -type chat -id $id {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $v enc]]
            j encryption -ns urn:xmpp:eme:0 -name OMEMO -namespace urn:xmpp:omemo:2
            j request -ns urn:xmpp:receipts
            j markable -ns urn:xmpp:chat-markers:0
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        }
    }

    # BENCH_MICRO=1: what single steps cost on one result of each kind.
    proc micro {} {
        variable ME
        set c $::_client
        set page [accountPageDump micro 25 [clock microseconds]]
        foreach {label i} {own 0 heartbeat 7 peer 10 plain 12 displayed 15 receipt 23} {
            set rn [lindex $page $i]
            set fwd [lindex [xsearch $rn forwarded -ns urn:xmpp:forward:0] 0]
            set msg [lindex [xsearch $fwd message] 0]
            set xml [::tacky::core::xml::write $rn]
            say [format "micro %-9s %5d bytes: write %.1f us, parse %.1f us, ingressAddresses %.1f us, FindEncrypted %.1f us, hasSealParts %.1f us" \
                $label [string length $xml] \
                [lindex [time {::tacky::core::xml::write $rn} 200] 0] \
                [lindex [time {::tacky::core::xml::parse $xml} 200] 0] \
                [lindex [time {$c ingressAddresses $msg} 200] 0] \
                [lindex [time {$c omemo FindEncrypted $msg} 200] 0] \
                [lindex [time {::xmpp::client::omemo::hasSealParts $msg} 200] 0]]
            set e [$c omemo FindEncrypted $msg]
            if {$e ne ""} {
                say [format "micro %-9s encFromNode %.1f us, xsearch-get-from %.2f us" $label \
                    [lindex [time {::xmpp::client::omemo::encFromNode $e} 200] 0] \
                    [lindex [time {xsearch $msg -get @from} 2000] 0]]
            }
        }
        set J2 $::bench::page::J2
        set env [$J2 envelope "hello there" peer0@test.example.com]
        say [format "micro sce parse %.1f us, unwrap %.1f us, Stamp %.1f us, jid compared %.2f us" \
            [lindex [time {::tacky::xmpp::sce::parse $env} 500] 0] \
            [lindex [time {::tacky::xmpp::sce::unwrap $env -from user@test.example.com -to peer0@test.example.com} 500] 0] \
            [lindex [time {::tacky::xmpp::sce::Stamp 2026-10-30T05:37:28Z} 500] 0] \
            [lindex [time {jid compared user@test.example.com} 2000] 0]]
        say "micro client cmd [namespace origin $c] proc? [llength [info procs [namespace origin $c]]] traces [trace info execution $c] alias [interp alias {} $c]"
        say [format "micro client tier %.2f us, message walkComplete %.2f us, cget -jid %.2f us" [lindex [time {$c tier} 5000] 0] [lindex [time {$c message walkComplete} 5000] 0] [lindex [time {$c cget -jid} 5000] 0]]
        say [format "micro client has %.2f us, client message walkComplete %.2f us, xsearch tag-ns-get %.2f us, OccupantIdOf %.2f us" \
            [lindex [time {$c has polls} 5000] 0] \
            [lindex [time {$c message walkComplete} 5000] 0] \
            [lindex [time {xsearch [lindex $page 12] forwarded -ns urn:xmpp:forward:0 -get tag} 5000] 0] \
            [lindex [time {$c message OccupantIdOf [lindex [xsearch [lindex [xsearch [lindex $page 12] forwarded -ns urn:xmpp:forward:0] 0] message] 0]} 2000] 0]]
        say [format "micro setting get %.1f us, jlog debug %.1f us, ParseTimestamp %.1f us" \
            [lindex [time {$c setting get -key link_previews} 2000] 0] \
            [lindex [time {jlog debug "x y z"} 2000] 0] \
            [lindex [time {ParseTimestamp 2026-10-30T05:37:28.743207Z} 2000] 0]]
    }

    # The dump's mix, $n results from $us0 on, ids under $tag.
    proc accountPageDump {tag n us0} {
        variable ME
        set dev [$::_client omemo device_id]
        set J2 $::bench::page::J2
        set out {}
        set theirs {}
        for {set i 0} {$i < $n} {incr i} {
            set us [expr {$us0 + $i * 1000000}]
            set peer peer[expr {$i % 10}]@test.example.com
            set sid $tag-s$i
            set r [expr {$i % 25}]
            if {$r < 7} {
                set m [ownOmemo $tag $i peer[expr {$i % 2}]@test.example.com \
                    "ours $i: [string repeat z [expr {10 + $i % 70}]]"]
            } elseif {$r < 10} {
                set hb [$J2 heartbeat $ME $dev v2]
                set m [j message -from $ME/js2 -to $ME -type chat {
                    j #as-is [::xmpp::client::omemo::encToNode [dict get $hb enc]]
                    j encryption -ns urn:xmpp:eme:0 -name OMEMO -namespace urn:xmpp:omemo:2
                    j store -ns urn:xmpp:hints
                }]
            } elseif {$r < 12} {
                set m [peerOmemo $tag $i peer[expr {$i % 2}]@test.example.com \
                    "theirs $i: [string repeat t [expr {10 + $i % 50}]]"]
                lappend theirs [list peer[expr {$i % 2}]@test.example.com $tag-c$i]
            } elseif {$r < 15 || [llength $theirs] == 0} {
                set id $tag-p$i
                lappend theirs [list $peer $id]
                set m [j message -from $peer/phone -to $ME -type chat -id $id -xml:lang en {
                    j body -body "line $i from $peer: [string repeat x [expr {20 + $i % 60}]]"
                    j request -ns urn:xmpp:receipts
                    j markable -ns urn:xmpp:chat-markers:0
                    j origin-id -ns urn:xmpp:sid:0 -id $id
                }]
            } elseif {$r < 23} {
                # Our <displayed/>, from Js (some for an id read already).
                lassign [lindex $theirs [expr {-1 - ($r % 3)}]] p id
                if {$id eq ""} { lassign [lindex $theirs end] p id }
                set m [j message -from $ME/js -to $p -type chat -id $tag-d$i {
                    j displayed -ns urn:xmpp:chat-markers:0 -id $id
                    j store -ns urn:xmpp:hints
                }]
            } else {
                lassign [lindex $theirs end] p id
                set m [j message -from $ME/js -to $p/phone -type chat -id $tag-r$i {
                    j received -ns urn:xmpp:receipts -id $id
                    j received -ns urn:xmpp:chat-markers:0 -id $id
                    j store -ns urn:xmpp:hints
                }]
            }
            # The archive's stanza-id, as the server stamps it.
            dict lappend m children [j stanza-id -ns urn:xmpp:sid:0 -by $ME -id $sid]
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
        set by [expr {[env BENCH_SORT excl] eq "incl" ? "incl" : "self"}]
        foreach k [lsort -command [list apply {{by a b} { expr {[set ::bench::page::${by}($b)] - [set ::bench::page::${by}($a)]}}} $by] [array names ::bench::page::self]] {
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

# BENCH_KEYED=1: the account's store a file on disk under a raw key, as
# every real store is (SQLCipher: each page read from the file is
# decrypted and authenticated), not the transient plaintext one; with it
# BENCH_RAW (900) bytes of raw_xml on every history row, near the size a
# real row has (the 2026-10-30 laptop's: 61 MB for 60,000 rows), spread
# over BENCH_CHATS (40) chats in runs of BENCH_CHUNK (25) as an archive walk
# stores them, so a chat's rows are scattered over the file; BENCH_READ=1
# marks every history chat read up to its newest row.
if {[::bench::page::env BENCH_KEYED 0]} {
    set ::bench::page::keyedPath /tmp/bench-keyed-[pid].aps
    foreach f [glob -nocomplain $::bench::page::keyedPath*] { file delete $f }
    set ::bench::page::common [tacky_env -mock conn -backend-client [list \
        -host test.example.com -username user -password pass -resource res \
        -store-path $::bench::page::keyedPath \
        -rawkey [::tacky::crypto::random 32]] \
        -extra-setup {set ::_client c} \
        -extra-cleanup {foreach f [glob -nocomplain $::bench::page::keyedPath*] { catch {file delete $f} }}]
} else {
    set ::bench::page::common [tacky_env -mock conn -account $::bench::page::ME]
}

test bench-catchup-page {the account and its rooms catch up a night's archive, timed} \
    {*}$::bench::page::common \
    -body {
        namespace eval ::bench::page {
            set N [env BENCH_N 1000]
            set DUMP [expr {[env BENCH_MIX ""] eq "dump"}]
            set NR [env BENCH_ROOMS [expr {$DUMP ? 0 : 4}]]
            set RN [env BENCH_ROOM_N 250]
            set H [env BENCH_HISTORY 20000]
            set REPS [env BENCH_REPS 3]
            tacky setting set -key messages_from_strangers -value 1
            set base [expr {[clock microseconds] - 90 * 86400 * 1000000}]
            set batch {}
            set rawPad [string repeat r [env BENCH_RAW [expr {[env BENCH_KEYED 0] ? 900 : 0}]]]
            set h0 [clock milliseconds]
            set keyed [env BENCH_KEYED 0]
            set NC [env BENCH_CHATS [expr {$keyed ? 40 : 10}]]
            set CH [env BENCH_CHUNK [expr {$keyed ? 25 : 500}]]
            for {set i 0} {$i < $H} {incr i} {
                set chat peer[expr {$keyed ? ($i / $CH) % $NC : $i % 10}]@test.example.com
                lappend by($chat) [dict create timestamp [expr {$base + $i * 1000000}] \
                    chat_jid $chat from_jid $chat/phone body "history $i" \
                    server_id hist$i own_id "" origin_id hist-o$i \
                    raw_xml [expr {$rawPad eq "" ? "" : "<message id='hist-o$i'>$rawPad</message>"}]]
                if {[llength $by($chat)] >= $CH} {
                    $::_client message messagestore store $by($chat)
                    set by($chat) {}
                }
            }
            foreach c [array names by] { if {[llength $by($c)]} { $::_client message messagestore store $by($c) } }
            if {[env BENCH_READ 0]} {
                for {set c 0} {$c < $NC} {incr c} {
                    $::_client message messagestore markOwnRead peer$c@test.example.com [expr {$base + $H * 1000000}]
                }
            }
            if {$keyed} {
                set fh [open $keyedPath rb]; set hdr [read $fh 16]; close $fh
                say "keyed store header plaintext? [string match {SQLite format 3*} $hdr]; client store [[$::_client store] db]: cache_size [[[$::_client store] db] onecolumn {PRAGMA cache_size}] cipher [catch {[[$::_client store] db] onecolumn {PRAGMA cipher_version}} cv] $cv"
                say "keyed store: $H history rows in [expr {[clock milliseconds] - $h0}] ms, [file size $keyedPath] bytes"
            }
            # The archive's stamps: a month back, or for the dump's mix two
            # hours, since its OMEMO 2 envelopes carry the <time/> they were
            # made at (now), and one a day or more after its archive stamp
            # is refused as a replay (omemo.tcl OpenEnvelope, SCE_AHEAD):
            # a month back, the mix's own and peer messages never opened.
            set us [expr {[clock microseconds] - ($DUMP ? 2 * 3600 : 30 * 86400) * 1000000}]
            set rooms {}
            for {set r 0} {$r < $NR} {incr r} { lappend rooms room$r@muc.test.example.com }
            if {$DUMP} { dumpSetup }
            if {$DUMP && [env BENCH_MICRO 0]} { micro }
            if {[env BENCH_PROF 0]} { wrapProf }
            if {[env BENCH_PRIM 0]} { wrapPrim }
            if {[env BENCH_SHAPES 0]} { wrapShapes }
            for {set rep 0} {$rep < $REPS} {incr rep} {
                set acct [expr {$DUMP ? [accountPageDump a$rep $N $us] : [accountPage a$rep $N $us]}]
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
                if {[env BENCH_DUP 0]} {
                    # The same results walked again: every one a row
                    # stored already, as the walk finds the rows the
                    # newest page stored.
                    $::_client conn fire_disconnect bench
                    set c3 [cpu]
                    $::_client conn configure -bound-jid $ME/res
                    $::_client conn fire_ready 0
                    walk "" $acct
                    set c4 [cpu]
                    say [format "round %d: account %d duplicates %.0f ms cpu (%.1f us each)" \
                        $rep $N [expr {$c4 - $c3}] [expr {($c4 - $c3) * 1000.0 / $N}]]
                }
            }
            set rec 0
            if {$DUMP} {
                set opened 0; set unread 0
                foreach pj {peer0@test.example.com peer1@test.example.com} {
                    foreach row [$::_client message messagestore rows $pj] {
                        set b [dict getdef $row body ""]
                        if {[string match "ours *" $b] || [string match "theirs *" $b]} { incr opened }
                        if {[dict getdef $row omemo_unreadable 0] || [string match "I sent you*" $b]} { incr unread }
                    }
                }
                say "dump: rows opened $opened, unreadable $unread"
            }
            if {[env BENCH_PROF 0]} { profReport }
            if {[env BENCH_PRIM 0] || [env BENCH_SHAPES 0]} { primReport }
        }
        expr 1
    } -result 1
