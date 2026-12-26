# A benchmark, not a suite: the account catch-up of some 5,000 archived
# stanzas against a real archive, with the mix a phone finds after a few
# hours away, and where its time goes. Named bench_*, so `run.tcl
# -integration` never picks it up by itself; run it by name against the
# ejabberd rig (its archive pages are 250, as on anotherim-server):
#
#   XMPP_PORT=6222 XMPP_HTTP_PORT=6280 XMPP_COMPONENT_PORT=6347 \
#     LIBTACKY_RUN_ARGS='-e BENCH_ROUNDS=1000' \
#     tests/servers/with_ejabberd.sh tests/servers/in_image.sh \
#     tclsh9.0 tests/run.tcl -v -integration bench_catchup.tcl
#
# BENCH_ROUNDS (default 1000) sets the size, BENCH_DEBUG=1 turns the debug
# log on (to a file), as a host with logging on runs, and BENCH_CONSOLE=1
# the account's XML console, BENCH_BYTES=1 counts the results' bytes (at
# a cost inside the stanza timing), and BENCH_MIX=merged has the receipts
# and <received/> markers sent as AutoReceipt sends them since 2026-10-12,
# BENCH_HISTORY=N puts N rows of older history in the store first, and
# BENCH_CALLERS=1 names the callers of every statement slower than 300 us,
# BENCH_MIX=dump the mix of the 2026-10-30 console dump instead (below),
# BENCH_KEYED=1 a persistent profile under a device key (every store an
# encrypted file, as the app's are; the history rows then 900 bytes of
# raw_xml each, chats in runs of 25), BENCH_COMPOSE=1 the account archive
# the walk read by owner and kind (count, bytes, OMEMO key exchanges), and
# with BENCH_CONSOLE=1 what this client wrote by kind, to the account's
# <CatchupDone>, to the rooms' and in BENCH_SETTLE_MS (5000) after. Every
# run prints when the first backlog row and the newest row of each chat
# were drawn (`draw:`) and each archive page's round trip (`pages`). The
# figures are
# printed to stderr as `bench: ...` lines; the one test passes whenever the
# catch-up completes, timing is never asserted (ROBOTS.md).
#
# What fills the archive of search5a (the account catching up), per round:
#   - an OMEMO message from romeo or juliet (tacky clients, markable,
#     asking a receipt), alternating;
#   - what our other device (search5a/Js, a bare session) sent back for it
#     the way message.tcl's AutoReceipt did before 2026-10-12: an XEP-0184
#     <received/> and, as a second stanza, an XEP-0333 <received/>, each
#     with <store/>;
# every 5th round a <displayed/> from that device (with <store/>), a plain
# message of ours from it, and the peer's receipt and marker for it (two
# stanzas with <store/>, as a peer running the same code sends); every 10th
# round a reaction and an OMEMO correction from the peer. Beside it a room
# (not OMEMO) gets one groupchat message per round from juliet, walked from
# the room's own archive once the account rejoins.
#
# BENCH_MIX=dump mirrors the account archive of the console dump of
# 2026-10-30 (a desktop back after a day away): per 25 archived stanzas
# (BENCH_ROUNDS counts these blocks, so 200 is 5,000 stanzas) 7 OMEMO
# messages of ours from our other device (search5a/Js2, a second libtacky
# client with an OMEMO device of its own, so they are really encrypted to
# this device, and keyed besides to BENCH_STALE (10) own devices that
# published once and never answer, each a key exchange on every message,
# as in the dump), 3 body-less OMEMO heartbeats of that device to this one,
# 8 <displayed/> and 2 receipts of ours (search5a/Js, a bare session) for
# the peers' messages, 2 OMEMO messages from romeo or juliet and 3 plain
# ones from them; the room gets one line per block.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::bench::prof {
    variable T
    variable N
    variable D
    array set T {}
    array set N {}
    array set D {}

    # Wrap the command $name so its inclusive time and calls are counted
    # under $label; a nested call of the same label counts once.
    proc wrap {name label} {
        # A type's method, named as snit's proc for it was
        # (::TYPE::Snit_methodNAME): wrapped as a method.
        if {[regexp {^(.*)::Snit_method(.+)$} $name -> type m]} {
            mock_wrap $type $m [string map [list @LABEL@ [list $label]] {
                set __L @LABEL@
                upvar #0 ::bench::prof::D($__L) __d
                if {![info exists __d]} { set __d 0 }
                incr __d
                set __t0 [clock microseconds]
                set __c [catch {@O@ {*}$args} __r __o]
                if {[incr __d -1] == 0} {
                    incr ::bench::prof::T($__L) [expr {[clock microseconds] - $__t0}]
                    incr ::bench::prof::N($__L)
                }
                dict incr __o -level
                return -options $__o $__r
            }]
            return
        }
        set orig ${name}__bench
        if {[info commands $orig] ne ""} return
        rename $name $orig
        proc $name args [string map [list @O@ [list $orig] @L@ [list $label]] {
            set L @L@
            upvar #0 ::bench::prof::D($L) d
            if {![info exists d]} { set d 0 }
            incr d
            set t0 [clock microseconds]
            set c [catch {uplevel 1 [list @O@ {*}$args]} r o]
            if {[incr d -1] == 0} {
                incr ::bench::prof::T($L) [expr {[clock microseconds] - $t0}]
                incr ::bench::prof::N($L)
            }
            dict incr o -level
            return -options $o $r
        }]
    }

    proc reset {} {
        variable T
        variable N
        array unset T
        array unset N
        array set T {}
        array set N {}
        array unset ::bench::sql
        array set ::bench::sql {}
        array unset ::bench::sqln
        array set ::bench::sqln {}
        array unset ::bench::sqlt
        array set ::bench::sqlt {}
        array unset ::bench::sqltn
        array set ::bench::sqltn {}
        array unset ::bench::events
        array set ::bench::events {}
        set ::bench::bytes 0
    }

    proc cpu {} {
        set f [open /proc/self/stat]
        set s [read $f]
        close $f
        set s [string range $s [expr {[string last ")" $s] + 2}] end]
        # utime, stime: fields 14 and 15, 11 and 12 after the comm.
        expr {([lindex $s 11] + [lindex $s 12]) * 10}
    }
}

# What a catch-up looks like from outside, for tables that compare one tree
# with another: when the account is ready, when the first backlog row and the
# newest row of each chat are drawn (message <Tail>), each archive page's
# round trip and client time, what the account archive holds by kind and
# owner (BENCH_COMPOSE=1) and what this client wrote meanwhile
# (BENCH_CONSOLE=1). Nothing here is asserted.
namespace eval ::bench::obs {
    variable on 0
    variable me ""
    variable t0 0
    variable states {}
    variable tails {}
    variable cdone {}
    variable pages
    variable results {}
    variable out {}
    variable backlogUs 0
    # This device's resources, each session's (own/this in the archive).
    variable myRes {}
    array set pages {}

    proc now {} { clock milliseconds }

    # A hook's own error, said once by its name and never raised: an error
    # in an execution trace would fail the traced method itself.
    proc err {where e} {
        if {[info exists ::bench::obs::errs($where)]} { incr ::bench::obs::errs($where); return }
        set ::bench::obs::errs($where) 1
        ::bench::catchup::say "obs hook $where failed: $e"
    }

    # The traces and listeners, once; begin and stop say when they count.
    proc install {me} {
        set ::bench::obs::me $me
        mock_trace add ::tacky_mam SendQuery enter ::bench::obs::onSend
        mock_trace add ::tacky_mam onResultMessage enter ::bench::obs::onResult
        mock_trace add ::tacky_mam OnFin enter ::bench::obs::onFin
        mock_trace add ::tacky_mam OnFin leave ::bench::obs::onFinDone
        tacky listen conn <State> -acc $me {apply {{ev} {
            if {[catch {
                if {$::bench::obs::on} { lappend ::bench::obs::states [list [::bench::obs::now] [dict get $ev -state]] }
            } e] == 1} { ::bench::obs::err State $e }
        }}}
        foreach e {<CatchupStarted> <CatchupDone>} {
            tacky listen message $e -acc $me [list apply {{e ev} {
                if {[catch {
                    if {$::bench::obs::on} {
                        set x {}
                        foreach k {-jid -count -reason} { if {[dict exists $ev $k]} { lappend x $k [dict get $ev $k] } }
                        ::bench::obs::say "event $e at [expr {[::bench::obs::now] - $::bench::obs::t0}] ms: $x"
                        if {$e eq "<CatchupDone>"} {
                            lappend ::bench::obs::cdone [list [::bench::obs::now] [dict get $ev -jid] [dict get $ev -count]]
                        }
                    }
                } err] == 1} { ::bench::obs::err $e $err }
            }} $e]
        }
        tacky listen message <Tail> -acc $me {apply {{ev} {
            if {[catch {
                if {$::bench::obs::on} {
                    lappend ::bench::obs::tails [list [::bench::obs::now] [dict get $ev -jid] [dict get $ev -timestamp]]
                }
            } e] == 1} { ::bench::obs::err Tail $e }
        }}}
    }

