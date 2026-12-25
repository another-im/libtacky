# The account catch-up against a real archive, held to one rule: after any
# absence, and any drop, resume or restart in the middle of the sync, the
# store holds exactly what the senders sent while the account was away --
# none lost, none twice, each chat in the order it was sent -- with no
# decrypted message turned back into a placeholder and no hole left where
# history is known.
#
# The catch-up is "peek, then walk": the newest page of the account archive
# first (one round trip, so the newest messages draw), then the forward
# walk from the stored anchor to the archive's end (message.tcl DoCatchup).
# The cases that prove the peek's own behaviour wait for the lane that
# builds it (`lane_*` constraints below); every case that holds an
# invariant the walk alone keeps today runs on every build.
#
# ejabberd answers 250 a page, Prosody 50 (its max_archive_query_results),
# so a "page" here is the server's (pageSize). The recipient, catchupa, is
# an account no other suite signs in to, and catchup0..catchup9 send to it
# alone; each case tags its bodies, so earlier cases' history in the archive
# is told apart.
#
# Bounds, not the clock (ROBOTS.md): a draw is "after one page", never "in
# N ms"; every wait is a 60 s hang guard on a success path.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require http

namespace eval ::test::catchup_hist {

    # What was missed comes by the walk alone; anotherim-server's Openfire
    # has an offline store besides, live at the presence (test_catchup.tcl).
    ::tcltest::testConstraint walkBringsAll [expr {![info exists ::env(XMPP_OPENFIRE_OURS)]}]
    variable HOST example.local
    variable TIMEOUT 60000
    variable ME catchupa@example.local
    variable POOL {catchup0 catchup1 catchup2 catchup3 catchup4
                   catchup5 catchup6 catchup7 catchup8 catchup9}

    # What this case sent: chat (the sender's bare JID) -> bodies in order.
    variable Sent
    array set Sent {}
    # The case's body prefix.
    variable Tag ""
    # The TcpProxy the recipient dials through, for the drop cases.
    variable Proxy ""
    # The run as the listeners saw it (arm): pages answered, the first
    # <Tail>, the account brackets' ends.
    variable Run
    array set Run {}
    variable Listeners {}
    # Scripts the listeners run once: at the first <Tail>, at a page.
    variable OnFirstTail ""
    variable OnFirstChatDone ""
    variable OnPage {}

    proc pass {user} { return ${user}pass }

    # The recipient's message store.
    proc store {args} {
        variable ME
        [tacky client $ME] message messagestore {*}$args
    }

    # The lanes this suite waits for (briefs/CONTRACT.md): a case marked
    # lane_X runs once lane X's behaviour is in the build, or when
    # CATCHUP_LANES names it (or "all"), which is how a case is seen to fail
    # on a build without it.
    proc landed {lane} {
        if {[info exists ::env(CATCHUP_LANES)]} {
            set want [split $::env(CATCHUP_LANES) ", "]
            if {"all" in $want || $lane in $want} { return 1 }
        }
        switch -- $lane {
            F1 { return [info exists ::tacky_message::PeekPageMax] }
            F2 { return [expr {[info exists ::tacky_message::PeekPageMax]
                        && "PeekRefuses" in [info class methods ::tacky_omemo -private]}] }
            O3 { return [expr {"HoldsForArchived" in [info class methods ::tacky_message -private]}] }
        }
        return 0
    }
    foreach lane {F1 F2 O3} {
        ::tcltest::testConstraint lane_$lane [landed $lane]
    }

