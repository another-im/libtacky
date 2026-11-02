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
# raw_xml each, chats in runs of 25). The figures are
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

namespace eval ::bench::catchup {
    variable HOST example.local
    variable TIMEOUT 900000
    variable ME search5a@example.local
    variable ROOM benchroom@conference.example.local
    variable ROUNDS [expr {[info exists ::env(BENCH_ROUNDS)] ? $::env(BENCH_ROUNDS) : 1000}]
    variable SENDERS {romeo juliet}

    proc pass {user} { return ${user}pass }
    proc say {args} { puts stderr "bench: [join $args]" }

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
        wait_events $waits $TIMEOUT
        set me [tacky client $ME]
        # Our OMEMO device on the server, its bundle fetched by the senders.
        foreach u $SENDERS {
            set ::bench::catchup::prep 0
            [tacky client $u@$HOST] omemo prepare_chat -jid $ME \
                -command {apply {args { set ::bench::catchup::prep 1 }}}
            wait_value ::bench::catchup::prep 1 $TIMEOUT
        }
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
        tacky account disable -acc $ME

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
                $peer message edit -chat $ME -timestamp [dict get $row timestamp] -body "$u says $i (edited)"
                incr sends
                catch {$peer message react -chat $ME -timestamp [dict get $row timestamp] -emoji "👍"}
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
            }
        }
        foreach s $SENDERS { ping $s@$HOST }
        rawPing
        AnswerDump
        rawPing
        foreach u $SENDERS { ping $u@$HOST }
        say "filled in [expr {[clock milliseconds] - $t0}] ms"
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
        $P ::tacky_message::Snit_methodCatchupPage "4 CatchupPage"
        $P ::tacky_message::Snit_methodParseResultNode "5 ParseResultNode"
        $P ::tacky_message::Snit_methodClassify "6 Classify"
        $P ::tacky_omemo::Snit_methoddecryptForwarded "7 omemo decryptForwarded"
        $P ::tacky_omemo::Snit_methodDoDecrypt  "7a omemo DoDecrypt"
        $P ::tacky_omemo::Snit_methodSynthesisePlain "7c omemo SynthesisePlain"
        $P ::tacky_omemo::Snit_methodSave       "7b omemo Save (session persist)"
        $P ::tacky_messagestore::Snit_methodstore "8 messagestore store"
        $P ::tacky_message::Snit_methodApplyMarkerVerdict "8a ApplyMarkerVerdict"
        $P ::tacky_message::Snit_methodApplyPatchVerdict "8b ApplyPatchVerdict"
        $P ::tacky_message::Snit_methodEmitTail "9 EmitTail"
        $P ::tacky_message::Snit_methodFlushRuns "9a FlushRuns"
        $P ::tacky_message::Snit_methodSettleCatchup "9b SettleCatchup"
        $P ::tacky_message::Snit_methodingestLive "9c ingestLive"
        $P ::tacky_message::Snit_methodOnMucCatchupForward "9d room page"
        $P ::tacky_store::Snit_methodsubmit     "10 store submit (other modules)"
        $P ::jlog_type::Snit_methodLog          "11 jlog Log"
        $P ::tacky_client::Snit_methodemit      "12 events (bus + host)"
        $P ::tacky_notify::Snit_methodOnNew     "13 notify OnNew"
        # ParseResultNode again, split by the verdict it returns.
        rename ::tacky_message::Snit_methodParseResultNode ::tacky_message::PRN__bench
        proc ::tacky_message::Snit_methodParseResultNode args {
            set t0 [clock microseconds]
            set c [catch {uplevel 1 [list ::tacky_message::PRN__bench {*}$args]} r o]
            set v ?
            catch {set v [dict get $r verdict]}
            if {$v eq "marker"} { append v / [dict get $r tier] [expr {[dict get $r own] ? "/own" : "/peer"}] }
            incr ::bench::prof::T([list 5v verdict $v]) [expr {[clock microseconds] - $t0}]
            incr ::bench::prof::N([list 5v verdict $v])
            dict incr o -level
            return -options $o $r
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
        lappend ls [tacky listen message <CatchupDone> -acc $ME -jid "" \
            {apply {{ev} { set ::bench::catchup::done [dict get $ev -count] }}}]
        lappend ls [tacky listen message <CatchupDone> -acc $ME -jid $ROOM?join \
            {apply {{ev} { set ::bench::catchup::rdone [dict get $ev -count] }}}]
        ::bench::prof::reset
        set c0 [::bench::prof::cpu]
        set t0 [clock milliseconds]
        tacky account enable -acc $ME
        try {
            wait_var ::bench::catchup::done $TIMEOUT
            set t1 [clock milliseconds]
            set c1 [::bench::prof::cpu]
            if {$::bench::catchup::rdone eq ""} { wait_var ::bench::catchup::rdone $TIMEOUT }
        } finally {
            foreach l $ls { tacky unlisten $l }
        }
        set t2 [clock milliseconds]
        set c2 [::bench::prof::cpu]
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
            fill
            if {[info exists ::env(BENCH_DEBUG)] && $::env(BENCH_DEBUG)} {
                jlog configureDebug -debug-level debug -debug-file /tmp/bench-debug.log
            }
            if {[info exists ::env(BENCH_CONSOLE)] && $::env(BENCH_CONSOLE)} {
                if {[catch {tacky account xml_console -acc $::bench::catchup::ME -enabled 1} e]} { ::bench::catchup::say "console: $e" }
                tacky listen account <XmlConsole> -acc $::bench::catchup::ME \
                    {apply {{ev} { incr ::bench::consolebytes [string length [dict get $ev -xml]] }}}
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
            instrument
            # The archive's bytes, as the wire carried them (near enough: the
            # result serialised again).
            if {[info exists ::env(BENCH_BYTES)] && $::env(BENCH_BYTES)} {
                trace add execution ::tacky_mam::Snit_methodonResultMessage enter \
                    {apply {{cmd op} { incr ::bench::bytes [string length [::tacky::core::xml::write [lindex $cmd end]]] }}}
            }
            # Count what the host is told during the walk, by name.
            trace add execution ::tacky_client::Snit_methodemit enter \
                {apply {{cmd op} { incr ::bench::events([lindex $cmd 5]/[lindex $cmd 6]) }}}
            lassign [catchup] n r
            expr {$n > 0 && $r ne ""}
        } -result 1
}
