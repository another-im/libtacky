# A benchmark, not a suite: what an account's reconnect costs, from
# `account enable` to the account's <CatchupDone> and every room's, with
# nothing missed and with a backlog, as a timeline of the stream's events,
# the IQ round trips and where the CPU went. Named bench_*, so `run.tcl
# -integration` never picks it up by itself; run it by name against the
# ejabberd rig:
#
#   XMPP_PORT=6222 XMPP_HTTP_PORT=6280 XMPP_COMPONENT_PORT=6347 \
#     LIBTACKY_RUN_ARGS='-e BENCH_ROUNDS=300' \
#     tests/servers/with_ejabberd.sh tests/servers/in_image.sh \
#     tclsh9.0 tests/run.tcl -v -integration bench_reconnect.tcl
#
# Knobs: BENCH_ROUNDS (default 300) the 1:1 rounds of the backlog,
# BENCH_ROOMS (4) the bookmarked rooms, BENCH_ROOM_MSGS (150) the backlog of
# each, BENCH_HISTORY (0) older rows put in the store first, BENCH_DISK=1 a
# store on disk in BENCH_DIR (/src/_build/bench-reconnect; the default is a transient
# one in the image's /tmp), BENCH_PROF=1 the CPU by procedure (exclusive,
# with the wrapping's own cost in it) and the account store's statements, BENCH_DEBUG=1 the debug log to a file.
# The user scale of 2026-10-30 (60,000 rows, 200 chats, 500 contacts):
# BENCH_KEYED=1 an encrypted store (a random raw key) whose history rows carry
# a 900-byte raw_xml as received rows do, BENCH_CHATS (50) the chats the
# history is spread over besides romeo and juliet, BENCH_CONTACTS (0) roster
# contacts added before the history, e.g. BENCH_HISTORY=60000 BENCH_KEYED=1
# BENCH_CHATS=200 BENCH_CONTACTS=500.
# The figures go to stderr as `bench: ...` lines; the one test passes when
# every catch-up completes, timing is never asserted (ROBOTS.md).
#
# The shape: the account (search6a) has ten 1:1 chats and BENCH_ROOMS rooms
# in its store. Two tacky peers (romeo with OMEMO 2, juliet with OMEMO 0.3
# alone) and eight bare sessions (plain, asking receipts and markers) write
# to it while it is away; our other device (a bare session, search6a/Js)
# answers what it sees with a receipt and a <received/> marker and now and
# then a <displayed/> and a reply; the tacky peers now and then correct and
# react. The rooms get groupchat messages from romeo and juliet. Phases:
# a reconnect with nothing missed, one with the backlog, one with nothing
# missed again, and (BENCH_RESUME, on by default) a resume: the account
# suspended as a laptop's sleep leaves it, the backlog written meanwhile
# and our other device (a phone, a second client of the account) editing
# BENCH_DRAFTS drafts (200) over BENCH_DRAFT_CHATS chats (5), then resumed,
# the server replaying what it queued for the session.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::bench::rc {
    variable HOST example.local
    variable TIMEOUT 900000
    variable ME search6a@example.local
    variable ROUNDS [expr {[info exists ::env(BENCH_ROUNDS)] ? $::env(BENCH_ROUNDS) : 300}]
    variable NROOMS [expr {[info exists ::env(BENCH_ROOMS)] ? $::env(BENCH_ROOMS) : 4}]
    variable ROOMMSGS [expr {[info exists ::env(BENCH_ROOM_MSGS)] ? $::env(BENCH_ROOM_MSGS) : 150}]
    variable TACKY {romeo juliet}
    variable BARE {search1a search1b search2a search2b search3a search3b search4a search4b}
    variable ROOMS {}

    proc pass {user} { return ${user}pass }
    proc say {args} { puts stderr "bench: [join $args]" }
    proc env {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }

    proc ping {acc} {
        variable HOST
        variable TIMEOUT
        set v ::bench::rc::pong[incr ::bench::rc::pn]
        set $v 0
        [tacky client $acc] iq request -type get -to $HOST \
            -payload [j ping -ns urn:xmpp:ping] \
            -command [list apply {{v args} { set $v 1 }} $v]
        wait_value $v 1 $TIMEOUT
    }

    # A ping on a bare session, answered through its -onstanza.
    proc rawPing {s} {
        variable HOST
        variable TIMEOUT
        set id rawping[incr ::bench::rc::pn]
        set ::bench::rc::rawpong($id) 0
        $s write [j iq -type get -to $HOST -id $id { j ping -ns urn:xmpp:ping }]
        wait_value ::bench::rc::rawpong($id) 1 $TIMEOUT
    }

    proc onBare {who stanza} {
        set tag [dict get $stanza tag]
        if {$tag eq "iq"} {
            set id [xsearch $stanza -get @id]
            if {[info exists ::bench::rc::rawpong($id)]} { set ::bench::rc::rawpong($id) 1 }
            return
        }
        # Our other device remembers what the peers sent it, to answer.
        if {$who eq "Js" && $tag eq "message"
                && ([xsearch $stanza body] ne "" || [xsearch $stanza encrypted] ne "")
                && [xsearch $stanza replace] eq ""
                && [xsearch $stanza -get @type] ne "groupchat"} {
            set id [xsearch $stanza -get @id]
            if {$id ne ""} { lappend ::bench::rc::seen [list [xsearch $stanza -get @from] $id] }
        }
    }

    proc bare {name user resource} {
        variable HOST
        variable TIMEOUT
        set ::bench::rc::ready($name) 0
        conn $name {*}[server_args] -host $HOST -username $user \
            -password [pass $user] -resource $resource \
            -onready [list apply {{n args} { set ::bench::rc::ready($n) 1 }} $name] \
            -onstanza [list ::bench::rc::onBare $resource]
        $name connect
        wait_value ::bench::rc::ready($name) 1 $TIMEOUT
        $name write [j presence]
    }

    # Older history in the store, as a desktop has after months: 40 % with
    # romeo and juliet, the rest over 50 other chats.
    proc History {me} {
        variable HOST
        variable ME
        set n [env BENCH_HISTORY 0]
        if {!$n} return
        set t0 [clock milliseconds]
        set base [expr {[clock microseconds] - 60 * 86400 * 1000000}]
        set batch {}
        for {set i 0} {$i < $n} {incr i} {
            set r [expr {$i % 10}]
            if {$r < 4} { set chat romeo@$HOST } elseif {$r < 8} { set chat juliet@$HOST } else {
                set chat other[expr {$i % [env BENCH_CHATS 50]}]@$HOST
            }
            set own [expr {$i % 3 == 0}]
            lappend batch [dict create timestamp [expr {$base + $i * 1000000}] \
                chat_jid $chat from_jid [expr {$own ? "$ME/old" : "$chat/phone"}] \
                body "history line $i [string repeat y [expr {$i % 80}]]" \
                server_id hist$i own_id [expr {$own ? "own$i" : ""}] \
                origin_id org$i raw_xml [expr {[env BENCH_KEYED 0] ? "<message id='org$i'>[string repeat r 900]</message>" : ""}]]
            if {[llength $batch] == 500 || $i == $n - 1} {
                foreach m $batch { lappend by([dict get $m chat_jid]) $m }
                foreach c [array names by] { $me message messagestore store $by($c) }
                array unset by
                set batch {}
            }
        }
        say "history: $n rows stored in [expr {[clock milliseconds] - $t0}] ms"
    }

    proc setup {} {
        variable HOST
        variable ME
        variable TACKY
        variable BARE
        variable NROOMS
        variable ROOMS
        variable TIMEOUT
        set args {}
        if {[env BENCH_DISK 0]} {
            set dir [env BENCH_DIR /src/_build/bench-reconnect]
            file delete -force $dir
            file mkdir $dir
            lappend args -transient 0 -config-dir $dir/config -data-dir $dir/data -cache-dir $dir/cache
            say "store on disk: $dir"
        }
        server_tacky {*}$args
        if {[env BENCH_KEYED 0]} {
            package require tacky::crypto
            tacky storage encrypt -key [::tacky::crypto::random 32]
            say "store keyed"
        }
        set waits {}
        foreach u [list {*}$TACKY search6a] {
            tacky account add -acc $u@$HOST -password [pass $u] -domain $HOST -username $u
            tacky account enable -acc $u@$HOST
            lappend waits [list message <CatchupDone> -acc $u@$HOST -jid ""]
        }
        wait_events $waits $TIMEOUT
        set me [tacky client $ME]
        # juliet speaks OMEMO 0.3 to us, romeo OMEMO 2.
        [tacky client juliet@$HOST] omemo set_mode -jid $ME -mode legacy
        foreach u $TACKY {
            set ::bench::rc::prep 0
            [tacky client $u@$HOST] omemo prepare_chat -jid $ME \
                -command {apply {args { set ::bench::rc::prep 1 }}}
            wait_value ::bench::rc::prep 1 $TIMEOUT
        }
        # The rooms: juliet owns them, romeo and we are in them, ours
        # bookmarked to autojoin.
        for {set r 0} {$r < $NROOMS} {incr r} {
            set room benchrc$r@conference.$HOST
            lappend ROOMS $room
            set ::bench::rc::j 0
            set l [tacky listen muc <Joined> -acc juliet@$HOST -jid $room {apply {args { set ::bench::rc::j 1 }}}]
            [tacky client juliet@$HOST] muc join -jid $room -nick juliet
            wait_value ::bench::rc::j 1 $TIMEOUT
            tacky unlisten $l
            set ::bench::rc::made 0
            [tacky client juliet@$HOST] muc create_instant -jid $room \
                -command {apply {args { set ::bench::rc::made 1 }}}
            wait_value ::bench::rc::made 1 $TIMEOUT
            foreach who [list romeo@$HOST $ME] nick {romeo me} {
                set ::bench::rc::j 0
                set l [tacky listen muc <Joined> -acc $who -jid $room {apply {args { set ::bench::rc::j 1 }}}]
                if {$who eq $ME} {
                    $me bookmarks item -jid $room -autojoin 1 -nick $nick
                } else {
                    [tacky client $who] muc join -jid $room -nick $nick
                }
                wait_value ::bench::rc::j 1 $TIMEOUT
                tacky unlisten $l
            }
            [tacky client juliet@$HOST] muc say -jid $room -body "room $r anchor"
        }
        # Every 1:1 chat with something in it.
        foreach u $TACKY {
            [tacky client $u@$HOST] message send -chat $ME -body "hello from $u"
        }
        foreach u $BARE {
            bare b_$u $u phone
            b_$u write [j message -to $ME -type chat -id a[clock microseconds] {
                j body -body "hello from $u"
            }]
            rawPing b_$u
        }
        foreach u $TACKY { ping $u@$HOST }
        ping $ME
        set nc [env BENCH_CONTACTS 0]
        if {$nc} {
            set t0 [clock milliseconds]
            for {set i 0} {$i < $nc} {incr i} { $me roster item -jid contact$i@$HOST -name "Contact $i" -groups {Friends} }
            ping $ME
            say "roster: $nc contacts added in [expr {[clock milliseconds] - $t0}] ms"
        }
        History $me
        after 2000 {set ::bench::rc::settle 1}
        vwait ::bench::rc::settle
    }

    # The backlog, written while the account is away.
    proc fill {} {
        variable HOST
        variable ME
        variable TACKY
        variable BARE
        variable ROUNDS
        variable ROOMS
        variable ROOMMSGS
        variable TIMEOUT
        set ::bench::rc::seen {}
        bare js search6a Js
        say "filling: $ROUNDS 1:1 rounds, [llength $ROOMS] rooms x $ROOMMSGS"
        set t0 [clock milliseconds]
        set nb [llength $BARE]
        for {set i 0} {$i < $ROUNDS} {incr i} {
            if {$i % 3 == 0} {
                set u [lindex $TACKY [expr {($i / 3) % 2}]]
                set peer [tacky client $u@$HOST]
                $peer message send -chat $ME -body "$u says $i: [string repeat x [expr {20 + $i % 60}]]"
                if {$i % 15 == 0} {
                    set row [lindex [dict get [$peer message messagestore get latest $ME 1] messages] end]
                    $peer message edit -chat $ME -id [row_id_of $peer $ME [dict get $row timestamp]] -body "$u says $i (edited)"
                    catch {$peer message react -chat $ME -id [row_id_of $peer $ME [dict get $row timestamp]] -emoji "👍"}
                }
            } else {
                set u [lindex $BARE [expr {$i % $nb}]]
                b_$u write [j message -to $ME -type chat -id p$i-[clock microseconds] {
                    j body -body "$u line $i [string repeat z [expr {$i % 70}]]"
                    j request -ns urn:xmpp:receipts
                    j markable -ns urn:xmpp:chat-markers:0
                }]
            }
            if {$i % 25 == 24} { Sync }
        }
        set k 0
        foreach room $ROOMS {
            for {set i 0} {$i < $ROOMMSGS} {incr i} {
                set u [lindex $TACKY [expr {$i % 2}]]
                [tacky client $u@$HOST] muc say -jid $room -body "room line $i in $room"
                if {[incr k] % 50 == 0} { foreach t $TACKY { ping $t@$HOST } }
            }
        }
        Sync
        say "filled in [expr {[clock milliseconds] - $t0}] ms"
        js close
        js destroy
    }

    proc Sync {} {
        variable TACKY
        variable BARE
        variable HOST
        foreach t $TACKY { ping $t@$HOST }
        foreach u $BARE { rawPing b_$u }
        rawPing js
        Answer
        rawPing js
    }

    # What search6a/Js sends for the peer messages it saw: a receipt and a
    # marker in one stanza, every 4th a <displayed/> and a reply of ours.
    proc Answer {} {
        foreach s $::bench::rc::seen {
            lassign $s from id
            incr ::bench::rc::answered
            js write [j message -to $from -type chat -id js[clock microseconds] {
                j received -ns urn:xmpp:receipts -id $id
                j received -ns urn:xmpp:chat-markers:0 -id $id
            }]
            if {$::bench::rc::answered % 4 == 0} {
                js write [j message -to [jid bare $from] -type chat -id jsd[clock microseconds] {
                    j displayed -ns urn:xmpp:chat-markers:0 -id $id
                    j store -ns urn:xmpp:hints
                }]
                js write [j message -to [jid bare $from] -type chat -id jsr[clock microseconds] {
                    j body -body "a reply of ours from the other device"
                    j request -ns urn:xmpp:receipts
                    j markable -ns urn:xmpp:chat-markers:0
                }]
            }
        }
        set ::bench::rc::seen {}
    }

    proc waitUntil {body {timeout 60000}} {
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            if {[clock milliseconds] > $deadline} { error "waitUntil timeout: $body" }
            settle 50
        }
    }
    proc settle {ms} {
        after $ms [list set ::bench::rc::_settled 1]
        vwait ::bench::rc::_settled
    }

    # Our other device, a phone: a second client of the account, outside
    # the account table, with a store and an OMEMO device of its own, which
    # writes the drafts (chatsync) the account's devices share.
    proc twin {} {
        variable HOST
        variable ME
        set c [tacky_client ::bench::rc::twinc -username search6a \
            -password [pass search6a] -host $HOST -resource phone -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        set ::bench::rc::twin $c
        return $c
    }

    # BENCH_DRAFTS draft edits on the phone over BENCH_DRAFT_CHATS chats, as
    # typing publishes them, while the account here is suspended.
    proc drafts {} {
        variable HOST
        variable TACKY
        variable BARE
        set n [env BENCH_DRAFTS 200]
        set chats [lrange [concat $TACKY $BARE] 0 [expr {[env BENCH_DRAFT_CHATS 5] - 1}]]
        set t0 [clock milliseconds]
        for {set i 0} {$i < $n} {incr i} {
            set chat [lindex $chats [expr {$i % [llength $chats]}]]@$HOST
            $::bench::rc::twin chatsync draft -jid $chat -text "draft $i [string repeat d [expr {$i % 40}]]"
            if {$i % 20 == 19} { settle 20 }
        }
        say "drafts: $n edits over [llength $chats] chats in [expr {[clock milliseconds] - $t0}] ms"
    }

    # ---- what is recorded while a reconnect runs -------------------------

    # The host events the account's client tells, with their time.
    proc onEmit {cmd op} {
        if {!$::bench::rc::rec} return
        if {[lindex $cmd 4] ne $::bench::rc::meCmd} return
        set t [expr {[clock microseconds] - $::bench::rc::t0}]
        set name [lindex $cmd 5]/[lindex $cmd 6]
        set rest [lrange $cmd 7 end]
        lappend ::bench::rc::evs [list $t $name $rest]
    }

    # Every IQ the account asks, with when it went, when it was answered
    # and how long its handler ran.
    proc wrapIq {} {
        rename ::iq::Snit_methodrequest ::iq::Snit_methodrequest__bench
        proc ::iq::Snit_methodrequest {type selfns win self args} {
            if {$::bench::rc::rec && $self eq "$::bench::rc::meCmd.iq"} {
                set i [incr ::bench::rc::iqn]
                set p [dict getdef $args -payload ""]
                set label [string range [regsub -all {\s+} [::tacky::core::xml::write $p] " "] 0 110]
                set ::bench::rc::iqs($i) [list [expr {[clock microseconds] - $::bench::rc::t0}] \
                    [dict getdef $args -to ""] $label "" ""]
                if {[dict exists $args -command]} {
                    dict set args -command [list ::bench::rc::iqAnswered $i [dict get $args -command]]
                }
            }
            tailcall ::iq::Snit_methodrequest__bench $type $selfns $win $self {*}$args
        }
    }
    proc iqAnswered {i cmd args} {
        set t [clock microseconds]
        set c [catch {uplevel #0 [list {*}$cmd {*}$args]} r o]
        set t1 [clock microseconds]
        if {[info exists ::bench::rc::iqs($i)]} {
            lset ::bench::rc::iqs($i) 3 [expr {$t - $::bench::rc::t0}]
            lset ::bench::rc::iqs($i) 4 [expr {$t1 - $t}]
        }
        return -options $o $r
    }

    # The CPU by procedure, exclusive of what it called (wrapped ones).
    proc wrapProf {} {
        set ::bench::rc::stack {}
        set n 0
        foreach ns {::tacky_message ::tacky_messagestore ::tacky_omemo ::tacky_chatlist
                    ::tacky_chatsync ::tacky_muc ::tacky_mam ::tacky_author ::tacky_notify
                    ::tacky_bookmarks ::tacky_roster ::tacky_chats ::tacky_store ::tacky_pubsub
                    ::tacky_caps ::tacky_disco ::tacky_vcard ::tacky_avatar ::tacky_stickers
                    ::tacky_push ::tacky_client ::iq ::conn ::tacky_presence ::tacky_blocking} {
            foreach c [info commands ${ns}::Snit_method*] {
                if {[string match *__bench $c] || [string match *__prof $c]} continue
                rename $c ${c}__prof
                proc $c args [string map [list @O@ [list ${c}__prof] @L@ [list [string trimleft $ns :]::[string range [namespace tail $c] 11 end]]] {
                    if {!$::bench::rc::rec} { tailcall @O@ {*}$args }
                    set t0 [clock microseconds]
                    lappend ::bench::rc::stack 0
                    set c [catch {uplevel 1 [list @O@ {*}$args]} r o]
                    set el [expr {[clock microseconds] - $t0}]
                    set inner [lindex $::bench::rc::stack end]
                    set ::bench::rc::stack [lrange $::bench::rc::stack 0 end-1]
                    if {[llength $::bench::rc::stack]} {
                        lset ::bench::rc::stack end [expr {[lindex $::bench::rc::stack end] + $el}]
                    }
                    incr ::bench::rc::self(@L@) [expr {$el - $inner}]
                    incr ::bench::rc::incl(@L@) $el
                    incr ::bench::rc::calls(@L@)
                    dict incr o -level
                    return -options $o $r
                }]
                incr n
            }
        }
        say "profiler: $n methods wrapped"
        # The account store's statements, by text, their time also taken off
        # the method that ran them.
        foreach v [[tacky client $::bench::rc::ME] message messagestore info vars db] {
            set db [set $v]
        }
        set cmd [namespace which -command $db]
        rename $cmd ${cmd}__prof
        proc $cmd {sub args} [string map [list @O@ [list ${cmd}__prof]] {
            if {!$::bench::rc::rec || $sub ni {eval onecolumn exists}} { tailcall @O@ $sub {*}$args }
            set t0 [clock microseconds]
            set c [catch {uplevel 1 [list @O@ $sub {*}$args]} r o]
            set el [expr {[clock microseconds] - $t0}]
            set k [string range [regsub -all {\s+} [string trim [lindex $args 0]] " "] 0 110]
            incr ::bench::rc::sql($k) $el
            incr ::bench::rc::sqln($k)
            if {[llength $::bench::rc::stack]} {
                lset ::bench::rc::stack end [expr {[lindex $::bench::rc::stack end] + $el}]
            }
            dict incr o -level
            return -options $o $r
        }]
    }

    # xsearch's calls and time, apart.
    proc wrapXsearch {} {
        rename ::xsearch ::xsearch__bench
        proc ::xsearch {node args} {
            if {!$::bench::rc::rec} { tailcall ::xsearch__bench $node {*}$args }
            set t0 [clock microseconds]
            set c [catch {uplevel 1 [list ::xsearch__bench $node {*}$args]} r o]
            incr ::bench::rc::xs [expr {[clock microseconds] - $t0}]
            incr ::bench::rc::xsn
            dict incr o -level
            return -options $o $r
        }
    }

    proc cpu {} {
        set f [open /proc/self/stat]
        set s [read $f]
        close $f
        set s [string range $s [expr {[string last ")" $s] + 2}] end]
        expr {([lindex $s 11] + [lindex $s 12]) * 10}
    }

    # Sign the account in and wait for its walk and every room's.
    proc reconnect {label} {
        variable ME
        variable ROOMS
        variable TIMEOUT
        set ::bench::rc::evs {}
        array unset ::bench::rc::iqs
        array unset ::bench::rc::self
        array unset ::bench::rc::incl
        array unset ::bench::rc::calls
        array unset ::bench::rc::sql
        array unset ::bench::rc::sqln
        set ::bench::rc::stack {}
        set ::bench::rc::xs 0
        set ::bench::rc::xsn 0
        set ::bench::rc::done ""
        set ::bench::rc::rdone [dict create]
        set ls {}
        lappend ls [tacky listen message <CatchupDone> -acc $ME -jid "" \
            {apply {{ev} { set ::bench::rc::done [list [clock microseconds] [dict get $ev -count]] }}}]
        foreach room $ROOMS {
            lappend ls [tacky listen message <CatchupDone> -acc $ME -jid $room?join \
                [list apply {{room ev} {
                    dict set ::bench::rc::rdone $room [list [clock microseconds] [dict get $ev -count]]
                    if {[dict size $::bench::rc::rdone] == [llength $::bench::rc::ROOMS]} { set ::bench::rc::rall 1 }
                }} $room]]
        }
        set ::bench::rc::rall [expr {[llength $ROOMS] == 0}]
        set c0 [cpu]
        set ::bench::rc::t0 [clock microseconds]
        set ::bench::rc::rec 1
        tacky account enable -acc $ME
        try {
            wait_var ::bench::rc::done $TIMEOUT
            if {!$::bench::rc::rall} { wait_value ::bench::rc::rall 1 $TIMEOUT }
            set tEnd [clock microseconds]
            set c1 [cpu]
            # What still runs after the last <CatchupDone>, for a while.
            after 3000 {set ::bench::rc::tail 1}
            vwait ::bench::rc::tail
        } finally {
            set ::bench::rc::rec 0
            foreach l $ls { tacky unlisten $l }
        }
        set c2 [cpu]
        report $label $tEnd [expr {$c1 - $c0}] [expr {$c2 - $c0}]
    }

    # The account suspended (the socket dropped without a footer, the
    # session kept on the server, as a laptop's sleep leaves it), the
    # backlog written meanwhile, then resumed: the server replays what it
    # queued for the session and the account walks its archive
    # (OnResumed). Timed from `conn resume` to the account's <CatchupDone>
    # and the end of the replay (no host event for a second).
    proc resumePhase {label} {
        variable ME
        variable TIMEOUT
        set me [tacky client $ME]
        $me conn suspend
        settle 500
        fill
        if {[info exists ::bench::rc::twin]} { drafts }
        settle 1000
        set ::bench::rc::evs {}
        array unset ::bench::rc::iqs
        array unset ::bench::rc::self
        array unset ::bench::rc::incl
        array unset ::bench::rc::calls
        array unset ::bench::rc::sql
        array unset ::bench::rc::sqln
        set ::bench::rc::stack {}
        set ::bench::rc::xs 0
        set ::bench::rc::xsn 0
        set ::bench::rc::done ""
        set ::bench::rc::rdone [dict create]
        set l [tacky listen message <CatchupDone> -acc $ME -jid "" \
            {apply {{ev} { set ::bench::rc::done [list [clock microseconds] [dict get $ev -count]] }}}]
        set c0 [cpu]
        set ::bench::rc::t0 [clock microseconds]
        set ::bench::rc::rec 1
        $me conn resume
        try {
            wait_var ::bench::rc::done $TIMEOUT
            set tA [clock microseconds]
            # The replay's end: a second with no host event.
            while 1 {
                set n [llength $::bench::rc::evs]
                settle 1000
                if {[llength $::bench::rc::evs] == $n} break
            }
            set last [lindex $::bench::rc::evs end 0]
            set tEnd [expr {$::bench::rc::t0 + ($last eq "" ? 0 : $last)}]
            if {$tEnd < $tA} { set tEnd $tA }
            set c1 [cpu]
        } finally {
            set ::bench::rc::rec 0
            tacky unlisten $l
        }
        report $label $tEnd [expr {$c1 - $c0}] [expr {$c1 - $c0}]
    }

    proc ms {us} { format %.1f [expr {$us / 1000.0}] }

    proc report {label tEnd cpu cpuTail} {
        variable ROOMS
        set t0 $::bench::rc::t0
        lassign $::bench::rc::done tA nA
        say "==== $label: account <CatchupDone> at [ms [expr {$tA - $t0}]] ms ($nA stored), last room at [ms [expr {$tEnd - $t0}]] ms; cpu [set cpu] ms to then, [set cpuTail] ms with 3 s after"
        dict for {room v} $::bench::rc::rdone {
            lassign $v t n
            say "  room $room <CatchupDone> at [ms [expr {$t - $t0}]] ms ($n stored)"
        }
        # The milestones, in order.
        say "  -- milestones (ms since enable)"
        set counts [dict create]
        foreach e $::bench::rc::evs {
            lassign $e t name rest
            dict incr counts $name
            if {$name in {conn/<State> message/<CatchupStarted> message/<CatchupDone> muc/<Joined> muc/<Joining>
                          bookmarks/<Changed> sm/<Resumed> omemo/<SelfReady> roster/<Changed>}
                    || [dict get $counts $name] == 1} {
                say [format "  %9s  %-28s %s" [ms $t] $name [string range $rest 0 90]]
            }
        }
        set ev {}
        dict for {k n} $counts { lappend ev "$k=$n" }
        say "  host events: [lsort $ev]"
        # The round trips, in the order they went.
        say "  -- iq (sent, answered, rtt, handler ms; to; payload)"
        set rtt 0
        foreach i [lsort -integer [array names ::bench::rc::iqs]] {
            lassign $::bench::rc::iqs($i) ts to lbl ta th
            if {$ta eq ""} {
                say [format "  %9s  %9s  %7s  %6s  %-28s %s" [ms $ts] - - - $to $lbl]
                continue
            }
            say [format "  %9s  %9s  %7s  %6s  %-28s %s" [ms $ts] [ms $ta] [ms [expr {$ta - $ts}]] [ms $th] $to $lbl]
        }
        say "  [array size ::bench::rc::iqs] iq requests"
        if {$::bench::rc::xsn} { say "  xsearch: $::bench::rc::xsn calls, [ms $::bench::rc::xs] ms" }
        if {[array size ::bench::rc::self]} {
            if {[array size ::bench::rc::sql]} {
                set tot 0
                foreach k [array names ::bench::rc::sql] { incr tot $::bench::rc::sql($k) }
                say "  -- sql, [ms $tot] ms in all, by text (top 25)"
                set i 0
                foreach k [lsort -command {apply {{a b} { expr {$::bench::rc::sql($b) - $::bench::rc::sql($a)}}}} [array names ::bench::rc::sql]] {
                    if {[incr i] > 25} break
                    say [format "  %9s ms %7d  %s" [ms $::bench::rc::sql($k)] $::bench::rc::sqln($k) $k]
                }
            }
            set top [env BENCH_TOP 40]
            foreach {by what} {self exclusive incl inclusive} {
                say "  -- cpu by method, $what (top $top)"
                set i 0
                foreach k [lsort -command [list apply {{by a b} { expr {[set ::bench::rc::${by}($b)] - [set ::bench::rc::${by}($a)]}}} $by] [array names ::bench::rc::self]] {
                    if {[incr i] > $top} break
                    say [format "  %9s ms excl %9s ms incl %7d calls  %s" [ms $::bench::rc::self($k)] [ms $::bench::rc::incl($k)] $::bench::rc::calls($k) $k]
                }
            }
        }
    }

    test bench-reconnect {an account reconnects with nothing missed, with a backlog, and with nothing missed again} \
        -constraints {withServer notProsody} \
        -cleanup {
            catch {tacky destroy}
        } -body {
            variable ME
            set ::bench::rc::rec 0
            setup
            set ::bench::rc::meCmd [tacky client $ME]
            wrapIq
            trace add execution ::tacky_client::Snit_methodemit enter ::bench::rc::onEmit
            if {[env BENCH_DEBUG 0]} {
                jlog configureDebug -debug-level debug -debug-file /tmp/bench-reconnect-debug.log
            }
            if {[env BENCH_PROF 0]} { wrapProf }
            if {[env BENCH_XSEARCH 0]} { wrapXsearch }
            tacky account disable -acc $ME
            after 1000 {set ::bench::rc::w 1}; vwait ::bench::rc::w
            reconnect "reconnect, nothing missed"
            tacky account disable -acc $ME
            fill
            reconnect "reconnect, backlog"
            tacky account disable -acc $ME
            after 1000 {set ::bench::rc::w 1}; vwait ::bench::rc::w
            reconnect "reconnect, nothing missed again"
            if {[env BENCH_RESUME 1]} {
                twin
                # The phone's first draft, read here live, so both devices
                # know each other's keys before the account goes away.
                set ::bench::rc::draftSeen 0
                set l [tacky listen chats <Draft> -acc $ME {apply {args { set ::bench::rc::draftSeen 1 }}}]
                $::bench::rc::twin chatsync draft -jid romeo@example.local -text "hello"
                catch {waitUntil {$::bench::rc::draftSeen} 20000}
                tacky unlisten $l
                say "the phone's first draft read here: $::bench::rc::draftSeen"
                resumePhase "resume after a suspend, backlog and the phone's drafts"
            }
            expr {1}
        } -result 1
}