    # The server's page: what one archive query brings at most.
    proc pageSize {} {
        expr {[info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "prosody" ? 50 : 250}
    }

    proc settle {ms} {
        set v ::test::catchup_hist::_settle[incr ::test::catchup_hist::_sn]
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    proc waitUntil {body {timeout 60000}} {
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            if {[clock milliseconds] > $deadline} { error "waitUntil timeout: $body" }
            settle 50
        }
    }

    # Every account in $accs answers a ping once what it wrote before is
    # through: the server handles one stream's stanzas in order, so by then
    # each message is archived.
    proc flush {accs} {
        variable HOST
        variable TIMEOUT
        # Answered, not given up on: a request ends by itself after a minute,
        # and that end counted as the server having read everything before it
        # (2026-12-24, a slow ejabberd: 92 of 500 messages there).
        set ::test::catchup_hist::pinged 0
        foreach acc $accs {
            [tacky client $acc] iq request -type get -to $HOST -timeout 0 \
                -payload [j ping -ns urn:xmpp:ping] \
                -command {apply {{st args} {
                    if {[xsearch $st -get @type] eq "result"} { incr ::test::catchup_hist::pinged }
                }}}
        }
        wait_value ::test::catchup_hist::pinged [llength $accs] [expr {3 * $TIMEOUT}]
    }

    # The front end and $n senders signed in, the recipient added (through
    # a proxy of its own when $proxied), holding the anchor the walk
    # continues after, then signed out. $omemo: the senders that write
    # OMEMO, each with a session to the recipient's device by the time this
    # returns. $profile: tacky_init options (a persistent store).
    proc start {n {omemo {}} {proxied 0} {profile {}} {exchange 0}} {
        variable HOST
        variable ME
        variable POOL
        variable TIMEOUT
        variable Sent
        variable Tag
        variable Proxy
        array unset Sent
        array set Sent {}
        set Tag t[clock microseconds]
        server_tacky {*}$profile
        set senders [lrange $POOL 0 [expr {$n - 1}]]
        set waits {}
        foreach u $senders {
            tacky account add -acc $u@$HOST -password [pass $u] -domain $HOST -username $u
            tacky account enable -acc $u@$HOST
            lappend waits [list message <CatchupDone> -acc $u@$HOST -jid ""]
        }
        wait_events $waits $TIMEOUT
        set via {}
        if {$proxied} {
            set Proxy [TcpProxy [namespace current]::proxy [server_address] $::test::server::PORT]
            set via [list -port [$Proxy port]]
        }
        tacky account add -acc $ME -password [pass catchupa] -domain $HOST -username catchupa {*}$via
        anchorAndLeave $senders $omemo $exchange
        return $senders
    }

    # The anchor: one message of the first sender, stored by the
    # recipient's walk; then the OMEMO senders' sessions to its device, and
    # the recipient signed out.
    proc anchorAndLeave {senders omemo {exchange 0}} {
        variable HOST
        variable ME
        variable TIMEOUT
        variable Tag
        set first [lindex $senders 0]
        [tacky client $first@$HOST] conn writeImmediate [j message -type chat -to $ME {
            j body -body "anchor $Tag"
        }]
        flush [lmap u $senders { string cat $u @ $HOST }]
        tacky account enable -acc $ME
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        if {[llength $omemo]} {
            set me [tacky client $ME]
            waitUntil {[$me omemo device_id] != 0}
            foreach u $omemo {
                # The recipient's device id is there before its device list
                # is published: asked too early, the sender finds no device
                # and writes in the clear. Asked again until it would encrypt
                # to this device: a list read before the publish that still
                # names a device an earlier case left behind (a front end
                # killed with its device on the list, a retire cut short)
                # reads as encrypting too, and every message then goes to
                # that device alone -- not for this one, all folded into one
                # unreadable run (2026-11-05 and 11-07 on loaded ejabberd
                # rigs: catchup0, the first one asked, 1 row for 500 sent).
                set c [tacky client $u@$HOST]
                set mine [$me omemo device_id]
                set deadline [expr {[clock milliseconds] + $TIMEOUT}]
                while 1 {
                    set ::test::catchup_hist::prep 0
                    $c omemo prepare_chat -jid $ME \
                        -command {apply {args { set ::test::catchup_hist::prep 1 }}}
                    wait_value ::test::catchup_hist::prep 1 $TIMEOUT
                    set listed [$c omemo device_list -jid $ME]
                    if {[dict get [$c omemo chat_state -jid $ME] enabled] && $mine in $listed} break
                    if {[clock milliseconds] > $deadline} { error "$u never saw $ME's OMEMO device $mine (listed: $listed)" }
                    if {[llength $listed]} {
                        puts stderr "note: $u listed $ME's devices $listed, not yet $mine; asking again"
                    }
                    settle 200
                }
                if {$exchange} { converse $u }
            }
        }
        set full [[tacky client $ME] cget -jid]
        tacky account disable -acc $ME
        # The session gone at the server before the backlog is written. A
        # message routed to it while it closes is that session's: ejabberd
        # files it in the archive only as the session takes it (a session
        # stuck behind an unread socket never does: the walk ends short)
        # and hands it to the next session as a live message, filed at its
        # arrival, out of the archive's order. Through the proxy the drop
        # cases dial by, the stream's close reaches the server only as this
        # interpreter's event loop forwards it, so under load the backlog's
        # first rounds went to it (2026-11-22, loaded ejabberd rigs: about
        # 100 rows of each chat out of order, or the newest 100 to 200
        # missing).
        gone $first $full
    }

    # Until the server has ended the recipient's session $full: its link
    # through the proxy (the drop cases') ended both ways, and a request
    # from sender $u to that resource answered with an error, which the
    # server gives once no session of it takes stanzas (RFC 6120
    # 10.5.3.2), or bounces as the closing one ends. A result would be the
    # signed-out recipient answering.
    proc gone {u full} {
        variable HOST
        variable Proxy
        variable TIMEOUT
        if {$Proxy ne ""} {
            $Proxy drain $TIMEOUT
            if {![$Proxy idle]} { error "the proxied stream did not end after the account's disable" }
        }
        if {[jid resource $full] eq ""} { error "no resource of the recipient to ask after: '$full'" }
        set ::test::catchup_hist::goneType ""
        [tacky client $u@$HOST] iq request -type get -to $full \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command {apply {{st} { set ::test::catchup_hist::goneType [xsearch $st -get @type] }}}
        waitUntil {$::test::catchup_hist::goneType ne ""} $TIMEOUT
        if {$::test::catchup_hist::goneType ne "error"} {
            error "$full answered after the account's disable ($::test::catchup_hist::goneType)"
        }
    }

    # One OMEMO message from sender $u, read by the recipient while
    # online: the recipient then holds the session it opened, and what the
    # sender writes next is on that session's chain, under the same base
    # key, rather than a key exchange from a device it has no session for.
    proc converse {u} {
        variable HOST
        variable ME
        variable Tag
        [tacky client $u@$HOST] message send -chat $ME -body "hello $Tag"
        waitUntil {"hello $Tag" in [::test::catchup_hist::texts $ME $u@$HOST]}
    }

    proc texts {acc chat} {
        lmap m [dict get [[tacky client $acc] message messagestore get latest $chat 5] messages] {
            ::test::helpers::msgText $m
        }
    }


    # The backlog: $plan is {user count mode ...}, mode `plain` (a stanza
    # as a plain client writes it, asking a receipt and markable) or
    # `omemo` (the sender's own `message send`, encrypted to the
    # recipient's device). The senders take turns, one message each.
    # $every: the rounds between two flushes. Each sender has a stream of
    # its own, and a loaded server reads one stream's burst before
    # another's, so between flushes the archive's order across senders is
    # the server's; $every 1 archives each round before the next is sent.
    proc fill {plan {every 100}} {
        variable HOST
        variable ME
        variable Sent
        variable Tag
        set most 0
        foreach {u n mode} $plan { set most [expr {max($most, $n)}] }
        set accs {}
        for {set i 0} {$i < $most} {incr i} {
            foreach {u n mode} $plan {
                if {$i >= $n} continue
                set body "$Tag $u $i"
                set c [tacky client $u@$HOST]
                if {$mode eq "omemo"} {
                    $c message send -chat $ME -body $body
                } else {
                    set id $Tag-$u-$i
                    $c conn writeImmediate [j message -type chat -to $ME -id $id {
                        j body -body $body
                        j request -ns urn:xmpp:receipts
                        j markable -ns urn:xmpp:chat-markers:0
                        j origin-id -ns urn:xmpp:sid:0 -id $id
                    }]
                }
                lappend Sent($u@$HOST) $body
            }
            # Keep the senders' queues short: a burst of thousands waits
            # in the shaper rather than in this interpreter's memory.
            if {$i % $every == $every - 1} {
                flush [lmap {u n mode} $plan { string cat $u @ $HOST }]
            }
        }
        flush [lmap {u n mode} $plan { string cat $u @ $HOST }]
        # An OMEMO send is the sender's own (encrypt, then write), and a
        # ping can pass it: each one is in only when the server has
        # acknowledged it (the sender's row no longer pending).
        foreach {u n mode} $plan {
            if {$mode ne "omemo"} continue
            set c [tacky client $u@$HOST]
            waitUntil {[::test::catchup_hist::unsent $c] == 0}
            set failed [lmap m [dict get [$c message messagestore get latest $ME 100000] messages] {
                if {[dict getdef $m server_status ""] ne "failed"} continue
                set m
            }]
            if {[llength $failed]} { error "$u: [llength $failed] sends failed (the first: [lindex $failed 0])" }
        }
    }

    # How many of $c's own messages to the recipient the server has yet to
    # acknowledge.
    proc unsent {c} {
        variable ME
        set n 0
        foreach m [dict get [$c message messagestore get latest $ME 100000] messages] {
            if {[dict getdef $m server_status ""] eq "pending"} { incr n }
        }
        return $n
    }

    proc cleanup {} {
        variable Proxy
        variable OnFirstTail
        variable OnFirstChatDone
        variable OnPage
        disarm
        set OnFirstTail ""
        set OnFirstChatDone ""
        set OnPage {}
        catch {server_tacky_destroy}
        if {$Proxy ne ""} {
            catch {$Proxy drain}
            catch {$Proxy destroy}
            set Proxy ""
        }
    }

    # -- watching the run --------------------------------------------------

    # Listen to the recipient's run: pages answered (mam <QueryEnd>), the
    # first <Tail> (with what the store held at that moment), each account
    # <CatchupDone> and whether its walk completed, <Ready>/<Resumed>.
    proc arm {} {
        variable ME
        variable Run
        variable Listeners
        array unset Run
        array set Run {pages 0 firstTail "" ends {} complete 0 doneSeen 0 resumed 0 readies 0 alerts {}}
        lappend Listeners [tacky listen mam <QueryEnd> -acc $ME ::test::catchup_hist::OnQueryEnd]
        lappend Listeners [tacky listen message <Tail> -acc $ME ::test::catchup_hist::OnTail]
        lappend Listeners [tacky listen message <CatchupDone> -acc $ME -jid "" \
            ::test::catchup_hist::OnDone]
        lappend Listeners [tacky listen message <CatchupDone> -acc $ME \
            ::test::catchup_hist::OnChatDone]
        lappend Listeners [tacky listen notify <Notify> -acc $ME {apply {{ev} {
            lappend ::test::catchup_hist::Run(alerts) [list [dict get $ev -jid] [dict get $ev -timestamp]]
        }}}]
        set c [tacky client $ME]
        $c bus subscribe catchup_hist <Resumed> {apply {args {
            incr ::test::catchup_hist::Run(resumed)
            lappend ::test::catchup_hist::Wire stream
        }}}
        $c bus subscribe catchup_hist <Ready> {apply {args {
            incr ::test::catchup_hist::Run(readies)
            lappend ::test::catchup_hist::Wire stream
        }}}
        # The archive queries on the wire, in order with the marks above.
        set ::test::catchup_hist::Wire {}
        $c conn configure -onconsole ::test::catchup_hist::OnWire
        $c conn console 1
    }

    # A chat's own <CatchupDone>: its mark on the wire log, and the first
    # one's view of the chat's newest page (bounded: a hole below it).
    proc OnChatDone {ev} {
        variable Run
        variable Wire
        set chat [dict get $ev -jid]
        if {$chat eq ""} return
        lappend Wire [list done $chat]
        if {![info exists Run(firstChatDone)]} {
            set Run(firstChatDone) [dict create pages [answered] chat $chat bounded ""]
            # The chat's newest page as a host asking for it on this event
            # reads it: in a later turn, once the page's holes are placed.
            # Then the case's own script, if it set one (OnFirstChatDone).
            after 0 [list apply {{chat} {
                dict set ::test::catchup_hist::Run(firstChatDone) bounded \
                    [dict get [::test::catchup_hist::store get latest $chat 50] bounded]
                set script $::test::catchup_hist::OnFirstChatDone
                set ::test::catchup_hist::OnFirstChatDone ""
                if {$script ne ""} { uplevel #0 $script }
            }} $chat]
        }
    }

    proc disarm {} {
        variable ME
        variable Listeners
        foreach l $Listeners { catch {tacky unlisten $l} }
        set Listeners {}
        catch {[tacky client $ME] bus unsubscribe catchup_hist}
        catch {[tacky client $ME] conn console 0}
    }

    proc OnQueryEnd {ev} {
        variable Run
        variable OnPage
        incr Run(pages)
        if {[dict exists $OnPage $Run(pages)]} {
            set script [dict get $OnPage $Run(pages)]
            dict unset OnPage $Run(pages)
            uplevel #0 $script
        }
    }

    # The first <Tail> of the run: how many pages had answered, and whether
    # the chat it names holds that chat's newest sent message already.
    proc OnTail {ev} {
        variable Run
        variable Sent
        variable OnFirstTail
        if {$Run(firstTail) ne ""} return
        set chat [dict get $ev -jid]
        set newest ""
        if {[info exists Sent($chat)]} {
            set mine [tagged $chat]
            if {[llength $mine]} { set newest [::test::helpers::msgText [lindex $mine end]] }
        }
        set want [expr {[info exists Sent($chat)] ? [lindex $Sent($chat) end] : ""}]
        set Run(firstTail) [dict create pages [answered] chat $chat \
            newest [expr {$want ne "" && $newest eq $want}] rows [snapshot]]
        if {$OnFirstTail ne ""} {
            set script $OnFirstTail
            set OnFirstTail ""
            uplevel #0 $script
        }
    }

    proc OnDone {ev} {
        variable ME
        variable Run
        set walked [[tacky client $ME] message walkComplete]
        lappend Run(ends) [list [dict get $ev -count] $walked $Run(pages)]
        if {$walked} { set Run(complete) 1 }
        incr Run(doneSeen)
    }

    # Signed in, until a run's walk reaches the archive's end.
    proc comeBack {} {
        variable ME
        variable TIMEOUT
        tacky account enable -acc $ME
        awaitComplete
    }

    proc awaitComplete {} {
        variable TIMEOUT
        wait_value ::test::catchup_hist::Run(complete) 1 $TIMEOUT
    }

    # The recipient's archive queries and their answers, as the wire has
    # them: {q to after} per query (to "" for the account archive, after
    # the RSM <after> id or "" for none), {r} per archive answer. The
    # listeners add {done chat} and `stream` (a <Ready> or <Resumed>).
    variable Wire {}
    variable Stamps
    array set Stamps {}
    proc stampsOnWire {dir xml} {
        variable Stamps
        if {$dir ne "in" || ![string match <message* $xml]} return
        set sid ""
        regexp {<stanza-id[^>]*\sid=['"]([^'"]+)} $xml -> sid
        if {$sid eq ""} return
        set stamp ""
        regexp {<delay[^>]*\sstamp=['"]([^'"]+)} $xml -> stamp
        set kind [expr {[string match *<result* $xml] ? "archive" : "live"}]
        lappend Stamps($sid) [list $kind $stamp]
    }
    proc OnWire {dir xml args} {
        variable Wire
        stampsOnWire $dir $xml
        if {![string match <iq* $xml] || ![string match *urn:xmpp:mam:2* $xml]} return
        if {$dir eq "out" && [string match *<query* $xml]} {
            set to ""
            regexp {\sto=['"]([^'"/]+)} $xml -> to
            set after ""
            regexp {<after>([^<]*)</after>} $xml -> after
            lappend Wire [list q $to $after]
        } elseif {$dir eq "in" && [string match *<fin* $xml]} {
            lappend Wire r
        }
    }

    # How many archive answers (a <fin/>) the wire has brought so far: a
    # page's mam <QueryEnd> comes only after the page is processed, so an
    # event inside the first page's processing sees 0 of them, 1 of these.
    proc answered {} {
        variable Wire
        llength [lsearch -all -exact $Wire r]
    }

    # The account archive's queries in the wire log: {index after} each.
    proc accountQueries {} {
        variable Wire
        variable ME
        set out {}
        set i 0
        foreach e $Wire {
            if {[lindex $e 0] eq "q" && [lindex $e 1] in [list "" $ME]} {
                lappend out [list $i [lindex $e 2]]
            }
            incr i
        }
        return $out
    }

    # -- the store ---------------------------------------------------------

    # Every message row of $chat, oldest first, across holes: `get after`
    # stops at a hole, so the read goes on past each one.
    proc allRows {chat} {
        variable ME
        set out {}
        set cursor 0
        while 1 {
            set page [dict get [store get after $chat $cursor 1000] messages]
            if {[llength $page]} {
                lappend out {*}$page
                set cursor [dict get [lindex $page end] timestamp]
                continue
            }
            set next ""
            foreach h [store hole list $chat] {
                if {$h > $cursor} { set next $h; break }
            }
            if {$next eq ""} break
            set cursor $next
        }
        return $out
    }

    # This case's rows of $chat: those whose text carries the case's tag
    # (the anchor's excepted), and the placeholders that came after the
    # anchor -- a message this device could not open is one of the case's
    # too, and must not be there at the end.
    proc tagged {chat} {
        variable Tag
        set out {}
        set past 0
        foreach m [allRows $chat] {
            set text [::test::helpers::msgText $m]
            if {$text eq "anchor $Tag"} { set past 1; continue }
            if {[string match "$Tag *" $text]} {
                lappend out $m
            } elseif {$past && [placeholder $m]} {
                lappend out $m
            }
        }
        return $out
    }

    # A row standing for a message this device has not read: an unreadable
    # run or placeholder, or a sealed row the walk has yet to open.
    proc placeholder {m} {
        if {[dict getdef $m unreadable ""] ne ""} { return 1 }
        if {[dict exists $m content] && [dict get $m content type] eq "unreadable"} { return 1 }
        if {[sealedPending $m]} { return 1 }
        return 0
    }

    # A sealed row (lane F2's): stored raw by the peek, its text to come
    # when the walk opens it in order.
    proc sealedPending {m} {
        expr {[dict getdef $m unreadable ""] eq "sealed"}
    }

    # server_id -> text of every decrypted (OMEMO, with text) row of the
    # case, as the store holds them now.
    proc snapshot {} {
        variable Sent
        set out {}
        foreach chat [array names Sent] {
            foreach m [tagged $chat] {
                set sid [dict getdef $m server_id ""]
                if {$sid eq "" || [dict getdef $m encryption ""] ne "omemo"} continue
                set text [::test::helpers::msgText $m]
                if {$text ne ""} { dict set out $sid $text }
            }
        }
        return $out
    }

    # What is wrong with the store against what was sent, as a list of
    # readable lines; {} when every chat holds exactly the case's messages
    # in the order sent, once each, no placeholder among them, every server
    # id once, no hole above the case's first row, and the OMEMO chats'
    # rows encrypted.
    proc verify {{omemo {}}} {
        set problems [verifyReal $omemo]
        if {[llength $problems]} {
            variable Sent
            set dump [list problems $problems]
            foreach chat [lsort [array names Sent]] {
                set rows {}
                foreach m [tagged $chat] {
                    set sid [dict getdef $m server_id ""]
                    set seen [expr {[info exists ::test::catchup_hist::Stamps($sid)] ? $::test::catchup_hist::Stamps($sid) : ""}]
                    lappend rows [list [dict get $m timestamp] $sid [::test::helpers::msgText $m] \
                        [dict getdef $m encryption ""] $seen]
                }
                lappend dump $chat $rows
            }
            puts stderr "RDUMP $dump"
        }
        return $problems
    }
    proc verifyReal {{omemo {}}} {
        variable HOST
        variable ME
        variable Sent
        set problems {}
        foreach chat [lsort [array names Sent]] {
            set rows [tagged $chat]
            set want $Sent($chat)
            # Our Openfire stamps by the millisecond and hands what was
            # missed over by two roads, the archive and its offline store:
            # lines of one millisecond that came by both have no order to
            # tell, and are taken in the order they were sent.
            if {[info exists ::env(XMPP_OPENFIRE_OURS)]} {
                set rows [lsort -command [list apply {{want a b} {
                    set d [expr {[dict get $a timestamp] / 1000 - [dict get $b timestamp] / 1000}]
                    if {$d} { return [expr {$d > 0 ? 1 : -1}] }
                    expr {[lsearch -exact $want [::test::helpers::msgText $a]] - [lsearch -exact $want [::test::helpers::msgText $b]]}
                }} $want] $rows]
            }
            set bodies [lmap m $rows { ::test::helpers::msgText $m }]
            if {$bodies ne $want} {
                set i 0
                while {$i < [llength $want] && [lindex $bodies $i] eq [lindex $want $i]} { incr i }
                lappend problems "$chat: [llength $bodies] rows for [llength $want] sent,\
                    first difference at $i: got \"[lindex $bodies $i]\" want \"[lindex $want $i]\""
            }
            set ph [llength [lsearch -all -inline -not -exact [lmap m $rows { placeholder $m }] 0]]
            if {$ph} { lappend problems "$chat: $ph placeholders" }
            # A row with no server id has none to repeat (Openfire stamps no
            # stanza-id on a one-to-one message it delivers live).
            set sids [lmap m $rows {
                set sid [dict getdef $m server_id ""]
                if {$sid eq ""} continue
                set sid
            }]
            if {[llength [lsort -unique $sids]] != [llength $sids]} {
                lappend problems "$chat: a server id twice"
            }
            if {[llength $rows]} {
                set first [dict get [lindex $rows 0] timestamp]
                set holes {}
                foreach h [store hole list $chat] {
                    if {$h > $first} { lappend holes $h }
                }
                if {[llength $holes]} { lappend problems "$chat: [llength $holes] holes in known history" }
            }
            if {![catch {store sealedRows $chat} sealed] && [llength $sealed]} {
                lappend problems "$chat: [llength $sealed] rows still sealed"
            }
            if {[lindex [split $chat @] 0] in $omemo} {
                set plain [llength [lsearch -all -inline -not -exact \
                    [lmap m $rows { dict getdef $m encryption "" }] omemo]]
                if {$plain} { lappend problems "$chat: $plain rows not OMEMO" }
            }
        }
        return $problems
    }

    # Rows decrypted at $before (a snapshot) that read otherwise now: gone
    # back to a placeholder, or to other text.
    proc degraded {before} {
        set now [snapshot]
        set worse {}
        dict for {sid text} $before {
            if {![dict exists $now $sid] || [dict get $now $sid] ne $text} { lappend worse $sid }
        }
        return [llength $worse]
    }

    # -- drops ---------------------------------------------------------------

    # The recipient's link cut as a network would (the proxy's kill), and on
    # ejabberd and MongooseIM its session ended on the server as well
    # (ejabberd's mod_http_api kick_session, from the loopback the rig lets
    # run every command; MongooseIM's GraphQL admin kickUserSession), so
    # the stream that follows is a fresh one, not a resumption.
    proc drop {{fresh 1}} {
        variable ME
        variable HOST
        variable Proxy
        set resource [jid resource [[tacky client $ME] cget -jid]]
        $Proxy kill
        if {$fresh && $::env(TACKY_SERVER) in {ejabberd mongoose}} {
            after 0 [list ::test::catchup_hist::kick $resource]
        }
    }

    proc kick {resource} {
        variable HOST
        set port [expr {[info exists ::env(XMPP_HTTP_PORT)] && $::env(XMPP_HTTP_PORT) ne ""
            ? $::env(XMPP_HTTP_PORT) : 5280}]
        if {$::env(TACKY_SERVER) eq "mongoose"} {
            # MongooseIM has no mod_http_api: its GraphQL admin API, which the
            # rig serves unprotected on the loopback (with_mongooseim.sh).
            set q [format {mutation { session { kickUserSession(user: "%s@%s/%s", reason: "test") { kicked } } }} \
                catchupa $HOST $resource]
            set body [format {{"query":"%s"}} [string map {\" \\\"} $q]]
            set tok [::http::geturl http://127.0.0.1:$port/api/graphql \
                -type application/json -query $body -timeout 10000]
        } else {
            set body [format {{"user":"catchupa","host":"%s","resource":"%s","reason":"test"}} $HOST $resource]
            set tok [::http::geturl http://127.0.0.1:$port/api/kick_session \
                -type application/json -query $body -timeout 10000]
        }
        set ::test::catchup_hist::kicked [::http::ncode $tok]
        ::http::cleanup $tok
    }

    set common {
        -cleanup { ::test::catchup_hist::cleanup }
    }

    # == 1. The first draw before the walk ==================================

    # 600 messages over 10 chats: the peek's one page draws the newest of
    # them before the walk brings the rest. At the first <Tail> one page
    # has answered and its chat holds its newest message; the first chat's
    # own <CatchupDone> comes before the second page and before the walk's
    # first query is on the wire, with a hole below the chat's newest page
    # (bounded); the account's "" <CatchupDone> comes pages later with the
    # total; no message alerts twice.
    test catchup-hist-first-draw-after-one-page \
        {after an absence with 600 messages in 10 chats, the first <Tail> and a chat's <CatchupDone> come after one archive page, before the walk's first query, with that chat's newest message stored; the run ends pages later with the archive whole and nothing alerted twice} \
        {*}$common -constraints {withServer lane_F1 walkBringsAll} -body {
            set senders [start 10]
            fill [concat {*}[lmap u $senders { list $u 60 plain }]]
            arm
            comeBack
            set ft $Run(firstTail)
            set fd $Run(firstChatDone)
            # The first chat <CatchupDone> on the wire log against the
            # first walk query (an RSM <after>).
            set firstDone [lsearch -index 0 $Wire done]
            set firstAfter -1
            foreach q [accountQueries] {
                if {[lindex $q 1] ne ""} { set firstAfter [lindex $q 0]; break }
            }
            list [dict get $ft pages] [dict get $ft newest] [dict get $fd pages] \
                [dict get $fd bounded] [expr {$firstDone >= 0 && $firstDone < $firstAfter}] \
                [expr {[lindex $Run(ends) end 0] == 600 && [lindex $Run(ends) end 2] > 1}] \
                [expr {[llength [lsort -unique $Run(alerts)]] == [llength $Run(alerts)]}] \
                [verify]
        } -result {1 1 1 1 1 1 1 {}}

    # The open chat under the run (the user, 2026-11-06, Android, after an
    # unlock: "Loading" over the chat's one newest bubble for ten seconds,
    # its known history gone until the walk was through). At the first
    # chat's <CatchupDone> -- the peek's page filed and its holes placed,
    # the walk's first query on the wire and unanswered -- a host's
    # `history` for catchup0's chat is answered in the same turn, with no
    # archive query of its own, holding the row stored before the absence
    # (the anchor, below the peek's hole) beside the page's newest rows.
    # The time the read took goes to stderr; nothing is asserted about it.
    test catchup-hist-open-chat-draws-its-stored-rows-under-the-run \
        {at the first chat's <CatchupDone> of a 600-message absence, the chat's newest page is answered at once, without an archive query, with the anchor stored before the absence beside the page's rows; the run then ends whole} \
        {*}$common -constraints {withServer lane_F1 walkBringsAll} -body {
            set senders [start 10]
            # Round by round: catchup0's newest line is then among the
            # account archive's newest page, the peek's, whatever the
            # server's load (2026-11-07: on a loaded Prosody rig its 60
            # lines were archived ahead of the others' and the page held
            # none of them).
            fill [concat {*}[lmap u $senders { list $u 60 plain }]] 1
            arm
            set ::test::catchup_hist::Probe {}
            set OnFirstChatDone {
                set chat catchup0@$::test::catchup_hist::HOST
                set c [tacky client $::test::catchup_hist::ME]
                set before [llength [::test::catchup_hist::accountQueries]]
                set ::test::catchup_hist::probeAnswer ""
                set t0 [clock microseconds]
                $c message history -chat $chat -limit 50 -command {apply {{msgs} {
                    set ::test::catchup_hist::probeAnswer [list ok $msgs]
                }}} -onerror {apply {{args} { set ::test::catchup_hist::probeAnswer [list err $args] }}}
                set took [expr {[clock microseconds] - $t0}]
                set sameTurn [expr {$::test::catchup_hist::probeAnswer ne ""}]
                if {$::test::catchup_hist::probeAnswer eq ""} { vwait ::test::catchup_hist::probeAnswer }
                lassign $::test::catchup_hist::probeAnswer how msgs
                set texts [lmap m $msgs { ::test::helpers::msgText $m }]
                puts stderr "bench: history for the open chat under the run: [llength $msgs] rows in $took us, same turn $sameTurn, archive queries before/after [list $before [llength [::test::catchup_hist::accountQueries]]]"
                set ::test::catchup_hist::Probe [dict create how $how sameTurn $sameTurn \
                    anchor [expr {"anchor $::test::catchup_hist::Tag" in $texts}] \
                    newest [expr {[lindex $::test::catchup_hist::Sent($chat) end] in $texts}] \
                    rows [llength $msgs] \
                    queried [expr {[llength [::test::catchup_hist::accountQueries]] - $before}] \
                    syncing [[tacky client $::test::catchup_hist::ME] message Syncing $chat]]
            }
            comeBack
            set p $::test::catchup_hist::Probe
            list [dict get $p how] [dict get $p sameTurn] [dict get $p anchor] [dict get $p newest] \
                [expr {[dict get $p rows] > 1}] [dict get $p queried] [dict get $p syncing] \
                [dict get $Run(firstChatDone) bounded] [verify]
        } -result {ok 1 1 1 1 0 1 1 {}}

    # Fewer missed messages than the peek's page: the peek reaches the
    # anchor, the gap is closed, and no walk follows.
    # Not on Openfire (`notOpenfire`): its account archive now and then
    # answers a message under a second id (the "row had stanza-id 1236, the
    # archive's is 1636" warnings of the full runs) and pages by messageID
    # while ordering by sentDate, so in one run of three the peek's page
    # brought a message the store already had and the run counted 31 rows
    # for 30; the store stayed whole (verify), but this case counts.
    # The one query after the peek is the gap's, once the server has our
    # initial presence (message.tcl AskGap): after the page's newest id,
    # not the anchor's.
    test catchup-hist-peek-closes-the-gap \
        {an absence of fewer messages than the peek's page takes the peek and the gap query after its newest row once our presence is back, no walk from the anchor, and the store ends whole} \
        {*}$common -constraints {withServer lane_F1 notOpenfire walkBringsAll} -body {
            set senders [start 3]
            fill [concat {*}[lmap u $senders { list $u 10 plain }]]
            arm
            comeBack
            set qs [accountQueries]
            set newest {0 ""}
            foreach chat [array names Sent] {
                set m [lindex [tagged $chat] end]
                if {[dict get $m timestamp] > [lindex $newest 0]} {
                    set newest [list [dict get $m timestamp] [dict getdef $m server_id ""]]
                }
            }
            list [llength $qs] [lindex $qs 0 1] [expr {[lindex $qs 1 1] eq [lindex $newest 1]}] \
                [lindex $Run(ends) end 0] [verify]
        } -result {2 {} 1 30 {}}

    # A drop while the peek's page is being filed: the next stream's walk
    # starts from the walk's frontier -- the anchor stored before the peek
    # -- not from the peek's newest rows, so the gap between them is walked
    # in order rather than left to paging.
    test catchup-hist-drop-after-peek-walks-from-the-frontier \
        {after a drop right after the peek, the next stream's first walk query continues after the anchor stored before the peek, and the store ends whole} \
        {*}$common -constraints {withServer lane_F1} -body {
            start 4 {} 1
            fill [concat {*}[lmap u {catchup0 catchup1 catchup2 catchup3} { list $u [expr {[pageSize] * 2}] plain }]]
            set anchorSid ""
            foreach m [allRows catchup0@$HOST] {
                if {[::test::helpers::msgText $m] eq "anchor $Tag"} { set anchorSid [dict get $m server_id] }
            }
            arm
            set OnFirstTail { ::test::catchup_hist::drop }
            comeBack
            # The queries after the second stream came up.
            set streams [lsearch -all -exact $Wire stream]
            set second [lindex $streams 1]
            set next ""
            foreach q [accountQueries] {
                lassign $q at after
                if {$at > $second && $after ne ""} { set next $after; break }
            }
            list [expr {$anchorSid ne "" && $next eq $anchorSid}] [verify]
        } -result {1 {}}

    # == 2. Nothing lost, nothing doubled, in order ===========================

    test catchup-hist-whole-within-one-page \
        {an absence that fits in one page (30 messages in 3 chats) is stored whole, in order, once each} \
        {*}$common -constraints withServer -body {
            set senders [start 3]
            fill [concat {*}[lmap u $senders { list $u 10 plain }]]
            arm
            comeBack
            verify
        } -result {}

    test catchup-hist-whole-over-two-pages \
        {an absence of two pages (about 1.6 of the server's page, in 4 chats) is stored whole, in order, once each} \
        {*}$common -constraints withServer -body {
            set senders [start 4]
            set each [expr {[pageSize] * 8 / 5 / 4}]
            fill [concat {*}[lmap u $senders { list $u $each plain }]]
            arm
            comeBack
            list [expr {$Run(pages) >= 2}] [verify]
        } -result {1 {}}

    test catchup-hist-whole-over-twenty-pages \
        {an absence of 20 of the server's pages in 10 chats is stored whole, in order, once each} \
        {*}$common -constraints withServer -body {
            set senders [start 10]
            set each [expr {[pageSize] * 20 / 10}]
            fill [concat {*}[lmap u $senders { list $u $each plain }]]
            arm
            comeBack
            list [expr {$Run(pages) >= 20}] [verify]
        } -result {1 {}}

    test catchup-hist-whole-omemo \
        {an OMEMO absence from two contacts (120 messages, over the peek's page) is stored whole, decrypted, in order, once each} \
        {*}$common -constraints withServer -body {
            set senders [start 2 {catchup0 catchup1}]
            fill {catchup0 60 omemo catchup1 60 omemo}
            arm
            comeBack
            verify {catchup0 catchup1}
        } -result {}

    test catchup-hist-whole-mixed \
        {a mixed absence (two OMEMO contacts, three plain, 200 messages) is stored whole, in order, once each} \
        {*}$common -constraints withServer -body {
            set senders [start 5 {catchup0 catchup1}]
            fill {catchup0 40 omemo catchup1 40 omemo catchup2 40 plain catchup3 40 plain catchup4 40 plain}
            arm
            comeBack
            verify {catchup0 catchup1}
        } -result {}

    # == 3. Drops, resumes, restarts ==========================================

    # The mix for the drop cases: enough pages that a cut lands inside the
    # walk (8 of the server's pages), OMEMO in two of the chats.
    proc dropPlan {} {
        set each [expr {[pageSize] * 8 / 4}]
        list catchup0 $each omemo catchup1 $each omemo catchup2 $each plain catchup3 $each plain
    }

    test catchup-hist-drop-after-first-page \
        {a drop right after the first page (the peek) is drawn, with a fresh stream after it: the next run leaves the store whole, and nothing decrypted becomes a placeholder} \
        {*}$common -constraints withServer -body {
            start 4 {catchup0 catchup1} 1
            fill [dropPlan]
            arm
            set OnFirstTail { ::test::catchup_hist::drop }
            comeBack
            list [degraded [dict get $Run(firstTail) rows]] [verify {catchup0 catchup1}] \
                [expr {[llength $Run(ends)] >= 2}]
        } -result {0 {} 1}

    test catchup-hist-drop-mid-walk \
        {a drop in the middle of the walk (at its third page), with a fresh stream after it: the next run leaves the store whole, and nothing decrypted becomes a placeholder} \
        {*}$common -constraints withServer -body {
            start 4 {catchup0 catchup1} 1
            fill [dropPlan]
            arm
            set OnPage {3 {
                set ::test::catchup_hist::cut [::test::catchup_hist::snapshot]
                ::test::catchup_hist::drop
            }}
            comeBack
            list [degraded $::test::catchup_hist::cut] [verify {catchup0 catchup1}]
        } -result {0 {}}

    test catchup-hist-resume-mid-walk \
        {a drop in the middle of the walk that the stream resumes (XEP-0198): the store ends whole, nothing decrypted becomes a placeholder} \
        {*}$common -constraints withServer -body {
            start 4 {catchup0 catchup1} 1
            fill [dropPlan]
            arm
            set OnPage {3 {
                set ::test::catchup_hist::cut [::test::catchup_hist::snapshot]
                ::test::catchup_hist::drop 0
            }}
            comeBack
            # Resumed or not is the server's choice; what is asserted is the
            # store. A run whose walk ended before the resumption leaves no
            # second <CatchupDone>, so wait for the link and a quiet store.
            waitUntil {$::test::catchup_hist::Run(resumed) + $::test::catchup_hist::Run(readies) >= 2}
            flush [list catchup0@$HOST]
            awaitComplete
            list [expr {$Run(resumed) >= 1}] [degraded $::test::catchup_hist::cut] \
                [verify {catchup0 catchup1}]
        } -result {1 0 {}}

    test catchup-hist-restart-after-first-page \
        {the account disabled right after its first page (the peek) and enabled again: the second run leaves the store whole, nothing decrypted becomes a placeholder} \
        {*}$common -constraints withServer -body {
            start 4 {catchup0 catchup1}
            fill [dropPlan]
            arm
            set ::test::catchup_hist::restart 0
            set OnFirstTail { after 0 {
                tacky account disable -acc catchupa@example.local
                set ::test::catchup_hist::restart 1
            } }
            tacky account enable -acc $ME
            wait_value ::test::catchup_hist::restart 1 $TIMEOUT
            set cut [dict get $Run(firstTail) rows]
            set Run(complete) 0
            tacky account enable -acc $ME
            awaitComplete
            list [degraded $cut] [verify {catchup0 catchup1}]
        } -result {0 {}}

    # A fresh front end on the same store, as an app killed and started
    # again: a persistent profile (tacky_init -transient 0) in a directory
    # of its own.
    test catchup-hist-new-process-after-first-page \
        {the front end destroyed right after the first page and a new one opened on the same store: its run leaves the store whole, nothing decrypted becomes a placeholder} \
        {*}$common -constraints withServer -body {
            set dir /tmp/catchup-hist-[pid]
            file delete -force $dir
            file mkdir $dir/cfg $dir/data $dir/cache
            set profile [list -transient 0 -config-dir $dir/cfg -data-dir $dir/data -cache-dir $dir/cache]
            start 4 {catchup0 catchup1} 0 $profile
            fill [dropPlan]
            arm
            set ::test::catchup_hist::restart 0
            set OnFirstTail { after 0 { set ::test::catchup_hist::restart 1 } }
            tacky account enable -acc $ME
            wait_value ::test::catchup_hist::restart 1 $TIMEOUT
            set cut [dict get $Run(firstTail) rows]
            disarm
            # Gone as a killed app goes: no device retired, no account
            # disabled (server_tacky_destroy would do both).
            catch {tacky destroy}
            server_tacky {*}$profile
            arm
            catch {tacky account enable -acc $ME}
            awaitComplete
            set r [list [degraded $cut] [verify {catchup0 catchup1}]]
            file delete -force $dir
            set r
        } -result {0 {}}

    # == 4. OMEMO out of order ==================================================

    test catchup-hist-omemo-long-gap-one-device \
        {300 OMEMO messages from one device, more than the peek's page: after the walk every one is decrypted, in order, none a placeholder} \
        {*}$common -constraints withServer -body {
            start 1 {catchup0}
            fill {catchup0 300 omemo}
            arm
            comeBack
            verify {catchup0}
        } -result {}

    # The recipient read the sender's first message before it went away,
    # so the gap is one chain of a session it holds (a key exchange from a
    # device with no session the peek takes whatever its cost: there is
    # nothing to lose). Past the ratchet's bound (the keys a decrypt would keep for the
    # messages before it must fit MAX_SKIPPED_KEYS, 1000: omemo.tcl
    # PeekRefuses), the peek does not open the newest messages: they show
    # as sealed placeholders at the first draw, and the walk, opening the
    # chain in order, gives them their text -- never an unreadable run.
    # The peek's page is read oldest row first, so the gap must put that
    # row past the bound: the page's size (PeekPageMax) on top of the
    # bound, with room.
    variable BEYOND [expr {[info exists ::env(CATCHUP_SEALED_GAP)] ? $::env(CATCHUP_SEALED_GAP)
        : $::tacky_message::PeekPageMax + 1100}]
    test catchup-hist-omemo-gap-beyond-the-skip-bound \
        {an OMEMO gap from one device past the skip bound: the first draw shows the newest as sealed placeholders, and after the walk every message has its text, none unreadable} \
        {*}$common -constraints {withServer lane_F2 walkBringsAll} -body {
            variable BEYOND
            start 1 {catchup0} 0 {} 1
            fill [list catchup0 $BEYOND omemo]
            arm
            set ::test::catchup_hist::sealedAtFirst 0
            set OnFirstTail {
                set ::test::catchup_hist::sealedAtFirst \
                    [expr {[llength [::test::catchup_hist::store sealedRows catchup0@example.local]] > 0}]
            }
            comeBack
            list $::test::catchup_hist::sealedAtFirst [verify {catchup0}]
        } -result {1 {}}

    # == 5. Holes ==============================================================

    # The walk cut short by the page cap (MaxForwardPages, lowered for the
    # case): the user pages back from the tail with `history -before`, as
    # a chat window does, and every message comes, through the hole, from
    # the server; the next connect, uncut, sweeps what is left.
    proc pageBack {chat} {
        variable ME
        variable TIMEOUT
        variable Tag
        set c [tacky client $ME]
        set got {}
        set before ""
        for {set n 0} {$n < 200} {incr n} {
            set ::test::catchup_hist::page ""
            set cmd {apply {{msgs} { set ::test::catchup_hist::page [list ok $msgs] }}}
            set err {apply {{args} { set ::test::catchup_hist::page [list err $args] }}}
            if {$before eq ""} {
                $c message history -chat $chat -limit 50 -command $cmd -onerror $err
            } else {
                $c message history -chat $chat -before $before -limit 50 -command $cmd -onerror $err
            }
            if {$::test::catchup_hist::page eq ""} {
                vwait ::test::catchup_hist::page
            }
            lassign $::test::catchup_hist::page how msgs
            if {$how ne "ok" || ![llength $msgs]} break
            set texts [lmap m $msgs { ::test::helpers::msgText $m }]
            set got [concat $texts $got]
            if {"anchor $Tag" in $texts} break
            set before [dict get [lindex $msgs 0] timestamp]
        }
        set out {}
        foreach t $got {
            if {[string match "$Tag *" $t]} { lappend out $t }
        }
        return $out
    }

    test catchup-hist-cut-walk-pages-back-whole \
        {a run cut short after one walk page: paging back from the tail brings every message of the gap, newest first, and the next connect leaves the store whole} \
        {*}$common -constraints {withServer lane_F1} -setup {
            set ::tacky_message::MaxForwardPages 1
        } -cleanup {
            set ::tacky_message::MaxForwardPages 400
            ::test::catchup_hist::cleanup
        } -body {
            set senders [start 2]
            set each [expr {[pageSize] * 3 / 2}]
            fill [concat {*}[lmap u $senders { list $u $each plain }]]
            arm
            tacky account enable -acc $ME
            wait_value ::test::catchup_hist::Run(doneSeen) 1 $TIMEOUT
            set paged [expr {[pageBack catchup0@$HOST] eq $Sent(catchup0@$HOST)}]
            set ::tacky_message::MaxForwardPages 400
            tacky account disable -acc $ME
            tacky account enable -acc $ME
            awaitComplete
            list $paged [verify]
        } -result {1 {}}

    # Lane F1: the next walk sweeps from its anchor, the newest citizen of
    # all chats, so the `newer` hole the cut run left above another chat's
    # newest, below that anchor, stays where history is known.
    test catchup-hist-cut-walk-next-connect-sweeps \
        {a run cut short by the page cap leaves holes; the next connect, uncut, leaves the store whole with no hole in known history} \
        {*}$common -constraints {withServer lane_F1} -setup {
            set ::tacky_message::MaxForwardPages 1
        } -cleanup {
            set ::tacky_message::MaxForwardPages 400
            ::test::catchup_hist::cleanup
        } -body {
            set senders [start 2]
            set each [expr {[pageSize] * 3 / 2}]
            fill [concat {*}[lmap u $senders { list $u $each plain }]]
            arm
            tacky account enable -acc $ME
            wait_value ::test::catchup_hist::Run(doneSeen) 1 $TIMEOUT
            set cut [expr {[lindex $Run(ends) 0 1] == 0}]
            set ::tacky_message::MaxForwardPages 400
            tacky account disable -acc $ME
            tacky account enable -acc $ME
            awaitComplete
            list $cut [verify]
        } -result {1 {}}

    # == 7. Quiet while syncing =================================================

    # Every element the recipient writes, in order, with the run's marks
    # between them (the live console, connection.tcl -onconsole).
    variable Chatter {}
    proc OnChatter {dir xml args} {
        variable Chatter
        if {$dir eq "out"} { lappend Chatter [list out $xml] }
    }

    # What an archived row could make this client say to its sender, by
    # kind: a receipt, a chat marker, an XEP-0490 publish, a vCard or avatar
    # ask, a disco#info ask. "" for anything else.
    proc chatter {xml} {
        if {[string match *urn:xmpp:mds:displayed:0* $xml] && [string match *<publish* $xml]} { return mds }
        if {[string match *urn:xmpp:receipts* $xml] && [string match *<received* $xml]} { return receipt }
        if {[string match *urn:xmpp:chat-markers:0* $xml]
                && [regexp {<(received|displayed|acknowledged)\M} $xml]} { return marker }
        if {[regexp {vcard-temp|urn:ietf:params:xml:ns:vcard-4.0|urn:xmpp:avatar:} $xml]} { return vcard }
        if {[string match *disco#info* $xml] && [string match "<iq*" $xml]} { return disco }
        return ""
    }

    proc toBare {xml} {
        if {[regexp {^<[a-z]+[^>]*\sto=['"]([^'"/]+)} $xml -> to]} { return $to }
        return ""
    }

    test catchup-hist-quiet-until-settled \
        {between <Ready> and the account's <CatchupDone> the client sends its senders no marker, receipt, MDS publish, vCard or disco ask for archived messages; after it, at most one of each kind per sender} \
        {*}$common -constraints withServer -body {
            variable Chatter
            set senders [start 10 {catchup0 catchup1}]
            fill [concat {catchup0 30 omemo catchup1 30 omemo} \
                {*}[lmap u [lrange $senders 2 end] { list $u 30 plain }]]
            set c [tacky client $ME]
            set Chatter {}
            arm
            $c conn configure -onconsole ::test::catchup_hist::OnChatter
            $c bus subscribe catchup_hist_q <Ready> {apply {args {
                lappend ::test::catchup_hist::Chatter ready
            }}}
            set dl [tacky listen message <CatchupDone> -acc $ME -jid "" {apply {{ev} {
                lappend ::test::catchup_hist::Chatter done
            }}}]
            comeBack
            flush [list $ME]
            $c conn console 0
            $c bus unsubscribe catchup_hist_q
            tacky unlisten $dl
            set peers [lmap u $senders { string cat $u @ $HOST }]
            set phase before
            set early {}
            set late {}
            foreach e $Chatter {
                if {$e eq "ready"} { set phase syncing; continue }
                if {$e eq "done"} { set phase after; continue }
                lassign $e dir xml
                set kind [chatter $xml]
                set to [toBare $xml]
                if {$kind eq "" || $to ni $peers} continue
                if {$phase eq "syncing"} { lappend early "$kind $to" }
                if {$phase eq "after"} { dict incr late "$kind $to" }
            }
            set twice [dict keys [dict filter $late script {k v} { expr {$v > 1} }]]
            list [lsort -unique $early] $twice [verify {catchup0 catchup1}]
        } -result {{} {} {}}

    # == 9. Messages in flight across the reconnect ===========================

    # $n plain messages from sender $u, one every $gapMs on the event
    # loop from now on, the recipient signing in again meanwhile: some land
    # before the run's newest page, some between it and the server's
    # taking our initial presence (AskGap), the rest live.
    proc trickle {u n gapMs} {
        variable HOST
        variable ME
        variable Sent
        variable Tag
        set ::test::catchup_hist::trickled 0
        for {set i 0} {$i < $n} {incr i} {
            set body "$Tag $u $i"
            set id $Tag-$u-$i
            lappend Sent($u@$HOST) $body
            after [expr {$i * $gapMs}] [list apply {{u body id} {
                [tacky client $u@$::test::catchup_hist::HOST] conn writeImmediate [j message -type chat \
                        -to $::test::catchup_hist::ME -id $id {
                    j body -body $body
                    j origin-id -ns urn:xmpp:sid:0 -id $id
                }]
                incr ::test::catchup_hist::trickled
            }} $u $body $id]
        }
    }

    # GTK-A's check (2026-11-28): a contact's 120 messages written back to
    # back while the account signs in again; one archived after the run's
    # newest page was cut and before the server had our presence was
    # delivered neither live nor by the page, and never stored.
    test catchup-hist-messages-in-flight-across-the-reconnect-are-all-stored \
        {120 messages a contact writes while the account signs in again, some before the run's newest page, some after it and before the server has our presence, some live, are all stored once each, in order} \
        {*}$common -constraints withServer -body {
            set senders [start 1]
            arm
            trickle catchup0 120 2
            after 40 [list tacky account enable -acc $ME]
            awaitComplete
            wait_value ::test::catchup_hist::trickled 120 $TIMEOUT
            flush [list catchup0@$HOST]
            flush [list $ME]
            catch {waitUntil {[llength [tagged catchup0@$HOST]] >= 120} 10000}
            verify
        } -result {}
}