    proc begin {} {
        variable pages
        set ::bench::obs::t0 [now]
        set ::bench::obs::states {}
        set ::bench::obs::tails {}
        set ::bench::obs::cdone {}
        set ::bench::obs::results {}
        set ::bench::obs::resultQ {}
        set ::bench::obs::out {}
        array unset pages
        array set pages {}
        set ::bench::obs::on 1
    }
    proc stop {} { set ::bench::obs::on 0 }

    proc Mine {selfns} {
        set c [set ${selfns}::client]
        expr {[jid bare [$c cget -jid]] eq $::bench::obs::me}
    }
    proc onSend {cmd op} {
        if {[catch {
            variable pages
            if {!$::bench::obs::on || ![Mine [lindex $cmd 2]]} return
            set qid [lindex $cmd end-1]
            set opts [lindex $cmd end]
            set pages($qid) [dict create send [now] archive [dict get $opts -to] n 0 first 0 fin 0 done 0]
        } e] == 1} { ::bench::obs::err onSend $e }
    }
    proc onResult {cmd op} {
        if {[catch {
            variable pages
            if {!$::bench::obs::on} return
            set st [lindex $cmd end]
            set qid [xsearch $st result -ns urn:xmpp:mam:2 -get @queryid]
            if {![info exists pages($qid)]} return
            dict incr pages($qid) n
            if {![dict get $pages($qid) first]} { dict set pages($qid) first [now] }
            if {[dict get $pages($qid) archive] eq ""
                    && [info exists ::env(BENCH_COMPOSE)] && $::env(BENCH_COMPOSE)} {
                lappend ::bench::obs::results $st
                lappend ::bench::obs::resultQ $qid
            }
        } e] == 1} { ::bench::obs::err onResult $e }
    }
    proc onFin {cmd op} {
        if {[catch {
            variable pages
            set qid [lindex $cmd end-1]
            if {[info exists pages($qid)]} { dict set pages($qid) fin [now] }
        } e] == 1} { ::bench::obs::err onFin $e }
    }
    proc onFinDone {cmd code r op} {
        if {[catch {
            variable pages
            set qid [lindex $cmd end-1]
            if {[info exists pages($qid)]} { dict set pages($qid) done [now] }
        } e] == 1} { ::bench::obs::err onFinDone $e }
    }

    proc onConsole {ev} {
        if {[catch {
            if {!$::bench::obs::on || [dict get $ev -dir] ne "out"} return
            lappend ::bench::obs::out [list [now] [dict get $ev -xml] [dict get $ev -bytes]]
        } e] == 1} { ::bench::obs::err onConsole $e }
    }

    proc say {args} { ::bench::catchup::say {*}$args }

    # A fixed piece of Tcl work, its time in us: the machine's speed at the
    # moment, to set times taken on a loaded machine against each other.
    # The process's state beside the calibration: resident and peak memory,
    # the timers pending and the event handlers' count, what a run that
    # slows everything down would show.
    proc procState {} {
        set f [open /proc/self/status]
        set st [read $f]
        close $f
        regexp {VmRSS:\s+(\d+)} $st -> rss
        regexp {VmHWM:\s+(\d+)} $st -> hwm
        regexp {Threads:\s+(\d+)} $st -> thr
        return "rss=[expr {$rss / 1024}]MB peak=[expr {$hwm / 1024}]MB threads=$thr timers=[llength [tacky::clock after info]] cmds=[llength [info commands ::*]]"
    }

    proc calib {} {
        set best ""
        foreach k {1 2 3} {
            set t [lindex [time {
                set d {}
                for {set i 0} {$i < 20000} {incr i} {
                    dict set d k[expr {$i % 512}] [list $i [string repeat x 8]]
                    lappend l [dict get $d k[expr {$i % 512}]]
                }
                unset l
            }] 0]
            if {$best eq "" || $t < $best} { set best $t }
        }
        return $best
    }

    proc median {l} {
        set l [lsort -real $l]
        set n [llength $l]
        if {!$n} { return 0 }
        lindex $l [expr {$n / 2}]
    }

    # The first-draw line: Ready, the first <Tail> of a backlog row, the
    # newest row of each chat in $chats drawn, against the account's
    # <CatchupDone> at $done ms.
    proc drawReport {chats newest done rdone {peerNewest {}}} {
        variable t0
        set ready ""
        foreach s $::bench::obs::states {
            lassign $s ms state
            if {$state eq "connected"} { set ready [expr {$ms - $t0}]; break }
        }
        set first ""
        set firstChat ""
        foreach t $::bench::obs::tails {
            lassign $t ms chat ts
            if {$chat in $chats && $ts > $::bench::obs::backlogUs} {
                set first [expr {$ms - $t0}]
                set firstChat $chat
                break
            }
        }
        set newestAt 0
        set per {}
        foreach chat $chats {
            set at ""
            foreach t $::bench::obs::tails {
                lassign $t ms c ts
                if {$c eq $chat && $ts >= [dict get $newest $chat]} { set at [expr {$ms - $t0}]; break }
            }
            lappend per "$chat=$at"
            if {$at eq ""} { set newestAt "" } elseif {$newestAt ne "" && $at > $newestAt} { set newestAt $at }
        }
        set peerAt 0
        set pper {}
        foreach chat $chats {
            set at ""
            if {[dict exists $peerNewest $chat]} {
                foreach t $::bench::obs::tails {
                    lassign $t ms c ts
                    if {$c eq $chat && $ts >= [dict get $peerNewest $chat]} { set at [expr {$ms - $t0}]; break }
                }
            }
            lappend pper "$chat=$at"
            if {$at eq ""} { set peerAt "" } elseif {$peerAt ne "" && $at > $peerAt} { set peerAt $at }
        }
        # An open chat draws archived rows at its own <CatchupDone> (the
        # host's rule): when every 1:1 chat has had its first one.
        set openAt 0
        set operChat {}
        foreach chat $chats {
            set at ""
            foreach c $::bench::obs::cdone {
                lassign $c ms jid n
                if {$jid eq $chat} { set at [expr {$ms - $t0}]; break }
            }
            lappend operChat "$chat=$at"
            if {$at eq ""} { set openAt "" } elseif {$openAt ne "" && $at > $openAt} { set openAt $at }
        }
        say "draw: ready (conn connected) $ready ms after enable; first backlog row drawn $first ms ($firstChat); newest row of every 1:1 chat drawn $newestAt ms ($per); every 1:1 chat's first <CatchupDone> (an open chat draws) $openAt ms ($operChat); newest peer row of every 1:1 chat drawn $peerAt ms ($pper); account <CatchupDone> $done ms; rooms $rdone ms; [llength $::bench::obs::tails] <Tail> events"
        # How many of the account's archive answers came before each draw:
        # the round trips it took, whatever the machine's speed.
        variable pages
        set rtNewest ""
        set rtPeer ""
        foreach {v at} [list rtNewest $newestAt rtPeer $peerAt] {
            if {$at eq ""} continue
            set n 0
            foreach qid [array names pages] {
                set p $pages($qid)
                if {[dict get $p archive] ne "" || ![dict get $p fin]} continue
                if {[dict get $p fin] - $t0 <= $at} { incr n }
            }
            set $v $n
        }
        say "draw: account archive answers before the newest row drew $rtNewest, before the newest peer row $rtPeer"
        # The evidence behind the draw figures: the account pages' sizes in
        # the order asked, the stamps the 1:1 chats ended with and their
        # <Tail> events up to the end of the second page.
        set sizes {}
        foreach qid [lsort -command {apply {{a b} {
                expr {[dict get $::bench::obs::pages($a) send] - [dict get $::bench::obs::pages($b) send]}
            }}} [array names pages]] {
            if {[dict get $pages($qid) archive] ne ""} continue
            lappend sizes "[dict get $pages($qid) n]@[expr {[dict get $pages($qid) fin] - $t0}]"
        }
        say "draw: account pages (results@ms of <fin>) [lrange $sizes 0 5][expr {[llength $sizes] > 6 ? " ... [lrange $sizes end-1 end]" : ""}]"
        foreach chat $chats {
            set ts {}
            foreach t $::bench::obs::tails {
                lassign $t ms c stamp
                if {$c eq $chat} { lappend ts "$stamp@[expr {$ms - $t0}]" }
            }
            say "draw: $chat newest [dict get $newest $chat] newest-peer [expr {[dict exists $peerNewest $chat] ? [dict get $peerNewest $chat] : "?"}]; <Tail> stamps@ms [lrange $ts 0 3][expr {[llength $ts] > 4 ? " ... [lrange $ts end-1 end]" : ""}]"
        }
        say "draw-row: ready=$ready first=$first newest=$newestAt open=$openAt done=$done rooms=$rdone peer=$peerAt rtnewest=$rtNewest rtpeer=$rtPeer"
    }

    proc pageReport {} {
        variable pages
        foreach kind {account room} {
            set rtt {}
            set cli {}
            set ns {}
            set k 0
            foreach qid [array names pages] {
                set p $pages($qid)
                if {($kind eq "account") != ([dict get $p archive] eq "")} continue
                if {![dict get $p done]} continue
                incr k
                lappend rtt [expr {[dict get $p fin] - [dict get $p send]}]
                lappend cli [expr {[dict get $p done] - [dict get $p fin]}]
                lappend ns [dict get $p n]
            }
            if {!$k} { say "pages ($kind): none"; continue }
            set sum 0; foreach x $ns { incr sum $x }
            set rs 0; foreach x $rtt { incr rs $x }
            set cs 0; foreach x $cli { incr cs $x }
            say [format "pages (%s): %d queries, %d results (%.1f a page); query to <fin> median %s ms, max %s ms, sum %d ms; <fin> handling (client) median %s ms, max %s ms, sum %d ms" \
                $kind $k $sum [expr {double($sum) / $k}] [median $rtt] [lindex [lsort -integer $rtt] end] $rs \
                [median $cli] [lindex [lsort -integer $cli] end] $cs]
        }
    }

    # Key elements of an OMEMO header that carry a key exchange: kex='true'
    # (OMEMO 2) or prekey='true' (0.3).
    proc Keys {n} {
        set all 0
        set kex 0
        set kexBytes 0
        set stack [list $n]
        while {[llength $stack]} {
            set n [lindex $stack end]
            set stack [lrange $stack 0 end-1]
            if {[dict get $n tag] eq "key"} {
                incr all
                set a [dict get $n attrs]
                if {([dict exists $a kex] && [dict get $a kex] in {true 1})
                        || ([dict exists $a prekey] && [dict get $a prekey] in {true 1})} {
                    incr kex
                    incr kexBytes [string length [::tacky::core::xml::write $n]]
                }
                continue
            }
            lappend stack {*}[dict get $n children]
        }
        list $all $kex $kexBytes
    }

    # A message's kind by what it carries.
    proc MsgKind {m} {
        set has {}
        foreach c [dict get $m children] {
            set t [dict get $c tag]
            set ns [dict get $c ns]
            switch -- $ns {
                urn:xmpp:omemo:2 - eu.siacs.conversations.axolotl {
                    if {$t eq "encrypted"} {
                        set p [expr {[xsearch $c payload] ne ""}]
                        dict set has omemo [expr {$p ? ($ns eq "urn:xmpp:omemo:2" ? "omemo2 message" : "omemo0 message") : ($ns eq "urn:xmpp:omemo:2" ? "omemo2 heartbeat" : "omemo0 heartbeat")}]
                    }
                }
                urn:xmpp:receipts { if {$t eq "received"} { dict set has receipt 1 } }
                urn:xmpp:chat-markers:0 {
                    if {$t in {received displayed acknowledged}} { dict set has marker-$t 1 }
                }
                urn:xmpp:reactions:0 { dict set has reaction 1 }
                urn:xmpp:message-correct:0 { dict set has correction 1 }
                urn:xmpp:message-retract:1 - urn:xmpp:message-retract:0 { dict set has retraction 1 }
                http://jabber.org/protocol/pubsub#event {
                    dict set has pubsub [xsearch $c items -get @node]
                }
                urn:xmpp:mds:displayed:0 { dict set has mds 1 }
                jabber:client - "" {
                    if {$t eq "body"} { dict set has body 1 }
                }
            }
        }
        if {[dict exists $has omemo]} {
            set k [dict get $has omemo]
            if {[dict exists $has correction]} { append k " (correction)" }
            return $k
        }
        if {[dict exists $has reaction]} { return reaction }
        if {[dict exists $has retraction]} { return retraction }
        if {[dict exists $has body]} { return [expr {[dict exists $has correction] ? "plain correction" : "plain message"}] }
        if {[dict exists $has marker-displayed]} { return displayed }
        if {[dict exists $has receipt] && [dict exists $has marker-received]} { return "receipt+received" }
        if {[dict exists $has receipt]} { return receipt }
        if {[dict exists $has marker-received]} { return "marker received" }
        if {[dict exists $has mds]} { return "mds" }
        if {[dict exists $has pubsub]} { return "pubsub event [dict get $has pubsub]" }
        set tags {}
        foreach c [dict get $m children] { lappend tags [dict get $c tag] }
        return "other ([join [lsort -unique $tags] ,])"
    }

    # The account archive the walk read, by owner and kind: count, bytes of
    # the result as the wire carried it (near enough), OMEMO keys and the
    # bytes of the key-exchange ones.
    proc composeReport {} {
        variable me
        variable pages
        set rs $::bench::obs::results
        if {![llength $rs]} return
        # The first account page by its own (the newest page when the run
        # peeks first, the oldest backlog when it walks at once).
        set firstQ ""
        foreach qid [array names pages] {
            if {[dict get $pages($qid) archive] ne ""} continue
            if {$firstQ eq "" || [dict get $pages($qid) send] < [dict get $pages($firstQ) send]} { set firstQ $qid }
        }
        array set fk {}
        foreach st $rs q $::bench::obs::resultQ {
            if {$q ne $firstQ} continue
            set m [xsearch $st result forwarded message -get node]
            if {$m eq ""} continue
            set from [xsearch $m -get @from]
            set who [expr {[jid bare $from] eq $me ? ([jid resource $from] in $::bench::obs::myRes ? "own/this" : "own/other") : "peer"}]
            incr fk([list $who [MsgKind $m]])
        }
        set fl {}
        foreach k [lsort [array names fk]] { lappend fl "[join $k " "]=$fk($k)" }
        say "archive first page ([dict get $pages($firstQ) n] results): [join $fl {, }]"
        array set c {}
        array set b {}
        array set kx {}
        array set kxb {}
        array set ka {}
        set total 0
        set bytes 0
        foreach st $rs {
            set m [xsearch $st result forwarded message -get node]
            if {$m eq ""} continue
            set from [xsearch $m -get @from]
            if {[jid bare $from] eq $me} {
                set r [jid resource $from]
                # By role: this device's own sessions, our other devices
                # (the bare session Js and the libtacky twin Js2), and the
                # stale devices of the dump.
                if {$r in $::bench::obs::myRes} {
                    set who own/this
                } elseif {[string match *stale* $r]} {
                    set who own/stale
                } else {
                    set who own/other
                }
            } else {
                set who peer
            }
            set k [list $who [MsgKind $m]]
            set n [string length [::tacky::core::xml::write $st]]
            lassign [Keys $m] all kex kexBytes
            incr c($k)
            incr b($k) $n
            incr ka($k) $all
            incr kx($k) $kex
            incr kxb($k) $kexBytes
            incr total
            incr bytes $n
        }
        say [format "archive: %d results, %d bytes (%.0f a result)" $total $bytes [expr {$total ? double($bytes) / $total : 0}]]
        set own 0; set ownB 0; set ownKx 0
        set kxAll 0
        foreach k [lsort -command {apply {{x y} { expr {$::bench::obs::_b($y) - $::bench::obs::_b($x)}}}} [ArraySet b [array get b]]] {
            say [format "  archive %-10s %-28s %6d  %5.1f %%  %9d bytes %5.1f %%  keys %6d  kex %6d  kex bytes %8d" \
                [lindex $k 0] [lindex $k 1] $c($k) [expr {100.0 * $c($k) / $total}] $b($k) [expr {100.0 * $b($k) / $bytes}] \
                $ka($k) $kx($k) $kxb($k)]
            incr kxAll $kxb($k)
            if {[string match own/* [lindex $k 0]]} {
                incr own $c($k); incr ownB $b($k); incr ownKx $kxb($k)
            }
        }
        say [format "archive-own: %d of %d results (%.1f %%), %d of %d bytes (%.1f %%); kex bytes %d (own %d, %.1f %% of all bytes)" \
            $own $total [expr {100.0 * $own / $total}] $ownB $bytes [expr {100.0 * $ownB / $bytes}] \
            $kxAll $ownKx [expr {100.0 * $kxAll / $bytes}]]
    }
    proc ArraySet {name list} {
        array unset ::bench::obs::_b
        array set ::bench::obs::_b $list
        array names ::bench::obs::_b
    }

    # One outbound element's kind, from the console's text.
    proc OutKind {xml} {
        if {[string match "<?xml*" $xml] || [string match "<stream:stream*" $xml]} { return "nonza stream header" }
        if {[catch {::tacky::core::xml::parse $xml} n]} {
            regexp {^<([^\s/>]+)} $xml -> t
            return "unparsed $t"
        }
        set t [dict get $n tag]
        set a [dict get $n attrs]
        set to [expr {[dict exists $a to] ? [dict get $a to] : ""}]
        set type [expr {[dict exists $a type] ? [dict get $a type] : ""}]
        switch -- $t {
            iq {
                set c [lindex [dict get $n children] 0]
                if {$c eq ""} { return "iq $type (empty)" }
                set ns [dict get $c ns]
                set k "iq $type $ns"
                if {[string match http://jabber.org/protocol/pubsub* $ns]} {
                    set op [lindex [dict get $c children] 0]
                    if {$op ne ""} {
                        set oa [dict get $op attrs]
                        append k " [dict get $op tag] [expr {[dict exists $oa node] ? [dict get $oa node] : ""}]"
                    }
                }
                if {$ns eq "urn:xmpp:mam:2"} {
                    append k [expr {[jid valid $to] && $to ne "" ? " (room)" : " (account)"}]
                }
                return $k
            }
            message {
                set k [MsgKind $n]
                if {$type eq "groupchat"} { set k "groupchat $k" }
                return "message $k"
            }
            presence {
                if {$to eq ""} { return "presence broadcast $type" }
                if {[jid resource $to] ne ""} { return "presence to full jid (room join) $type" }
                return "presence to bare $type"
            }
            r - a - enable - resume { return "sm $t" }
            default { return "nonza $t" }
        }
    }

    # What this client wrote: between enable and the account's
    # <CatchupDone> ($done ms after begin), on to the rooms' ($rdone), and
    # in the settle after.
    proc outReport {done rdone} {
        variable t0
        if {![llength $::bench::obs::out]} return
        array set w {}
        array set wb {}
        set kinds {}
        set tot {0 0 0}
        foreach o $::bench::obs::out {
            lassign $o ms xml bytes
            set at [expr {$ms - $t0}]
            set i [expr {$at <= $done ? 0 : ($at <= $rdone ? 1 : 2)}]
            set k [OutKind $xml]
            if {![info exists w($k)]} { set w($k) {0 0 0}; set wb($k) 0; lappend kinds $k }
            lset w($k) $i [expr {[lindex $w($k) $i] + 1}]
            if {$i == 0} { incr wb($k) $bytes }
            lset tot $i [expr {[lindex $tot $i] + 1}]
        }
        set stz 0
        foreach k $kinds {
            if {![string match sm* $k] && ![string match nonza* $k]} { incr stz [lindex $w($k) 0] }
        }
        say "outbound: [lindex $tot 0] elements to the account <CatchupDone> ($stz stanzas, sm and nonzas apart), [lindex $tot 1] more to the rooms', [lindex $tot 2] in the settle after"
        foreach k [lsort -command {apply {{x y} { expr {[lindex $::bench::obs::_w($y) 0] - [lindex $::bench::obs::_w($x) 0]}}}} [WSet [array get w]]] {
            say [format "  out %-70s %6d %6d %6d  %8d bytes" $k {*}$w($k) $wb($k)]
        }
        say "outbound-row: walk=$stz total_walk=[lindex $tot 0] rooms=[lindex $tot 1] settle=[lindex $tot 2]"
    }
    proc WSet {list} {
        array unset ::bench::obs::_w
        array set ::bench::obs::_w $list
        array names ::bench::obs::_w
    }
}

namespace eval ::bench::catchup {
    variable HOST example.local
    variable TIMEOUT 900000
    variable ME search5a@example.local
    variable ROOM benchroom@conference.example.local
    variable ROUNDS [expr {[info exists ::env(BENCH_ROUNDS)] ? $::env(BENCH_ROUNDS) : 1000}]
    variable SENDERS {romeo juliet}

    proc pass {user} { return ${user}pass }
    # BENCH_SAYFILE: every line also appended there as it is said (run.tcl
    # prints a suite's output only when it ends).
    proc say {args} {
        puts stderr "bench: [join $args]"
        if {[info exists ::env(BENCH_SAYFILE)] && $::env(BENCH_SAYFILE) ne ""} {
            set f [open $::env(BENCH_SAYFILE) a]
            puts $f "[clock format [clock seconds] -format %T] bench: [join $args]"
            close $f
        }
    }

    proc ping {acc} {
        variable HOST
        variable TIMEOUT
        set v ::bench::catchup::pong[incr ::bench::catchup::pn]
        set $v 0
        [tacky client $acc] iq request -type get -to $HOST \
            -payload [j ping -ns urn:xmpp:ping] \
            -command [list apply {{v args} { set $v 1 }} $v]
        wait_value $v 1 $TIMEOUT
    }

    proc rawPing {} {
        variable HOST
        variable TIMEOUT
        set ::bench::catchup::rawpong 0
        js write [j iq -type get -to $HOST -id rawping[incr ::bench::catchup::pn] {
            j ping -ns urn:xmpp:ping
        }]
        wait_value ::bench::catchup::rawpong 1 $TIMEOUT
    }

    proc onJs {stanza} {
        if {[dict get $stanza tag] eq "iq" && [string match rawping* [xsearch $stanza -get @id]]} {
            set ::bench::catchup::rawpong 1
        }
        # The peers' messages reach this device live too; remember who
        # sent which id, so the receipts go to the full JID that asked.
        if {[dict get $stanza tag] eq "message"
                && ([xsearch $stanza body] ne "" || [xsearch $stanza encrypted] ne "")
                && [xsearch $stanza replace] eq ""} {
            set id [xsearch $stanza -get @id]
            if {$id ne ""} { lappend ::bench::catchup::seen [list [xsearch $stanza -get @from] $id] }
        }
    }

    proc newestRow {acc chat} {
        set m [lindex [dict get [[tacky client $acc] message messagestore get latest $chat 1] messages] end]
        return $m
    }


    # The senders, the room and the account with one message stored, then
    # the account signed out while the backlog piles up.
    proc fill {} {
        variable HOST
        variable ME
        variable ROOM
        variable ROUNDS
        variable SENDERS
        variable TIMEOUT
        if {[Keyed]} {
            # A persistent profile under a device key, as the app keeps
            # one: every account's store an encrypted file (SQLCipher), so
            # each page read from it is decrypted and authenticated.
            set dir /tmp/bench-keyed-[pid]
            file delete -force $dir
            file mkdir $dir/cfg $dir/data $dir/cache
            set ::bench::catchup::profile [list -transient 0 -config-dir $dir/cfg -data-dir $dir/data -cache-dir $dir/cache]
            set ::bench::catchup::key [::tacky::crypto::random 32]
            server_tacky {*}$::bench::catchup::profile
            tacky storage encrypt -key $::bench::catchup::key
        } else {
            server_tacky
        }
        set waits {}
        foreach u [list {*}$SENDERS search5a] {
            tacky account add -acc $u@$HOST -password [pass $u] -domain $HOST -username $u
            tacky account enable -acc $u@$HOST
            lappend waits [list message <CatchupDone> -acc $u@$HOST -jid ""]
        }
        say "fill: accounts enabled, waiting for their first walks"
        wait_events $waits $TIMEOUT
        say "fill: first walks done"
        set me [tacky client $ME]
        # Our OMEMO device on the server, its bundle fetched by the senders.
        foreach u $SENDERS {
            set ::bench::catchup::prep 0
            [tacky client $u@$HOST] omemo prepare_chat -jid $ME \
                -command {apply {args { set ::bench::catchup::prep 1 }}}
            wait_value ::bench::catchup::prep 1 $TIMEOUT
        }
        say "fill: senders prepared OMEMO to us"
        # The room: juliet owns it, we are in it, and it is
        # bookmarked to autojoin, so the account rejoins and walks it.
        set ::bench::catchup::j 0
        tacky listen muc <Joined> -acc juliet@$HOST -jid $ROOM {apply {args { set ::bench::catchup::j 1 }}}
        [tacky client juliet@$HOST] muc join -jid $ROOM -nick juliet
        wait_value ::bench::catchup::j 1 $TIMEOUT
        set ::bench::catchup::made 0
        [tacky client juliet@$HOST] muc create_instant -jid $ROOM \
            -command {apply {args { set ::bench::catchup::made 1 }}}
        wait_value ::bench::catchup::made 1 $TIMEOUT
        set ::bench::catchup::j 0
        tacky listen muc <Joined> -acc $ME -jid $ROOM {apply {args { set ::bench::catchup::j 1 }}}
        $me bookmarks item -jid $ROOM -autojoin 1 -nick me
        wait_value ::bench::catchup::j 1 $TIMEOUT
        say "fill: room joined"
        [tacky client juliet@$HOST] muc say -jid $ROOM -body "room anchor"
        # A 1:1 anchor, so the account's walk is the forward one.
        [tacky client romeo@$HOST] message send -chat $ME -body anchor
        ping romeo@$HOST
        ping juliet@$HOST
        ping $ME
        History $me
        if {[Dump]} { DumpDevices $me }
        after 1000 {set ::bench::catchup::settle 1}
        vwait ::bench::catchup::settle
        lappend ::bench::obs::myRes [jid resource [$me cget -jid]]
        tacky account disable -acc $ME
        # A <Tail> past this stamp draws a backlog row.
        set ::bench::obs::backlogUs [clock microseconds]

        # Our other device, a bare session of the same account.
        set ::bench::catchup::seen {}
        set ::bench::catchup::jsready 0
        conn js {*}[server_args] -host $HOST -username search5a \
            -password [pass search5a] -resource Js \
            -onready {apply {args { set ::bench::catchup::jsready 1 }}} \
            -onstanza ::bench::catchup::onJs
        js connect
        wait_value ::bench::catchup::jsready 1 $TIMEOUT
        js write [j presence]

        if {[Dump]} {
            FillDump
            return
        }
        say "filling: $ROUNDS rounds"
        set t0 [clock milliseconds]
        set sends 0
        for {set i 0} {$i < $ROUNDS} {incr i} {
            set u [lindex $SENDERS [expr {$i % 2}]]
            set peer [tacky client $u@$HOST]
            $peer message send -chat $ME -body "$u says $i: [string repeat x [expr {20 + $i % 60}]]"
            incr sends
            if {$i % 10 == 9} {
                set row [newestRow $u@$HOST $ME]
                $peer message edit -chat $ME -id [row_id_of $peer $ME [dict get $row timestamp]] -body "$u says $i (edited)"
                incr sends
                catch {$peer message react -chat $ME -id [row_id_of $peer $ME [dict get $row timestamp]] -emoji "👍"}
            }
            [tacky client juliet@$HOST] muc say -jid $ROOM -body "room line $i"
            if {$i % 50 == 49} {
                foreach s $SENDERS { ping $s@$HOST }
                rawPing
                Answer
            }
        }
        foreach s $SENDERS { ping $s@$HOST }
        rawPing
        Answer
        rawPing
        foreach u $SENDERS { ping $u@$HOST }
        say "filled in [expr {[clock milliseconds] - $t0}] ms"
        js close
        js destroy
    }

    proc Keyed {} { expr {[info exists ::env(BENCH_KEYED)] && $::env(BENCH_KEYED)} }

    proc Dump {} { expr {[info exists ::env(BENCH_MIX)] && $::env(BENCH_MIX) eq "dump"} }

    proc settle {ms} {
        after $ms [list set ::bench::catchup::_settled 1]
        vwait ::bench::catchup::_settled
    }
    proc waitUntil {body {timeout 60000}} {
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            if {[clock milliseconds] > $deadline} { error "waitUntil timeout: $body" }
            settle 50
        }
    }

    # Another session of search5a outside tacky's account table, a libtacky
    # client with a store and an OMEMO device of its own, its device on
    # both our lists once this returns.
    proc twin {name resource} {
        variable HOST
        set c [tacky_client ::bench::catchup::$name -username search5a \
            -password [pass search5a] -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        waitUntil {[$c omemo listed_device_id] != 0}
        return $c
    }

    # The dump's devices, while the account here is still online: BENCH_STALE
    # own devices that publish and go away for good (their ids stay on our
    # lists, their bundles on PEP), then our other device, Js2, which has
    # sessions with this device and the peers before the account signs out:
    # its first message is the key exchange this device answers live.
    proc DumpDevices {me} {
        variable HOST
        variable ME
        variable TIMEOUT
        set n [expr {[info exists ::env(BENCH_STALE)] ? $::env(BENCH_STALE) : 10}]
        set t0 [clock milliseconds]
        for {set i 0} {$i < $n} {incr i} {
            set c [twin stale$i stale$i]
            # Gone without a word: no retireDevice, as a wiped install.
            $c destroy
        }
        set js2 [twin js2 Js2]
        set ::bench::catchup::js2 $js2
        foreach u {romeo juliet} {
            set ::bench::catchup::prep 0
            $js2 omemo prepare_chat -jid $u@$HOST \
                -command {apply {args { set ::bench::catchup::prep 1 }}}
            wait_value ::bench::catchup::prep 1 $TIMEOUT
        }
        set ::bench::catchup::prep 0
        $js2 omemo prepare_chat -jid $ME \
            -command {apply {args { set ::bench::catchup::prep 1 }}}
        wait_value ::bench::catchup::prep 1 $TIMEOUT
        # The first messages: key exchanges, answered by this device live.
        set myDev [$me omemo device_id]
        foreach u {romeo juliet} {
            $js2 message send -chat $u@$HOST -body "hello from Js2 to $u"
        }
        waitUntil {[$js2 omemo Session $ME $myDev v2] ne "" || [$js2 omemo Session $ME $myDev legacy] ne ""}
        settle 2000
        set ::bench::catchup::myDev $myDev
        say "dump devices: $n stale own devices, Js2 device [$js2 omemo device_id], ours $myDev, in [expr {[clock milliseconds] - $t0}] ms"
    }

    # A ping on Js2's stream, answered past everything written before it:
    # "ok", else what the answer said.
    proc Js2Ping {js2} {
        variable HOST
        variable TIMEOUT
        set ::bench::catchup::js2pong ""
        $js2 iq request -type get -to $HOST -payload [j ping -ns urn:xmpp:ping] \
            -command {apply {{st} {
                set t [xsearch $st -get @type]
                set ::bench::catchup::js2pong [expr {$t eq "result" ? "ok" : "answered '$t' [xsearch $st error 0 -get tag]"}]
            }}}
        wait_var ::bench::catchup::js2pong $TIMEOUT
        return $::bench::catchup::js2pong
    }

    # The dump's mix, BENCH_ROUNDS blocks of 25 archived stanzas.
    proc FillDump {} {
        variable HOST
        variable ME
        variable ROOM
        variable ROUNDS
        variable SENDERS
        variable TIMEOUT
        set js2 $::bench::catchup::js2
        set myDev $::bench::catchup::myDev
        set p [expr {[$js2 omemo Session $ME $myDev v2] ne "" ? "v2" : "legacy"}]
        say "filling (dump mix): $ROUNDS blocks of 25, heartbeats under $p"
        set ::bench::catchup::js2fail 0
        set t0 [clock milliseconds]
        set k 0
        for {set i 0} {$i < $ROUNDS} {incr i} {
            # 2 OMEMO messages from the peers, 3 plain ones.
            foreach u $SENDERS {
                [tacky client $u@$HOST] message send -chat $ME -body "$u says $i: [string repeat x [expr {20 + $i % 60}]]"
            }
            for {set j 0} {$j < 3} {incr j} {
                set u [lindex $SENDERS [expr {$j % 2}]]
                set id plain$i-$j
                [tacky client $u@$HOST] conn writeImmediate [j message -to $ME -type chat -id $id {
                    j body -body "a plain line $i.$j from $u"
                    j request -ns urn:xmpp:receipts
                    j markable -ns urn:xmpp:chat-markers:0
                    j origin-id -ns urn:xmpp:sid:0 -id $id
                }]
            }
            # 7 OMEMO messages of ours from Js2.
            for {set j 0} {$j < 7} {incr j} {
                set u [lindex $SENDERS [expr {($i + $j) % 2}]]
                $js2 message send -chat $u@$HOST -body "ours from Js2 $i.$j: [string repeat z [expr {10 + ($i * 7 + $j) % 70}]]"
            }
            # 3 heartbeats of Js2 to this device.
            for {set j 0} {$j < 3} {incr j} {
                $js2 omemo Heartbeat $ME $myDev $p
            }
            [tacky client juliet@$HOST] muc say -jid $ROOM -body "room line $i"
            if {$i % 4 == 3} {
                foreach s $SENDERS { ping $s@$HOST }
                rawPing
                AnswerDump
                # Paced by its own stream: written faster than the server
                # takes them, Js2's messages were lost with its stream.
                if {[Js2Ping $js2] ne "ok"} { incr ::bench::catchup::js2fail }
            }
        }
        foreach s $SENDERS { ping $s@$HOST }
        rawPing
        AnswerDump
        rawPing
        foreach u $SENDERS { ping $u@$HOST }
        say "filled in [expr {[clock milliseconds] - $t0}] ms"
        # Js2's stream still holds what it wrote (its big key-laden
        # messages leave at the server's pace): a ping answered on that
        # stream is past every one of them, and destroying it before
        # dropped most of the mix.
        set t1 [clock milliseconds]
        set r [Js2Ping $js2]
        say "Js2 drained in [expr {[clock milliseconds] - $t1}] ms ($r); its pings during the fill failed $::bench::catchup::js2fail times"
        js close
        js destroy
        $js2 destroy
    }

    # What search5a/Js sends for the peer messages it saw, the dump's ratio:
    # per 5 peer messages 8 <displayed/> (some answered twice, as a second
    # device reading again does) and 2 merged receipts, each with <store/>.
    proc AnswerDump {} {
        variable ME
        set seen $::bench::catchup::seen
        set ::bench::catchup::seen {}
        set i 0
        foreach s $seen {
            lassign $s from id
            set to [jid bare $from]
            # Our own (Js2's messages and heartbeats reach this session too).
            if {$to eq $ME} continue
            incr i
            foreach n [expr {$i % 5 < 3 ? {1 2} : {1}}] {
                js write [j message -to $to -type chat -id js[clock microseconds]d$n {
                    j displayed -ns urn:xmpp:chat-markers:0 -id $id
                    j store -ns urn:xmpp:hints
                }]
            }
            if {$i % 5 < 2} {
                js write [j message -to $from -type chat -id js[clock microseconds]r {
                    j received -ns urn:xmpp:receipts -id $id
                    j received -ns urn:xmpp:chat-markers:0 -id $id
                    j store -ns urn:xmpp:hints
                }]
            }
        }
    }

    # BENCH_HISTORY rows of older history in the account's store, as a
    # phone has after months of use: 40 % each with romeo and juliet, the
    # rest over 50 other chats.
    proc History {me} {
        variable HOST
        variable ME
        set n [expr {[info exists ::env(BENCH_HISTORY)] ? $::env(BENCH_HISTORY) : 0}]
        if {!$n} return
        set t0 [clock milliseconds]
        set base [expr {[clock microseconds] - 60 * 86400 * 1000000}]
        set batch {}
        # Keyed: 900 bytes of raw_xml a row (a real row's size) and the chats
        # in runs of 25, as an archive walk stores them.
        set keyed [Keyed]
        set pad [expr {$keyed ? [string repeat r 900] : ""}]
        for {set i 0} {$i < $n} {incr i} {
            set r [expr {($keyed ? $i / 25 : $i) % 10}]
            if {$r < 4} { set chat romeo@$HOST } elseif {$r < 8} { set chat juliet@$HOST } else {
                set chat other[expr {($keyed ? $i / 25 : $i) % 50}]@$HOST
            }
            set own [expr {$i % 3 == 0}]
            lappend batch [dict create timestamp [expr {$base + $i * 1000000}] \
                chat_jid $chat from_jid [expr {$own ? "$ME/old" : "$chat/phone"}] \
                body "history line $i [string repeat y [expr {$i % 80}]]" \
                server_id hist$i own_id [expr {$own ? "own$i" : ""}] \
                origin_id org$i raw_xml [expr {$keyed ? "<message id='org$i'>$pad</message>" : ""}]]
            if {[llength $batch] == 500} {
                foreach m $batch { lappend by([dict get $m chat_jid]) $m }
                foreach c [array names by] { $me message messagestore store $by($c) }
                array unset by
                set batch {}
            }
        }
        foreach m $batch { lappend by([dict get $m chat_jid]) $m }
        foreach c [array names by] { $me message messagestore store $by($c) }
        say "history: $n rows stored in [expr {[clock milliseconds] - $t0}] ms"
    }

    # What search5a/Js sends for the peer messages it saw: the receipt and
    # the marker as two stanzas with <store/>, and every 5th a displayed, a
    # plain message of ours and the peer's receipt and marker for it.
    proc Answer {} {
        variable HOST
        variable ME
        set merged [expr {[info exists ::env(BENCH_MIX)] && $::env(BENCH_MIX) eq "merged"}]
        foreach s $::bench::catchup::seen {
            lassign $s from id
            incr ::bench::catchup::answered
            if {$merged} {
                # As AutoReceipt sends since 2026-10-12: one stanza, no
                # <store/>.
                js write [j message -to $from -type chat -id js[clock microseconds] {
                    j received -ns urn:xmpp:receipts -id $id
                    j received -ns urn:xmpp:chat-markers:0 -id $id
                }]
            } else {
                js write [j message -to $from -type chat -id js[clock microseconds] {
                    j received -ns urn:xmpp:receipts -id $id
                    j store -ns urn:xmpp:hints
                }]
                js write [j message -to $from -type chat -id js[clock microseconds]b {
                    j received -ns urn:xmpp:chat-markers:0 -id $id
                    j store -ns urn:xmpp:hints
                }]
            }
            if {$::bench::catchup::answered % 5 == 0} {
                js write [j message -to $from -type chat -id js[clock microseconds]c {
                    j displayed -ns urn:xmpp:chat-markers:0 -id $id
                    j store -ns urn:xmpp:hints
                }]
                set own js[clock microseconds]d
                js write [j message -to [jid bare $from] -type chat -id $own {
                    j body -body "a reply of ours from the other device"
                    j request -ns urn:xmpp:receipts
                    j markable -ns urn:xmpp:chat-markers:0
                }]
                set peer [tacky client [jid bare $from]]
                if {$merged} {
                    $peer conn writeImmediate [j message -to $ME/Js -type chat -id r[clock microseconds] {
                        j received -ns urn:xmpp:receipts -id $own
                        j received -ns urn:xmpp:chat-markers:0 -id $own
                    }]
                } else {
                    $peer conn writeImmediate [j message -to $ME/Js -type chat -id r[clock microseconds] {
                        j received -ns urn:xmpp:receipts -id $own
                        j store -ns urn:xmpp:hints
                    }]
                    $peer conn writeImmediate [j message -to $ME/Js -type chat -id m[clock microseconds] {
                        j received -ns urn:xmpp:chat-markers:0 -id $own
                        j store -ns urn:xmpp:hints
                    }]
                }
            }
        }
        set ::bench::catchup::seen {}
    }

    # Every place a catch-up spends its time, counted while it runs.
    proc instrument {} {
        set P ::bench::prof::wrap
        $P ::conn::Snit_methodOnEvent           "1 stanza in (Tcl, all)"
        $P ::tacky_mam::Snit_methodonResultMessage "2 mam result collect"
        $P ::tacky_mam::Snit_methodOnFin        "3 mam page (fin+callback)"
        $P ::tacky_message_archivepage::Snit_methodfilePage "4 filePage"
        $P ::tacky_message::Snit_methodParseResultNode "5 ParseResultNode"
        $P ::tacky_message::Snit_methodClassify "6 Classify"
        $P ::tacky_omemo_read::Snit_methoddecryptForwarded "7 omemo decryptForwarded"
        $P ::tacky_omemo_read::Snit_methodDoDecrypt  "7a omemo DoDecrypt"
        $P ::tacky_omemo_read::Snit_methodSynthesisePlain "7c omemo SynthesisePlain"
        $P ::tacky_omemo_identity::Snit_methodCommit     "7b omemo Commit (session persist)"
        $P ::tacky_messagestore::Snit_methodstore "8 messagestore store"
        $P ::tacky_message::Snit_methodApplyMarkerVerdict "8a ApplyMarkerVerdict"
        $P ::tacky_message::Snit_methodApplyPatchVerdict "8b ApplyPatchVerdict"
        $P ::tacky_message::Snit_methodEmitTail "9 EmitTail"
        $P ::tacky_message::Snit_methodFlushRuns "9a FlushRuns"
        $P ::tacky_message_accountwalk::Snit_methodSettleCatchup "9b SettleCatchup"
        $P ::tacky_message::Snit_methodingestLive "9c ingestLive"
        $P ::tacky_message_roomwalks::Snit_methodOnMucCatchupForward "9d room page"
        $P ::tacky_store::Snit_methodsubmit     "10 store submit (other modules)"
        $P ::jlog_type::Snit_methodLog          "11 jlog Log"
        $P ::tacky_client::Snit_methodemit      "12 events (bus + host)"
        $P ::tacky_notify::Snit_methodOnNew     "13 notify OnNew"
        # ParseResultNode again, split by the verdict it returns.
        mock_wrap ::tacky_message ParseResultNode {
            set __t0 [clock microseconds]
            set __c [catch {@O@ {*}$args} __r __o]
            set __v ?
            catch {set __v [dict get $__r verdict]}
            if {$__v eq "marker"} { append __v / [dict get $__r tier] [expr {[dict get $__r own] ? "/own" : "/peer"}] }
            incr ::bench::prof::T([list 5v verdict $__v]) [expr {[clock microseconds] - $__t0}]
            incr ::bench::prof::N([list 5v verdict $__v])
            dict incr __o -level
            return -options $__o $__r
        }
        foreach c [info commands ::tacky::omemo::ratchet::*] {
            if {[string match *__bench $c]} continue
            $P $c "14 ratchet [namespace tail $c]"
        }
    }

    # The sqlite3 handles opened from here on time every statement (by its
    # verb and table) and count the outermost transactions, each a commit.
    # (A `profile` callback would do it in C, but its script clobbers the
    # interpreter's result in the middle of an `eval`.)
    proc watchSql {} {
        rename ::sqlite3 ::sqlite3__bench
        proc ::sqlite3 {name args} {
            set r [uplevel 1 [list ::sqlite3__bench $name {*}$args]]
            if {[llength $args]} {
                set cmd [uplevel 1 [list namespace which -command $name]]
                # BENCH_CACHE_MIB: every store's page cache that many MiB
                # (SQLite's default, which the stores keep, is 2), set with
                # the first statement after the key (nothing may come before
                # PRAGMA key on an encrypted file).
                if {[info exists ::env(BENCH_CACHE_MIB)] && $::env(BENCH_CACHE_MIB) ne ""} {
                    set ::bench::cachePending(${cmd}__bench) 1
                }
                rename $cmd ${cmd}__bench
                proc $cmd {sub args} [string map [list @O@ [list ${cmd}__bench]] {
                    switch -- $sub {
                        eval - onecolumn - exists {
                            if {[info exists ::bench::cachePending(@O@)]
                                    && ![regexp -nocase {^\s*PRAGMA\s+(key|cipher|rekey)} [lindex $args 0]]} {
                                unset ::bench::cachePending(@O@)
                                @O@ eval "PRAGMA cache_size = -[expr {$::env(BENCH_CACHE_MIB) * 1024}]"
                            }
                            set t0 [clock microseconds]
                            set c [catch {uplevel 1 [list @O@ $sub {*}$args]} r o]
                            ::bench::catchup::onSql [lindex $args 0] \
                                [expr {[clock microseconds] - $t0}] @O@
                        }
                        transaction {
                            incr ::bench::txdepth
                            set c [catch {uplevel 1 [list @O@ $sub {*}$args]} r o]
                            if {[incr ::bench::txdepth -1] == 0} {
                                incr ::bench::sqln(COMMIT)
                                incr ::bench::sql(COMMIT) 0
                            }
                        }
                        default {
                            set c [catch {uplevel 1 [list @O@ $sub {*}$args]} r o]
                        }
                    }
                    dict incr o -level
                    return -options $o $r
                }]
            }
            return $r
        }
        set ::bench::txdepth 0
    }
    proc onSql {sql us {db ""}} {
        # BENCH_PLANS=1: every statement's plan read once; one that scans a
        # whole table (no index) is reported with its time.
        if {$db ne "" && [info exists ::env(BENCH_PLANS)] && $::env(BENCH_PLANS)
                && ![info exists ::bench::plan($sql)]} {
            set ::bench::plan($sql) ""
            # One SELECT only: EXPLAIN covers the first statement of a
            # string, and the rest would run a second time.
            set one [string trimright [string trim $sql] ";"]
            if {[regexp -nocase {^(SELECT|WITH)\M} $one] && [string first ";" $one] < 0
                    && ![catch {$db eval "EXPLAIN QUERY PLAN $one"} p]} {
                foreach {id parent notused detail} $p {
                    if {[regexp {^SCAN (\w+)( AS \w+)?$} $detail -> tbl]} {
                        lappend ::bench::plan($sql) "SCAN $tbl"
                    }
                }
            }
        }
        set k [string toupper [lindex [regexp -inline {^\s*(\w+)} $sql] 1]]
        if {$k in {INSERT UPDATE DELETE REPLACE SELECT}} {
            if {[regexp -nocase {(?:INTO|UPDATE|FROM)\s+(\w+)} $sql -> tbl]} {
                append k " " $tbl
            }
        }
        incr ::bench::sql($k) $us
        incr ::bench::sqln($k)
        set t [regsub -all {\s+} [string trim $sql] " "]
        # A long column list says nothing: what follows FROM tells them apart.
        set f [string first " FROM " $t]
        if {$f > 60} { set t "[string range $t 0 40] ...[string range $t $f end]" }
        set t [string range $t 0 220]
        incr ::bench::sqlt($t) $us
        incr ::bench::sqltn($t)
        # Who asked, for a slow one: the procs on the stack, once a caller.
        if {$us > 300 && [info exists ::env(BENCH_CALLERS)] && $::env(BENCH_CALLERS)} {
            set chain {}
            for {set l [expr {[info level] - 2}]} {$l > 0 && [llength $chain] < 8} {incr l -1} {
                set w [namespace tail [lindex [info level $l] 0]]
                if {[string match *__bench $w] || $w eq "apply"} continue
                lappend chain $w
            }
            incr ::bench::callers([list $t $chain])
        }
    }

    proc report {label wall cpu count pages} {
        variable ROUNDS
        say "==== $label: $count stored, $pages archive pages, wall $wall ms, process cpu $cpu ms, [expr {[info exists ::bench::bytes] ? $::bench::bytes : 0}] bytes of results (incl. the trace's own serialising)"
        if {[info exists ::bench::consolebytes]} { say "  console: $::bench::consolebytes bytes of XML told to the host" }
        foreach k [lsort -dictionary [array names ::bench::prof::T]] {
            set t $::bench::prof::T($k)
            set n $::bench::prof::N($k)
            say [format "  %-36s %8.1f ms %7d calls %8.1f us/call" $k [expr {$t / 1000.0}] $n [expr {$n ? double($t) / $n : 0}]]
        }
        set total 0
        set calls 0
        foreach k [array names ::bench::sql] {
            incr total $::bench::sql($k)
            if {$k ne "COMMIT"} { incr calls $::bench::sqln($k) }
        }
        say [format "  %-36s %8.1f ms %7d statements, %d commits" "sql (statements, Tcl side)" \
            [expr {$total / 1e3}] $calls [expr {[info exists ::bench::sqln(COMMIT)] ? $::bench::sqln(COMMIT) : 0}]]
        set i 0
        foreach k [lsort -command {apply {{a b} { expr {$::bench::sql($b) - $::bench::sql($a)}}}} [array names ::bench::sql]] {
            if {$k eq "COMMIT" || [incr i] > 14} continue
            say [format "    %-34s %8.1f ms %7d" $k [expr {$::bench::sql($k) / 1e3}] $::bench::sqln($k)]
        }
        say "  slowest statements by total time:"
        set i 0
        foreach k [lsort -command {apply {{a b} { expr {$::bench::sqlt($b) - $::bench::sqlt($a)}}}} [array names ::bench::sqlt]] {
            if {[incr i] > 14} break
            say [format "    %8.1f ms %6d  %s" [expr {$::bench::sqlt($k) / 1e3}] $::bench::sqltn($k) $k]
        }
        if {[array exists ::bench::callers]} {
            say "  callers of slow statements:"
            foreach k [lsort -command {apply {{a b} { expr {$::bench::callers($b) - $::bench::callers($a)}}}} [array names ::bench::callers]] {
                say "    $::bench::callers($k)  [lindex $k 1]  [string range [lindex $k 0] 0 60]"
            }
        }
        if {[array exists ::bench::plan]} {
            say "  statements that scan a whole table:"
            foreach k [array names ::bench::plan] {
                if {$::bench::plan($k) eq ""} continue
                set t [regsub -all {\s+} [string trim $k] " "]
                set f [string first " FROM " $t]
                if {$f > 60} { set t "[string range $t 0 40] ...[string range $t $f end]" }
                say "    $::bench::plan($k): [string range $t 0 260]"
            }
        }
        set ev {}
        foreach k [array names ::bench::events] { lappend ev "$k=$::bench::events($k)" }
        say "  host events: [lsort $ev]"
    }

    proc countEvent {module event args} {
        incr ::bench::events($module/$event)
    }

    # Sign the account back in and wait for the account walk and the
    # room's.
    proc catchup {} {
        variable ME
        variable ROOM
        variable TIMEOUT
        set ::bench::catchup::pages 0
        set ::bench::catchup::done ""
        set ::bench::catchup::rdone ""
        set ::bench::catchup::stored 0
        set ls {}
        set ::bench::catchup::startedAt ""
        lappend ls [tacky listen message <CatchupStarted> -acc $ME -jid "" \
            {apply {{ev} { if {$::bench::catchup::startedAt eq ""} { set ::bench::catchup::startedAt [list [clock milliseconds] [::bench::prof::cpu]] } }}}]
        lappend ls [tacky listen mam <QueryEnd> -acc $ME \
            {apply {{ev} { incr ::bench::catchup::pages }}}]
        # The counts may be 0 (a room whose join history carried every
        # line), which wait_var reads as not yet: it waits on the flags.
        set ::bench::catchup::doneFlag 0
        set ::bench::catchup::rdoneFlag 0
        lappend ls [tacky listen message <CatchupDone> -acc $ME -jid "" \
            {apply {{ev} { set ::bench::catchup::done [dict get $ev -count]; set ::bench::catchup::doneFlag 1 }}}]
        # A room may take more than one bracket (its newest page at the
        # join, then its walk in line behind the account's): every one is
        # counted and the room is done when each has closed.
        set ::bench::catchup::rstarts 0
        set ::bench::catchup::rdones 0
        set ::bench::catchup::rlast 0
        lappend ls [tacky listen message <CatchupStarted> -acc $ME -jid $ROOM?join \
            {apply {{ev} { incr ::bench::catchup::rstarts }}}]
        lappend ls [tacky listen message <CatchupDone> -acc $ME -jid $ROOM?join \
            {apply {{ev} {
                set ::bench::catchup::rdone [dict get $ev -count]
                set ::bench::catchup::rdoneFlag 1
                incr ::bench::catchup::rdones
                set ::bench::catchup::rlast [clock milliseconds]
            }}}]
        set ::bench::catchup::proc0 [::bench::obs::procState]
        set ::bench::catchup::calib0 [::bench::obs::calib]
        ::bench::prof::reset
        set c0 [::bench::prof::cpu]
        ::bench::obs::begin
        set t0 [clock milliseconds]
        tacky account enable -acc $ME
        say "catchup: account enabled"
        try {
            wait_var ::bench::catchup::doneFlag $TIMEOUT
            set t1 [clock milliseconds]
            set c1 [::bench::prof::cpu]
            say "catchup: account <CatchupDone> after [expr {$t1 - $t0}] ms"
            wait_var ::bench::catchup::rdoneFlag $TIMEOUT
            # A walk in line starts when the account's settles: a moment
            # for it to open, then until every bracket has closed.
            settle 250
            waitUntil {$::bench::catchup::rstarts <= $::bench::catchup::rdones} $TIMEOUT
            say "catchup: room <CatchupDone> after [expr {$::bench::catchup::rlast - $t0}] ms ($::bench::catchup::rdones brackets)"
        } finally {
            foreach l $ls { tacky unlisten $l }
        }
        set t2 $::bench::catchup::rlast
        set c2 [::bench::prof::cpu]
        set ::bench::catchup::doneMs [expr {$t1 - $t0}]
        set ::bench::catchup::rdoneMs [expr {$t2 - $t0}]
        if {$::bench::catchup::startedAt ne ""} {
            lassign $::bench::catchup::startedAt ts cs
            say "before the walk: <CatchupStarted> [expr {$ts - $t0}] ms after enable, cpu [expr {$cs - $c0}] ms"
        }
        report "account walk" [expr {$t1 - $t0}] [expr {$c1 - $c0}] \
            $::bench::catchup::done $::bench::catchup::pages
        say "room walk done [expr {$t2 - $t0}] ms after sign-in ($::bench::catchup::rdone stored), cpu to then [expr {$c2 - $c0}] ms"
        list $::bench::catchup::done $::bench::catchup::rdone
    }

    test bench-catchup {the account catches up a mixed backlog of some 5,000 archived stanzas} \
        -constraints {withServer notProsody} \
        -setup {
            ::bench::catchup::watchSql
        } -cleanup {
            catch {tacky destroy}
            catch {file delete -force /tmp/bench-keyed-[pid]}
        } -body {
            variable ROUNDS
            # BENCH_DEBUG_FILL=1: the debug log from the start, the fill
            # included, to _build/bench-fill-debug.log in the checkout.
            if {[info exists ::env(BENCH_DEBUG_FILL)] && $::env(BENCH_DEBUG_FILL)} {
                jlog configureDebug -debug-level debug -debug-file /src/_build/bench-fill-debug.log
            }
            fill
            ::bench::catchup::say "proc: after the fill [::bench::obs::procState], calib [::bench::obs::calib] us"
            if {[info exists ::env(BENCH_DEBUG)] && $::env(BENCH_DEBUG)} {
                jlog configureDebug -debug-level debug -debug-file /tmp/bench-debug.log
            }
            # BENCH_KEYED: the app started again on that profile, as the
            # laptop was: every store opened afresh, nothing in its cache.
            if {[::bench::catchup::Keyed]} {
                set t0 [clock milliseconds]
                tacky destroy
                # Locked until unlocked: server_tacky's setting waits for it.
                catch {server_tacky {*}$::bench::catchup::profile}
                tacky storage unlock -key $::bench::catchup::key
                tacky setting set -key messages_from_strangers -value 1
                ::bench::catchup::say "reopened the keyed profile in [expr {[clock milliseconds] - $t0}] ms"
            }
            if {[info exists ::env(BENCH_CONSOLE)] && $::env(BENCH_CONSOLE)} {
                if {[catch {tacky account xml_console -acc $::bench::catchup::ME -enabled 1} e]} { ::bench::catchup::say "console: $e" }
                tacky listen account <XmlConsole> -acc $::bench::catchup::ME \
                    {apply {{ev} {
                        incr ::bench::consolebytes [string length [dict get $ev -xml]]
                        ::bench::obs::onConsole $ev
                    }}}
            }
            instrument
            ::bench::obs::install $::bench::catchup::ME
            # The archive's bytes, as the wire carried them (near enough: the
            # result serialised again).
            if {[info exists ::env(BENCH_BYTES)] && $::env(BENCH_BYTES)} {
                mock_trace add ::tacky_mam onResultMessage enter \
                    {apply {{cmd op} { incr ::bench::bytes [string length [::tacky::core::xml::write [lindex $cmd end]]] }}}
            }
            # Count what the host is told during the walk, by name.
            mock_trace add ::tacky_client emit enter \
                {apply {{cmd op} { incr ::bench::events([lindex $cmd 5]/[lindex $cmd 6]) }}}
            lassign [catchup] n r
            # What this client says once the walks are over, held until then.
            if {[info exists ::env(BENCH_CONSOLE)] && $::env(BENCH_CONSOLE)} {
                ::bench::catchup::settle [expr {[info exists ::env(BENCH_SETTLE_MS)] ? $::env(BENCH_SETTLE_MS) : 5000}]
            }
            ::bench::obs::stop
            set cal1 [::bench::obs::calib]
            ::bench::catchup::say "calib: $::bench::catchup::calib0 us before the run, $cal1 us after (a fixed Tcl loop; times on a loaded machine scale with it)"
            ::bench::catchup::say "calib-row: before=$::bench::catchup::calib0 after=$cal1"
            ::bench::catchup::say "proc: before $::bench::catchup::proc0; after [::bench::obs::procState]"
            lappend ::bench::obs::myRes [jid resource [[tacky client $::bench::catchup::ME] cget -jid]]
            set newest {}
            set chats {}
            foreach u $::bench::catchup::SENDERS {
                set chat $u@$::bench::catchup::HOST
                lappend chats $chat
                dict set newest $chat [dict get [::bench::catchup::newestRow $::bench::catchup::ME $chat] timestamp]
            }
            # The newest row from a peer in each chat: our own other
            # device's messages may be the newest and stay sealed until the
            # walk opens them in order, while what the user waits for is
            # the peers'.
            set peerNewest {}
            foreach chat $chats {
                set ts 0
                foreach m [dict get [[tacky client $::bench::catchup::ME] message messagestore get latest $chat 300] messages] {
                    if {[dict exists $m is_outgoing]} {
                        set own [dict get $m is_outgoing]
                    } else {
                        set own [expr {[jid bare [dict getdef $m from_jid ""]] eq $::bench::catchup::ME}]
                    }
                    if {!$own && [dict get $m timestamp] > $ts} { set ts [dict get $m timestamp] }
                }
                dict set peerNewest $chat $ts
            }
            ::bench::obs::drawReport $chats $newest $::bench::catchup::doneMs $::bench::catchup::rdoneMs $peerNewest
            ::bench::obs::pageReport
            ::bench::obs::composeReport
            ::bench::obs::outReport $::bench::catchup::doneMs $::bench::catchup::rdoneMs
            expr {$n > 0 && $r ne ""}
        } -result 1
}
